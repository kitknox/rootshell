#!/bin/bash
# Run on macOS with Xcode. Optionally pass two bundled theme names for the animation.
# Pass --all for a smoke render of every theme instead of the gallery.
set -euo pipefail
cd "$(dirname "$0")/../.."
scene=rootshell/UI/Settings/Appearance
out=.build/theme-room
mkdir -p "$out"
swiftc -module-cache-path "$out/cache" -parse-as-library \
    "$scene"/PreviewRGB.swift "$scene"/ThemeRoom{Model,Scene,Painter*}.swift \
    scripts/theme-room/Render.swift -o "$out/render"
"$out/render" "$@"
