ts() {
  if [[ $1 == (-h|--help) ]]; then
    print -r -- "ts    pick a tmux session (live preview of its pane) and switch to it"
    print -r -- "      j/k move · Enter switch (attaches when outside tmux) · / search, Esc back · q or Esc quit"
    print -r -- "      Rows: session, its @state option or window count, and whether a terminal shows it"
    return 0
  fi
  if (( $# )); then
    print -u2 "ts: unknown argument '$1' (ts -h)"
    return 1
  fi
  if ! tmux list-sessions >/dev/null 2>&1; then
    print "ts: no tmux sessions"
    return 0
  fi

  local tab=$'\t' name state shown
  local -a rows
  tmux list-sessions -F "#{session_name}${tab}#{?@state,#{@state},#{session_windows} window(s)}${tab}#{?session_attached,● shown,}" |
    while IFS=$tab read -r name state shown; do
      rows+=("$(printf '\e[36m%-28s\e[0m \e[90m%-40s\e[0m %s\t%s' "${name#neeto-}" "${state[1,40]}" "$shown" "$name")")
    done

  local normal='rebind(j,k,q)+change-prompt(tmux> )'
  local pick
  pick=$(printf '%s\n' "${rows[@]}" | fzf --ansi --height=90% --layout=reverse --border --with-shell='/bin/bash -c' \
    --delimiter='\t' --with-nth=1 --prompt='tmux> ' --no-sort \
    --header='j/k move   Enter switch   / search   q quit' \
    --preview='tmux capture-pane -ep -t "={2}:" 2>/dev/null | tail -n 60' \
    --preview-window='right,55%,border-left' \
    --bind='j:down,k:up,q:abort' \
    --bind='/:unbind(j,k,q)+change-prompt(search> )' \
    --bind="esc:transform:[ \"\$FZF_PROMPT\" = 'search> ' ] && echo '$normal' || echo abort")
  [[ -n $pick ]] || return 0
  local session=${pick##*$tab}

  if [[ -n $TMUX ]]; then
    tmux switch-client -t "=$session"
  else
    tmux attach -t "=$session"
  fi
}

_ts_completion() {
  _arguments '(-h --help)'{-h,--help}'[show help]'
}
