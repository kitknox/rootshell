#!/usr/bin/env python3
"""Serve a single interrupted esbuild download, then the real packages on retry."""
from http.server import SimpleHTTPRequestHandler, HTTPServer
from pathlib import Path
import os

os.chdir(Path.home() / "Library/Caches/rootshell/wasm-tools/public")


class InterruptOnce(SimpleHTTPRequestHandler):
    interrupted = False

    def copyfile(self, source, outputfile):
        if not InterruptOnce.interrupted and self.path.startswith("/wasm/esbuild/") and self.path.endswith("/package.zip"):
            InterruptOnce.interrupted = True
            self.close_connection = True
            outputfile.write(source.read(4096))
            return
        super().copyfile(source, outputfile)


with HTTPServer(("127.0.0.1", 8081), InterruptOnce) as server:
    server.serve_forever()
