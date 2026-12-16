typeset -g NOTIFY_LONG_SECONDS=${NOTIFY_LONG_SECONDS:-60}
(( ${+NOTIFY_LONG_SKIP} )) || typeset -ga NOTIFY_LONG_SKIP=(
  nvim vim vi less more man ssh tmux lazygit lg claude rex top htop btop fzf yazi watch psql irb
  'rails c' 'rails console' 'tail -f'
)

_notify_long_preexec() {
  typeset -g _notify_long_cmd=$1 _notify_long_expanded=$3 _notify_long_start=$EPOCHSECONDS
}

_notify_long_precmd() {
  local st=$?
  [[ -n $_notify_long_start ]] || return 0
  local secs=$(( EPOCHSECONDS - _notify_long_start ))
  unset _notify_long_start
  (( secs >= NOTIFY_LONG_SECONDS )) || return 0
  _notify_long_skipped "$_notify_long_cmd" && return 0
  _notify_long_skipped "$_notify_long_expanded" && return 0
  _notify_long_watching && return 0

  local took="${secs}s"
  (( secs >= 60 )) && took="$(( secs / 60 ))m$(( secs % 60 ))s"
  local mark="✓ Done"
  (( st == 0 )) || mark="✗ Failed (exit $st)"
  local cmd=${_notify_long_cmd//$'\n'/ }
  (( ${#cmd} > 80 )) && cmd="${cmd[1,79]}…"
  _notify "$mark · ${PWD:t} · $took" "$cmd"
}

_notify_long_skipped() {
  local -a words=(${(z)1})
  (( ${NOTIFY_LONG_SKIP[(Ie)${words[1]:t}]} )) && return 0
  (( ${#words} >= 2 && ${NOTIFY_LONG_SKIP[(Ie)${words[1]:t} $words[2]]} ))
}

_notify_long_terminal_app() {
  if [[ -n $__CFBundleIdentifier ]]; then print -r -- $__CFBundleIdentifier
  elif [[ -n $REX_BLOCK ]]; then print com.superlogical.rex
  else
    case $TERM_PROGRAM in
      ghostty) print com.mitchellh.ghostty ;;
      Apple_Terminal) print com.apple.Terminal ;;
      iTerm.app) print com.googlecode.iterm2 ;;
      WezTerm) print com.github.wez.wezterm ;;
    esac
  fi
}

# True when this terminal app is frontmost and, inside tmux, this pane is the one on screen.
# It can't tell which tab of the terminal is showing, so an unknown terminal always notifies.
_notify_long_watching() {
  local app=$(_notify_long_terminal_app)
  [[ -n $app ]] || return 1
  [[ $(lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null) == *\"$app\"* ]] || return 1
  [[ -z $TMUX ]] && return 0
  [[ $(tmux display -p -t "$TMUX_PANE" '#{&&:#{session_attached},#{&&:#{window_active},#{pane_active}}}' 2>/dev/null) == 1 ]]
}

if [[ -o interactive ]]; then
  zmodload zsh/datetime
  autoload -Uz add-zsh-hook
  add-zsh-hook preexec _notify_long_preexec
  add-zsh-hook precmd _notify_long_precmd
fi
