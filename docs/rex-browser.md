# Control rootshell browser panes from Rex

Turn on **Remote Control** in **Settings → Connections → Multiplexers** on the device running rootshell. This device-wide setting is off by default. It lets programs on connected Rex servers control browser panes in their own Rex windows, including panes you opened by hand.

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

## Actions

| Action | Arguments and behavior |
| --- | --- |
| `client.browser.open` | Requires `url`. Opens and focuses a private pane. `placement` accepts `right` (default), `left`, `up`, `down`, or `floating`. Splits go beside the terminal layout. Use `floating` if all terminals float. |
| `client.browser.list` | Returns `panes` with each pane's UUID (`pane`), `focused`, `floating`, `minimized`, `loading`, `can_go_back`, and `can_go_forward`. |
| `client.browser.navigate` | Requires `url`. Loads it in an existing pane. |
| `client.browser.back`, `client.browser.forward` | Move through page history. |
| `client.browser.reload`, `client.browser.stop` | Reload the page or stop loading. |
| `client.browser.focus` | Select the tab and bring the pane forward, restoring a minimized card. |
| `client.browser.close` | Closes the pane before the next action runs. If pane confirmation is enabled, Rex returns `refused`. Close the pane in rootshell with ⌘W to confirm. |

All actions except `list` return the affected `pane` UUID. Actions on existing panes accept `pane=UUID`. Omit it to use the focused browser or, when a terminal has focus, the only browser in the window. An unknown ID or ambiguous selection fails. Pane IDs are local to this client. Replies omit URLs, titles, and page contents.

Use HTTP or HTTPS URLs without embedded credentials. For a remote development server, connect over SSH to use server-local `localhost` links through the same forwarding path as `rex open`. A successful command means rootshell accepted the navigation. WebKit loads the page asynchronously.

## Lua

Keep Remote Control enabled for menu actions too. To add a preview to **Run Rex Action** in the tab menu, put this [custom action](https://www.superlogical.com/rex/docs/customize/actions) in your Rex `init.lua`. Rex queues the command until the function returns.

```lua
rex.action{
  name = "preview",
  title = "Preview development server",
  run = function(ctx, args)
    rex.client.queue("client.browser.open", {
      url = "http://localhost:3000",
      placement = "floating",
    })
  end,
}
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
