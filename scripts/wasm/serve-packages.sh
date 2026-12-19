#!/bin/bash
set -eu
cd "$HOME/Library/Caches/rootshell/wasm-tools/public"
exec python3 -m http.server 8080 --bind "${1:-127.0.0.1}"
