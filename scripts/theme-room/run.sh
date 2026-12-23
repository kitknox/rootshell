#!/bin/bash
# Run on macOS with Xcode. Optionally pass two bundled theme names for the animation.
# Pass --all for render, crop and Reduce Motion checks across the catalog.
# --tour makes a looping GIF of 12 rooms, including their touch effects.
# --playback exercises 105 frames per theme at 30 fps (about 26 minutes).
set -euo pipefail
cd "$(dirname "$0")/../.."
scene=rootshell/UI/Settings/Appearance
out=.build/theme-room
mkdir -p "$out"
xcrun -sdk macosx metal -c "$scene"/ThemeRoomLight.metal -o "$out/room.air"
xcrun -sdk macosx metallib "$out/room.air" -o "$out/room.metallib"
swiftc -module-cache-path "$out/cache" -parse-as-library \
    "$scene"/PreviewRGB.swift "$scene"/ThemeRoom{Model,Scene,Picture,Outlook,Painter*}.swift "$scene"/RetrieverPortrait.swift \
    "$scene"/../Scenery/Scenic*.swift \
    scripts/theme-room/{Render,Checks,Playback}.swift -o "$out/render"
"$out/render" "$@"
