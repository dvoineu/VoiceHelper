// Accelerate implementation of the pinned 16 kHz Silero 6.2.0 network.
// Batch the independent convolutions, keeping the LSTM continuous across blocks.
// See Resources/SpeechDetection/PROVENANCE.txt for the model and license.
#include <Accelerate/Accelerate.h>
#include "FraziaSilero.h"
#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

enum { frames = 32, window = 512, hidden = 128, gates = 4 * hidden };

struct FraziaSilero {
    float basis[258 * 256];
    float conv0[128 * 129 * 3], bias0[128];
    float conv1[64 * 128 * 3], bias1[64];
    float conv2[64 * 64 * 3], bias2[64];
    float conv3[128 * 64 * 3], bias3[128];
    float input[gates * hidden], recurrent[gates * hidden];
    float biasI[gates], biasH[gates], output[hidden], offset;
    float h[hidden], c[hidden];
    // Scratch sized for the widest layer, reused across blocks.
    float columns[frames * 4 * 3 * 129], values[frames * 4 * 258];
};

typedef struct { const unsigned char * cursor, * end; } Reader;

static int word(Reader * r) {
    if (r->end - r->cursor < 4) return -1;
    int32_t value;
    memcpy(&value, r->cursor, 4);
    r->cursor += 4;
    return value;
}

// GGML VAD stores tensors consecutively without alignment padding. Validate
// names, dimensions and types before copying into aligned Float32 buffers.
static bool tensor(Reader * r, const char * name, int type, int d0, int d1, int d2, float * dst) {
    int rank = (d0 > 0) + (d1 > 0) + (d2 > 0);
    int len = (int) strlen(name);
    if (word(r) != rank || word(r) != len || word(r) != type) return false;
    int dims[] = {d0, d1, d2}, elements = 1;
    for (int i = 0; i < rank; ++i) {
        if (word(r) != dims[i]) return false;
        elements *= dims[i];
    }
    int bytes = elements * (type == 1 ? 2 : 4);
    if (r->end - r->cursor < len + bytes || memcmp(r->cursor, name, len) != 0) return false;
    r->cursor += len;
    if (type == 1) {
        for (int i = 0; i < elements; ++i) {
            __fp16 value;
            memcpy(&value, r->cursor + 2 * i, 2);
            dst[i] = value;
        }
    } else {
        memcpy(dst, r->cursor, bytes);
    }
    r->cursor += bytes;
    return true;
}

FraziaSilero * frazia_silero_create(const void * data, size_t length) {
    if (!data || length != 885098) return NULL;
    const unsigned char * start = data;
    if (memcmp(start, "lmgg\x0a\0\0\0silero-16k", 18) != 0) return NULL;
    Reader r = {start + 18, start + length};
    const int header[] = {6, 2, 0, window, 64, 4, 129,128,3, 128,64,3, 64,64,3, 64,128,3,
                          hidden, hidden, hidden, 1};
    for (size_t i = 0; i < sizeof(header) / sizeof(*header); ++i) {
        if (word(&r) != header[i]) return NULL;
    }
    FraziaSilero * s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    if (!tensor(&r, "_model.encoder.0.reparam_conv.weight", 1, 3, 129, 128, s->conv0) ||
        !tensor(&r, "_model.encoder.0.reparam_conv.bias", 0, 128, 0, 0, s->bias0) ||
        !tensor(&r, "_model.encoder.1.reparam_conv.weight", 1, 3, 128, 64, s->conv1) ||
        !tensor(&r, "_model.encoder.1.reparam_conv.bias", 0, 64, 0, 0, s->bias1) ||
        !tensor(&r, "_model.encoder.2.reparam_conv.weight", 1, 3, 64, 64, s->conv2) ||
        !tensor(&r, "_model.encoder.2.reparam_conv.bias", 0, 64, 0, 0, s->bias2) ||
        !tensor(&r, "_model.encoder.3.reparam_conv.weight", 1, 3, 64, 128, s->conv3) ||
        !tensor(&r, "_model.encoder.3.reparam_conv.bias", 0, 128, 0, 0, s->bias3) ||
        !tensor(&r, "_model.decoder.rnn.weight_ih", 0, hidden, gates, 0, s->input) ||
        !tensor(&r, "_model.decoder.rnn.weight_hh", 0, hidden, gates, 0, s->recurrent) ||
        !tensor(&r, "_model.decoder.rnn.bias_ih", 0, gates, 0, 0, s->biasI) ||
        !tensor(&r, "_model.decoder.rnn.bias_hh", 0, gates, 0, 0, s->biasH) ||
        !tensor(&r, "_model.decoder.decoder.2.weight", 1, hidden, 0, 0, s->output) ||
        !tensor(&r, "_model.decoder.decoder.2.bias", 0, 0, 0, 0, &s->offset) ||
        !tensor(&r, "_model.stft.forward_basis_buffer", 1, 256, 1, 258, s->basis) ||
        r.cursor != r.end) {
        free(s);
        return NULL;
    }
    return s;
}

