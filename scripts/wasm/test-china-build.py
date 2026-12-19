#!/usr/bin/env python3
"""Check a China iOS app and its unfiltered xcodebuild log."""
import argparse
import plistlib
import re
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
parser.add_argument("log", type=Path)
args = parser.parse_args()

# Package resolution is shared across schemes. Only the target graph tells
# us which products Xcode actually included in this build.
targets = set()
success = False
with args.log.open(errors="replace") as log:
    for line in log:
        match = re.match(r"\s*Target '([^']+)' in project ", line)
        if match:
            targets.add(match[1])
        if "** BUILD SUCCEEDED **" in line:
            success = True

errors = []
if not success:
    errors.append("No successful build in log")
for name in {"rootshell-china", "HelixKit-product", "vim-product"} - targets:
    errors.append(f"Missing target {name}")
for name in targets:
    if name.startswith(("Merry", "SwiftOpenAI", "FluidAudio", "VPNTunnel", "rootshellvpn")):
        errors.append(f"Unexpected target {name}")

info = plistlib.loads((args.app / "Info.plist").read_bytes())
if not info["CFBundleIdentifier"].endswith(".cn"):
    errors.append("Expected the China app")
if "NSMicrophoneUsageDescription" in info:
    errors.append("Unexpected microphone permission for voice or dictation")
for path in args.app.rglob("*"):
    if path.suffix in {".app", ".appex", ".systemextension", ".framework"} and (
        "vpn" in path.name.lower() or path.name.startswith(("Merry", "SwiftOpenAI", "FluidAudio"))
    ):
        errors.append(f"Unexpected bundle {path.name}")
    if path.suffix == ".wasm":
        errors.append(f"Unexpected bundled module {path.name}")
for resource in ("Wasm/devtools-catalog.pub", "Wasm/wasm-host.js", "Wasm/commands.plist",
                 "VimRuntime.bundle/Contents/Resources/vim/plugin/rootshell_lsp.vim"):
    if not (args.app / resource).is_file():
        errors.append(f"Missing {resource}")
if errors:
    raise SystemExit("\n".join(errors))
print("PASS China editor dependencies and app contents")
