"""Measure main/current HTTP upload memory with public synthetic PCM on localhost.

Audio stays in RAM in both client and server; no credentials or external network.
The 30-minute input is a legacy/manual recording, beyond the new live capture cap.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import argparse
import subprocess
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]

WRAPPER = r'''
import Foundation
import AVFoundation
import Darwin
enum AudioRecorder {
 static let sampleRate: Double = 16000
 struct Recording { let samples: [Float]; let duration: TimeInterval }
}
'''

BENCH = r'''
func report(_ seconds: Int, _ stage: String) {
 var info = mach_task_basic_info(), n = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
 let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n) } }
 var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
 print("HTTP_AUDIO_SECONDS=\(seconds) STAGE=\(stage) RSS=\(result == KERN_SUCCESS ? info.resident_size : 0) MAX_RSS=\(usage.ru_maxrss)")
}
@main struct Benchmark {
 static func main() async throws {
  let port = CommandLine.arguments[1]
  for seconds in [60,600,1800] {
   let samples = [Float](repeating: 0.1, count: seconds * 16000)
   report(seconds, "pcm-ready")
   let text = try await OpenAITranscriber.transcribe(.init(samples: samples, duration: Double(seconds)),
    config: .init(baseURL: "http://127.0.0.1:\(port)", apiKey: "fixture", model: "fixture", language: nil))
   guard text == "complete" else { fatalError("incomplete response") }
   report(seconds, "uploaded")
  }
 }
}
'''


class Sink(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        remaining = int(self.headers["Content-Length"])
        while remaining:
            data = self.rfile.read(min(remaining, 32768))
            if not data:
                return
            remaining -= len(data)
        data = b'{"text":"complete"}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def source(path, ref=None):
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
    server = ThreadingHTTPServer(("127.0.0.1", 0), Sink)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix="vh11-http-") as temp:
            for name, ref in [("baseline", args.baseline), ("streamed", None)]:
                encoding = source("Sources/Frazia/AudioRecorder.swift", ref)
                encoding = encoding[encoding.index("enum AudioEncoding"):]
                error = source("Sources/Frazia/WhisperLocalTranscriber.swift", ref)
                error = error[error.index("enum TranscriptionError"):error.index("/// Local speech-to-text")]
                code = WRAPPER + error + encoding + source("Sources/Frazia/TranscriptionDeadline.swift", ref)
                code += source("Sources/Frazia/ResourceLimits.swift")
                if ref is None:
                    code += source("Sources/Frazia/MultipartAudioBody.swift")
                code += source("Sources/Frazia/OpenAITranscriber.swift", ref) + BENCH
                path = Path(temp) / (name + ".swift")
                executable = Path(temp) / name
                path.write_text(code)
                subprocess.run(["swiftc", "-parse-as-library", "-O", str(path), "-o", str(executable)], cwd=ROOT, check=True)
                print(f"\n{name} ({ref or 'working tree'})", flush=True)
                subprocess.run(["/usr/bin/time", "-l", str(executable), str(server.server_port)], check=True)
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    main()
