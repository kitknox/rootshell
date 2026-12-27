# Credential requests from remote programs

A program on a host connected over SSH or tssh can ask Rootshell for a password or token. Rootshell shows a sheet with the host, the requesting command, and the prompt. Fill the field from your password manager with AutoFill (for example 1Password, which unlocks with Face ID or Touch ID), tap **Send**, and the value goes back to the program that asked. Typical uses are `sudo` passwords, unlocking the GNOME keyring, and tokens for CLIs such as `gh`.

The request travels over a forwarded Unix socket, the same way GPG agent forwarding does, not over terminal output. Other programs cannot fake a request by printing escape sequences, and the reply reaches only the helper that asked.

## Enable it

Turn on **Credential Requests** in the connection's Advanced settings or in the profile editor. It is off by default and is not available for Mosh, which cannot forward a socket.

Install the helper on the remote host from a checkout containing this feature:

```sh
install -m 755 scripts/rootshell-askpass "$HOME/bin/"
```

The helper needs `perl`, `socat`, or an `nc` that supports `-U`. Most Linux distributions and macOS include `perl`.

## Save a password

Turn on **Save Password** in the sheet before you tap **Send**. The next time the same prompt arrives on the same connection, the sheet offers **Send Saved Password**, which asks for Face ID, Touch ID, or your passcode and sends it.

```mermaid
flowchart LR
    A[Program asks] --> B[Sheet: host, command, prompt]
    B -->|Send Saved Password| C[Face ID or passcode] --> E[Program gets the value]
    B -->|type or AutoFill, Send| D{Replace saved password?}
    D -->|Yes| C
    D -->|No| E
```

An entry matches the destination user, host, port, prompt text, and ordered list of jump hosts. Each jump includes its user, host, and port. The same address reached through two different bastions has separate entries.

If the password changes, type the new one. **Replace Saved Password** is already on. Tap **Send** and authenticate to replace the saved value and send it. Cancelling authentication leaves the request open and the old password unchanged. Remove an entry with **Forget Saved Password** in the sheet or in **Settings → Saved Passwords**.

The switch is missing when the device has no passcode.

## Examples

```sh
# sudo
SUDO_ASKPASS="$HOME/bin/rootshell-askpass" sudo -A apt upgrade

# GNOME keyring on a headless login
rootshell-askpass "Keyring password" | gnome-keyring-daemon --unlock

# A token for one command
GH_TOKEN=$(rootshell-askpass "GitHub token") gh pr list
```

The first argument is the prompt shown in the sheet; it defaults to `Password:`. The value is printed to standard output followed by a newline. The helper exits 1 when the request is cancelled, times out, or cannot reach Rootshell, and prints the reason to standard error.

## How the helper finds Rootshell

When the setting is on, Rootshell creates `~/.rootshell` (mode 0700) on connect and forwards a socket named `askpass-<pane>.sock` inside it. The pane token also reaches the remote as `LC_ROOTSHELL_PANE`. The helper tries, in order:

1. `$ROOTSHELL_ASKPASS_SOCK`, if set.
2. `~/.rootshell/askpass-$LC_ROOTSHELL_PANE.sock`.
3. The newest socket in `~/.rootshell` that accepts a connection. This covers tmux panes and reattached tssh sessions whose environment carries an older pane token.

Set `ROOTSHELL_ASKPASS_DIR` to look in a directory other than `~/.rootshell`.

## Security

- Any process running as your remote user (or as root) can **ask**. Nothing is sent unless you tap **Send** for that request, or tap **Send Saved Password** and pass Face ID, Touch ID, or the passcode.
- The command shown in the sheet is reported by the server and can be spoofed by the requesting process. Treat it as a hint, and cancel requests you did not expect.
- Rootshell does not log or cache the value, and stores it only if you turn on **Save Password**. Each request needs its own approval.
- A saved password is kept in this device's Keychain, where the Secure Enclave guards it. It is not synced or included in backups, and iOS erases it if you turn off the device passcode.
- The prompt is chosen by the requesting process, so a malicious one can use the text of a prompt you saved. Read the sheet before you approve, as you would before typing the password.
- Only one request per connection is shown at a time; others are refused with `busy`. An unanswered request is cancelled after two minutes, and its sheet closes as soon as the helper exits or the connection ends.

## Troubleshooting

If the helper reports that no connection is available:

- Check that the setting is on for this connection and that you reconnected after enabling it.
- Check that sshd allows Unix-socket forwarding. `AllowStreamLocalForwarding` must be `yes` or `remote` (the default is `yes`).
- Check that `~/.rootshell/askpass-*.sock` exists while the connection is open.

## Request protocol

One request per connection on the socket:

```
ROOTSHELL-ASKPASS 1
PROMPT <text>
COMMAND <text>
END
```

Rootshell replies `OK`, a newline, and the value, or `ERR <reason>` followed by a newline, where the reason is `canceled`, `busy`, `timeout`, or `protocol`, and then closes the connection. The client must keep its write side open until the reply arrives. Requests are limited to 8 KiB, and control and bidirectional formatting characters are removed before display.
