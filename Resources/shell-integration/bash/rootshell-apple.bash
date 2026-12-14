# Apple's Bash 3.2 runs the login profile normally. At its first prompt
# install the same hooks that newer Bash installs from ENV.
# The system readline splits multiline commands even in timestamped files.
# Use history -s only for files containing continuations. Bash counts these
# as new commands, so keep its exit write separate from the shared file.
function __rootshell_read_apple_history() {
  builtin local line entry=''
  while IFS= builtin read -r line; do
    if [[ $line =~ ^#[0-9]+$ ]]; then
      [[ -z $entry ]] || builtin history -s -- "$entry"
      entry=''
    else
      entry="${entry:+$entry$'\n'}$line"
    fi
  done
  [[ -z $entry ]] || builtin history -s -- "$entry"
  HISTFILE=$__rootshell_history.session
  builtin shopt -u histappend
}

# The login profile may have prepended or appended hooks. Replace just our
# invocation with a no-op so command separators on either side stay valid.
__rootshell_bootstrap='builtin source "$GHOSTTY_SHELL_INTEGRATION_DIR/bash/rootshell-apple.bash"'
PROMPT_COMMAND=${PROMPT_COMMAND//"$__rootshell_bootstrap"/:}
# Starship moves the original command here and evaluates it inside
# starship_precmd. Remove our one-shot invocation from that copy too.
if [[ ${STARSHIP_PROMPT_COMMAND-} == *"$__rootshell_bootstrap"* ]]; then
  STARSHIP_PROMPT_COMMAND=${STARSHIP_PROMPT_COMMAND//"$__rootshell_bootstrap"/:}
fi
builtin unset __rootshell_bootstrap
builtin export -n PROMPT_COMMAND
builtin source "$GHOSTTY_SHELL_INTEGRATION_DIR/bash/ghostty.bash"
if builtin declare -F __ghostty_hook >/dev/null; then
  # A login profile can exec Homebrew Bash with our bootstrap still exported.
  __ghostty_hook
elif [[ ${FUNCNAME[*]-} == *starship_precmd* ]]; then
  # Restore Up Arrow now. Leave bash-preexec's installer queued in
  # PROMPT_COMMAND for the next top-level prompt. A DEBUG trap installed
  # here sees Starship's own commands as input and dies on function return.
  __ghostty_precmd
  # The first command has no preexec (OSC 133 C). Don't report the
  # installer's exit status as its result (OSC 133 D) at the next prompt.
  _ghostty_executing=""
elif [[ ${PROMPT_COMMAND-} == *'__bp_install'* ]]; then
  __bp_trap_string="$(trap -p DEBUG)"
  trap - DEBUG
  __bp_install
fi
