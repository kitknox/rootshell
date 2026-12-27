# herdr-core

[herdr-core](https://github.com/herdrdev/herdr-core) (`hc`) keeps terminals and coding agents running on a host after every viewer leaves. rootshell connects to it over an existing SSH connection, lists its terminals on a gateway tab, and opens any of them as a native tab. Closing that tab detaches: the program keeps running in the core, and you can open it again later from this or any other device.

herdr-core is a separate product from herdr. It has no workspaces, tabs or panes, only a flat list of terminals that can start each other. The Herdr app arranges those terminals into spaces and tabs. When it has, rootshell groups them the same way in the sidebar and on the gateway. Otherwise it shows the list nested by parent.

## Connect

Choose **herdr-core** as the auto-start option in a profile or connection. When session discovery is on and `herdr-core` is installed on the host, the session picker also offers a **herdr-core** row. Like herdr control mode, this needs SSH or tssh (or a local macOS session through rootshell's helper); Mosh has no auxiliary channels.

The gateway tab keeps your shell. While connected it is covered by the terminal list:

- Tap a terminal to open it as a tab, or to switch to its tab if it is already open.
- **New Terminal** starts the host's shell in a new terminal. When the host has templates, its menu lists them too.
- **Show Finished** includes terminals whose program ended. Their context menu removes them.
- **New herdr-core Terminal**, on a space or in a terminal's menu, starts one in the same space.
- A terminal's context menu can **Kill** it (after confirmation) or toggle **Keep After Loss**, which restarts a shell in place if its program is lost. **Kill** is also in the menu of its tab.
- **Detach from herdr-core**, or Escape on the gateway, returns the gateway to its shell and closes the opened tabs. Nothing running in the core is affected.

New Tab (⌘T) from a herdr-core tab or its gateway starts a new herdr-core terminal, in the same space as the tab. herdr-core terminals are single surfaces, so splitting one does nothing.

If herdr-core is missing on the host, the gateway shows its install command with a button that types it into the gateway shell. A core that speaks a different protocol generation asks to be updated.

## How it works

rootshell runs `herdr-core connect` over an exec channel on the gateway's connection. It looks the binary up on `PATH`, then in `~/.local/bin`, as herdr-core's own machine dialer does. Login banners printed before the protocol starts are skipped.

The connection starts with `hello {framed: true}` and then uses herdr-core's framed protocol: JSON-RPC on channel 0 and one credited byte stream per opened terminal. An `events.subscribe` stream keeps the list current. Spaces and tabs are read from the `herdr-app` document and never written. Everything shares the one exec channel.

- **Output.** Each opened terminal gets its own `terminal.attach` stream. herdr-core paints the current screen (with the scrollback set by **herdr-core Scrollback Lines**, 2000 by default) and then streams raw output into the tab's terminal. rootshell returns credit as bytes reach the terminal, so a slow device gets a fresh repaint instead of an unbounded backlog.
- **Input.** Keys go to the stream as typed. Terminal-generated replies (color and mode reports, kitty graphics answers) are tagged as automatic input when both the core and the attach support it, so they never count as you typing.
- **Size and focus.** The tab's grid is sent on every change. Selecting a tab sends focus, which makes rootshell the active viewer: herdr-core sizes a terminal for the viewer that last attached, typed, resized or gained focus. Theme colors and cell size are sent as display facts so the core can answer the program's color and cell-size queries itself.
- **Reconnecting.** If the connection drops, rootshell reconnects with backoff (immediately when the app returns to the foreground), takes a fresh snapshot, and reattaches every open tab. The repaint replaces the screen and scrollback in place.
- **Kept terminals.** When a kept terminal's program is lost, its tab shows that it is waiting for a new shell and reattaches when herdr-core restarts it.

## Agent status

Programs that report through OSC 7501 send that status in their terminal output, so an opened terminal's agent status works exactly as it does in any other tab. For terminals that are not open, herdr-core's status events update the badges in the list, and a change to blocked, done or error posts a notification under your coding-agent notification policy. Tapping it opens the gateway.

## Pasting files

Images and files pasted or dropped onto a herdr-core tab are sent with `terminal.put`, which stores them beside the terminal and returns the path that is inserted. This also works for terminals on machines added to the core with `hc machine add`, where an SFTP upload through the gateway would reach the wrong host.

## Machines

Terminals on machines added to the core appear in the same list as `machine/t7`, and open the same way. Their programs and files stay on that machine.
