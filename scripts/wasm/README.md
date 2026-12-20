# Local developer tools

The iPhone and iPad App Store and China schemes include the restricted WASI host in
Debug and Release. Build normally in Xcode. The app contains the catalog's
public verification key and the WebKit host. It contains no compilers.
Keep `ROOTSHELL_ENABLE_WASM=NO` so arbitrary modules remain disabled.

## Use in rootshell

Open Settings → Terminal → Developer Tools, or use the local shell. Merry
uses the same tools in the regular App Store build. The China build offers
local shell and editor support without VPN or AI features, including Merry.

```sh
toolchain available
toolchain install --all
# Or select packages individually
toolchain install swift rust editor
toolchain list
command -v esbuild tsc clang clang++ python-check py_compile go swiftc rustc
esbuild main.ts --bundle --outfile=out.js
tsc --noEmit main.ts
clang -Wall main.c -o app.wasm
clang++ -std=c++20 main.cpp -o app.wasm
python-check main.py
py_compile main.py -o main.pyc
go check main.go
go build -o main.wasm main.go
swiftc -typecheck main.swift
swiftc main.swift -o swift.wasm
rustc --emit=metadata main.rs
rustc --edition=2024 main.rs -o rust.wasm
toolchain doctor
toolchain remove esbuild
```

`toolchain install --all` (also `toolchain install all`) installs every supported package,
skips verified current versions, and updates outdated ones. It continues past
individual failures and returns a nonzero status if any failed. Run it again
to retry only missing or damaged packages. Ctrl-C stops the batch.

Change to the project root under Documents before building. Tools see a
virtual filesystem rooted at that directory. SDK files are read-only. C
and C++ target WASI Preview 1. The driver supports explicit input files, -c,
-fsyntax-only, -o, -std=, joined -I/-D/-U flags and common warning and
optimization options. The C++ library requires exceptions disabled. The
Python commands compile source without importing or running it. Artifacts
can be exported. The developer toolchain cannot execute them.

### Swift and Rust

