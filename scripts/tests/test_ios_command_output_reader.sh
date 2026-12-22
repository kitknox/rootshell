#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
    rootshell/Core/IOSSystem/IOSCommandOutputReader.swift \
    scripts/tests/IOSCommandOutputReaderTests.swift -o "$scratch/test"
"$scratch/test"
