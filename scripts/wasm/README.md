# Local developer tools prototype

This opt-in iOS build runs reviewed compilers from a signed download. It does
not turn on the general WASM runner. Leave both build flags off for shipping
until the download model has been reviewed. There is no release signing key
in this repo and no production deployment step in these scripts.

## Run on a simulator

Use macOS with Python 3 and the Xcode command line tools. Run the packaging step **before** the Xcode build.
The script downloads pinned npm tarballs, checks SHA-512, creates static ZIP
packages with a signed index and generates an Ed25519 development key pair.
Each developer has their own private key in the macOS login Keychain, labeled
`rootshell WASM developer catalog`. This key is independent of Apple signing.
The helper migrates the original development PEM if present, verifies the
signature using the original public key, then removes the PEM. It never
writes a new private key file. Rebuild the app if you rotate the key.

```sh
scripts/wasm/build-packages.py
scripts/wasm/serve-packages.sh
```

In a second terminal, from the repository root, use a specific simulator ID.

```sh
xcodebuild -project rootshell.xcodeproj -scheme rootshell-AppStore \
  -destination "id=$UDID" ROOTSHELL_ENABLE_DEVTOOLS=YES build
```

The debug catalog defaults to http://127.0.0.1:8080/wasm/. For a test device,
serve on the Mac's LAN address and set the app launch environment variable
`ROOTSHELL_DEVTOOLS_URL` to the reachable base URL. Use HTTPS on devices where
transport policy requires it. Production uses https://www.rootshell.com/wasm/
and requires a separately provisioned `devtools-release.pub`. Never publish
the debug catalog or use the development key in production.

In a local terminal, or in Settings → Terminal → Developer Tools, install
only the packages you want. No AI account is needed.

```sh
toolchain available
toolchain install esbuild typescript
toolchain list
command -v esbuild tsc
printf 'export const x: number = 42' > example.ts
tsc --noEmit example.ts
esbuild example.ts --bundle --outfile=example.js
toolchain doctor
toolchain remove esbuild
```

The current directory under Documents is the tool's virtual root. Change to
the project root first. Only installed tool names are discoverable. SDK files
are read from the verified package in memory. The app stores a single atomic
file with the signed index and compressed archive per tool in Application
Support/WasmTools, excluded from backup. An update replaces this file only
after verification. A new executable digest requires a new app build.
The CLI accepts up to 8 MiB of standard input and 32 MiB of combined output.
Commands time out after 120 seconds. Go's heap target is advisory.

## Optional Helix bridge

The pinned HelixKit 0.1.8 binary uses process spawning. The sibling Helix
fork’s optional `host-lsp` feature
replaces the iOS TypeScript server transport with a private socket pair.
The other endpoint goes to the same WASI host used by `tsc --lsp --stdio`.
Each editor and its Tokio workers keep an iOS-local working directory to avoid
changing the app-wide current directory. Two related fork fixes let trust
reloads work without a global config and omit an absent previousResultId in
LSP requests. Helix still prompts before starting a server for a new project.
No TCP port is exposed for editor traffic. Without this override the command
line and Settings work, but the stock editor has no embedded server.

Run `scripts/wasm/build-helix.sh iphonesimulator` with a sibling
`../helix` checkout (or `HELIX_CHECKOUT`) containing the host-lsp feature and
its fetched grammars. Use the fork's Rust nightly-2026-02-12 with rust-src.
The script compiles that checkout directly and stores build products under `~/Library/Caches/rootshell/wasm-tools/helix-build`. Add the printed
`ROOTSHELL_DEVTOOLS_HELIX_ARCHIVE=...` argument to the xcodebuild invocation.
For a physical device replace iphonesimulator with iphoneos. Reopen a
TypeScript file after installation to start the server. Use
`toolchain servers` from another pane to see active sessions.

## Cleaning up

Stop the package server and builds first. The entire directory
`~/Library/Caches/rootshell/wasm-tools` is disposable. Run the package and
editor build scripts again to regenerate it. The signing key survives cache
cleanup. Only the 32-byte development **public** key is generated in this
checkout. If you delete the development Keychain item, regenerate
packages, rebuild the debug app and reinstall the tools.

## Smoke test

On a dedicated simulator, install the debug app and launch it with
`ROOTSHELL_TEST_DEVTOOLS=1`. The test installs missing packages, exercises
LocalShellProcess, a pipe, a filename with spaces, file output, good and bad
type checks and the editor's JSON-RPC transport. It leaves the packages
installed so the same launch can be repeated with the package server stopped.
The test also checks rejection of a changed catalog signature, modified ZIP,
unknown package and symlink to the tool store.
Check Library/Caches/devtools-test.log in the app data container for PASS.

The log includes wall time per invocation, successive esbuild launches, a
cancelled type check, and overlapping esbuild and TypeScript requests. The
timings measure the complete shell operation. They do not identify a JIT tier.

To exercise update recovery, first install both packages in a dedicated test
simulator. Run `python3 scripts/wasm/test-update-server.py` on the Mac, then
launch the app with all three environment variables set.

```text
ROOTSHELL_TEST_DEVTOOLS=1
ROOTSHELL_TEST_TOOL_UPDATE=1
ROOTSHELL_DEVTOOLS_URL=http://127.0.0.1:8081/wasm/
```

The server cuts off the first esbuild ZIP after 4 KiB. The test checks that
the installed file remains byte-for-byte unchanged, runs the old version,
then retries the update. Restart the fixture before each run.
