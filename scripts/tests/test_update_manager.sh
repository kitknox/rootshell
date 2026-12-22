#!/bin/bash
# Run with the Sparkle.framework from the Standalone build or its SwiftPM artifact.
# The logic-only XCTest target does not link Sparkle. This executable uses a fresh
# defaults domain and exits before any network request or updater UI.
set -euo pipefail
framework=$(cd "${1:?Pass the path to Sparkle.framework}" && pwd)
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Exercise the shipped defaults without writing to the app's preferences.
cp rootshell/Info.plist "$scratch/Info.plist"
plutil -replace CFBundleIdentifier -string "test.rootshell-updates.$(uuidgen)" "$scratch/Info.plist"
plutil -replace CFBundleVersion -string 1 "$scratch/Info.plist"
plutil -replace CFBundleName -string UpdateTests "$scratch/Info.plist"
plutil -replace SUFeedURL -string https://example.invalid/appcast.xml "$scratch/Info.plist"

xcrun swiftc -j 2 -parse-as-library -target "$(uname -m)-apple-ios18.0-macabi" -D STANDALONE \
    -F "${framework%/*}" -Xlinker -rpath -Xlinker "${framework%/*}" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$scratch/Info.plist" \
    rootshell/App/UpdateManager.swift scripts/tests/UpdateManagerTests.swift -o "$scratch/test"
"$scratch/test"
for scenario in notify off check; do
    "$scratch/test" "$scenario"
done
