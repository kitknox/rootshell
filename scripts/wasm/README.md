# Local developer tools

The iPhone and iPad App Store scheme includes the restricted WASI host in
Debug and Release. Build normally in Xcode. The app contains the catalog's
public verification key and the WebKit host. It contains no compilers.
Keep `ROOTSHELL_ENABLE_WASM=NO` so arbitrary modules remain disabled.

## Use in rootshell

Open Settings → Terminal → Developer Tools, or use the local shell. Merry
uses the same tools without a separate installation.

```sh
toolchain available
toolchain install esbuild typescript llvm python go
toolchain list
command -v esbuild tsc clang clang++ python-check py_compile go
esbuild main.ts --bundle --outfile=out.js
tsc --noEmit main.ts
clang -Wall main.c -o app.wasm
clang++ -std=c++20 main.cpp -o app.wasm
python-check main.py
py_compile main.py -o main.pyc
go check main.go
go build -o main.wasm main.go
toolchain doctor
toolchain remove esbuild
```

Change to the project root under Documents before building. Tools see a
virtual filesystem rooted at that directory. SDK files are read-only. C
and C++ target WASI Preview 1. The driver supports explicit input files, -c,
-fsyntax-only, -o, -std=, joined -I/-D/-U flags and common warning and
optimization options. The C++ library requires exceptions disabled. The
Python commands compile source without importing or running it. Go accepts
explicit files from a single main package with the fmt dependency closure
from Go 1.27.4. Module downloads, cgo, go run and go test are unavailable.
Artifacts can be exported. The developer toolchain cannot execute them.

The CLI accepts 8 MiB of stdin and 32 MiB combined output. Commands time
out after 120 seconds. Go's heap target is advisory. Installation writes
the signed index and compressed archive atomically to Application Support
under WasmTools, excluded from device backups. An executable digest change
requires updating the approved pin in the app and rebuilding.

## Catalog hosting and signing

Both configurations trust the same public key in
`Resources/Wasm/devtools-catalog.pub`. Release always uses
https://www.rootshell.com/wasm/. Debug in the simulator tries
http://127.0.0.1:8080/wasm/ first. On devices Debug uses production unless
the launch environment sets `ROOTSHELL_DEVTOOLS_URL` to a reachable base URL.
An unavailable development server triggers a fresh request to production.
A signature, hash or pin mismatch fails verification.

Only the catalog maintainer needs the private signing key. The macOS login
Keychain entry is labeled `rootshell WASM developer catalog`. It is independent
of Apple code signing. The signer refuses to silently rotate a checked-in
public key. Preserve the Keychain entry across cache cleanups.

Use macOS with Python 3, Xcode command line tools and Go 1.27.4. Build all
five packages under `~/Library/Caches/rootshell/wasm-tools/public/wasm/`.
The default without --all packages only esbuild and TypeScript for a small
local test catalog. Do not publish that subset over the full catalog.

```sh
scripts/wasm/build-packages.py --all
scripts/wasm/serve-packages.sh
```

The server binds to loopback by default. Supply a LAN address to test a
physical device. Publish only versioned package ZIPs and the two catalog
files. Verify the ZIPs first and publish catalog.json and catalog.sig last.
Keep versions immutable. Distribution via App Store review is separate
from publishing these files.

## Editors

The bundled Vim runtime uses the host's rs-lsp transport. Run `:LspStart`
in a named buffer, `:LspDiagnostics` to view diagnostics and `:LspStop`
to stop. TypeScript and JavaScript support `:LspHover` and the insert-mode
mapping `imap <C-Space> <Plug>(RootshellComplete)`.

The stock HelixKit 0.1.8 binary predates host language services. Build the
sibling Helix fork with its optional host-lsp feature. The script reads
`../helix` (or `HELIX_CHECKOUT`) with its fetched grammars and uses Rust
nightly-2026-02-12 with rust-src. Run the matching script before Xcode.

```sh
scripts/wasm/build-helix.sh iphonesimulator
scripts/wasm/build-helix.sh iphoneos
```

The scripts link a local xcconfig for each SDK so Xcode uses that archive
on the next build. Without an override Xcode uses the stock framework.
Trust only known workspaces. The editor uses the same home as the local shell
for `~/.config/helix` and `~/.local/share/helix`. In a second pane, run
`toolchain servers` to see active editor connections, the last file checked
and the diagnostic count or startup error. Tab completes toolchain commands,
package names and installed tools, including after install or removal.
Helix uses a private socket pair, with no
TCP listener for language-server requests. TypeScript uses tsc --lsp.
The other frontends provide single-document diagnostics through the same
protocol. They do not provide clangd, gopls or ty semantic features.

## Cleaning up

Stop the package server and builds before deleting
`~/Library/Caches/rootshell/wasm-tools`. All contents are disposable.
Rebuild the Helix override and packages as needed. Signing keys and app
installations survive cache cleanup.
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

Set ROOTSHELL_TEST_COMPILERS=1 to test C, C++, Python and Go artifacts.
Set ROOTSHELL_TEST_FALLBACK=1 with ROOTSHELL_DEVTOOLS_URL=http://127.0.0.1:1/wasm/
to check catalog lookup and package update through production fallback.
