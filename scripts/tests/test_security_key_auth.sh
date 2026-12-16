#!/bin/bash
# After building rootshell-Standalone for Mac Catalyst, run
# scripts/tests/test_security_key_auth.sh <path to this project's DerivedData>
# The logic-only XCTest target doesn't link the app or NIOSSH. Use the debug
# dylib to exercise the actual SSH delegates without starting the app.
set -euo pipefail
derived=$(cd "${1:?Provide the project DerivedData directory}" && pwd)
cd "$(dirname "$0")/../.."
build="$derived/Build"
products="$build/Products/DebugStandalone-maccatalyst"
app="$products/rootshell.app/Contents"
if [[ ! -f "$app/MacOS/rootshell.debug.dylib" ]]; then
    echo "Build rootshell-Standalone in Debug for Mac Catalyst first." >&2
    exit 1
fi

# Include the C modules imported by the Swift packages and app bridging header.
flags=(-Xcc -IPackages/RootshellPushKit/Sources/CXWing/include)
for module in "$build"/Intermediates.noindex/GeneratedModuleMaps-maccatalyst/*.modulemap; do
    if grep -q 'umbrella' "$module"; then flags+=(-Xcc "-fmodule-map-file=$module"); fi
done
for module in "$derived"/SourcePackages/checkouts/*/Sources/*/include/module.modulemap; do
    flags+=(-Xcc "-I${module%/*}")
done

scratch=$(mktemp -d)
trap 'rm -f "$scratch/test" && rmdir "$scratch"' EXIT
xcrun swiftc -target "$(uname -m)-apple-ios18.0-macabi" -parse-as-library \
    -Fsystem "$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport/System/Library/Frameworks" \
    -I "$products" -F "$products" -Xcc "-I$products/include" "${flags[@]}" \
    -Xlinker -rpath -Xlinker "$app/MacOS" -Xlinker -rpath -Xlinker "$app/Frameworks" \
    "$app/MacOS/rootshell.debug.dylib" scripts/tests/SecurityKeyAuth.swift -o "$scratch/test"
"$scratch/test"
