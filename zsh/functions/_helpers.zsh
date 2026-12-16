typeset -g DEV_REPOS=${${~DEV_REPOS:-$HOME/dev/repos}:A}
typeset -g WT_BASE=${${~WT_BASE:-$DEV_REPOS/.worktrees}:A}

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

# Sets reply=(owner repo number) from a GitHub PR URL, with or without https://
_gh_parse_pr_url() {
  [[ $1 =~ '^(https?://)?(www\.)?github\.com/([^/]+)/([^/]+)/pull/([0-9]+)([/?#]|$)' ]] || return 1
  reply=($match[3] $match[4] $match[5])
}

# "STATE<TAB>head sha" of the worktree's PR, an open one first; a closed or merged one only if HEAD is at or behind its head
_wt_pr_info() {
  local dir=$1 branch=$2 slug line
  local -a prs f
  slug=$(_gh_slug "$dir") || return 0
  # pr-<n> is the branch wt -p makes for a fork PR
  if [[ $branch =~ '^pr-([0-9]+)$' ]]; then
    prs=(${(f)"$(gh pr view $match[1] -R $slug --json number,state,headRefOid \
      --jq '"\(.number)\t\(.state)\t\(.headRefOid)"' 2>/dev/null)"})
  elif [[ -n $branch && $branch != '(detached)' ]]; then
    # --head ignores the owner, so forks' PRs from a same-named branch come back too
    prs=(${(f)"$(gh pr list -R $slug --head "$branch" --state all --json number,state,headRefOid,headRepositoryOwner \
      --jq "map(select((.headRepositoryOwner.login | ascii_downcase) == \"${(L)slug%%/*}\")) | sort_by(.state != \"OPEN\") | .[] | \"\(.number)\t\(.state)\t\(.headRefOid)\"" 2>/dev/null)"})
  fi
  for line in $prs; do
    f=("${(@ps:\t:)line}")
    if [[ $f[2] == OPEN ]] || _wt_at_pr_head $dir $f[1] $f[3]; then
      print -r -- "$f[2]"$'\t'"$f[3]"
      return 0
    fi
  done
}

_wt_at_pr_head() {
  local dir=$1 number=$2 sha=$3
  [[ $sha =~ '^[0-9a-f]{40}$' ]] || return 1
  git -C $dir cat-file -e "$sha^{commit}" 2>/dev/null ||
    git -C $dir fetch --quiet --no-write-fetch-head origin refs/pull/$number/head 2>/dev/null || return 1
  git -C $dir merge-base --is-ancestor HEAD $sha 2>/dev/null
}

_wt_puma_port() {
  local line
  [[ -f $1/.dev_launch.local ]] || return 0
  while IFS= read -r line; do
    [[ $line =~ '^PUMA_PORT=([0-9]+)' ]] && { print $match[1]; return }
  done <$1/.dev_launch.local
}

# Commits on HEAD that no remote has. A PR's head counts as pushed: fork and pruned branches have no remote ref
_wt_unpushed() {
  local dir=$1 pr_head=$2
  if [[ -n $pr_head ]] && git -C "$dir" merge-base --is-ancestor HEAD "$pr_head" 2>/dev/null; then
    print 0
    return
  fi
  git -C "$dir" rev-list --count HEAD --not --remotes 2>/dev/null
}
