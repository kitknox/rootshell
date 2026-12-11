# Shell Integration Code

This is the shell-specific shell-integration code that is
used for the shell-integration feature set that Ghostty
supports.

This README is meant as developer documentation and not as
user documentation. For user documentation, see the main
README or [ghostty.org](https://ghostty.org/docs)

## Implementation Details

### Bash

Automatic [Bash](https://www.gnu.org/software/bash/) shell integration works by
starting Bash in POSIX mode and using the `ENV` environment variable to load
our integration script (`bash/ghostty.bash`). This prevents Bash from loading
its normal startup files, which becomes our script's responsibility (along with
disabling POSIX mode).

Bash shell integration can also be sourced manually from `bash/ghostty.bash`.
This also works for older versions of Bash.

```bash
# Ghostty shell integration for Bash. This must be at the top of your bashrc!
if [ -n "${GHOSTTY_RESOURCES_DIR}" ]; then
    builtin source "${GHOSTTY_RESOURCES_DIR}/shell-integration/bash/ghostty.bash"
fi
```

Apple’s `/bin/bash` 3.2 skips `ENV` during login. The rootshell helper
sets a one-shot `PROMPT_COMMAND` that sources `bash/rootshell-apple.bash`
after login startup. A profile that replaces `PROMPT_COMMAND` can prevent
this hook from running.

### Elvish

For [Elvish](https://elv.sh), `$GHOSTTY_RESOURCES_DIR/src/shell-integration`
contains an `./elvish/lib/ghostty-integration.elv` file.

Elvish, on startup, searches for paths defined in `XDG_DATA_DIRS`
variable for `./elvish/lib/*.elv` files and imports them. They are thus
made available for use as modules by way of `use <filename>`.

Ghostty launches Elvish, passing the environment with `XDG_DATA_DIRS` prepended
with `$GHOSTTY_RESOURCES_DIR/src/shell-integration`. It contains
`./elvish/lib/ghostty-integration.elv`. The user can then import it
by `use ghostty-integration` every time after shell startup or
autostart integration in `$XDG_CONFIG_HOME/elvish/rc.elv`,
which will run the integration routines.

If you decide to autostart `ghostty-integration` with `rc.elv`, you should
detect whether the terminal is Ghostty or not. To do this, add this to the end
of your `rc.elv` file:

```elvish
if (eq $E:TERM "xterm-ghostty") {
  try { use ghostty-integration } catch { }
}
```

### Fish

For [Fish](https://fishshell.com/), Ghostty prepends to the
`XDG_DATA_DIRS` directory. Fish automatically loads configuration
files in `<XDG_DATA_DIR>/fish/vendor_conf.d/*.fish` on startup,
allowing us to automatically integrate with the shell. For details
on the Fish startup process, see the
[Fish documentation](https://fishshell.com/docs/current/language.html).

### Nushell

For [Nushell](https://www.nushell.sh/), Ghostty prepends to the
`XDG_DATA_DIRS` directory, making the `ghostty` module available through
Nushell's vendor autoload mechanism. Ghostty then automatically imports
the module using the `-e "use ghostty *"` flag when starting Nushell.

Nushell provides many shell features itself, such as `title` and `cursor`,
so our integration focuses on Ghostty-specific features like `sudo`,
`ssh-env`, and `ssh-terminfo`.

The shell integration is automatically enabled when running Nushell in Ghostty,
but you can also load it manually is shell integration is disabled:

```nushell
source $GHOSTTY_RESOURCES_DIR/shell-integration/nushell/vendor/autoload/ghostty.nu
use ghostty *
```

### Zsh

Automatic [Zsh](https://www.zsh.org/) integration works by temporarily setting
`ZDOTDIR` to our `zsh` directory. An existing `ZDOTDIR` environment variable
value will be retained and restored after our shell integration scripts are
run.

However, if `ZDOTDIR` is set in a system-wide file like `/etc/zshenv`, it will
override Ghostty's `ZDOTDIR` value, preventing the shell integration from being
loaded. In this case, the shell integration needs to be loaded manually.

To load the Zsh shell integration manually:

```zsh
if [[ -n $GHOSTTY_RESOURCES_DIR ]]; then
  source "$GHOSTTY_RESOURCES_DIR"/shell-integration/zsh/ghostty-integration
fi
```

Shell integration requires Zsh 5.1+.


## Local history on macOS

**File → Reopen Closed Tab** (⌘⇧T) restores regular local shell tabs,
newest first. The theme picker now defaults to ⌃⌘T on all platforms. Both commands
can be remapped. The list lasts until quit and holds up to 20 tabs.
Older entries drop out when their combined scrollback exceeds 64 MiB,
keeping at least the most recent tab.

Reopening and launch restoration both start fresh shells. Each pane
keeps its UUID, current directory, and shell history. Commands are
available in the line editor without being run again. Background jobs,
unsent input, and shell variables do not survive. The shell preset is
remembered for zsh, Bash and fish. Custom command lines use the current
Local Shell setting.

**Settings → Session → Restore Local Shell History** is independent of
scrollback. The helper passes a pane-specific directory to the shell
integration. zsh and Bash save the shell’s filtered history and load it
at the first prompt. On Apple Bash, a restored multiline history uses
a pane-local exit file to avoid appending imported commands to shared
history. fish uses a named history seeded from the original history file.
New fish entries stay in that pane. Startup files that disable history or
skip shell integration can prevent recovery.

These are native plaintext files in a user-only directory under
Application Support, excluded from backup. They are separate from the
encrypted scrollback and the window state JSON. On launch rootshell
removes histories absent from saved windows. To remove all pane histories,
turn the setting off and restart rootshell.

Run `python3 scripts/tests/test_local_shell_history.py` on macOS to test
the bundled hooks in interactive PTYs with temporary home directories.