The [Swift frontend distribution](https://www.npmjs.com/package/@live-codes/swift-wasm)
provides Swift 6.3.3 and wasm-ld. Package 6.3.3.1 also includes the matching
Swift.org WASI Foundation, FoundationXML and XCTest modules and libraries.
Use `toolchain update swift` to replace the earlier core-only SDK. Supply
explicit source files. The driver supports parsing, type checking, object emission, linking
and basic optimization flags. Multi-file checks use the whole input list.
Editor checks cover the open file. The WASI implementation of Foundation
does not include every API available on Apple platforms. SwiftPM, compiler
plugins and macro expansion are not supported. Specify `-swift-version 5`
or `-swift-version 6` for an explicit language mode.

SwiftUI, UIKit, AppKit and other Apple SDK frameworks require Xcode for
type checking and linking. Use `swiftc -parse MyView.swift` for syntax.
Helix and Vim show a syntax-only warning for recognized missing platform
frameworks and keep reporting syntax errors. They do not fabricate SDK
declarations. A successful parse does not imply a valid app build.

The [Rust compiler distribution](https://www.npmjs.com/package/@ai-ecoverse/wasi-rustc)
includes rustc 1.98.1 with its built-in linker and WASI standard library.
Supply one crate root. Rust modules can refer to local files. Supported
options include --edition=2015/2018/2021/2024, --crate-type=rlib, -O,
--emit=metadata and -o. Without -o, metadata checks discard their temporary
output. Rust compiler threads can instantiate only the pinned compiler
with its own shared linear memory. No Cargo, build scripts, external
proc-macro executables, or arbitrary process spawning are exposed.

### Go

After upgrading rootshell, run `toolchain update go` or use Update in
Settings. The checker in package 1.27.4.1 uses Go 1.27.4 with Linux ARM64
build selection, sibling Go files, standard library type metadata, local
module source and vendored packages. Test files are included when checking
a test file. It reports a partial syntax check if imports are unavailable.
Go build still targets WASI and accepts explicit main-package files with
the fmt dependency closure. No downloads, cgo, go run or go test.

Open a common workspace containing both modules to resolve a local
replacement like `../rootshell/push`. With the two repos side by side,
run `go check rootshell-push/internal/api/handlers.go` from their parent.
Open that file from the same parent in Vim or from a trusted common
workspace in Helix. The checker never walks above its workspace root.
Run `python3 scripts/wasm/test-go-check.py` with Wasmtime installed to
exercise these cases against the packaged checker.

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

Use macOS with Python 3, Xcode command line tools, Go 1.27.4, Zig 0.17.1
and Node 22 with npm. Build all eight packages under `~/Library/Caches/rootshell/wasm-tools/public/wasm/`.
The default without --all packages only esbuild and TypeScript for a small
local test catalog. Do not publish that subset over the full catalog.

```sh
scripts/wasm/build-packages.py --all
scripts/wasm/serve-packages.sh
```

The server binds to loopback by default. Supply a LAN address to test a
physical device. Publish only versioned package ZIPs and the two catalog
files. Verify the ZIPs first and publish catalog.json and catalog.sig last.
Publish only the latest package for each language during development. Distribution via App Store review is separate
from publishing these files.

### Extending the shipped catalog

For the editor rollout, use the seven original ZIPs in the local catalog cache.
The published metadata is frozen in `shipped-catalog.json`. Every package must
decode with the existing client, even entries it will never install. The new
`editor` entry uses the same structure. The shipped app selects only its seven
known names. Preserve their URLs, bytes, signing key and executable pins.

```sh
scripts/wasm/build-packages.py --extend
swift scripts/wasm/TestCatalogCompatibility.swift
```

The first command checks the original ZIP hashes, builds and tests the editor
package, and signs a local catalog. The second verifies the signature, size,
legacy decoding, unchanged entries and all ZIP digests. Upload only the new
versioned ZIP first and deploy the matching catalog and signature together.
Keep the old ZIPs available. Future incompatible compiler updates will need a
separate catalog URL for newer clients.

## Editors

### File manager

On iPhone and iPad, open a supported file in the built-in editor and tap
the `</>` button. Install the matching package from this menu if needed.
Installed servers start when a tab loads. Tap the issue count to see
diagnostics and select a message to jump to the affected text.

The menu follows the server's advertised features. Use Control-Space for
completions or Option-Command-K for Quick Help. Typing a trigger character
such as the dot in `console.` can also show completions. Use the arrow keys
and Tab to insert a suggestion, or Escape to dismiss the list.

Each tab owns a separate connection. A local file inside Documents uses
its containing directory as the workspace. Other files, including SFTP and
object storage buffers, use an isolated empty workspace on the device.
The server sees the open text in memory. Remote dependencies are unavailable.
Navigation can open regular files inside the local workspace. Rename and
code actions only apply edits confined to the current buffer. Changes use
the editor's undo and save workflow. Use Restart Server to refresh the
workspace or Stop Server to disconnect the tab.

### Optional editor package

Install the optional services with `toolchain install editor`. This package
adds no executable shell commands. The editor host runs the signed, pinned
adapter in an isolated WebKit view per server. The Zig adapter is based on
[zigtools/playground](https://github.com/zigtools/playground/tree/60baeb6b2bba8686adb8557d9484688ff9106862).
The package includes its dependencies' licenses.

| Files | Features |
| --- | --- |
| Zig | ZLS diagnostics, completion, hover, definitions and formatting, including Zig standard library sources |
| Bash and sh | mvdan/sh syntax errors and formatting via sh-syntax. Use a sh or dash shebang for POSIX mode |
| Lua 5.3, Ruby, TOML | Syntax diagnostics from luaparse, Prism and smol-toml |
| HTML, CSS | Completion, hover, formatting and diagnostics. HTML reports parse errors |
| JSON, JSONC, YAML | Diagnostics, formatting and schema-aware completion and hover |

ZLS gets a read-only snapshot of workspace `.zig` files. It does not run
`build.zig` or external compilers. JSON and YAML can reference workspace
`*.schema.json` files via `$schema` and `# yaml-language-server: $schema=./test.schema.json`.
No remote schemas are fetched. Snapshots skip hidden directories, symlinks,
node_modules and Zig build output, and scan up to 4096 entries, reading at
most 256 files or 4 MiB. Restart the server to refresh other files on disk.
Vim uses the current buffer's directory as the root for these services.

In a Debug AppStore build, set `ROOTSHELL_TEST_DEVTOOLS=1` and
`ROOTSHELL_TEST_EDITOR=1` with the local catalog server running to install
the package and test the ten document types over the actual transport.
Then launch with `ROOTSHELL_TEST_HELIX_WORKSPACE=1` and
`ROOTSHELL_TEST_EDITOR=1` to check Helix with Zig and TOML.
See `Library/Caches/devtools-test.log` and `Library/Caches/helix-workspace-test.log`.
Run `vim -Nu NONE -i NONE -n -es -S scripts/wasm/editor/test-vim.vim` from
the repository root to check the Vim file types, requests and UTF-16 positions.

The bundled Vim runtime uses the host's rs-lsp transport. Run `:LspStart`
in a named buffer, `:LspDiagnostics` to view diagnostics and `:LspStop`
to stop. Servers advertising hover and completion support `:LspHover` and the insert-mode
mapping `imap <C-Space> <Plug>(RootshellComplete)`.

Xcode resolves HelixKit 0.1.10 and Vim 0.2.5 through Swift Package Manager.
HelixKit 0.1.10 adds the host registrations for the editor package.
HelixKit registers the shell home and optional host transport on startup.
The Vim plugin ships in the app's VimRuntime.bundle.

Trust only known workspaces. The editor uses the same home as the local shell
for `~/.config/helix` and `~/.local/share/helix`. In a second pane, run
`toolchain servers` to see active editor connections, the last file checked
and the diagnostic count or startup error. Tab completes toolchain commands,
package names and installed tools, including after install or removal.
Helix uses a private socket pair, with no
TCP listener for language-server requests. TypeScript uses tsc --lsp.
The C/C++, Go, Python, Swift and Rust frontends provide compiler-backed diagnostics through the same
protocol. They do not provide clangd, gopls, ty, SourceKit-LSP or rust-analyzer semantic features.

## Cleaning up

Stop the package server and builds before deleting
`~/Library/Caches/rootshell/wasm-tools`. All contents are disposable.
Rebuild the packages as needed. Signing keys and app installations survive cache cleanup.

## Smoke test

After building the China scheme, run
`python3 scripts/wasm/test-china-build.py /path/to/rootshell.app /path/to/xcodebuild.log`
with the full log of that build. This checks the target graph and bundle
for editor resources, unwanted AI dependencies and embedded VPN components.

For either DebugAppStore or DebugChina, run `toolchain install go typescript`
in the local shell on a dedicated simulator. Relaunch with
`ROOTSHELL_TEST_HELIX_WORKSPACE=1` to check shell completions, Helix trust
across editor launches, and live Go and TypeScript diagnostics. DebugChina
also checks that Merry and VPN are absent from command completion. Look for
PASS in Library/Caches/helix-workspace-test.log in the app data container.

For the remaining tests, install DebugAppStore and launch it with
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


Set ROOTSHELL_TEST_LANGUAGES=1 together with ROOTSHELL_TEST_DEVTOOLS=1 to
install Go, Rust and Swift and check valid builds and invalid diagnostics
on a Debug device or simulator. The results are in Library/Caches/devtools-test.log.

For bulk installation, set ROOTSHELL_TEST_INSTALL_ALL=1 and
ROOTSHELL_TEST_DEVTOOLS=1 in a Debug build. The test runs both spellings,
checks that the second run skips all current packages and verifies every
installed archive. It also confirms that --all cannot be used with remove.


Use ROOTSHELL_TEST_FOUNDATION=1 with ROOTSHELL_TEST_DEVTOOLS=1 to
check the production Swift SDK update, compile and link a Codable sample,
and verify the syntax-only boundary for SwiftUI.