void frazia_silero_free(FraziaSilero * s) { free(s); }

static void multiply(int rows, int in, int out, const float * x, const float * w, float * y) {
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, rows, out, in, 1, x, in, w, in, 0, y, out);
}

// GGML's convolution gathers Float16 inputs in [channel, tap] order.
static void convolution(FraziaSilero * s, int batch, int width, int stride, int in, int out,
                        const float * weights, const float * bias) {
    int steps = (width + stride - 1) / stride;
    float * dest = s->columns;
    for (int b = 0; b < batch; ++b) {
        for (int t = 0; t < width; t += stride) {
            const float * src = s->values + (b * width + t) * in;
            for (int ch = 0; ch < in; ++ch) {
                *dest++ = t > 0 ? src[ch - in] : 0;
                *dest++ = src[ch];
                *dest++ = t + 1 < width ? src[ch + in] : 0;
            }
        }
    }
    multiply(batch * steps, in * 3, out, s->columns, weights, s->values);
    for (int i = 0; i < batch * steps; ++i) {
        float * row = s->values + i * out;
        for (int j = 0; j < out; ++j) {
            float x = row[j] + bias[j];
            row[j] = x < 0 ? 0 : (width == 1 ? x : (float)(__fp16)x);
        }
    }
}

// One sequential step per frame. Compute the cell and hidden state in place.
static float decode(FraziaSilero * s, const float * projected) {
    float g[gates], candidate[hidden], cell[hidden];
    cblas_sgemv(CblasRowMajor, CblasNoTrans, gates, hidden, 1, s->recurrent, hidden, s->h, 1, 0, g, 1);
    for (int i = 0; i < gates; ++i)
        g[i] = (g[i] + s->biasH[i]) + (projected[i] + s->biasI[i]);
    const int n = hidden, m = gates;
    vvtanhf(candidate, g + 2*n, &n);
    vDSP_vneg(g, 1, g, 1, m);
    vvexpf(g, g, &m);
    for (int i = 0; i < n; ++i) {
        s->c[i] = s->c[i] / (1 + g[n+i]) + candidate[i] / (1 + g[i]);
    }
    vvtanhf(cell, s->c, &n);
    float score = s->offset;
    for (int i = 0; i < n; ++i) {
        float h = cell[i] / (1 + g[3*n+i]);
        if (!isfinite(h)) return NAN;
        s->h[i] = h;
        score += (float)(__fp16)(h > 0 ? h : 0) * s->output[i];
    }
    return 1 / (1 + expf(-score));
}

int frazia_silero_run(FraziaSilero * s, const float * samples, int count, float * probabilities, int capacity) {
    if (!s || !samples || !probabilities || count <= 0 || count > frames * window) return 0;
    int batch = (count + window - 1) / window;
    if (batch > capacity) return 0;
    // Four 256-point windows per frame with 64 samples of reflection on each side.
    for (int b = 0; b < batch; ++b) {
        float padded[window + 128];
        for (int i = 0; i < window; ++i) {
            int idx = b * window + i;
            padded[64+i] = idx < count ? (float)(__fp16)samples[idx] : 0;
        }
        for (int i = 1; i <= 64; ++i) {
            padded[64-i] = padded[64+i];
            padded[63+window+i] = padded[63+window-i];
        }
        for (int j = 0; j < 4; ++j)
            memcpy(s->columns + (b*4+j)*256, padded + j*128, 256 * sizeof(float));
    }
    // Keep the worker single threaded and restore its settings before handing it back to GCD.
    const enum BLAS_THREADING previous = BLASGetThreading();
    BLASSetThreading(BLAS_THREADING_SINGLE_THREADED);
    multiply(batch*4, 256, 258, s->columns, s->basis, s->values);
    for (int i = 0; i < batch*4; ++i) {
        for (int j = 0; j < 129; ++j) {
            float real = s->values[i*258+j], imag = s->values[i*258+129+j];
            s->values[i*129+j] = (float)(__fp16)sqrtf(real*real + imag*imag);
        }
    }
    convolution(s, batch, 4, 1, 129, 128, s->conv0, s->bias0);
    convolution(s, batch, 4, 2, 128, 64, s->conv1, s->bias1);
    convolution(s, batch, 2, 2, 64, 64, s->conv2, s->bias2);
    convolution(s, batch, 1, 1, 64, 128, s->conv3, s->bias3);
    multiply(batch, hidden, gates, s->values, s->input, s->columns);
    for (int i = 0; i < batch; ++i) probabilities[i] = decode(s, s->columns + i*gates);
    BLASSetThreading(previous);
    return batch;
}
