#!/bin/bash
# Build the render bench host and run it in a headless simulator.
#
# Usage:
#   scripts/render-bench/run.sh [--build-kit] [--ghostty-source <path>]
#       [--kit <GhosttyKitAppStore.xcframework>] [--device <name or udid>]
#       [--label <name>] [--keep] [-- <bench options>]
#
# Bench options (after --):
#   --scenarios a,b,c   subset of scenarios (default: all)
#   --seconds N         measured window per scenario (default 8)
#   --panes N           surfaces running the scenario side by side
#   --flags N           ghostty_render_debug_set_flags bits (see ghostty.h)
#   --opacity X         background-opacity
#   --contrast          enable color-preserving text contrast
#   --blending MODE     native (default), linear, or linear-corrected
#   --config LINE       extra config line, such as "cursor-line = true"
#
# Results land in .build/render-bench/results/<label>.jsonl and are printed
# as a table. Compare two runs with scripts/render-bench/compare.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/.build/render-bench"
GHOSTTY_SOURCE="${GHOSTTY_SOURCE_DIR:-$PROJECT_DIR/../ghostty-dec20}"
KIT=""
BUILD_KIT=false
DEVICE="rootshell render bench"
LABEL="run"
KEEP=false
BENCH_ARGS=()
BUNDLE_ID="com.rootshell.renderbench"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build-kit) BUILD_KIT=true; shift ;;
        --ghostty-source) GHOSTTY_SOURCE="$2"; shift 2 ;;
        --kit) KIT="$2"; shift 2 ;;
        --device) DEVICE="$2"; shift 2 ;;
        --label) LABEL="$2"; shift 2 ;;
        --keep) KEEP=true; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        --) shift; BENCH_ARGS=("$@"); break ;;
        *) echo "ERROR: unknown option: $1" >&2; exit 1 ;;
    esac
done

GHOSTTY_SOURCE="$(cd "$GHOSTTY_SOURCE" && pwd)"
if [[ "$BUILD_KIT" == true ]]; then
    echo "Building GhosttyKit from $GHOSTTY_SOURCE..."
    (cd "$GHOSTTY_SOURCE" && zig build -Dxcframework-target=rootshell_appstore \
        -Doptimize=ReleaseFast -Dappstore=true -Dsentry=false --prefix "$GHOSTTY_SOURCE/zig-out")
fi
[[ -n "$KIT" ]] || KIT="$GHOSTTY_SOURCE/macos/GhosttyKitAppStore.xcframework"
SLICE="$KIT/ios-arm64-simulator"
if [[ ! -f "$SLICE/libghostty-internal.a" ]]; then
    echo "ERROR: no simulator library in $KIT (pass --build-kit or --kit)" >&2
    exit 1
fi

APP="$OUT_DIR/RenderBench.app"
mkdir -p "$APP" "$OUT_DIR/results"
echo "Compiling RenderBench against $KIT..."
xcrun -sdk iphonesimulator swiftc -O -target arm64-apple-ios17.0-simulator \
    -I "$SLICE/Headers" -L "$SLICE" -lghostty-internal -lc++ -lresolv \
    -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework IOSurface -framework UIKit \
    "$SCRIPT_DIR/RenderBench.swift" -o "$APP/RenderBench" 2> >(grep -v '^ld: warning' >&2)

cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>RenderBench</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>RenderBench</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>MinimumOSVersion</key><string>17.0</string>
    <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
    <key>UILaunchScreen</key><dict/>
    <key>CADisableMinimumFrameDurationOnPhone</key><true/>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
    </dict>
    <key>UISupportedInterfaceOrientations</key>
    <array><string>UIInterfaceOrientationLandscapeRight</string><string>UIInterfaceOrientationPortrait</string></array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1

UDID="$(xcrun simctl list devices -j | jq -r --arg d "$DEVICE" \
    '[.devices[][] | select(.isAvailable and (.name == $d or .udid == $d))][0].udid // empty')"
if [[ -z "$UDID" ]]; then
    RUNTIME="$(xcrun simctl list runtimes -j | jq -r \
        '[.runtimes[] | select(.isAvailable and .platform == "iOS")] | sort_by(.version | split(".") | map(tonumber)) | last.identifier')"
    echo "Creating simulator '$DEVICE' ($RUNTIME)..."
    UDID="$(xcrun simctl create "$DEVICE" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB "$RUNTIME")"
fi
BOOTED_HERE=false
if [[ "$(xcrun simctl list devices -j | jq -r --arg u "$UDID" '.devices[][] | select(.udid == $u).state')" != "Booted" ]]; then
    echo "Booting $UDID (headless)..."
    xcrun simctl boot "$UDID"
    BOOTED_HERE=true
fi
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"

RESULTS="$OUT_DIR/results/$LABEL.jsonl"
: > "$RESULTS"
echo "Running on $UDID, results in $RESULTS"
xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$BUNDLE_ID" \
    --label "$LABEL" "${BENCH_ARGS[@]}" 2>&1 | while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
        "BENCH {"*) printf '%s\n' "${line#BENCH }" >> "$RESULTS"; printf '.' ;;
        BENCH-DONE) echo; break ;;
        BENCH-ERROR*) echo "$line" >&2 ;;
    esac
done
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
if [[ "$BOOTED_HERE" == true && "$KEEP" == false ]]; then
    xcrun simctl shutdown "$UDID"
fi

"$SCRIPT_DIR/compare.sh" "$LABEL"
