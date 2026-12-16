# Source after oh-my-zsh: compdef comes from its compinit
() {
  # Parse with aliases off, or .zshrc aliases like cd=z and cat=bat would expand inside these functions
  setopt local_options no_aliases
  local dir=${${(%):-%x}:A:h} f
  for f in $dir/_helpers.zsh $dir/[^_]*.zsh(N); do
    [[ ${f:t} == init.zsh ]] || source $f
  done
}

if (( $+functions[compdef] )); then
  compdef _wt_completion wt
  compdef _prs_completion prs
  compdef _ghn_completion ghn
  compdef _ghwatch_completion ghwatch
  compdef _ts_completion ts
  compdef _freeup_completion freeup
fi
