"""One-request loopback fixture for the manual Issue #8 recovery scenario.

Run after SessionProcessTests/testWorker in long-offline mode, then run that
worker in long-retry mode. Only public WAV data and a fake key are accepted.
"""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json


class Fixture(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        assert self.path == "/v1/audio/transcriptions"
        assert self.headers["Authorization"] == "Bearer fixture-current-key"
        assert b"fixture-model" in body and b"en\r\n" in body
        assert len(body) > 1920000
        response = json.dumps({"text": "Public fixture recovered after offline restart."}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)
        print("RECOVERY_SERVER one request: original model/language, current fixture key, 60s WAV", flush=True)

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    server = HTTPServer(("127.0.0.1", 14683), Fixture)
    server.handle_request()
    server.server_close()
