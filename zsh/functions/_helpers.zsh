typeset -g DEV_REPOS=${DEV_REPOS:-$HOME/dev/repos}
typeset -g WT_BASE=${WT_BASE:-$DEV_REPOS/.worktrees}

_short_path() {
  print -r -- "${1/#$HOME/~}"
}

_git_main_root() {
  local common
  common=$(git -C "${1:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  if [[ -z $common ]]; then
    print -u2 "not in a git repo"
    return 1
  fi
  print -r -- "${common:h:A}"
}

# owner/repo of the origin remote, for gh -R
_gh_slug() {
  local url
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  [[ $url =~ 'github\.com[:/]([^/]+)/([^/]+)$' ]] || return 1
  print -r -- "$match[1]/${match[2]%.git}"
}

# "STATE<TAB>head sha" of the PR behind a worktree: from a <repo>-pr-<n> folder name, else by branch
_wt_pr_info() {
  local dir=$1 branch=$2 slug
  slug=$(_gh_slug "$dir") || return 0
  if [[ ${dir:t} =~ '-pr-([0-9]+)$' ]]; then
    gh pr view $match[1] -R $slug --json state,headRefOid --jq '"\(.state)\t\(.headRefOid)"' 2>/dev/null
  elif [[ -n $branch && $branch != '(detached)' ]]; then
    gh pr list -R $slug --head "$branch" --state all --limit 1 --json state,headRefOid \
      --jq '.[0] // empty | "\(.state)\t\(.headRefOid)"' 2>/dev/null
  fi
}

# Commits on HEAD that no remote has. A PR's head sha counts as pushed: fork PRs and
# squash-merged branches whose remote branch was pruned have no remote ref to compare with.
_wt_unpushed() {
  local dir=$1 pr_head=$2
  if [[ -n $pr_head ]] && git -C "$dir" merge-base --is-ancestor HEAD "$pr_head" 2>/dev/null; then
    print 0
    return
  fi
  git -C "$dir" rev-list --count HEAD --not --remotes 2>/dev/null || print 0
}
