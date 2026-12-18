<p align="center">
  <img src="icon.png" alt="rootshell" width="160" height="160">
</p>

<h1 align="center">rootshell</h1>

<p align="center">A free, Metal-accelerated terminal emulator for iPhone, iPad, Vision Pro, and Mac.</p>

<p align="center">
  <a href="https://discord.gg/EpndzfR4qW"><img src="https://img.shields.io/badge/Discord-Join%20the%20community-5865F2?logo=discord&logoColor=white" alt="Join the rootshell community on Discord"></a>
</p>

**[Website](https://www.rootshell.com)** · **[Discord](https://discord.gg/EpndzfR4qW)** · **[App Store](https://apps.apple.com/app/rootshell-local-terminal-ssh/id6755794662)** · **[App Store (China)](https://apps.apple.com/app/rootshell-%E6%9C%AC%E5%9C%B0%E7%BB%88%E7%AB%AF-ssh/id6763402687)** · **[Changelog](CHANGELOG.md)** · **[TestFlight Beta](https://testflight.apple.com/join/DEVnH3N2)** · **[macOS Download](https://www.rootshell.com/downloads/rootshell-macos-latest.tar.xz)**

<a href="https://apps.apple.com/app/rootshell-local-terminal-ssh/id6755794662">
  <img src="https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83" alt="Download on the App Store" height="60">
</a>

## About

rootshell is an MIT-licensed open source terminal emulator built for Apple platforms. It features GPU-accelerated rendering powered by libghostty, native SSH with post-quantum key exchange, Secure Enclave key storage, VPN tunneling, a built-in Tailscale client, HTTP and HTTPS traffic capture, high performance HEVC screen sharing for Mac and Linux, an agent inbox that tracks coding agents and long-running commands across sessions, end-to-end encrypted push notifications and coding-agent hooks, a built-in file browser and native git client, a voice-controlled AI agent, cloud provider integration (AWS, Azure, Linode, DigitalOcean), Kubernetes node debugging, native tmux, herdr, and Rex server integration, and Rootshell Roam, a mosh-compatible and tssh (QUIC+KCP) mobile terminal protocol with seamless network roaming and session persistence.

For full feature details, screenshots, and documentation, visit **[www.rootshell.com](https://www.rootshell.com)**.

## Open Source

rootshell is open source under the [MIT License](LICENSE). This repository contains the app source and is also the place to:

- Report bugs
- Request features
- Ask questions about functionality
- Contribute improvements

## Reporting Issues

Before opening an issue, please:

1. **Check existing issues** to avoid duplicates
2. **Update to the latest version** via the App Store, TestFlight, or the macOS download
3. **Include relevant details** when reporting bugs:
   - App version (Settings → About)
   - Device and OS version
   - Steps to reproduce
   - Expected vs actual behavior
   - Any error messages or screenshots

### Issue Templates

- **Bug Report** - Something isn't working correctly
- **Feature Request** - Suggest a new feature or improvement
- **Question** - General questions about usage

## Getting the App

rootshell is **completely free** with no ads, subscriptions, or in-app purchases.

| Platform | Link |
|----------|------|
| iPhone & iPad | [App Store](https://apps.apple.com/app/rootshell-local-terminal-ssh/id6755794662) |
| iPhone & iPad (China) | [App Store (China)](https://apps.apple.com/app/rootshell-%E6%9C%AC%E5%9C%B0%E7%BB%88%E7%AB%AF-ssh/id6763402687) |
| visionOS (beta) | [TestFlight](https://testflight.apple.com/join/DEVnH3N2) |
| macOS (sandboxed, beta) | [TestFlight](https://testflight.apple.com/join/DEVnH3N2) |
| macOS (standalone) | [Direct Download](https://www.rootshell.com/downloads/rootshell-macos-latest.tar.xz) |
| macOS (Homebrew) | See below |

### Install via Homebrew

```bash
brew tap kitknox/rootshell
brew trust --cask kitknox/rootshell/rootshell
brew install --cask rootshell
```

### Updating the standalone Mac app

Open **Settings → General → Software Updates** to see the installed build, the last check and the next scheduled check. By default, **Notify Me** checks daily while rootshell is running and asks before downloading. Choose **Off** for manual checks only.

Choosing **Install on Quit** starts a check right away. With this setting on, **Check for Updates…** also downloads eligible updates in the background. If an update needs your approval, choose **Review Update…** in the rootshell menu.

Once you see **Ready to Install on Quit**, finish your work and quit rootshell with **⌘Q** to install the update. Closing a window can leave rootshell running. To restart right away, choose **Install and Relaunch…** and confirm in the dialog.

## Key Features

### Terminal & Rendering
- **Metal Accelerated** - GPU-accelerated rendering powered by [libghostty](https://github.com/ghostty-org/ghostty) with buttery smooth scrolling
- **450+ Themes** - Curated color themes with live preview, favorites, and per-tab overrides
- **Custom Themes** - Create your own themes with a full color picker, duplicate built-in themes, or import Ghostty theme files. Theme-aware UI tints the entire app
- **Day/Night Themes** - Automatic theme switching based on sunrise/sunset at your location
- **Tabs & Splits** - Resizable split windows within tabs with session persistence
- **Browser Panes** - Float a page over a tmux, Rex, herdr, or herdr-core window or split it beside the terminal layout. The browser stays on this device and closes with the window. Other clients may see the terminal resize, but they see no browser or placeholder pane
- **Browser Client Certificates** - Import a PKCS#12 file (`.p12` or `.pfx`) with one client identity and its intermediate certificates in **Settings → Browser → Client Certificates**. When a site requests a certificate, check the host, port and route before choosing **Send**. On standalone Mac builds, **Show Mac Keychain Certificates** also lists matching Mac identities. Imported keys stay in the device Keychain even after private browsing. Remove them in Browser settings. The original file remains where you selected it, and existing connections may stay signed in.
- **Browser Search** - Type a query in the address bar. Google is the default. Change it in **Settings → Browser** or start a single search with `@duckduckgo`, `@chatgpt`, `@claude` or `@google`. Use ↑ and ↓ to select a suggestion and Return to open it. Online suggestions send partial text to the selected search engine through the tab’s route. They are on by default for Google, DuckDuckGo, Bing, Kagi and Startpage. Turn them off in **Settings → Browser**. Private tabs always use local suggestions.
- **Tab Bar Position** - Put any horizontal tab style at the top or below the terminal, above the keyboard or toolbar when it is visible
- **Rounded Panes** - Optional style that draws panes, splits, and docked sidebars as separate rounded cards with lit edges and gaps between them; integrated tabs join the card and show progress
- **Program Icons** - Tabs and the sidebar show the logo of the program in the focused pane: shells (bash, zsh, fish, Nushell, Elvish, xonsh), editors (Vim, Neovim, Helix, Emacs), monitors (htop, btop), and tools such as Git, Python, Ruby, Node.js, Cargo, Deno, Homebrew, and tmux, with category icons for everything else. Automatic in macOS local shells, Rex, and tmux and herdr control mode; elsewhere, source the [bash/zsh](scripts/shell-integration-demo.sh) or [fish](scripts/shell-integration-demo.fish) shell integration demo
- **Session Restoration** - Tabs, splits, themes, and connections restore automatically on launch
- **Nerd Fonts** - Multiple monospace Nerd Fonts built-in with full icon support
- **Custom Font Import** - Import TTF and OTF fonts with live preview, auto-grouped by family, or choose monospace fonts installed by other apps
- **Clickable Hyperlinks** - URLs in terminal output are interactive: Cmd+click or context menu to open
- **Cursor Blink Styles** - 7 animated cursor modes: normal, breathing, heartbeat, neon flicker, pulse, candle, and rootshell
- **Vertical Tab Sidebar** - Tab switcher as a vertical list (⌘⇧\\) with search, keyboard navigation, drag to reorder, context menus on every row, and pinning as a docked, resizable column
- **Grouped Tabs** - Automatic tab sections for local shells, remote hosts (collapsed by subnet), networks, Kubernetes and cloud sessions, and tmux gateways. Group by project or remote host with manual overrides
- **Move Tabs Between Windows** - Drag a tab or a whole group into another window without disconnecting (iPad and Mac)
- **Interactive Tab Swipe** - Swipe between tabs with a live carousel; both terminals stay live during the gesture
- **Tab Exposé** - See live previews of every tab in the current group or project, including Screen Sharing sessions. Pull down from the tab bar or press ⌘⇧A to open it; swipe sideways or use ⌘⌥[ and ⌘⌥] to page between scopes, each of which remembers its last-selected tab. On a tab attached to herdr, tmux, or zellij it opens on that session's own tabs with live, colored previews of every pane; pick one to switch the session, or page over to your app tabs
- **Tab Hover Previews** - Rest the pointer on a tab in the tab bar or the vertical tab sidebar to see a live thumbnail of it in a glass card that slides along as you move between tabs. Pinch to resize it, and click it to open Tab Exposé with that tab highlighted (iPad and Mac; off in Settings if you prefer)
- **Pixel-Smooth Scrollback** - Sub-cell scroll offsets with ProMotion 120 Hz rendering on iPhone
- **HDR Brightness Boost** - Drive the terminal brighter on HDR-capable displays via a floating HUD (⌘⌃B), clamped to display headroom
- **Visor** - Quake-style drop-down terminal summoned by a global hotkey. Slides from any screen edge, joins all Spaces, and floats above other apps (macOS Standalone)
- **Battery Controls** - Cap refresh rate at Auto, Adaptive, 60, or 30 Hz with automatic throttling under Low Power Mode or thermal pressure

### tmux Control Mode
- **Native tmux Integration** - Attach with `tmux -CC` and tmux windows become native tabs, panes become native splits, with native copy/paste, scrollback search, and per-window font size
- **Sessions Dashboard** - Every session with window counts and live tappable previews (⌘⇧S). Switch, create, rename, or kill sessions
- **Window & Pane Administration** - Create, rename, move, link/unlink, and kill windows; zoom, swap, break, and move panes from native menus
- **Seamless Resume** - Control mode sessions reattach automatically across app restarts over tssh
- **Inline Graphics in Panes** - Kitty graphics and iTerm2 inline images render inside panes, with OSC 52 clipboard, OSC 9;4 progress, and notification passthrough
- **Auto-Start Modes** - Off, tmux, or tmux control mode per connection, with configurable tab-close and new-tab actions

### herdr Control Mode

Requires **rootshell 1.0.12-147 or newer** and **herdr 0.9.0 or newer** on the host.

- **Native Tabs & Panes** - herdr tabs and splits become native rootshell tabs and panes, with sidebar navigation, keyboard shortcuts, Tab Exposé, and native management controls
- **Workspaces & Worktrees** - Manage workspaces and Git worktrees from the workspace dashboard, and move panes between tabs or workspaces
- **Agent Activity** - herdr's agent detection takes priority, with per-pane status and notifications that return to the matching pane
- **Flexible Connections** - Enable Control Mode in the session picker, select **herdr (control)** for auto-start, or use `--herdr-control` in Quick Connect. Supports SSH, tssh, and local macOS sessions
- **Optional Fork** - Regular upstream herdr supports most features through fallback mode, including native selection and automatic scrolling while selecting. The experimental rootshell fork adds pixel-smooth native scrolling, global scrollback search, and shared viewing on capable servers

See the [herdr control mode guide](docs/herdr-control-mode.md) for setup, the fork and fallback comparison, installation, returning to upstream herdr, and protocol details.

### Rex

- **Flexible Connections** - Connect to a local Rex server on Mac, over SSH or tssh (with session discovery and profile auto-start for the last-used or a named session), at a Tailscale address, or by scanning a QR code or pasting a pairing link over an encrypted relay tunnel with no account required (direct pairing and tailnet connections are excluded from China App Store builds)
- **Native Sessions, Tabs & Splits** - Persistent Rex sessions stay running on the server after you disconnect and appear under one server header in the sidebar as native tabs and splits. Create and rename sessions and tabs, split, move, resize, or zoom panes, reopen closed tabs, and detach without stopping remote programs. On attach or reconnect, each pane restores its screen, scrollback, and cursor before streaming live output
- **Floating Panes** - Open, float, dock, move, resize, minimize, and restore floating panes over a window's layout (⌘⌥N, ⌘⌥Return, ⌘⌥M, ⌘⌥⇧Return). Floating panes match your tab style, corners, program icons, and agent badges, and minimized panes can be tapped to restore or dragged to another corner
- **Typing Prediction & Offline Recovery** - Local echo on remote Rex servers reduces perceived latency. Reconnecting panes accept typing while offline and deliver queued keystrokes to the original pane in order when the connection returns; over tssh, panes show the roaming banner and wait out longer outages
- **File Transfers & Path Tools** - Drag, drop, or paste files, images, and folders into a Rex pane to upload them and insert the remote path (local Mac servers reuse readable paths directly). Browse the remote program's folder with **Insert → Path**, preview paths shown in a pane with Quick Look, and transfer files or directories (`-r`) between the local shell and a connected Rex server using `rex cp` (for example, `rex cp report.pdf :docs/` or `rex cp :docs/report.pdf .`)
- **Remote Control & Server Actions** - Optionally enable Remote Control (off by default in Settings → Connections → Multiplexers) so `rex open` can open server files, URLs, or forwarded localhost sign-in pages (over SSH) on your device and `rex do` can split, close, or move panes and tabs. Run server-defined actions from **Run Rex Action** in the tab menu, including text prompts and searchable pickers
- **[Scriptable Browser and Screen Sharing Panes](docs/rex-browser.md)** - With Remote Control enabled, use `rex do` or Lua to route a private web preview through a network or SSH profile, change a browser’s route, or open a saved Screen Sharing profile beside a Rex terminal or in a floating pane
- **Agent Status & Connection Info** - Coding agent badges restore on attach and update live in Rex panes. Connection Info reports the Rex server version, connection state, working directory, active sizing client, and SSH or tssh gateway details

### Visual Effects
- **Custom Shaders** - Import shaders directly from Shadertoy with full uniform support
- **Cursor Effects** - Warp, Sweep, Tail, Blaze, Blaze Tapered, Blaze No Trail, Frozen, Gradient, Rainbow, Tesla Coil, Neon, Aurora, and Silk cursor animations
- **Background Effects** - Solar (real-time sun tracking), Starfield, Fireflies, Aurora, Nebula, Aquarium, Butterflies, and Jellyfish. Butterflies flock, court, and perch with real physics; Butterflies and Jellyfish steer around active terminal text
- **Live Weather** - A sky that follows current conditions and the time of day: layered clouds, rain, snow, fog, wind, thunderstorms, sun, moon, and stars. Use device location (rounded to about 1 km and sent only to the weather providers) or a chosen city; the tab sidebar shows conditions and a six-hour forecast
- **Theme Gradient** - A soft, drifting gradient built from your theme's colors in eight styles or your own colors, as a terminal effect or a window-wide backdrop that shows around Rounded Panes and through transparent terminals
- **Video Backgrounds** - Play looping video files as terminal backgrounds with speed control
- **Photo Backgrounds** - Terminal background from photo library with opacity presets, 9 image filters, and Ken Burns cinematic pan/zoom animation
- **Window Transparency** - Configurable transparency with blur (macOS)

### SSH & Networking
- **Native SSH Client** - Written entirely in Swift with no external dependencies
- **Jump Hosts** - Ordered chains of jump hosts with separate credentials per hop, including comma-separated `-J` lists for ssh, tssh, scp, and sftp. tssh relays UDP through consecutive hops for VPNs and resumed sessions
- **SSH Agent Forwarding** - Three approval modes: auto-approve, per-session, per-request
- **Secure Enclave Keys** - Hardware-protected P-256 keys generated in and never leaving the Secure Enclave, alongside software Ed25519, ECDSA, and RSA keys with biometric protection
- **Passkey-Backed Keys** - `sk-ecdsa-sha2-nistp256` keys created, held, and synced by your passkey provider (iCloud Keychain or a third-party manager like 1Password), confirmed per signature with Face ID or Touch ID
- **Post-Quantum SSH** - `mlkem768x25519-sha256` hybrid key exchange and ML-DSA host key signatures for end-to-end post-quantum protection, plus hybrid ML-DSA-44 + Ed25519 user keys (`ssh-mldsa44-ed25519`, interoperable with OpenSSH 10.4) and experimental pure ML-DSA-44/65/87. Also supports `sntrup761x25519-sha512` (OpenSSH 9.0+)
- **Keyboard-Interactive Auth** - RFC 4256 challenge-response (2FA, OTP, PAM) across every launch path, with password-manager AutoFill in auth prompts
- **OpenPubkey SSH (opkssh)** - Sign in with Google, Microsoft, GitLab, or a custom OIDC issuer to create an SSH identity with no key files. Ephemeral key presented as an OpenSSH certificate with silent renewal
- **SSH Certificates** - Attach OpenSSH user certificates (`-cert.pub`) to any saved key for `TrustedUserCAKeys` servers, and validate host keys against trusted certificate authorities with OpenSSH-style host patterns
- **SSHFP Host Key Verification** - Optionally check host keys against SSHFP DNS records over DNS-over-HTTPS (Cloudflare, Quad9, Google, Mullvad, or 360 Secure DNS), show the result in the host key prompt, and connect automatically on a DNSSEC-validated match. Off by default
- **GPG Agent Forwarding** - rootshell acts as your GPG agent over SSH and tssh: sign and decrypt remotely with keys that never leave the device. Reuse existing SSH and YubiKey keys or import GPG keys, with per-connection approval modes
- **SSH Agent Server** - Local OpenSSH-compatible agent exposes saved keys (YubiKey, FIDO2, and opkssh included) to other apps and CLI tools via `SSH_AUTH_SOCK`, with code-signature client authorization and an audit log (macOS Standalone)
- **External SSH Agents** - Use identities from a local ssh-agent, including 1Password, across profiles, jump hosts, agent forwarding, and VPN (macOS Standalone)
- **Port Forwarding** - Local (`-L`), remote (`-R`), and dynamic SOCKS5 (`-D`) forwarding
- **Remote Ports** - An optional globe in the terminal corner lists the TCP ports the remote host listens on. Pick one to forward it to this device's loopback address and open it in an in-app browser tab, over SSH, tssh, Mosh/Roam, and tmux or herdr control-mode panes. See [remote listening ports](docs/remote-listening-ports.md)
- **VPN Tunnel** - Any SSH or TSSH profile can act as a system-level VPN, routing all device traffic through the remote server. Per-profile DNS presets, route exclusions, Home Screen/Control Center widgets, Live Activity with real-time stats, Siri Shortcuts support, and an optional Block HTTP/3 (QUIC) setting. On macOS Standalone, runs as a system extension with live status and traffic stats. Auto Recovery reconnects a VPN left on before a restart or app update, and `vpn` in the iOS and visionOS local shell shows status and starts or stops saved profiles
- **Multipath TCP** - MPTCP over Apple Network.framework maintains subflows on WiFi and cellular simultaneously for near-instant handover (requires Linux 5.6+ on server)
- **Native SCP & SFTP** - Built-in `scp` and interactive `sftp` client with tab completion, glob patterns, and real-time progress
- **[Markdown preview](docs/markdown-preview.md)** - Review live local, SFTP and rootplex documents with offline Mermaid diagrams, syntax highlighting, private annotations and optional agent feedback.
- **File Manager** - Two-pane browser (⌘⇧U) for local folders, SSH and tssh hosts, and S3-compatible cloud storage, with a transfer queue, Quick Look previews, pasting files from the clipboard, and hardware keyboard navigation. **Browse as Root** switches a remote pane to sudo, with password and one-time-code prompts in a sheet
- **Background SSH Tunnels** - Maintain port forwards without a terminal UI with auto-start on launch and byte transfer statistics
- **Auto-start Multiplexer** - Automatically attach to or create a tmux, herdr, Rex, or zmx session on connect
- **Multiplexer Session Discovery** - After connecting, lists active tmux, zellij, herdr, Rex, and zmx sessions with per-multiplexer detail and a live terminal preview
- **Host Shorthand (HSS)** - Pattern-based hostname expansion with YAML configuration
- **Connection Health** - Real-time RTT and packet loss tracking with time series chart and negotiated cryptographic algorithm details
- **Transfer to Nearby Device** - Hand off a live tssh session to another iCloud-paired device; the receiver reattaches to the same tsshd PTY with recent scrollback intact
- **No SSH Compression** - The SSH transport only ever negotiates `none`, with no zlib codec linked. Compression side channels do not apply, including the shared-context attack across multiplexed channels ([arXiv:2609.07709](https://arxiv.org/abs/2609.07709), CCS 2026) and compression-bomb DoS
- **Login Banners** - Server banners shown inline, sanitized against control-sequence injection
- **Scrollback Encryption** - Persisted scrollback encrypted at rest with AES-256-GCM and restored on session reconnect with full ANSI colors

### Tailscale

Built-in Tailscale is available on iPhone, iPad, and macOS Standalone. It is not in the China App Store version, where we were blocked from including VPN support.

- **No Tailscale App Needed** - Sign in under Settings → VPN → Tailscale and join your tailnet from rootshell itself, with MagicDNS names, subnet routes, and copyable peer hostnames and IPs
- **Whole Device (VPN)** - Tailnet addresses become reachable from other apps. Optionally send traffic matching domain, wildcard, IP, or CIDR rules through a saved SSH or tssh host, or route everything else through it, and capture HTTP(S) traffic without leaving the tailnet. Disconnect the separate Tailscale app first
- **rootshell Only** - Reach the tailnet from SSH, SFTP, Mosh, tssh, and Screen Sharing while another VPN stays connected; other apps are unaffected. Optional exit node with local network access, automatic connection on first use of a tailnet device, and tailnet access for `curl`, `git`, and `ping` in the iOS local shell (or an `ALL_PROXY` proxy for new Mac local shells)
- **Browser Exit Nodes** - With rootshell Only enabled, open a browser tab’s **Route** menu and choose a device under **Tailscale Exit Nodes**. Each tab can use a different exit without changing the app-wide setting. If the exit becomes unavailable, the tab stops connecting until the exit returns or you choose another route.
- **Headscale** - Set a custom coordination server to join a self-hosted Headscale tailnet instead of Tailscale's, and sign in with a pre-auth key instead of the login page
- **Quick Controls** - Start Tailscale from the VPN widget, Control Center, or the Connect VPN shortcut, and follow uptime and traffic in VPN settings and the Live Activity
- **Tailnet Discovery** - Device discovery and SSH to your tailnet with no-auth support

### HTTP & HTTPS Capture

Available on iPhone, iPad, visionOS, and macOS Standalone; excluded from sandboxed macOS builds. HTTP capture requires the VPN extension, so it is also unavailable in the China App Store version, where we were blocked from including VPN support.

- **Traffic Inspection** - Capture HTTP/1.1, HTTP/2, and WebSocket frames through an existing SSH or tssh VPN, or use Local Capture through your device's internet connection without a remote server
- **Selective HTTPS Decryption** - Guided capture-certificate setup and host rules with wildcards, exclusions, and ports. HTTPS is not decrypted by default; unmatched hosts appear as connections. Apps that reject the certificate are automatically skipped on subsequent connections. HTTP/3 (QUIC) is blocked while recording so clients can retry over HTTP/2 or HTTP/1.1
- **Request Details** - Search and filter traffic, inspect headers, cookies, bodies, and timing, and view JSON and plist trees, readable XML, HTML previews, images, forms, source, or hex. Requests show the server's country flag, location, and network
- **Copy & Export** - Copy requests as cURL, save request/response messages or bodies, and export sessions as HAR or ZIP. Choose **HAR without Cookies and Auth** to omit cookie and authorization headers. Enable **Record Packets for pcap** before starting a session to export pcapng with embedded TLS keys for Wireshark
- **Rewrite Rules** - Change request or response headers and replace body text using wildcard or regular-expression URL matching. Body rewrites apply to bodies up to 1 MB
- **Sessions & Storage** - Review and rename saved sessions, configure body and session size limits, and choose how many sessions to keep. Recording pauses at the session-size limit
- **Flexible Placement** - Dock capture beside the terminal, use a resizable floating overlay, or expand it to full size on iPad and Mac; iPhone uses a sheet

To start capturing:

1. Open **Settings → Connections → VPN → Open HTTP Capture**, the **File** menu, or the terminal context menu, or press **⌃⌘H**. You can also add HTTP Capture to the keyboard toolbar.
2. For HTTPS, choose **Set Up** in the capture panel or **Capture Settings → Certificate** and follow the trust guide. On iPhone and iPad, download and install the profile in **Settings → General → VPN & Device Management**, then enable full trust in **Settings → General → About → Certificate Trust Settings**. On Mac, choose **Install and Trust…**. Add the hosts to decrypt under **Capture Settings → Decrypted Hosts**, such as `api.example.com` or `*.example.com`; the first matching rule wins, and `-host` excludes a host.
3. Press **Record**, then generate traffic in the app or browser you want to inspect. If no rootshell VPN is connected, Record starts Local Capture automatically. Press **Stop** to finish the session; the VPN stays connected and can be disconnected in VPN settings.

### Screen Sharing
- **High Performance Mode** - Adaptive-bitrate HEVC over UDP, decoded on the GPU through Metal and tuned for Apple silicon. Up to 4K at 60 FPS and 60 Mbps, tracking the network as conditions change, with video and audio encrypted with AES-256 SRTP
- **Nothing to Install** - Connect to any Mac with Screen Sharing enabled in System Settings
- **Linux Desktops** - Connect to [wayshare](https://github.com/kitknox/wayshare) servers on Linux, including Hyprland desktops, in both High Performance and Standard modes with Apple SRP login. Option is sent as Alt on Linux remotes
- **Match Client Sizing** - The Mac creates a real virtual display sized exactly to your device: no panning, no scaling, no letterboxing, and it follows rotation
- **Remote System Audio** - The remote Mac's audio plays on your device, scheduled against the server's clock for tight A/V sync
- **Standard Mode** - RFB over TCP for constrained networks, VPNs, and non-Mac servers: headless Mac mini, Raspberry Pi, lab boxes, Linux. VNC password, Apple Diffie-Hellman, Apple Remote Desktop, Apple SRP, and VeNCrypt authentication
- **Full Input Support** - Tap to click, pinch to zoom, trackpad and mouse with a real pointer and native scrolling, hardware keyboards with physical key identity, and two-way clipboard with optional shared-clipboard sync
- **Login Window Detection** - An on-device vision model spots the macOS login screen and offers to type your saved password. No frame or text read from one ever leaves the device
- **Curtain Mode** - Hide your session on the remote Mac’s display while you keep control (requires Remote Management). Choose **Enable Curtain Mode on Connect** under **Session** for each connection that should request it on every connect and reconnect. The session menu still lets you turn it off or enable it with a message.
- **Flexible Placement** - A tab, a split beside terminals, a separate window, or full screen, with a draggable HUD for status and controls. Standard mode tunnels over SSH or tssh jump hosts; Macs appear in Browse via Bonjour; profiles sync across devices

### YubiKey & FIDO2
- **YubiKey PIV** - SSH authentication with hardware-bound private keys via NFC or USB-C. Lightning is not enabled because Yubico has not provided MFi approval. Supports RSA, ECDSA, and Ed25519 (firmware 5.7+) with key generation directly on device
- **Use an existing yubikey-agent key** - rootshell supports the hybrid PIV format used by [Filippo Valsorda’s yubikey-agent v0.2.0](https://github.com/FiloSottile/yubikey-agent/tree/v0.2.0). Connect the same physical YubiKey and choose **Import** beside the identity under **Keys on YubiKey**. This registers a reference to the key. Use your existing PIV PIN and server authorization. No reset or regeneration is needed.
- **Using both apps** - Turn on **yubikey-agent compatibility** in **New Key** for the recommended set or a supported key in a retired slot. This adds `O=yubikey-agent` to each new certificate’s issuer so [yubikey-agent 0.2 discovers it](https://github.com/FiloSottile/yubikey-agent/blob/v0.2.0/main.go) and treats it as its own during setup. The switch defaults to off each time you open the sheet. Existing keys are unchanged. Slot `9a` already accepts any issuer.
- **Hybrid SSH keys** - In YubiKey generation, choose **Generate recommended SSH key set** to create separate identities for modern and older SSH servers. YubiKey 4 and 5 use hardware P-384 with ML-DSA-87. Firmware 5.7 also pairs hardware Ed25519 with ML-DSA-44. Firmware 6 uses hardware ML-DSA-44 with Ed25519. The second half signs in memory from a seed sealed on the token under a PIN-protected wrapping key in Iris Images. The set uses retired PIV slots 82–83 (also 84 on 5.7). Check for uncertificated keys before confirming on older firmware. Authorize the strongest supported public key per server and reserve the separate P-384 key for older servers.
- **FIDO2 Security Key (iPhone, iPad, and Mac Catalyst)** - Apple Authentication Services handles compatible external keys using WebAuthn ECDSA P-256. The credential reference defaults to encrypted device backups. Choose **Sync with iCloud** to use the same physical key on another device, or **This Device Only** to exclude the reference from backups. Enable **Require PIN or Biometrics** for mandatory user verification.
- **Native OpenSSH Security Key (iPhone NFC or Mac Standalone USB)** - Create or import resident `ssh:` credentials directly on a CTAP2 key. On Mac, if several USB keys are connected, touch the one you want or select it from the list before entering its PIN. You may need to touch it again to confirm the operation. New hardware credentials default to Ed25519-SK. Select P-256-SK for older hardware or P-384-SK when both the key and server support it. rootshell always uses the selected algorithm. Creation requires resident storage and `credProtect`, discovery requires credential management, and each signature requires user verification. Save the reference separately on each device. Use **FIDO2 Security Key** on iPad.
- **Key Import** - Import existing SSH private keys to YubiKey PIV slots with optional keychain deletion
- **YubiKey PIV PIN Caching** - Wired connections cache for the session. NFC connections cache across taps with session batching for multi-tab signing. Native FIDO2 requests never cache or automatically retry a PIN.

To require user verification on the server, prefix the security key's line in `authorized_keys` with `verify-required `. If Apple reports a domain association error for `beta.rootshell.com`, check connectivity and retry later. Resetting the security key will not fix the association. Native OpenSSH credentials are separate from Apple WebAuthn credentials and need their own public key on the server.

P-256, P-384, and Ed25519 are classical algorithms. For post-quantum authentication, choose a compatible ML-DSA hybrid under **Generate New Key**. Hybrid key exchange protects the session independently of the authentication key. See [NIST's post-quantum transition guidance](https://csrc.nist.gov/pubs/ir/8547/final).

### Rootshell Roam
- **Mosh-Compatible Protocol** - Native [mosh](https://mosh.org)-compatible implementation built entirely in Swift with SSP (State Synchronization Protocol) support. Works with any standard mosh-server installation
- **tssh/trzsz Support** - [tssh](https://github.com/trzsz/trzsz-ssh) connections with UDP-based terminal transport offering full native scrollback and lower interactive latency than mosh, with Zstandard output compression on compatible tsshd servers
- **QUIC + KCP Transports** - Choose between QUIC (TLS 1.3, modern congestion control) or KCP (AES-GCM-256) for tssh transport, with rebuilt reconnection engines for fast, stable recovery after network changes. Configure in Settings → Roam → Transport Mode
- **Session Resumption** - Roam sessions survive app termination and device reboots. Credentials are stored in the Keychain and sessions resume automatically. tssh reattachment restores full-screen contents, saved cursors, and terminal and keyboard modes.
- **Seamless Network Roaming** - Switch between WiFi and cellular without dropping your session. Handles IP address changes, network transitions, and temporary connectivity loss with a status banner
- **STUN Firewall Traversal** - Automatic NAT hole-punching via STUN to enable connections through stateful firewalls without VPN tunnels
- **Predictive Local Echo** - Keystroke predictions displayed immediately while waiting for server confirmation, making typing responsive on high-latency connections
- **Hardware-Accelerated Crypto** - Apple hardware-accelerated AES with key state caching for OCB encryption/decryption

### Cloud & Infrastructure
- **Cloud Providers** - AWS (including IAM Identity Center sign-in with automatic credential refresh), Azure, Linode, DigitalOcean, Tailscale, and NetBird (cloud or self-hosted) with OAuth and token authentication
- **Serial Console** - Direct access to Linode LISH and AWS EC2 serial consoles
- **Kubernetes** - Cluster browsing, node debugging via debug pods, EKS kubeconfig generation
- **Mesh Device Details** - Tailscale and NetBird peers show OS, owner, client version, mesh path, exit nodes and subnet routes, and key expiry
- **Connection Profiles** - Save connections with tags, folders, iCloud sync, and a searchable icon catalog: ~180 SF Symbols, 95 Nerd Font developer icons, and website favicons

### AI Integration
- **AI Agent** - Built-in assistant accessible via ⌘I in SSH sessions
  - Providers: Anthropic Claude, OpenAI, Google Gemini, OpenRouter, AWS Bedrock
  - Web search and page fetch tools
  - Thinking model support with extended reasoning
- **Voice Agent** - Real-time bidirectional voice conversation powered by Google Gemini Flash via WebSocket with sub-second latency. Reads terminal scrollback, types keystrokes, pastes text, and executes commands hands-free. Floating bubble overlay with live transcript, tool approval cards, three approval modes, and 30-voice selection
- **AI Commit Messages** - `git commit` auto-generates commit messages from staged diffs using your configured AI provider with preview and edit support
- **MCP Server** - Connect external AI tools to execute SSH commands and access cloud resources

### Agent Inbox
- **Coding Agent Cards** - Claude Code, Codex, Cursor, Copilot, OpenCode, Antigravity, and Pi are recognized in any tab and shown in the vertical tab bar as cards with live status: working, waiting for your input, or done
- **On-Device Detection** - Detection reads the terminal screen on device, so it works identically for local shells, SSH, tssh, Rex, and tmux control mode panes with nothing to install on the server. Split tabs are pane-aware: tapping a card focuses the exact pane
- **Program Status Protocol** - Programs can report working, idle, waiting, completed, and failed states plus progress directly over OSC 7501, taking priority over screen detection. The bundled Vim and Helix report their own status, including failed saves
- **Smart Notifications** - One notification per event, and an agent that delegates to background agents is tracked through the wait instead of reported done early
- **Agent Messages** - Notifications from coding-agent hooks collect in an inbox panel (⌃⌘I) with Needs You, Working, Done, Failed, and Archived sections; select one to open its pane. The Live Activity can show an unread count or unread statuses
- **Project Grouping** - Group the inbox by project to see each project's agents side by side, each card naming its git branch
- **Long-Running Commands** - Builds, test runs, deployments, file transfers, and password or confirmation prompts like sudo appear as cards too: badged while running, marked unread when they finish unseen, notifying when one blocks on input. Programs reporting OSC 9;4 progress feed the same cards. Off by default under Settings → Agents & Commands
- **Subscription Usage** - Claude, Codex, GitHub Copilot, and Antigravity plan usage shown per provider with reset countdowns, per-model breakdowns, and a pace mark. Sign-ins never leave memory, and Antigravity's never leave the host; only usage figures and plan labels persist

### Push Notifications & Agent Hooks

- **Notifications From Any Computer** - Pair a computer under Settings → Notifications → Push Notifications, then use the dependency-free `rootshell-notify` CLI from scripts, cron jobs, CI, builds, or deployments. Set a title, body, status, priority, and optional target device; notifications arrive while rootshell is in the background
- **Agent Hooks** - The setup command detects Claude Code, Codex, Pi, Oh My Pi, and Hermes and adds idempotent hooks, extensions, or plugins without replacing existing configuration. All of them report completed turns; Claude Code, Pi, Oh My Pi, and Hermes also report permission prompts, questions, and other requests for input, and Pi, Oh My Pi, and Hermes report failed turns. Visible Codex approval prompts are detected on device because its pre-review hook cannot reliably say whether user action is required. Notification titles name the sending host
- **Jump Back to Work** - Tapping an agent notification returns to its originating rootshell window, tab, and pane, including panes managed through tmux control mode
- **Post-Quantum End-to-End Encryption** - Titles, summaries, and routing hints are encrypted on the sender with X-Wing (ML-KEM-768 + X25519); the stateless relay sees only ciphertext. Hooks send a short, credential-scrubbed summary and never send prompts, terminal output, transcripts, files, or environment variables
- **Per-Device Control** - Every paired computer has its own revocable credential, and automatic agent notifications can be enabled or disabled independently for each destination without affecting manual notifications

To get started, open Settings → Notifications → Push Notifications → Pair a Computer. rootshell creates a pairing bundle for that device and displays a complete install command containing it. Copy that generated command into the computer you want notifications from. Only the command generated by the target device can pair that device.

The generated command installs `rootshell-notify` in `~/.local/bin`, pairs the device, sends a test notification, and installs hooks for the Claude Code, Codex, Pi, Oh My Pi, and Hermes installations it finds. Codex asks you to review and trust the new hook from `/hooks`, and Hermes needs `hermes plugins enable rootshell-push`. See the [push notification and agent hook guide](push/README.md) for manual setup, custom notifications, upgrades, per-device controls, troubleshooting, and protocol details.

### Built-in Tools
- **rf File Browser** - Yazi-inspired Swift-native TUI file browser with miller columns, vim navigation, tabs, ripgrep search, bookmarks, file operations, bat syntax-highlighted preview, kitty image preview, git status indicators, and 700+ Nerd Font icons. Includes SFTP and S3-compatible cloud storage browsing, with yank/paste between local, SFTP and storage tabs. Configurable via `~/.config/rf/rf.yaml`
- **Native Git** - Swift-native git powered by libgit2 with truecolor output and Nerd Font icons. Supports init, clone, status, add, commit, diff, log, blame, branch, reset, pull, push, fetch, rm, mv, show, revert, cherry-pick, rebase, reflog, worktree, clean, apply, switch. Commit signing with GPG and SSH keys (`-S`, `commit.gpgsign`, SSHSIG), SSH transport, [Helix](https://github.com/kitknox/helix/tree/ios) editor integration, syntax-highlighted pager via bat
- **Helix Editor** - Native [Helix](https://github.com/kitknox/helix/tree/ios) text editor (`hx`) with tree-sitter syntax highlighting, system clipboard, git diff gutter, and full CLI argument support
- **POSIX Shell** - Run shell scripts on device via `sh` with if/for/while/case, functions, pipelines, background jobs (`&`, `jobs`, `wait`, `$!`), parameter expansion, here-documents, redirections, brace expansion, `set -e`/`-u`/`-x`/`-o pipefail`, and `trap`
- **bat** - Syntax-highlighted file viewing with automatic paging
- **ripgrep** - Fast regex-based file search (`rg`) with all standard flags
- **mtr/traceroute** - Interactive TUI with per-hop loss, RTT, jitter, AS lookups, truecolor gradients, and report formats (text, CSV, JSON, XML)
- **vim 9.2** - "Huge" feature set with 24-bit color, langmap, and vartabs
- **curl** - curl 8.23.0 with HTTP/2 via nghttp2
- **croc** - Encrypted peer-to-peer file transfers with LAN peer discovery over multicast and relay fallback
- **imgcat** - Display images inline using Kitty graphics protocol (PNG, JPEG, HEIC)
- **libarchive** - bsdtar, unzip with Zip64, RAR/RAR5, 7-Zip, Zstandard, lz4 support
- **xz** - XZ/LZMA2 compression and decompression
- **On-demand developer tools** - On iPhone and iPad, install approved TypeScript, esbuild, C/C++, Python, Go, Swift and Rust tools in Settings → Terminal → Developer Tools or with `toolchain install --all`. Both the regular and China builds support offline compilation in the local shell and [language services in the file manager, Helix and Vim](scripts/wasm/README.md#editors). Merry can use the same tools in the regular build. Generated programs cannot execute locally.
- **WASM Runtime** - Compile your own CLI tools in any language that targets WASI Preview 1 (C/C++ via clang/wasi-sdk, Rust, Go, TinyGo, Swift, Zig, and more) and run them on device by dropping the `.wasm` into the rootshell directory. Sandboxed filesystem access plus a host-provided socket ABI for TCP, UDP, TLS, and DNS. See [`wasm/`](wasm/) for end-to-end Rust, Go, and Swift demos, the full host ABI reference, and the raw/cooked terminal mode docs. **Removed from App Store builds starting with rootshell 1.0.17-184** to comply with App Store Review Guideline 2.5.2

### Input & Interaction
- **Terminal Mouse Support** - Full mouse event passthrough for tmux, vim, zellij
- **Links from Remote Programs** - Opt-in device-side browser opening for tools such as Codex over SSH, native tmux, and Mosh, with an included `BROWSER` helper. See [remote URL opening](docs/remote-url-opening.md)
- **Credential Requests from Remote Programs** - Opt-in per connection: `sudo -A`, keyring unlocks, and CLI tokens on an SSH or tssh host ask Rootshell over a forwarded socket, and you answer with password-manager AutoFill or a password saved behind Face ID. See [remote credential requests](docs/remote-credential-requests.md)
- **Keyboard Shortcuts** - Fully customizable keybindings with menu bar integration and Ghostty keybind config compatibility
- **Terminal Keyboard** - rootshell's own on-screen keyboard in 23 layouts, including US English, French AZERTY, German and English QWERTZ, Portuguese, Nordic, Turkish, and Ukrainian, with long-press alternatives and seven styles from Flat to Steampunk. Enable several layouts and a globe key beside 123 switches between them; on a Cyrillic layout Control-С is still Control-C. Dock it, detach it to float over the terminal on iPhone and iPad, or split it around the fold on iPhone Duo
- **Customizable Toolbar** - Drag-and-drop keyboard toolbar with custom keys that send arbitrary text or key sequences, plus up to five configurable drawer rows. Sticky modifier keys with single-tap one-shot and double-tap lock. Swipe across modifiers to combine them, or swipe from the drawer button to open rows and send a drawer key in one gesture
- **Clipboard Manager** - Optional device-only encrypted clipboard history (⌘⇧C) capturing copies, pastes, and OSC 52 writes, with transforms: base64, hex, URL encode/decode, JWT decode, hashes, JSON format, shell escape, ANSI strip. Off by default; turning it off wipes the store
- **Spacebar Trackpad** - Long-press the on-screen spacebar to move the cursor like a trackpad
- **Input Language Switching** - Karabiner-style input-source switch on a clean Command tap, a dedicated shortcut (default ⌘⇧Space), and reliable Korean (Hangul) composition
- **Compose Overlay** - Floating text editor (⌘⇧K) for drafting input with autocorrect, spell check, predictive text, and dictation before sending to the terminal
- **Mod-Tap Keys** - QMK-style dual-function keys: one action on tap, another on hold. 55 source keys, 14 tap actions, configurable hold threshold
- **Dictation & CJK Input** - iOS dictation and full CJK input method composition in the terminal with preedit overlay
- **Touch Selection** - Single-finger drag to select, two-finger to scroll, magnifier loupe with draggable selection handles
- **Virtual Keyboard** - Tab key toolbar with double-tap for literal tab, arrow joystick mode on iPhone

### Sync & Persistence
- **iCloud Sync** - Connection history, known hosts, and profiles sync across devices
- **Config Import** - Import connection profiles and keys from your OpenSSH config (concrete Host blocks, IdentityFile keys matched by fingerprint, and ProxyJump chains) and fonts, themes, keybindings, and appearance from a desktop Ghostty config
- **Backup & Restore** - Export all app data (keys, passwords, profiles, themes, fonts, shortcuts, cloud accounts, settings) into a single AES-256-GCM encrypted `.rootshellbackup` file with intelligent merging on restore
- **Shell Startup & Custom Prompt** - `~/.rootshellrc` sourced on new shell tabs. Fully customizable prompt via `.promptrc.toml` with Starship-compatible format strings, 11 modules, Powerline arrows, and transient prompt support
- **Local Shell** - Full terminal sessions on iOS and macOS

### Platform Integration
- **25 Languages** - Arabic, Brazilian Portuguese, Catalan, Czech, Danish, Dutch, Finnish, French, German, Hebrew, Hungarian, Italian, Japanese, Korean, Norwegian Bokmal, Polish, Portuguese, Romanian, Simplified Chinese, Slovenian, Spanish, Swedish, Traditional Chinese, Ukrainian, Vietnamese
- **Siri & Shortcuts** - Open any saved connection profile from Shortcuts, Siri, or automation triggers. VPN connect/disconnect intents, plus Open Local Shell, Open SSH Connection, Run Command over SSH (runs in the background with real exit codes and separate stderr), and Get Connection Profiles actions
- **AppleScript** - Open folders, create tabs or windows from a profile, and list and focus terminal panes by UUID across tabs and windows, including tmux and herdr control-mode panes (macOS)
- **iPhone Duo** - Layouts for both displays on iOS 27.1: a side rail or camera-aware tabs on the front display, the terminal above the fold in laptop pose, and a Terminal Keyboard that splits around the fold
- **Open in rootshell** - Files shared from other apps open directly in a new shell tab in your editor, honoring `EDITOR` from `~/.rootshellrc`
- **Live Activity & Widgets** - Lock Screen and Dynamic Island show active sessions with real-time stats. Home Screen widgets for VPN and WiFi info
- **Paste Image Upload** - Paste clipboard images into SSH sessions to upload files to the remote server and insert the path at cursor

## Privacy

rootshell collects no analytics or crash data unless otherwise part of the TestFlight platform itself.

## Building from Source

Building rootshell requires:

- iOS/iPadOS 18.0+, macOS 14.0+, or visionOS 26.0+
- Xcode 26.4+
- An Apple Silicon Mac for iOS Simulator builds

Clone the repository, open `rootshell.xcodeproj` in Xcode, and let Swift Package Manager resolve the project dependencies:

```bash
git clone https://github.com/kitknox/rootshell.git
cd rootshell
open rootshell.xcodeproj
```

The project builds for the Simulator as-is, signed ad-hoc under upstream's
identifiers — no signing setup needed. Building to a device, or anything that
needs real entitlements, has to be signed under your own Apple Developer team.
Run `scripts/setup-dev-signing.sh` and see
[`docs/contributor-signing.md`](docs/contributor-signing.md); do not edit
`project.pbxproj` to change the team.

The macOS VPN host is a separate prebuilt artifact. After changing VPN code or
signing identities, use `scripts/deploy-vpn-host.sh` to rebuild, sign, notarize,
and refresh `rootshell/Resources/rootshellvpn.app` before rebuilding Standalone.
See the [VPN build instructions](docs/contributor-signing.md#vpn) for credentials
and profiles, or use `scripts/deploy-vpn-host.sh --build-only` for an unsigned
universal compile check.

Use the `rootshell-AppStore` scheme for sandboxed App Store builds or `rootshell-Standalone` for the unsandboxed Mac Catalyst build. For example, build for the iOS Simulator with:

```bash
xcodebuild -project rootshell.xcodeproj \
  -scheme rootshell-AppStore \
  -configuration DebugAppStore \
  -sdk iphonesimulator -arch arm64 build
```

### macOS Local Shells

Local shells on macOS use the `rootshell-helper` source included in this repository. The Standalone target builds the native background app and embeds it at `Contents/Helpers/rootshell-helper.app` with Code Sign on Copy; no prebuilt helper binary is stored in Git. Organizer distribution signs and notarizes the helper as nested code with the containing app. A sandboxed macOS build can connect to the same helper when it is launched separately because both products use the provisioned `group.com.kk2.ghostty` App Group container.

Build the helper alone with:

```bash
xcodebuild -project rootshell.xcodeproj \
  -scheme rootshell-helper \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO \
  build
```

See [`rootshell-helper/README.md`](rootshell-helper/README.md) for its security model, tests, and independent release workflow.

## License

rootshell is released under the [MIT License](LICENSE). See [Third-Party Notices](THIRD_PARTY_NOTICES.md) for licenses and attribution covering bundled dependencies.

## Links

- [Website & Documentation](https://www.rootshell.com)
