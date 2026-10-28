"""Generate anonymized speech/no-speech fixtures locally; no user recording/API.

Apple Milena/Samantha/Whisper audio is generated into /tmp only, not redistributed.
The checked-in manifest/text/recipe, seed, voice/OS metadata and WAV hashes identify
this focused corpus. Synthetic Whisper voice is not human whisper qualification.
"""
import argparse
from array import array
import hashlib
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import wave

ROOT = Path(__file__).resolve().parents[1]
RATE = 16000


def read(path):
    with wave.open(str(path), 'rb') as source:
        assert source.getnchannels() == 1 and source.getsampwidth() == 2 and source.getframerate() == RATE
        values = array('h', source.readframes(source.getnframes()))
        if sys.byteorder != 'little':
            values.byteswap()
        return [v / 32768 for v in values]


def write(path, samples):
    values = array('h', (round(max(-1, min(1, x)) * 32767) for x in samples))
    if sys.byteorder != 'little':
        values.byteswap()
    with wave.open(str(path), 'wb') as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(RATE)
        output.writeframes(values.tobytes())


def normalize(samples, peak=0.5):
    maximum = max(map(abs, samples), default=0)
    return [x * peak / maximum for x in samples] if maximum else samples


def synthesize(item, folder):
    parts = item.get('parts') or [[item['voice'], item['text']]]
    samples = []
    for index, (voice, text) in enumerate(parts):
        path = folder / f"{item['id']}-source-{index}.wav"
        subprocess.run(['/usr/bin/say', '-v', voice, '-r', '175', '--file-format=WAVE',
                        '--data-format=LEI16@16000', '-o', str(path), text], check=True)
        if samples:
            samples += [0.0] * 1600
        samples += read(path)
    samples = normalize(samples)
    if item['id'].endswith('_short'):
        active = [i for i, value in enumerate(samples) if abs(value) > .005]
        samples = samples[max(0, active[0] - 160):min(len(samples), active[-1] + 161)]
    return samples, ' '.join(text for _, text in parts)


def controls():
    count = 32000
    rng = random.Random(1200)
    white = [rng.gauss(0, .1) for _ in range(count)]
    low = 0
    pink = []
    for value in white:
        low = .99 * low + .01 * value
        pink.append(low)
    burst = [white[i] if 12000 <= i < 15200 else white[i] * .001 for i in range(count)]
    click = [0.0] * count
    click[16000] = .8
    return {'silence_1s': [0.0] * RATE, 'silence_5s': [0.0] * (5 * RATE),
            'dc': [.1] * count, 'white': normalize(white, .2), 'pink': normalize(pink, .2),
            'hum': [.2 * math.sin(2 * math.pi * 50 * i / RATE) for i in range(count)],
            'click': click, 'burst': burst,
            'beep': [.2 * math.sin(2 * math.pi * 1000 * i / RATE) for i in range(RATE)]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=Path('/tmp/voicehelper-speech-corpus-v1'))
    args = parser.parse_args()
    folder = args.output.resolve()
    folder.mkdir(parents=True, exist_ok=True)
    definition = json.loads((ROOT / 'Tests/Fixtures/speech-corpus.json').read_text())
    rows = []

    def add(identifier, samples, expected, language, split, label, base, variant):
        path = folder / (identifier + '.wav')
        write(path, samples)
        rows.append(dict(id=identifier, file=path.name, expected=expected, language=language, split=split,
                         label=label, base=base, variant=variant, duration=len(samples) / RATE,
                         sha256=hashlib.sha256(path.read_bytes()).hexdigest()))

    for item in definition['utterances']:
        samples, expected = synthesize(item, folder)
        for gain in [1, .1, .01, .001]:
            variant = 'gain-' + str(gain)
            add(item['id'] + '-' + variant, [v * gain for v in samples], expected, item['language'], item['split'], 'speech', item['id'], variant)
        rng = random.Random(1200)
        rms = math.sqrt(sum(x * x for x in samples) / len(samples))
        noisy = normalize([x + rng.gauss(0, rms / math.sqrt(10)) for x in samples])
        add(item['id'] + '-noise', noisy, expected, item['language'], item['split'], 'speech', item['id'], 'noise-10dB')
        middle = len(samples) // 2
        paused = [0.0] * 6400 + samples[:middle] + [0.0] * 4000 + samples[middle:] + [0.0] * 6400
        add(item['id'] + '-pause', paused, expected, item['language'], item['split'], 'speech', item['id'], 'pause')
    for name, samples in controls().items():
        for gain in [1, .01]:
            add(name + '-' + str(gain), [v * gain for v in samples], '', 'auto',
                'calibration' if name in ['silence_1s', 'white', 'click'] else 'holdout', 'nonSpeech', name, str(gain))
    metadata = dict(version=definition['version'], synthesis='macOS say; Milena/Samantha/Whisper, 175wpm',
                    os=subprocess.check_output(['sw_vers'], text=True).strip(), sample_rate=RATE,
                    seed=1200, cases=rows)
    (folder / 'manifest.json').write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
    print(f"{len(rows)} fixtures; {len(definition['utterances'])} distinct synthetic utterances; {folder / 'manifest.json'}")


if __name__ == '__main__':
    main()
