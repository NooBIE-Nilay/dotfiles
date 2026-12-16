openpr() {
  if [[ $1 == (-h|--help) || ! $1 =~ 'github\.com/([^/]+)/([^/]+)/pull/([0-9]+)' ]]; then
    print "Usage: openpr <github PR url>"
    print "Clones the repo into $(_short_path $DEV_REPOS)/<repo> if needed, then opens the PR in its own worktree (wt -p)"
    [[ $1 == (-h|--help) ]]
    return
  fi
  local url=$1 owner=$match[1] repo=$match[2]
  local dir=$DEV_REPOS/$repo

  if [[ ! -d $dir ]]; then
    _openpr_step "Cloning $owner/$repo into $(_short_path $dir)"
    gh repo clone $owner/$repo $dir -- --progress || return 1
  fi
  wt -p $url
}

_openpr_step() {
  printf '\e[36m→ %s\e[0m\n' "$*"
}
