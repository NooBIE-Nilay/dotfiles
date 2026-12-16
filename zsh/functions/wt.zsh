wt() {
  local -a o_all o_list o_pr o_branch o_clean o_dry o_nosetup o_help
  zparseopts -D -F -- A=o_all -all=o_all l=o_list -list=o_list p:=o_pr -pr:=o_pr b:=o_branch -branch:=o_branch \
    c=o_clean -clean=o_clean n=o_dry -dry-run=o_dry S=o_nosetup -no-setup=o_nosetup h=o_help -help=o_help || return 1
  if (( ${#o_help} )); then
    _wt_help
    return 0
  fi
  if (( $# )); then
    print -u2 "wt: '$1' isn't a command. Use -b $1 for a branch, -p for a PR, -l to list, -c to clean (wt -h)"
    return 1
  fi
  if (( (${#o_list} > 0) + (${#o_pr} > 0) + (${#o_branch} > 0) + (${#o_clean} > 0) > 1 )); then
    print -u2 "wt: pick one of -l, -p, -b, -c"
    return 1
  fi
  if (( ${#o_dry} && ! ${#o_clean} )); then
    print -u2 "wt: -n only goes with -c (wt -c -n lists what wt -c would remove)"
    return 1
  fi

  local scope=repo
  (( ${#o_all} )) && scope=all
  if (( ${#o_clean} )); then
    _wt_clean $scope ${o_dry:+list}
    return
  fi
  if (( ${#o_list} )); then
    _wt_print_list $scope
    return
  fi
  if (( ! ${#o_pr} && ! ${#o_branch} )); then
    _wt_pick $scope
    return
  fi

  local setup=yes root
  (( ${#o_nosetup} )) && setup=no
  if (( ${#o_pr} )); then
    local arg=$o_pr[-1] number=$o_pr[-1] want slug
    local -a reply
    if _gh_parse_pr_url $arg; then
      root=$DEV_REPOS/$reply[2]
      number=$reply[3]
      want=$reply[1]/$reply[2]
      if [[ ! -d $root/.git ]]; then
        print -u2 "wt: $reply[2] isn't cloned in $(_short_path $DEV_REPOS) (openpr <url> clones it)"
        return 1
      fi
      slug=$(_gh_slug $root)
      if [[ ${(L)slug} != ${(L)want} ]]; then
        print -u2 "wt: $(_short_path $root) is a clone of ${slug:-a repo with no GitHub origin}, not $want"
        return 1
      fi
    fi
    if [[ $number != <-> ]]; then
      print -u2 "wt: -p takes a PR number or URL, not '$arg'"
      return 1
    fi
    [[ -n $root ]] || root=$(_git_main_root) || return 1
    mkdir -p $WT_BASE
    _wt_pr ${root:A} $number $setup
    return
  fi

  root=$(_git_main_root) || return 1
  mkdir -p $WT_BASE
  _wt_branch $root $o_branch[-1] $setup
}

_wt_help() {
  print -r -- "wt                   pick one of this repo's worktrees and cd into it (j/k, Enter;
                     d deletes one with its branch and databases, after asking)
wt -l                list worktrees (repo, branch, ✎ = uncommitted changes, folder)
wt -p 8401           open that PR in its own worktree (<repo>-pr-8401) and cd into it
wt -p <PR url>       the same, from anywhere (the repo comes from the URL)
wt -b <branch>       worktree for an existing branch, or a new branch from origin/main
wt -c                remove worktrees whose PR is merged or closed (asks first)
wt -c -n             only list what -c would remove, one path per line (read-only)
-A                   with the picker, -l or -c: every repo in $(_short_path $DEV_REPOS)
-S / --no-setup      don't set up a new worktree (by default it gets the main checkout's
                     git-ignored .env* files and runs bin/setup when the repo has one)
Worktrees live in $(_short_path $WT_BASE). A worktree with uncommitted changes or commits
that aren't on GitHub is never removed, and the main checkout can't be."
}

_wt_print_list() {
  local -a rows=("${(@f)$(_wt_list $1)}")
  rows=(${rows:#})
  if (( ! ${#rows} )); then
    print "wt: no worktrees${${1:#all}:+ in this repo} (wt -b <branch> or wt -p <PR> creates one)"
    return 0
  fi
  local r mark
  local -a f
  for r in $rows; do
    f=("${(@ps:\t:)r}")
    mark='  '
    [[ -n $(git -C $f[2] status --porcelain 2>/dev/null) ]] && mark=$'\e[33m✎\e[0m '
    printf '\e[36m%-22s\e[0m %s%-40s \e[90m%s\e[0m\n' "${f[1]#neeto-}" "$mark" "${f[3][1,40]}" "$(_short_path $f[2])"
  done
}

# Path of the worktree that has the branch checked out, if any
_wt_find_branch() {
  git -C $1 worktree list --porcelain | awk -v b="refs/heads/$2" '/^worktree /{p=substr($0,10)} $0=="branch "b{print p; exit}'
}

_wt_pr() {
  local root=$1 number=$2 setup=$3 repo=${1:t}
  local slug info
  slug=$(_gh_slug $root) || { print -u2 "wt: $repo has no GitHub origin"; return 1 }
  info=$(gh pr view $number -R $slug --json headRefName,isCrossRepository,title \
    --jq '[.headRefName, .isCrossRepository, .title] | @tsv' 2>/dev/null)
  if [[ -z $info ]]; then
    print -u2 "wt: PR #$number not found in $repo"
    return 1
  fi
  local -a f=("${(@ps:\t:)info}")
  local branch=$f[1] dir existing
  # A fork PR's head branch name (often main) means nothing here: it lives in pr-<n>
  [[ $f[2] == true ]] && branch=pr-$number
  existing=$(_wt_find_branch $root $branch)
  if [[ -n $existing ]]; then
    print "→ #$number ($branch) is already checked out in $(_short_path $existing)"
    cd $existing || return 1
    return 0
  fi
  dir=$(_wt_free_dir $WT_BASE/$repo-pr-$number)

  print "→ #$number $f[3]"
  if [[ $f[2] == true ]]; then
    git -C $root fetch origin pull/$number/head:$branch || return 1
    git -C $root worktree add $dir $branch || return 1
  else
    git -C $root fetch origin $branch || return 1
    if git -C $root show-ref --verify --quiet refs/heads/$branch; then
      git -C $root worktree add $dir $branch || return 1
      git -C $dir merge --ff-only --quiet origin/$branch 2>/dev/null ||
        print -u2 $'\e[33m'"wt: your local $branch has diverged from origin/$branch and wasn't updated: this isn't the PR's latest code"$'\e[0m'
    else
      git -C $root worktree add --track -b $branch $dir origin/$branch || return 1
    fi
  fi
  cd $dir || return 1
  _wt_setup $root $setup
}

# <dir>, or <dir>-2, -3… when that folder is taken (_wt_find_branch already found this branch's own worktree)
_wt_free_dir() {
  local dir=$1 n=2
  while [[ -e $dir || -L $dir ]]; do
    dir=$1-$n
    (( n++ ))
  done
  [[ $dir == $1 ]] || print -u2 "→ $(_short_path $1) belongs to another branch or repo, so using $(_short_path $dir)"
  print -r -- $dir
}

_wt_branch() {
  setopt local_options extended_glob
  local root=$1 branch=$2 setup=$3 repo=${1:t} existing
  existing=$(_wt_find_branch $root $branch)
  if [[ -n $existing ]]; then
    print "→ $branch is already checked out in $(_short_path $existing)"
    cd $existing || return 1
    return 0
  fi
  local dir
  dir=$(_wt_free_dir $WT_BASE/$repo-${branch//[^A-Za-z0-9._-]##/-})

  git -C $root fetch origin --quiet
  if git -C $root show-ref --verify --quiet refs/heads/$branch; then
    git -C $root worktree add $dir $branch || return 1
  elif git -C $root show-ref --verify --quiet refs/remotes/origin/$branch; then
    git -C $root worktree add --track -b $branch $dir origin/$branch || return 1
  else
    local main
    main=$(git -C $root symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null) || main=origin/main
    print "→ new branch $branch from $main"
    git -C $root worktree add --no-track -b $branch $dir $main || return 1
  fi
  cd $dir || return 1
  _wt_setup $root $setup
}

# Run from inside the new worktree. Never copies .dev_launch.local: bin/setup reserves a fresh Puma port per worktree.
_wt_setup() {
  local root=$1 setup=$2 f rel setup_ran=0
  # neeto-cal-web's bin/setup drops the database, so never in the main checkout
  _wt_root_of $PWD >/dev/null || return 1
  if [[ $setup == yes ]]; then
    for f in $root/.env*(N.) $root/playwright-tests/.env*(N.); do
      rel=${f#$root/}
      [[ -e $rel || ! -d ${rel:h} ]] && continue
      git -C $root check-ignore -q -- $rel || continue
      cp -p -- $f $rel && print "→ copied $rel from the main checkout"
    done
    if [[ -x bin/setup ]]; then
      print "→ bin/setup (gems, yarn, its own database and ports; takes a few minutes)"
      if bin/setup; then
        setup_ran=1
      else
        print -u2 $'\e[31mwt: bin/setup failed; the worktree is kept, fix the error and run bin/setup again\e[0m'
      fi
    fi
  fi
  print -n $'\e[90m'
  print "Worktree ready: $(_short_path $PWD)"
  if (( ! setup_ran )); then
    [[ -f package.json ]] && print "  yarn install        (node_modules aren't shared between worktrees)"
    [[ -f Gemfile ]] && print "  bundle install"
  fi
  print "  wt -c               removes it once the PR is merged"
  print -n $'\e[0m'
}

# Worktrees as "repo<TAB>path<TAB>branch" (main checkouts and deleted ones left out)
_wt_list() {
  local -a roots
  local d root
  if [[ $1 == all ]]; then
    for d in $DEV_REPOS/*(N/); do
      [[ -d $d/.git ]] && roots+=(${d:A})
    done
  else
    root=$(_git_main_root) || return 1
    roots=($root)
  fi
  for root in $roots; do
    git -C $root worktree list --porcelain | awk -v root=$root -v repo=${root:t} '
      /^worktree /{p=substr($0,10); b="(detached)"; pr=0}
      /^branch /{b=substr($0,19)}
      /^prunable/{pr=1}
      /^$/{if (p != "" && p != root && !pr) print repo "\t" p "\t" b; p=""}
      END{if (p != "" && p != root && !pr) print repo "\t" p "\t" b}'
  done
}

_wt_pick() {
  local scope=$1 r mark n
  local normal='rebind(j,k,d,q)+change-prompt(worktree> )'
  local -a rows shown f pick
  while true; do
    rows=("${(@f)$(_wt_list $scope)}")
    rows=(${rows:#})
    if (( ! ${#rows} )); then
      print "wt: no worktrees${${scope:#all}:+ in this repo} (create one: wt -p <PR> or wt -b <branch>)"
      return 0
    fi
    shown=()
    for r in $rows; do
      f=("${(@ps:\t:)r}")
      n=$(git -C $f[2] status --porcelain 2>/dev/null | wc -l | tr -d ' ')
      mark=''
      (( n > 0 )) && mark=$'\e[33m'" ✎$n"$'\e[0m'
      shown+=("$(printf '\e[36m%-22s\e[0m %s%s\t%s' "${f[1]#neeto-}" "$f[3]" "$mark" "$f[2]")")
    done
    pick=("${(@f)$(printf '%s\n' $shown | fzf --ansi --height=60% --layout=reverse --border --with-shell='/bin/bash -c' \
      --delimiter='\t' --with-nth=1 --prompt='worktree> ' --expect=d \
      --header=$'j/k move   Enter cd   d delete   / search   q quit\n✎ = uncommitted changes' \
      --preview='echo {2}; echo; git -C {2} log -5 --format="%C(yellow)%h%C(reset) %s %C(brightblack)(%cr)%C(reset)" --color=always; echo; git -C {2} -c color.status=always status -sb' \
      --preview-window='right,50%,wrap,border-left' \
      --bind='j:down,k:up,q:abort' \
      --bind='/:unbind(j,k,d,q)+change-prompt(search> )' \
      --bind="esc:transform:[ \"\$FZF_PROMPT\" = 'search> ' ] && echo '$normal' || echo abort")}")
    # --expect: line 1 is the key (d, or empty for Enter), line 2 the chosen row
    [[ -n $pick[2] ]] || return 0
    local dir=${pick[2]##*$'\t'}
    if [[ $pick[1] == d ]]; then
      _wt_delete $dir
      continue
    fi
    cd $dir || return 1
    return 0
  done
}

# Prints the main checkout of a linked worktree; fails for the main checkout itself or a non-worktree
_wt_root_of() {
  local dir=$1 common gitdir
  common=$(git -C $dir rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  gitdir=$(git -C $dir rev-parse --path-format=absolute --git-dir 2>/dev/null)
  if [[ -z $common ]]; then
    print -u2 "wt: $(_short_path $dir) isn't a git worktree"
    return 1
  fi
  if [[ ${gitdir:A} == ${common:A} || ${dir:A} == ${common:h:A} ]]; then
    print -u2 "wt: $(_short_path $dir) is the main checkout, not a worktree"
    return 1
  fi
  print -r -- ${common:h:A}
}

# Databases bin/setup made for this worktree: in its database.yml but not the main checkout's
_wt_databases() {
  local dir=$1 root=$2 line
  local -a main_dbs
  local re='^[[:space:]]*database:[[:space:]]*([A-Za-z0-9_-]+)[[:space:]]*$'
  if [[ -f $root/config/database.yml ]]; then
    while IFS= read -r line; do
      [[ $line =~ $re ]] && main_dbs+=($match[1])
    done <$root/config/database.yml
  fi
  [[ -f $dir/config/database.yml ]] || return 0
  while IFS= read -r line; do
    [[ $line =~ $re ]] || continue
    [[ $match[1] == *_(development|test) ]] || continue
    (( ${main_dbs[(Ie)$match[1]]} )) && continue
    print -r -- $match[1]
  done <$dir/config/database.yml
}

# Why a worktree must be kept (uncommitted changes, commits not on GitHub, git failing), or nothing
_wt_keep_reason() {
  local dir=$1 pr_head=$2 changes unpushed
  if ! changes=$(git -C $dir status --porcelain 2>/dev/null); then
    print "git status fails in it"
    return
  fi
  changes=${#${(f)changes}}
  (( changes > 0 )) && { print "$changes uncommitted change(s)"; return }
  if ! unpushed=$(_wt_unpushed $dir $pr_head); then
    print "git can't tell which commits are on GitHub"
    return
  fi
  (( unpushed > 0 )) && print "$unpushed commit(s) not on GitHub"
}

# Git-ignored files that go with the folder, leaving out what's rebuilt or made per worktree anyway
_wt_ignored_files() {
  local entry
  for entry in ${(0)"$(git -C $1 status --porcelain -z --ignored 2>/dev/null)"}; do
    [[ $entry == '!! '* ]] || continue
    entry=${${entry#'!! '}%/}
    [[ $entry == (*/|)(node_modules|tmp|log|coverage|.dev_launch.local|.DS_Store)(/*|) ]] && continue
    [[ $entry == (*/|)public/(packs|vite)* ]] && continue
    print -r -- $entry
  done
}

_wt_print_ignored() {
  local label=$1 more=; shift
  (( $# )) || return 0
  (( $# > 8 )) && more=" and $(( $# - 8 )) more"
  print "$label${(j:, :)argv[1,8]}$more (git-ignored, deleted with the folder)"
}

# Deletes the ~/.neeto/ports claim bin/setup left for the worktree's Puma port once its process is gone
_wt_release_port() {
  local dir=$1 port=$2 repo=${1:t} claim pid
  [[ -n $port ]] || return 0
  # Same folder name bin/launch uses: the neeto-*-web part of the checkout's path
  [[ $dir =~ 'neeto-[A-Za-z0-9_]+-web' ]] && repo=$MATCH
  claim=$HOME/.neeto/ports/$repo/puma-$port.pid
  [[ -f $claim ]] || return 0
  pid=$(<$claim)
  # An empty claim is being written right now
  [[ $pid == <1-> ]] || return 0
  ps -p $pid >/dev/null 2>&1 && return 0
  rm -f $claim && print "released Puma port $port"
}

# Removes one checked worktree, its branch when it has no commits of its own (else only a safe -d),
# the databases passed in and its stale port claim. Fails when it keeps any of them.
_wt_remove() {
  local dir=$1 root=$2 branch=${3:-(detached)}; shift 3
  local main own=0 db current port err flag deleted failed=0
  current=$(git -C $dir branch --show-current 2>/dev/null) || { print -u2 "kept $(_short_path $dir): git can't read its branch"; return 1 }
  if [[ ${current:-(detached)} != $branch ]]; then
    print -u2 "kept $(_short_path $dir): it's on ${current:-a detached HEAD} now, not $branch"
    return 1
  fi
  main=$(git -C $root symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null) || main=origin/main
  [[ $branch != '(detached)' ]] && own=$(git -C $dir rev-list --count $main..HEAD 2>/dev/null || print 1)
  port=$(_wt_puma_port $dir)
  if [[ ${PWD:A}/ == ${dir:A}/* ]]; then
    cd $root || return 1
  fi
  git -C $root worktree remove $dir || return 1
  print "removed $(_short_path $dir)"
  if [[ $branch != ('(detached)'|main|master|${main#origin/}) ]]; then
    flag=-D deleted="deleted branch $branch"
    (( own )) && flag=-d deleted="deleted branch $branch (merged)"
    if err=$(git -C $root branch $flag $branch 2>&1 >/dev/null); then
      print $deleted
    else
      print -u2 "kept branch $branch: ${${(f)err}[1]#error: }"
      failed=1
    fi
  fi
  for db in "$@"; do
    if dropdb --if-exists $db 2>/dev/null; then
      print "dropped database $db"
    else
      print -u2 "kept database $db (still in use? freeup --db finds it later)"
      failed=1
    fi
  done
  _wt_release_port $dir $port
  return $failed
}

_wt_delete() {
  local dir=$1 root branch info reason answer
  root=$(_wt_root_of $dir) || { sleep 1; return 1 }
  branch=$(git -C $dir branch --show-current)
  info=$(_wt_pr_info $dir $branch)
  reason=$(_wt_keep_reason $dir ${info#*$'\t'})
  if [[ -n $reason ]]; then
    print -u2 "wt: kept $(_short_path $dir): $reason. Commit and push, or stash, first."
    sleep 2
    return 1
  fi
  local -a dbs=("${(@f)$(_wt_databases $dir $root)}") ignored=(${(f)"$(_wt_ignored_files $dir)"})
  dbs=(${dbs:#})

  print
  print $'\e[1m'"Delete $(_short_path $dir)?"$'\e[0m'
  print "  folder:    the worktree folder"
  [[ -n $branch ]] && print "  branch:    $branch (deleted when it has no commits of its own)"
  (( ${#dbs} )) && print "  databases: ${(j:, :)dbs}"
  _wt_print_ignored "  files:     " $ignored
  read -r "answer?Delete? [y/N] "
  if [[ $answer != [yY]* ]]; then
    print "Kept."
    return 0
  fi
  _wt_remove $dir $root "$branch" $dbs
  local removed=$?
  sleep 1
  return $removed
}

_wt_clean() {
  local scope=$1 mode=$2 d r state info reason
  [[ $mode == list ]] || print -u2 "Checking PR state of each worktree…"

  local -a rows remove kept f
  rows=("${(@f)$(_wt_list $scope)}")
  for r in ${rows:#}; do
    f=("${(@ps:\t:)r}")
    info=$(_wt_pr_info $f[2] $f[3])
    state=${info%%$'\t'*}
    [[ $state == (MERGED|CLOSED) ]] || continue
    reason=$(_wt_keep_reason $f[2] ${info#*$'\t'})
    if [[ -n $reason ]]; then
      kept+=("$(_short_path $f[2]) ($state, $reason)")
      continue
    fi
    remove+=("$f[2]"$'\t'"$f[3]"$'\t'"$state"$'\t'"${info#*$'\t'}")
  done

  if [[ $mode == list ]]; then
    for r in $remove; do print -r -- ${r%%$'\t'*}; done
    return 0
  fi

  for r in $kept; do print $'\e[33mkept:\e[0m '"$r"; done
  if (( ! ${#remove} )); then
    print "Nothing to clean: no clean worktree has a merged or closed PR"
    return 0
  fi
  local -a dbs
  local root answer failed=0
  print "Worktrees whose PR is merged or closed:"
  for r in $remove; do
    f=("${(@ps:\t:)r}")
    print "  ${(L)f[3]}  $(_short_path $f[1])  ($f[2])"
    _wt_print_ignored "      files:     " ${(f)"$(_wt_ignored_files $f[1])"}
    root=$(_wt_root_of $f[1] 2>/dev/null) || continue
    dbs=("${(@f)$(_wt_databases $f[1] $root)}")
    dbs=(${dbs:#})
    (( ${#dbs} )) && print "      databases: ${(j:, :)dbs}"
  done
  read -r "answer?Remove these ${#remove} worktree(s) with their databases? [y/N] "
  [[ $answer == [yY]* ]] || return 0

  if [[ $scope == all ]]; then
    for d in $DEV_REPOS/*(N/); do
      [[ -d $d/.git ]] && git -C $d worktree prune
    done
  else
    git -C "$(_git_main_root || print .)" worktree prune
  fi
  for r in $remove; do
    f=("${(@ps:\t:)r}")
    root=$(_wt_root_of $f[1]) || { failed=1; continue }
    reason=$(_wt_keep_reason $f[1] $f[4])
    [[ -z $reason ]] || { print -u2 "kept $(_short_path $f[1]): $reason"; failed=1; continue }
    dbs=("${(@f)$(_wt_databases $f[1] $root)}")
    _wt_remove $f[1] $root "$f[2]" ${dbs:#} || failed=1
  done
  return $failed
}

_wt_completion() {
  _arguments -s \
    '(-l --list)'{-l,--list}'[list worktrees]' \
    '(-p --pr)'{-p,--pr}'[open a PR (number or URL) in its own worktree]:pull request:_wt_complete_prs' \
    '(-b --branch)'{-b,--branch}'[worktree for a branch (new from origin/main if missing)]:branch:_wt_complete_branches' \
    '(-c --clean)'{-c,--clean}'[remove worktrees whose PR is merged or closed]' \
    '(-n --dry-run)'{-n,--dry-run}'[with -c: only list what it would remove]' \
    '(-A --all)'{-A,--all}'[every repo (picker, -l, -c)]' \
    '(-S --no-setup)'{-S,--no-setup}"[don't copy env files or run bin/setup]" \
    '(-h --help)'{-h,--help}'[show help]'
}

# This repo's open PRs from a cache refreshed in the background (gh is too slow for every Tab)
_wt_complete_prs() {
  zmodload zsh/datetime
  local root slug cache
  root=$(_git_main_root 2>/dev/null) || return 1
  slug=$(_gh_slug $root) || return 1
  cache=~/.cache/wt/prs-${root:t}
  mkdir -p ${cache:h}
  if [[ ! -f $cache ]] || (( EPOCHSECONDS - $(stat -f %m $cache) > 600 )); then
    if [[ ! -f $cache.lock ]] || (( EPOCHSECONDS - $(stat -f %m $cache.lock) > 60 )); then
      touch $cache.lock
      ( gh pr list -R $slug --limit 50 --json number,title --jq '.[] | "\(.number):\(.title)"' >$cache.$$ 2>/dev/null &&
          mv -f $cache.$$ $cache; rm -f $cache.$$ $cache.lock ) >/dev/null 2>&1 &!
    fi
  fi
  [[ -f $cache ]] || return 1
  local -a prs=(${(f)"$(<$cache)"})
  _describe 'pull request' prs
}

_wt_complete_branches() {
  local -a branches=(${(f)"$(git for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null
    git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin 2>/dev/null | grep -vx HEAD)"})
  compadd -a branches
}
