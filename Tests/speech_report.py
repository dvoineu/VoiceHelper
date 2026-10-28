"""Summarize actual anonymous native ASR/VAD corpus measurements, including errors."""
import argparse
import collections
import json
import math
from pathlib import Path


def percentile(values, fraction):
    return sorted(values)[max(0, math.ceil(len(values) * fraction) - 1)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    args = parser.parse_args()
    results = [json.loads((args.folder / ('results-' + split + '.json')).read_text()) for split in ['calibration', 'holdout']]
    print('| Split/model | Speech output before→after | VAD speech rejected | False non-speech text before→after | Added VAD p50/p95 ms | WER before→after | CER before→after |')
    print('|---|---:|---:|---:|---:|---:|---:|')
    for data in results:
        for model in sorted({r['model'] for r in data['rows']}):
            rows = [r for r in data['rows'] if r['model'] == model]
            speech = [r for r in rows if r['label'] == 'speech']
            noise = [r for r in rows if r['label'] == 'nonSpeech']
            reject = sum(r['vad'] == 'nonSpeech' for r in speech)
            outputs = [sum(bool(r[k]) for r in speech) for k in ['baseline', 'candidate']]
            false = [sum(bool(r[k]) for r in noise) for k in ['baseline', 'candidate']]
            times = [r['vad_ms'] for r in rows]
            wer = [sum(r[k + '_wer'] for r in speech) / len(speech) for k in ['baseline', 'candidate']]
            cer = [sum(r[k + '_cer'] for r in speech) / len(speech) for k in ['baseline', 'candidate']]
            print(f"| {data['split']}/{model} | {outputs[0]}→{outputs[1]} /{len(speech)} | {reject}/{len(speech)} | {false[0]}→{false[1]} /{len(noise)} | {percentile(times,.5):.2f}/{percentile(times,.95):.2f} | {wer[0]:.3f}→{wer[1]:.3f} | {cer[0]:.3f}→{cer[1]:.3f} |")
            print('<!-- decisions', dict(collections.Counter(r['vad'] for r in speech)), '-->')
    print('\nSpeech cases with no candidate text (not hidden):')
    for data in results:
        for r in data['rows']:
            if r['label'] == 'speech' and not r['candidate']:
                print(f"- {r['model']} / {r['id']}: VAD={r['vad']}, raw={r['raw_asr']!r}, outcome={r['failure']}")


if __name__ == '__main__':
    main()
