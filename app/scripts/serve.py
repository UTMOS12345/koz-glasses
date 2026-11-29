#!/usr/bin/env python3
"""Linux/Mac version of serve.ps1: serves browser/ on http://localhost:8080
and proxies /proxy/gemini/* and /proxy/groq/* to the AI providers (they block
direct browser calls via CORS). Standard library only. Listens on localhost
only, so browser/config.js (API keys) is not exposed to the network.

Run:  python3 scripts/serve.py        (then open http://localhost:8080)
"""
import http.server
import os
import sys
import urllib.error
import urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "browser")
PROXIES = {
    "/proxy/gemini/": "https://generativelanguage.googleapis.com/",
    "/proxy/groq/": "https://api.groq.com/",
}


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".wasm": "application/wasm",
        ".js": "application/javascript; charset=utf-8",
        ".gz": "application/octet-stream",  # tesseract unpacks it itself
    }

    def __init__(self, *a, **kw):
        super().__init__(*a, directory=ROOT, **kw)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def do_POST(self):
        prefix = next((p for p in PROXIES if self.path.startswith(p)), None)
        if not prefix:
            self.send_error(404)
            return
        target = PROXIES[prefix] + self.path[len(prefix):]
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        req = urllib.request.Request(target, data=body, method="POST")
        req.add_header("Content-Type", "application/json")
        req.add_header("Accept", "application/json")
        # Groq's Cloudflare rejects Python's default "Python-urllib" agent (error 1010 -> HTTP 403)
        req.add_header("User-Agent", "glasses-ocr-proxy/1.0")
        if self.headers.get("Authorization"):
            req.add_header("Authorization", self.headers["Authorization"])
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                status, data = r.status, r.read()
        except urllib.error.HTTPError as e:
            status, data = e.code, e.read()
        except Exception as e:  # network down etc.
            status, data = 502, ('{"error":{"message":"proxy: %s"}}' % e).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(f"Glasses OCR web: http://localhost:{port}/   (Ctrl+C to stop)")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
