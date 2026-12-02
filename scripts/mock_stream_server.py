#!/usr/bin/env python3
"""Lokaler Mock-Streamserver für den Stream-Simulationstest (CI). Fehlerbilder statt echter Anbieter.
  /ok.m3u8       -> Weiterleitung auf Apples öffentlichen Test-HLS-Stream
  /404.m3u8      -> HTTP 404
  /empty.m3u8    -> 200 ohne Inhalt
  /garbage.m3u8  -> 200 mit Müll
  /slow.m3u8     -> antwortet erst nach 40 s
  /flap.m3u8     -> wechselt zwischen 503 und leerer Playlist
"""
import sys, time, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OK = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8"
flap = {"n": 0}

class H(BaseHTTPRequestHandler):
    def log_message(self, fmt, *a):
        sys.stderr.write("mock %s %s\n" % (self.command, self.path))

    def _send(self, code, body=b"", ctype="application/vnd.apple.mpegurl", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self): self.do_GET()

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/ok.m3u8":
            self._send(302, extra={"Location": OK})
        elif path == "/404.m3u8":
            self._send(404, b"not found", "text/plain")
        elif path == "/empty.m3u8":
            self._send(200)
        elif path == "/garbage.m3u8":
            self._send(200, b"<html>kein Stream</html>", "text/html")
        elif path == "/slow.m3u8":
            time.sleep(40)
            self._send(200)
        elif path == "/flap.m3u8":
            flap["n"] += 1
            if flap["n"] % 2:
                self._send(503, b"busy", "text/plain")
            else:
                self._send(200, b"#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-ENDLIST\n")
        else:
            self._send(404, b"?", "text/plain")

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8099
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
