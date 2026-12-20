#!/bin/bash
# Exercise both production managers without using the developer's Keychain.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Swift Crypto re-exports CryptoKit on Apple platforms.
echo '@_exported import CryptoKit' > "$scratch/Crypto.swift"
xcrun swiftc -emit-module -module-name Crypto "$scratch/Crypto.swift" -emit-module-path "$scratch/Crypto.swiftmodule"
xcrun swiftc -parse-as-library -I "$scratch" \
    rootshell/Core/Clipboard/ClipboardHistoryStore.swift \
    rootshell/Core/Persistence/ScrollbackEncryptionManager.swift \
    scripts/tests/HistoryKeyTests.swift -o "$scratch/test"
"$scratch/test"

# Stand in for UIKit notifications, settings and the async store on macOS.
sed 's/^import UIKit$/import Observation/' rootshell/Core/Clipboard/ClipboardHistoryManager.swift > "$scratch/Clipboard.swift"
cat scripts/tests/DeferredClipboardTests.swift >> "$scratch/Clipboard.swift"
xcrun swiftc -parse-as-library "$scratch/Clipboard.swift" -o "$scratch/clipboard"
"$scratch/clipboard"
