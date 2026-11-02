"""Compare actual main/current capture code with accelerated 1/10/30-minute PCM.

No microphone, network, model, audio file or user settings are used. Swift sources
and executables exist only in a temporary directory. Output is aggregate RSS/time.
"""
from pathlib import Path
import argparse
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

WRAPPER = r'''
import Foundation
import AVFoundation
import Darwin
func log(_ text: String) {}
enum AudioInterruption: String { case deviceUnavailable, inputChanged, configurationChanged, conversionFailed, inputStalled, systemSleep, recordingLimit }
enum AudioRecorder { static let sampleRate: Double = 16000
struct Recording { let samples: [Float]; let duration: TimeInterval; var interruption: AudioInterruption? = nil }
enum RecorderError: Error { case conversion }
}
'''

BENCH = r'''
func report(_ at: Int, count: Int = 0) {
 var info = mach_task_basic_info(), n = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
 let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n) } }
 print("CAPTURE_AUDIO_SECONDS=\(at) RSS=\(result == KERN_SUCCESS ? info.resident_size : 0) FRAMES=\(count)")
}
let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
input.frameLength = 16000; input.floatChannelData![0].update(repeating: 0.1, count: 16000)
let capture = try AudioCaptureBuffer(format: format, onLevel: nil, onChunk: nil, onInterruption: { print("INTERRUPTION=\($0.rawValue)") })
report(0)
for second in 1...1800 { capture.consume(input); if [60,600,1800].contains(second) { report(second) } }
let result = capture.finish()
report(1800, count: result.samples.count)
'''

def source(path, ref):
    if ref:
        probe = subprocess.run(["git", "cat-file", "-e", f"{ref}:{path}"], cwd=ROOT, capture_output=True)
        if probe.returncode:
            path = path.replace("Sources/Frazia/", "Sources/VoiceHelper/")
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT, text=True)
    return (ROOT / path).read_text()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="4d750a99c35abda46468021de4d4ee0046b1c35d")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vh11-capture-") as temp:
        for name, ref in [("baseline", args.baseline), ("bounded", None)]:
            recorder = source("Sources/Frazia/AudioRecorder.swift", ref)
            chunks = recorder[recorder.index("struct PCMChunkBuffer"):recorder.index("/// Lifecycle")]
            capture = source("Sources/Frazia/AudioCaptureEngine.swift", ref)
            capture = capture[capture.index("final class AudioCaptureBuffer"):]
            limits = "enum ResourceLimits { static let recordingSamples = 9600000; static let convertedBlockFrames = 65536 }\n"
            path = Path(temp) / (name + ".swift")
            executable = Path(temp) / name
            path.write_text(WRAPPER + chunks + limits + capture + BENCH)
            subprocess.run(["swiftc", "-O", str(path), "-o", str(executable)], cwd=ROOT, check=True)
            print(f"\n{name} ({ref or 'working tree'})", flush=True)
            subprocess.run(["/usr/bin/time", "-l", str(executable)], check=True)


if __name__ == "__main__":
    main()
