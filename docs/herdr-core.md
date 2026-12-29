# herdr-core

[herdr-core](https://github.com/herdrdev/herdr-core) (`hc`) keeps terminals and coding agents running on a host after every viewer leaves. rootshell connects to it over an existing SSH connection, lists its terminals on a gateway tab, and opens any of them as a native tab. Closing that tab detaches: the program keeps running in the core, and you can open it again later from this or any other device.

herdr-core is a separate product from herdr. It has no workspaces, tabs or panes, only a flat list of terminals that can start each other. The Herdr app arranges those terminals into spaces and tabs. When it has, rootshell groups them the same way in the sidebar and on the gateway. Otherwise it shows the list nested by parent.

## Connect

Choose **herdr-core** as the auto-start option in a profile or connection. When session discovery is on and `herdr-core` is installed on the host, the session picker also offers a **herdr-core** row. Like herdr control mode, this needs SSH or tssh (or a local macOS session through rootshell's helper); Mosh has no auxiliary channels.

The gateway tab keeps your shell. Its connection card shows how long you’ve been connected, how many terminals are open here and how many spaces the host has.

In **Settings → Multiplexers → herdr-core**, **Show Other Machines** is on by default. **Show Background Terminals** is off by default. Turn it on to see helpers started by a running terminal that have no tab of their own in Herdr. Open tabs stay listed either way. Turning off **Show Other Machines** preserves the space and working directory for New Tab from an open remote helper.

- Tap a terminal to open it as a tab, or to switch to its tab if it is already open.
- **New Terminal** starts the host's shell in a new terminal. When the host has templates, its menu lists them too.
- **Show Finished** under **Options** includes terminals whose program ended. A finished child with its own Herdr tab or space label stays available here even when background terminals are hidden. Choose **Remove** from its menu to clear it.
- **New herdr-core Terminal** on a space header starts a terminal on the machine that owns the space. From a terminal's menu, it follows that terminal's machine and joins the space if the same machine owns it. A terminal displayed in another machine's space starts a sibling in its own working directory outside that space.
- The sidebar header shows the host, transport and open tab count. Select the header or choose **herdr-core Terminals…** from a tab to return to the gateway.
- The refresh button beside **New Terminal** reloads the space layout and templates. A request to start a terminal in a space waits for the layout and retries a failed read once. If the layout is still unavailable, the request stops.
- A terminal's menu and its tab menu offer **Kill** (after confirmation) and **Keep After Loss**, which recovers a shell in place if the program is lost. Kill checks the terminal's creation time and machine identity again before ending it.
- The power button asks you to confirm **Disconnect**. This returns the gateway to its shell and closes the opened tabs. Nothing running in the core is affected.

With a hardware keyboard, use ↑ and ↓ (or K and J) to select a live terminal. Return opens it, T starts a terminal beside it and X asks before killing it. N starts a terminal on the gateway host, R refreshes spaces and templates or retries a failed connection, and Escape disconnects.

New Tab (⌘T) follows the same placement rules as the terminal menu. From the gateway it starts on the gateway host. If the selected target disappears, the request fails. herdr-core terminals are single surfaces, so splitting one does nothing.

If herdr-core is missing on the host, the gateway shows its install command with a button that types it into the gateway shell. A core that speaks a different protocol generation asks to be updated.

## How it works

rootshell runs `herdr-core connect` over an exec channel on the gateway's connection. It looks the binary up on `PATH`, then in `~/.local/bin`, as herdr-core's own machine dialer does. Login banners printed before the protocol starts are skipped.

The connection starts with `hello {framed: true}` and then uses herdr-core's framed protocol: JSON-RPC on channel 0 and one credited byte stream per opened terminal. An `events.subscribe` stream keeps the list current. Spaces and tabs are read from the `herdr-app` document and never written. Everything shares the one exec channel.

- **Output.** Each opened terminal gets its own `terminal.attach` stream. herdr-core paints the current screen (with the scrollback set by **herdr-core Scrollback Lines**, 2000 by default) and then streams raw output into the tab's terminal. rootshell returns credit as bytes reach the terminal, so a slow device gets a fresh repaint instead of an unbounded backlog.
- **Input.** Keys go to the stream as typed. Terminal-generated replies (color and mode reports, kitty graphics answers) are tagged as automatic input when both the core and the attach support it, so they never count as you typing.
- **Size and focus.** The tab's grid is sent on every change. Selecting a tab sends focus, which makes rootshell the active viewer: herdr-core sizes a terminal for the viewer that last attached, typed, resized or gained focus. Theme colors and cell size are sent as display facts so the core can answer the program's color and cell-size queries itself.
- **Reconnecting.** If the connection drops, rootshell reconnects with backoff (immediately when the app returns to the foreground). It checks a fresh snapshot and machine list before updating the open tabs. The repaint replaces the screen and scrollback in place.
- **Kept terminals.** When a kept terminal's program is lost, its tab shows that it is waiting for a new shell and reattaches when herdr-core restarts it.

## Agent status

Programs that report through OSC 7501 send that status in their terminal output, so an opened terminal's agent status works exactly as it does in any other tab. For other listed terminals, herdr-core's status events update the badges in the list, and a change to blocked, done or error posts a notification under your coding-agent notification policy. Hidden terminals don’t send notifications. If a layout refresh could change whether a helper is visible, rootshell checks its latest status when the refresh completes. Other terminals can notify immediately. Tapping a notification opens the gateway.

## Pasting files

Images and files pasted or dropped onto a herdr-core tab are sent with `terminal.put`, which stores them beside the terminal and returns the path that is inserted. This also works for terminals on machines added to the core with `hc machine add`, where an SFTP upload through the gateway would reach the wrong host.

## Machines

Terminals on machines added to the core appear in the same list as `machine/t7`, and open the same way. Their programs and files stay on that machine. If a machine name changes hands while a terminal is starting, rootshell checks the permanent machine ID and terminal creation time before attaching. If it cannot verify the result, look for the new terminal in the refreshed list.
