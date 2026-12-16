_notify() {
  local title=${1//[[:cntrl:]]/ } message=${2//[[:cntrl:]]/ }
  if [[ -n $REX_BLOCK ]] && { : >/dev/tty } 2>/dev/null; then
    # Rex turns OSC 777 into a macOS notification that opens this tab when clicked
    local esc=$'\e'
    local seq="$esc]777;notify;${title//;/,};${message}"$'\a'
    [[ -n $TMUX ]] && seq="${esc}Ptmux;${seq//$esc/$esc$esc}$esc\\"
    printf '%s' "$seq" >/dev/tty
  elif (( $+commands[terminal-notifier] )); then
    terminal-notifier -title "$title" -message "$message" -sound default >/dev/null 2>&1
  else
    osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
      -e 'end run' -- "$title" "$message" >/dev/null 2>&1
  fi
}

notify() {
  if [[ $# -eq 0 || $1 == (-h|--help) ]]; then
    print "notify TITLE [MESSAGE]   macOS notification (Rex tab, terminal-notifier or osascript)"
    print "e.g.  bin/rails test; notify 'Tests finished' \"exit \$?\""
    return 0
  fi
  _notify "$1" "${2:-}"
}
