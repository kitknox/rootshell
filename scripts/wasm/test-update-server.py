#!/usr/bin/env python3
"""Serve a single interrupted esbuild download, then the real packages on retry."""
from http.server import SimpleHTTPRequestHandler, HTTPServer
from pathlib import Path
import os

os.chdir(Path.home() / "Library/Caches/rootshell/wasm-tools/public")


class InterruptOnce(SimpleHTTPRequestHandler):
    interrupted = False

    def do_GET(self):
        if not InterruptOnce.interrupted and self.path.startswith("/wasm/esbuild/") and self.path.endswith("/package.zip"):
            InterruptOnce.interrupted = True
            body = Path(self.translate_path(self.path)).read_bytes()[:4096]
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()


with HTTPServer(("127.0.0.1", 8081), InterruptOnce) as server:
    server.serve_forever()
