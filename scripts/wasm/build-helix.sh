#!/bin/bash
# Build the opt-in editor transport without modifying the editor checkout or the resolved Swift package.
set -euo pipefail
cd "$(dirname "$0")/../.."
checkout="${HELIX_CHECKOUT:-../helix}"
checkout="$(cd "$checkout" && pwd)"
export CARGO_TARGET_DIR="$HOME/Library/Caches/rootshell/wasm-tools/helix-build"
case "${1:-iphonesimulator}" in
    iphonesimulator) target=aarch64-apple-ios-sim ;;
    iphoneos) target=aarch64-apple-ios ;;
    *) echo "Expected iphonesimulator or iphoneos" >&2; exit 2 ;;
esac
if [[ ! -d "$checkout/runtime/grammars/sources/typescript" ]]; then
    echo "Fetch the pinned Helix tree-sitter grammar sources in $checkout first." >&2
    exit 1
fi
if ! grep -q '^host-lsp =' "$checkout/helix-ios/Cargo.toml"; then
    echo "This checkout needs the helix-ios host-lsp feature." >&2
    exit 1
fi
cd "$checkout"
export SDKROOT="$(xcrun --sdk "${1:-iphonesimulator}" --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=18.0
export "CFLAGS_${target//-/_}=-isysroot $SDKROOT"
cargo +nightly-2026-02-12 build --release --locked --features host-lsp --manifest-path helix-ios/Cargo.toml --target "$target" -Z build-std
echo "ROOTSHELL_DEVTOOLS_HELIX_ARCHIVE=$CARGO_TARGET_DIR/$target/release/libhelix_ios.a"

# Xcode's optional include falls back to the stock framework after cache cleanup.
sdk="${1:-iphonesimulator}"
config="$CARGO_TARGET_DIR/$sdk.xcconfig"
printf 'ROOTSHELL_DEVTOOLS_HELIX_ARCHIVE[sdk=%s*] = "%s"\n' "$sdk" "$CARGO_TARGET_DIR/$target/release/libhelix_ios.a" > "$config"
ln -sfn "$config" "$OLDPWD/.devtools-helix-$sdk.xcconfig"
