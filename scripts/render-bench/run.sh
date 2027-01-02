#!/bin/bash
# Build the render bench host and run it in a headless simulator or on Mac Catalyst.
#
# Usage:
#   scripts/render-bench/run.sh [--build-kit] [--ghostty-source <path>]
#       [--kit <GhosttyKitAppStore.xcframework>] [--device <name or udid>]
#       [--label <name>] [--keep] [--catalyst] [-- <bench options>]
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
#   --cursor-effect NAME  bundled shader (e.g. tesla_coil) for --scenarios cursor-moves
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
CATALYST=false
BENCH_ARGS=()
BUNDLE_ID="com.rootshell.renderbench"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build-kit) BUILD_KIT=true; shift ;;
        --ghostty-source) GHOSTTY_SOURCE="$2"; shift 2 ;;
        --kit) KIT="$2"; shift 2 ;;
        --device) DEVICE="$2"; shift 2 ;;
        --label) LABEL="$2"; shift 2 ;;
        --catalyst) CATALYST=true; shift ;;
        --keep) KEEP=true; shift ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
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
if [[ "$CATALYST" == true ]]; then
    # Simulator Metal cannot read the current color attachment. Use the
    # Mac's GPU to exercise the single-pass cursor path and --flags 16.
    SDK=macosx
    SUPPORT="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    TARGET="$(uname -m)-apple-ios17.0-macabi"
    SLICE="$KIT/ios-arm64_x86_64-maccatalyst"
    LIBRARY=ghostty-catalyst
    LIBS=("-l$LIBRARY" -F "$SUPPORT/System/Library/Frameworks" -L "$SUPPORT/usr/lib")
    APP="$OUT_DIR/RenderBenchCatalyst.app"
    CONTENTS="$APP/Contents"
    RESOURCES="$CONTENTS/Resources"
    BIN="$CONTENTS/MacOS/RenderBench"
else
    SDK=iphonesimulator
    TARGET=arm64-apple-ios17.0-simulator
    SLICE="$KIT/ios-arm64-simulator"
    LIBRARY=ghostty-internal
    LIBS=("-l$LIBRARY")
    APP="$OUT_DIR/RenderBench.app"
    CONTENTS="$APP"
    RESOURCES="$APP"
    BIN="$APP/RenderBench"
fi
if [[ ! -f "$SLICE/lib$LIBRARY.a" ]]; then
    echo "ERROR: no $TARGET library in $KIT (pass --build-kit or --kit)" >&2
    exit 1
fi

# Keep non-cursor comparisons working with older --kit builds.
if grep -q ghostty_surface_cursor_passes "$SLICE/Headers/ghostty.h"; then
    LIBS+=(-D HAS_CURSOR_PASS_COUNTERS)
fi
mkdir -p "$RESOURCES" "$(dirname "$BIN")" "$OUT_DIR/results"
echo "Compiling RenderBench against $KIT..."
xcrun -sdk "$SDK" swiftc -O -target "$TARGET" \
    -I "$SLICE/Headers" -L "$SLICE" "${LIBS[@]}" -lc++ -lresolv \
    -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework IOSurface -framework UIKit \
    "$SCRIPT_DIR/RenderBench.swift" -o "$BIN" 2> >(grep -v '^ld: warning' >&2)

cat > "$CONTENTS/Info.plist" <<PLIST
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
cp "$PROJECT_DIR"/Resources/shaders/cursor_*.glsl "$RESOURCES/"
# Use a fixed palette so Aurora is reproducible without the app theme manager.
sed -e 's/{{COLOR_A}}/vec4(0.49,0.81,1.0,1.0)/g' -e 's/{{COLOR_B}}/vec4(0.73,0.60,0.97,1.0)/g' \
    "$RESOURCES/cursor_aurora_template.glsl" > "$RESOURCES/cursor_aurora.glsl"
if [[ "$CATALYST" == true ]]; then
    plutil -insert LSUIElement -bool true "$CONTENTS/Info.plist"
fi
codesign --force --sign - "$APP" >/dev/null 2>&1

RESULTS="$OUT_DIR/results/$LABEL.jsonl"
collect_results() {
    local line complete=false failed=false
    : > "$RESULTS"
    while IFS= read -r line; do
        line="${line%$'\r'}"
        case "$line" in
            "BENCH {"*) printf '%s\n' "${line#BENCH }" >> "$RESULTS" ;;
            BENCH-DONE) complete=true ;;
            BENCH-ERROR*) echo "$line" >&2; failed=true ;;
        esac
    done
    if [[ "$failed" == true ]]; then return 1; fi
    if [[ "$complete" != true || ! -s "$RESULTS" ]]; then
        echo "BENCH-ERROR missing or incomplete results for $LABEL" >&2
        return 1
    fi
}

if [[ "$CATALYST" == true ]]; then
    "$BIN" --label "$LABEL" "${BENCH_ARGS[@]}" | collect_results
    "$SCRIPT_DIR/compare.sh" "$LABEL"
    exit 0
fi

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

echo "Running on $UDID, results in $RESULTS"
status=0
xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$BUNDLE_ID" \
    --label "$LABEL" "${BENCH_ARGS[@]}" 2>&1 | collect_results || status=$?
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
if [[ "$BOOTED_HERE" == true && "$KEEP" == false ]]; then
    xcrun simctl shutdown "$UDID"
fi

if [[ "$status" -ne 0 ]]; then exit "$status"; fi
"$SCRIPT_DIR/compare.sh" "$LABEL"
