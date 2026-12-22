#!/bin/bash
set -euo pipefail
[[ "$CONFIGURATION" == Debug* ]] || exit 0
case "$PLATFORM_NAME" in
    iphoneos) slice=ios-arm64 ;;
    iphonesimulator) slice=ios-arm64-simulator ;;
    *) exit 0 ;;
esac

fw="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/nvim.framework"
runtime="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/NvimRuntime"
if [[ "${ROOTSHELL_NEOVIM:-NO}" != YES ]]; then
    # Clean up only a previously enabled build in this target's products.
    if [[ -f "$runtime/.rootshell-port" ]]; then
        rm -rf "$runtime" "$fw"
    fi
    exit 0
fi

version=v0.1.0
binary=b277f815536ef2bfe274d46720ebb7d9e244d01271564e5ee8404ec84383096c
resources=f5eb46448274519a230338440345ad0c6e3e4cb91079e5826fd0cec8fe5b4ea6
base="https://github.com/kitknox/neovim-rootshell/releases/download/$version"

fetch() {
    local name=$1 expected=$2
    curl --fail --location --silent --show-error --retry 3 \
        --proto '=https' "$base/$name.zip" -o "$stage/$name.zip"
    (cd "$stage" && echo "$expected  $name.zip" | shasum -a 256 -c -)
    unzip -qo "$stage/$name.zip" -d "$stage"
    rm "$stage/$name.zip"
}

# Cache the verified pair per target. An interrupted download never becomes
# the next build's input. Native development can use a local build directory.
out=${ROOTSHELL_NEOVIM_DIR:-}
if [[ -z "$out" ]]; then
    out="$TARGET_TEMP_DIR/neovim-$version-$binary-$resources"
    if [[ ! -d "$out" ]]; then
        stage=$(mktemp -d "$TARGET_TEMP_DIR/neovim.XXXXXX")
        trap 'rm -rf "$stage"' EXIT
        fetch nvim.xcframework "$binary"
        fetch NvimRuntime "$resources"
        mv "$stage" "$out"
        trap - EXIT
    fi
fi

framework="$out/nvim.xcframework/$slice/nvim.framework"
headers="$SRCROOT/rootshell/Features/Neovim"
cmp "$headers/NeovimHost.h" "$framework/Headers/rootshell.h"
cmp "$headers/SharedGrammars.h" "$framework/Headers/SharedGrammars.h"
test -x "$framework/nvim"
test -s "$out/NvimRuntime/plugin/rootshell.lua"

mkdir -p "$fw" "$runtime"
rsync -a --delete --delete-excluded --exclude Headers --exclude Modules "$framework/" "$fw/"
rsync -a --delete "$out/NvimRuntime/" "$runtime/"
touch "$runtime/.rootshell-port"
if [[ "$CODE_SIGNING_ALLOWED" == YES ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$fw"
fi
