# Control browser and Screen Sharing panes from Rex

Turn on **Remote Control** in **Settings → Connections → Multiplexers** on the device running rootshell. This device-wide setting is off by default. Enable it only for trusted servers. Programs on connected Rex servers can choose browser routes, open saved Screen Sharing profiles and control panes in their own Rex windows, including panes you opened by hand.

With a Rex terminal focused, open its tab menu and choose **Connection Info → Rex Client → Client ID**. Or run `rex client list` on the server and use the short ID in the last column of the rootshell row. If several devices share a label, `rex client list --short=false` shows full IDs to match against Connection Info.

Replace `a1b2c3` below with your client ID. Run the commands in a Rex terminal to open the rootshell website in a browser split.

```sh
client=a1b2c3
rex -C "$client" actions
rex -C "$client" do client.browser.open url=https://rootshell.com placement=right --json
rex -C "$client" do client.browser.list --json
rex -C "$client" do client.browser.reload
```

Each command acts in the window containing the targeted Rex block. You can specify a block with `-b`. With only a session, rootshell uses the selected tab in that session or its active window. With neither, select a window belonging to the connection first.

## Browser actions

| Action | Arguments and behavior |
| --- | --- |
| `client.browser.open` | Requires `url`. Opens and focuses a private pane using `route` (default `automatic`). `placement` accepts `right` (default), `left`, `up`, `down`, or `floating`. Splits go beside the terminal layout. Use `floating` if all terminals float. |
| `client.browser.list` | Returns `panes` with each pane's UUID (`pane`), `focused`, `floating`, `minimized`, `route` (kind only), `loading`, `can_go_back`, and `can_go_forward`. |
| `client.browser.navigate` | Requires `url`. Uses the current route unless you supply a new `route`. |
| `client.browser.route` | Requires `route`. Reloads the page through the new route only if the route changes. Use `client.browser.reload` to refresh on the current route. |
| `client.browser.back`, `client.browser.forward` | Move through page history. |
| `client.browser.reload`, `client.browser.stop` | Reload the page or stop loading. |
| `client.browser.focus` | Select the tab and bring the pane forward, restoring a minimized card. |
| `client.browser.close` | Closes the pane before the next action runs. If pane confirmation is enabled, Rex returns `refused`. Close the pane in rootshell with ⌘W to confirm. |

All actions except `list` return the affected `pane` UUID. Actions on existing panes accept `pane=UUID`. Omit it to use the focused browser or, when another kind of pane has focus, the only browser in the window. An unknown ID or ambiguous selection fails. Pane IDs are local to this client. Replies omit URLs, titles, and page contents.

Use HTTP or HTTPS URLs without embedded credentials. A successful command means rootshell accepted the navigation. WebKit loads the page asynchronously.

## Browser routes

These commands load a site through the SSH profile named Build Mac, switch to Wi-Fi, then navigate through the current Rex SSH gateway.

```sh
rex -C "$client" do client.browser.open url=https://app.internal 'route=ssh:Build Mac' first_hop=wifi
rex -C "$client" do client.browser.route route=wifi
rex -C "$client" do client.browser.navigate url=http://localhost:3000 route=gateway
```

| `route` | Where the browser connects |
| --- | --- |
| `automatic` | System routing with in-app Tailscale for tailnet hosts. |
| `wifi`, `cellular`, `wired`, `never-cellular`, `interface:en0` | A network policy or named interface. Replace `en0` with the interface name on the device. |
| `tailnet`, `exit-node:ID` | In-app Tailscale or a specific exit node by stable peer ID. |
| `gateway` | The current Rex connection’s SSH or tssh tunnel, if available. |
| `ssh:PROFILE` | A saved SSH or Mosh profile. Optional `first_hop` selects a network policy or interface for the SSH connection. It defaults to `automatic`. |
| `tssh:PROFILE` | A saved tssh profile. |
| `profile:PROFILE` | The route from a saved browser profile. The new pane stays private and uses its own cookies. |

Use an exact, unique profile name or UUID. Unknown or ambiguous names fail. If the selected network or tunnel is unavailable, the browser shows the error without falling back to another route. Changing routes can change which cookies are available. Use `navigate` with both `url` and `route` to load a different page without first reloading the old one on the new route. Changing routes this way starts a fresh page history.

With automatic or direct network routing, server-local `localhost` links use the same SSH forwarding as `rex open`. A tunnel route such as `ssh:Build Mac` resolves `localhost` at that tunnel’s destination instead. The pane list reports only the route kind, such as `ssh`, `interface`, or `live-session`. It omits profile names, network identifiers and endpoints.

## Screen Sharing

Use the exact name or UUID of a saved Screen Sharing profile on the device. These commands open a floating pane, list Screen Sharing panes and focus the new pane.

```sh
rex -C "$client" do client.screen_sharing.open 'profile=Office Mac' placement=floating --json
rex -C "$client" do client.screen_sharing.list --json
rex -C "$client" do client.screen_sharing.focus
```

`open` returns a `pane` UUID and supports the same placements as browser panes. The connection uses the saved quality setting without the manual transport warning. You handle any password, host key or certificate prompts in rootshell. Scripts cannot supply a host or password. The reply confirms pane creation. It does not wait for login.

`list` returns only `pane`, `focused`, `floating` and `minimized` for each Screen Sharing pane. `client.screen_sharing.focus` and `client.screen_sharing.close` accept `pane=UUID` and default to the focused or only Screen Sharing pane. If pane confirmation or a profile’s pre-disconnect action is enabled, close it in rootshell. Rex receives no screen contents or credentials.

## Lua

Keep Remote Control enabled for menu actions too. For a connection with an SSH or tssh gateway, add a preview to **Run Rex Action** in the tab menu using this [custom action](https://www.superlogical.com/rex/docs/customize/actions) in your Rex `init.lua`. Rex queues the command until the function returns.

```lua
rex.action{
  name = "preview",
  title = "Preview development server",
  run = function(ctx, args)
    rex.client.queue("client.browser.open", {
      url = "http://localhost:3000",
      route = "gateway",
      placement = "floating",
    })
  end,
}
```

To open a saved Screen Sharing profile from a menu action, use this call inside its `run` function.

```lua
rex.client.queue("client.screen_sharing.open", {
  profile = "Office Mac",
  placement = "right",
})
```

For a [Lua script](https://www.superlogical.com/rex/docs/automate/lua-scripts) that needs the result, save this as `preview.lua` and run `rex -C "$client" do ./preview.lua --json`. It opens a pane and returns its ID for later use with commands such as `rex -C "$client" do client.browser.reload pane=UUID`.

```lua
local reply, err = rex.call("client.perform", {
  client_id = rex.client_id,
  session_id = rex.session_id,
  block_id = rex.block_id,
  action = "client.browser.open",
  args = { url = "http://localhost:3000", placement = "right" },
})
if err then error(err, 0) end
return reply.result
```
