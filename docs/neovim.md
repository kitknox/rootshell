# Neovim on iOS

The local shell exposes `nvim` in Debug iOS builds with `ROOTSHELL_NEOVIM=YES`.
The first enabled build downloads the pinned [Neovim release](https://github.com/kitknox/neovim-rootshell/releases/tag/v0.1.0).
The embed phase verifies both archives and checks the host headers before
signing the selected slice. Ordinary builds do not fetch the editor.
Release builds omit it.

```sh
xcodebuild -project rootshell.xcodeproj -scheme rootshell-AppStore \
    -destination "id=$SIMULATOR_UDID" ROOTSHELL_NEOVIM=YES build
```

Run `nvim --version`, then `nvim --clean` in a local shell. Open a Swift or
Go file and use `:Inspect` to check highlighting. Rotate the device,
resize the terminal and change the system theme. Exit with `:q`.

For native development, follow the
[fork build guide](https://github.com/kitknox/neovim-rootshell/tree/v0.1.0/contrib/rootshell).
Set the Xcode build setting `ROOTSHELL_NEOVIM_DIR` to the absolute path of
that checkout's `build/rootshell` to test a locally built framework and
runtime. Keep `NeovimHost.h` and `SharedGrammars.h` in sync with the
released framework headers.

## Integration

Each invocation has its own editor and TUI threads, environment and working
directory. The host supplies file access checks, streams, shell commands,
resize notifications and language server endpoints. Ghostty handles color
queries and in-band resize reports. Local shell dimensions provide a fallback.
The parser registry reuses 27 constructors from Helix and adds Vim, Vimdoc
and query. All 30 have highlighting queries. Neovim keeps its own queries
where available. The port translates Helix capture names and expands query
inheritance for the rest. JavaScript and Ruby builtin detection is approximate
because Neovim lacks Helix's local variable predicate. Set
`vim.g.rootshell_treesitter = false` to disable the port's automatic startup.
Neovim's own filetype plugins still run.
Set `vim.g.rootshell_lsp = false` in init.lua to disable automatic host LSP
registration. Use `:checkhealth` with care as desktop provider checks can
expect external executables.

## Lua plugins

LuaJIT runs with JIT and FFI disabled. Use trusted configurations and
plugins. They share the app process and can access app data. External
installers, native modules and nested PTYs are unsupported.

### LazyVim

For testing the upstream starter in a separate local shell tab, choose a
fresh name for both paths to avoid touching your main configuration.

```sh
mkdir -p ~/.config
git clone https://github.com/LazyVim/starter ~/.config/rs-lv-smoke
export NVIM_APPNAME=rs-lv-smoke
nvim
```

The launcher honors NVIM_APPNAME for config, data, state and cache. Use
`unset NVIM_APPNAME` in the shell to return to the default profile.
The runtime adapts the supported upstream lazy.nvim FFI guard in memory.
Set `vim.g.rootshell_lazy_compat = false` before loading lazy.nvim to opt
out. The Git CLI accepts blob:none with a warning because libgit2 retrieves
the full objects. Allow for extra bandwidth on first install.

The starter smoke test used LazyVim 16.0.3, starter commit 803bc181 and
lazy.nvim stable at 85c7ff37. It runs the starter and upstream plugin files
unchanged. The adapter recognizes the lazy.nvim 11.17.5 startup and timer
code. A future upstream change to that code can require an adapter update.
LazyVim gets rootshell's built-in LSP and Tree-sitter support. The iOS
defaults skip Mason, desktop parser installers, Blink, Flash, Noice,
Conform and nvim-lint. LuaRocks is off by default. Additional plugins
that depend on FFI, native extensions or desktop tools can still fail.

Check a new install by opening `:Lazy`, dismissing it with `q`, and
pressing Space then e. Open the file picker from the dashboard with f.
Quit and relaunch to test the cached startup.

### Scrolling on iOS

The iOS adapter selects Neovim's native status column after LazyVim's
default options and before your own `lua/config/options.lua`. This preserves
relative numbers and diagnostic signs and avoids repeated failed FFI lookups
for each fold marker.
