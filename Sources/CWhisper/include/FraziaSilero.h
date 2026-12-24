#ifndef FRAZIA_SILERO_H
#define FRAZIA_SILERO_H
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// One state per recording. Input weights must be the verified Silero 6.2.0 GGML resource.
typedef struct FraziaSilero FraziaSilero;
FraziaSilero * frazia_silero_create(const void * data, size_t length);
void frazia_silero_free(FraziaSilero * context);
/// Process 1...16384 normalized samples in order. Only the final block may need zero padding.
/// Returns the number of 512-sample frames written to probabilities, or zero on error.
int frazia_silero_run(FraziaSilero * context, const float * samples, int count,
                      float * probabilities, int capacity);

#ifdef __cplusplus
}
#endif
#endif
