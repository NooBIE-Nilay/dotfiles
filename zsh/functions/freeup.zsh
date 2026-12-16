typeset -g _FREEUP_CONF=$HOME/.config/freeup

freeup() {
  local -a o_clean o_unused o_keep o_db o_help
  zparseopts -D -F -- c=o_clean -clean=o_clean u=o_unused -unused=o_unused k+:=o_keep -keep+:=o_keep \
    d=o_db -db=o_db h=o_help -help=o_help || return 1
  if (( ${#o_help} )); then
    _freeup_help
    return 0
  fi
  if (( $# )); then
    print -u2 "freeup: unknown argument '$1' (freeup -h)"
    return 1
  fi
  if (( ${#o_db} && ${#o_unused} )); then
    print -u2 "freeup: pick one of --db, --unused"
    return 1
  fi
  if (( ${#o_keep} )); then
    local name
    mkdir -p $_FREEUP_CONF
    for name in ${o_keep:#-(k|-keep)}; do
      grep -qxiF -- $name $_FREEUP_CONF/ignore 2>/dev/null || print -r -- $name >>$_FREEUP_CONF/ignore
      print "✓ freeup won't suggest $name again"
    done
    return 0
  fi
  zmodload zsh/datetime
  local mode=show
  (( ${#o_clean} )) && mode=clean
  if (( ${#o_unused} )); then
    _freeup_unused $mode
    return
  fi
  if (( ${#o_db} )); then
    _freeup_db $mode
    return
  fi

  print -u2 "Scanning (this can take a few minutes)…"
  local -a items=("${(@f)$(_freeup_scan)}")
  items=(${items:#})
  _freeup_show $items
  if [[ $mode == clean ]]; then
    _freeup_clean $items
  else
    print
    print "Nothing was deleted (dry run). Pick what to remove: freeup -c   (databases: freeup --db)"
  fi
}

_freeup_help() {
  print -r -- "freeup               dry run: what can go, with sizes (nothing is touched)
freeup -c            pick items (Tab), then confirm with y. What freeup is sure about (it comes
                     back when needed) goes to the Trash; big logs are emptied in place. What it
                     can't be sure about is moved to a check folder for you to look through and
                     delete yourself (~/Desktop/Check before deleting/<date>/, or another folder
                     when the Desktop syncs to iCloud; FREEUP_CHECK_DIR overrides it)
freeup --unused      apps, Homebrew tools, app data, background items and projects you may
                     have forgotten, with the reason for each (dry run)
freeup --unused -c   pick which of those to remove, then confirm
freeup --keep NAME   never suggest that one again (kept in ~/.config/freeup/ignore)
freeup --db          leftover Postgres databases of deleted checkouts and worktrees (dry run)
freeup --db -c       pick which of those to drop (permanent), then confirm

Never touched: Desktop, Documents, Movies, Music, Pictures, repos named *-before or *-after,
the check folder, and anything a process has open. Protect more paths in .zshrc with
FREEUP_KEEP=(~/some/folder ~/another) or FREEUP_KEEP=~/some/folder:~/another."
}

_freeup_size() {
  if (( $1 >= 1048576 )); then
    printf '%.1f GB' $(( $1 / 1048576.0 ))
  else
    printf '%.0f MB' $(( $1 / 1024.0 ))
  fi
}

_freeup_free_kb() {
  df -k $HOME | awk 'END {print $4}'
}

_freeup_mtime() {
  stat -f %m "$1" 2>/dev/null
}

_freeup_days_ago() {
  print $(( (EPOCHSECONDS - $1) / 86400 ))
}

_freeup_scratch() {
  print -r -- ${FREEUP_SCRATCH:-/private/tmp/claude-$UID}
}

# Every repo and worktree folder under ~/dev
_freeup_repos() {
  local d
  for d in ~/dev/*(N/) ~/dev/*/*(N/) $WT_BASE/*(N/); do
    [[ -e $d/.git && ! -L $d ]] && print -r -- ${d:A}
  done | sort -u
}

_freeup_keep_paths() {
  local -a keep
  if [[ ${(t)FREEUP_KEEP} == array* ]]; then
    keep=($FREEUP_KEEP)
  else
    keep=(${(s.:.)FREEUP_KEEP})
  fi
  print -l ~/Desktop ~/Documents ~/Movies ~/Music ~/Pictures ${keep/#\~/$HOME} $FREEUP_CHECK_DIR $_freeup_base
  [[ -s $_FREEUP_CONF/check_dir ]] && print -r -- "$(<$_FREEUP_CONF/check_dir)"
}

# The path is protected, inside a protected folder, or contains one
_freeup_protected() {
  local p=${1%/} k
  for k in ${(f)"$(_freeup_keep_paths)"}; do
    k=${k%/}
    [[ -n $k ]] || continue
    [[ $p == $k || $p == $k/* || $k == $p/* ]] && return 0
  done
  [[ $p =~ '/dev/(.*/)?[^/]+-(before|after)(/|$)' ]]
}

_freeup_load_open_files() {
  typeset -ga _freeup_open=(${(f)"$(lsof -nP -Fn 2>/dev/null | sed -n 's/^n\(\/.*\)/\1/p')"})
  typeset -ga _freeup_cwds=(${(f)"$(lsof -nP -a -d cwd -Fn 2>/dev/null | sed -n 's/^n\(\/.*\)/\1/p')"})
}

# Errs towards "in use": anything open inside the path; for node_modules also its checkout being worked in or served
_freeup_in_use() {
  (( ${_freeup_open[(Ie)$1]} || ${_freeup_open[(I)${(b)1}/*]} )) && return 0
  [[ ${1:t} == node_modules ]] || return 1
  local checkout port
  checkout=$(git -C ${1:h} rev-parse --show-toplevel 2>/dev/null) || checkout=${1:h}
  (( ${_freeup_cwds[(Ie)$checkout]} || ${_freeup_cwds[(I)${(b)checkout}/*]} )) && return 0
  port=$(_wt_puma_port $checkout)
  [[ -n $port && -n $(lsof -nP -iTCP:$port -sTCP:LISTEN -t 2>/dev/null) ]]
}

# Days since the repo was last worked on: newest of its HEAD log and its changed files
_freeup_idle_days() {
  local repo=$1 newest=0 m f
  local -a files=("$(git -C $repo rev-parse --path-format=absolute --git-path logs/HEAD 2>/dev/null)")
  for f in ${(f)"$(git -C $repo status --porcelain 2>/dev/null)"}; do
    files+=($repo/${f[4,-1]})
  done
  for f in $files; do
    m=$(_freeup_mtime $f) || continue
    (( m > newest )) && newest=$m
  done
  (( newest )) || { print 0; return }
  _freeup_days_ago $newest
}

# One line per candidate: group, method, path, label. Groups: back (comes back by itself), call
# (your call). Methods: empty (its contents to the Trash), rm (to the Trash), truncate (logs,
# emptied in place), check (to the check folder for you to look through)
_freeup_candidates() {
  local t=$'\t' pair d v r name days nm dir l lang newest p used
  for pair in "$HOME/Library/Caches/Yarn|Yarn cache" \
      "$HOME/.yarn/berry/cache|Yarn Berry cache" \
      "$HOME/.npm/_cacache|npm cache" \
      "$HOME/Library/Caches/Homebrew/downloads|Homebrew downloads" \
      "$HOME/Library/Caches/BraveSoftware|Brave cache (logins kept)" \
      "$HOME/Library/Caches/Google|Chrome cache (logins kept)" \
      "$HOME/Library/Caches/node-gyp|node-gyp headers" \
      "$HOME/Library/Caches/electron|Electron downloads"; do
    [[ -d ${pair%%|*} ]] && print -r -- "back${t}empty${t}${pair%%|*}${t}${pair#*|}"
  done
  for d in ~/.local/share/mise/installs/ruby/*/lib/ruby/gems/*/cache(N/); do
    [[ $d =~ 'installs/ruby/([^/]+)/' ]] || continue
    [[ -L ~/.local/share/mise/installs/ruby/$match[1] ]] && continue
    print -r -- "back${t}empty${t}$d${t}Ruby $match[1] downloaded .gem files (installed gems stay)"
  done

  # Repos: node_modules after 7 idle days (or once a worktree's PR is merged); Rails caches and big logs always
  local -a merged_worktrees
  local wt_dir wt_info
  for wt_dir in $WT_BASE/*(N/); do
    wt_info=$(_wt_pr_info $wt_dir "$(git -C $wt_dir branch --show-current 2>/dev/null)")
    [[ $wt_info == MERGED$t* || $wt_info == CLOSED$t* ]] && merged_worktrees+=(${wt_dir:A})
  done
  for r in ${(f)"$(_freeup_repos)"}; do
    name=${r:t}
    days=
    for nm in $r/node_modules $r/playwright-tests/node_modules; do
      [[ -d $nm && ! -L $nm ]] || continue
      git -C $r check-ignore -q $nm 2>/dev/null || continue
      dir=${nm:h}
      [[ -f $dir/yarn.lock || -f $dir/package-lock.json || -f $dir/pnpm-lock.yaml ]] || continue
      if (( ${merged_worktrees[(Ie)$r]} )); then
        print -r -- "back${t}rm${t}$nm${t}$name: PR merged or closed (wt -c removes the whole worktree)"
        continue
      fi
      [[ -n $days ]] || days=$(_freeup_idle_days $r)
      (( days >= 7 )) && print -r -- "back${t}rm${t}$nm${t}$name idle $days days; reinstall to restore"
    done
    [[ -d $r/tmp/cache ]] && print -r -- "back${t}empty${t}$r/tmp/cache${t}$name Rails cache"
    for l in $r/log/*.log*(N.) $r/test/dummy/log/*.log*(N.); do
      (( $(stat -f %z $l) > 20971520 )) && print -r -- "back${t}truncate${t}$l${t}$name log"
    done
  done

  # Claude scratch folders with nothing changed in 3 days
  for d in $(_freeup_scratch)/*(N/); do
    [[ -z $(find $d -type f -mtime -3 -print 2>/dev/null | head -1) ]] &&
      print -r -- "call${t}check${t}$d${t}Claude scratch, untouched 3+ days"
  done

  # Ruby and Node versions that no repo pins and that aren't the newest (nor nvm's default)
  local -a pins=(${(f)"$(find ~/dev -maxdepth 4 \( -name node_modules -o -name .git \) -prune -o -type f \
      \( -name .ruby-version -o -name .node-version -o -name .nvmrc -o -name .tool-versions -o -name mise.toml -o -name .mise.toml \) \
      -exec cat {} + 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)*' | sort -u)"})
  if (( ${#pins} )); then
    local nvm_default=
    [[ -s ~/.nvm/alias/default ]] && nvm_default=$(<~/.nvm/alias/default)
    for lang in mise/ruby mise/node nvm/node; do
      local -a versions=()
      if [[ $lang == nvm/node ]]; then
        [[ ${nvm_default#v} =~ '^[0-9.]+$' ]] || continue
        for d in ~/.nvm/versions/node/v*(N/); do versions+=(${d:t}); done
      else
        for d in ~/.local/share/mise/installs/${lang#mise/}/*(N/); do
          [[ -L $d ]] || versions+=(${d:t})
        done
      fi
      newest=$(print -l $versions | sort -V | tail -1)
      for v in $versions; do
        [[ $v == $newest ]] && continue
        used=
        for p in $pins ${nvm_default#v}; do
          if [[ ${v#v} == $p || ${v#v} == $p.* ]]; then
            used=1
            break
          fi
        done
        [[ -n $used ]] && continue
        if [[ $lang == nvm/node ]]; then
          print -r -- "call${t}check${t}$HOME/.nvm/versions/node/$v${t}node $v (nvm): no repo pins it (its global packages go too)"
        else
          print -r -- "call${t}check${t}$HOME/.local/share/mise/installs/${lang#mise/}/$v${t}${lang#mise/} $v (mise): no repo pins it (its global packages go too)"
        fi
      done
    done
  fi

  # Apps
  local vm="$HOME/Library/Application Support/Claude/vm_bundles/claudevm.bundle"
  if [[ -f $vm/rootfs.img ]] && (( EPOCHSECONDS - $(_freeup_mtime $vm/rootfs.img) > 2592000 )); then
    print -r -- "call${t}check${t}$vm${t}Claude desktop VM, unused 30+ days (its session data goes too)"
  fi
  if [[ -d "$HOME/Library/Application Support/Arc" && ! -d /Applications/Arc.app && ! -d ~/Applications/Arc.app ]]; then
    print -r -- "call${t}check${t}$HOME/Library/Application Support/Arc${t}Arc isn't installed (holds its profiles and logins)"
  fi
  for d in ~/Downloads/*.(dmg|pkg)(N.); do
    print -r -- "call${t}check${t}$d${t}Installer from $(stat -f '%Sm' -t '%e %b %Y' $d)"
  done
}

# Sizes in KB for paths given one per line on stdin: "kb<TAB>path"
_freeup_measure() {
  tr '\n' '\0' | xargs -0 -P 8 -n 1 du -skx 2>/dev/null
}

# Candidates that pass every check, biggest first: group, method, path, label, KB
_freeup_scan() {
  _freeup_load_open_files
  local c
  local -a lines paths f
  for c in ${(f)"$(_freeup_candidates)"}; do
    f=("${(@ps:\t:)c}")
    _freeup_protected $f[3] && continue
    # A log can be emptied while its server runs; everything else must be closed
    if [[ $f[2] != truncate ]] && _freeup_in_use $f[3]; then
      print -u2 "kept (in use): $(_short_path $f[3])"
      continue
    fi
    lines+=($c)
    paths+=($f[3])
  done
  (( ${#paths} )) || return 0
  local -A kb_of
  local kb p i
  while IFS=$'\t' read -r kb p; do
    kb_of[$p]=$kb
  done < <(print -l $paths | _freeup_measure)
  for (( i = 1; i <= ${#lines}; i++ )); do
    kb=${kb_of[$paths[i]]}
    [[ -n $kb ]] && (( kb >= 10240 )) && print -r -- "$lines[i]"$'\t'"$kb"
  done | sort -t $'\t' -k5,5 -rn
}

_freeup_show() {
  local total=0 group sum item
  local -a rows f
  for group in back call; do
    sum=0
    rows=()
    for item in "$@"; do
      f=("${(@ps:\t:)item}")
      [[ $f[1] == $group ]] || continue
      (( sum += f[5] ))
      rows+=("$(printf '  %8s  %s  \e[90m%s\e[0m' "$(_freeup_size $f[5])" "$f[4]" "$(_short_path $f[3])")")
    done
    (( ${#rows} )) || continue
    (( total += sum ))
    print
    if [[ $group == back ]]; then
      print $'\e[1m'"Comes back when needed (to the Trash): $(_freeup_size $sum)"$'\e[0m'
    else
      print $'\e[1m'"Your call (to a check folder, for you to delete): $(_freeup_size $sum)"$'\e[0m'
    fi
    print -l -- $rows
  done
  print
  print "Up to $(_freeup_size $total) can go; $(_freeup_size $(_freeup_free_kb)) free now"
}

# Synced to iCloud or another cloud folder? With iCloud's "Desktop & Documents" on, those two sync too
_freeup_in_cloud() {
  local real=${1:A} d
  [[ $real == "$HOME/Library/Mobile Documents"* || $real == "$HOME/Library/CloudStorage"* ]] && return 0
  if [[ $(defaults read com.apple.finder FXICloudDriveDesktop 2>/dev/null) == 1 ]]; then
    for d in ~/Desktop ~/Documents; do
      [[ $real == $d || $real == $d/* ]] && return 0
    done
  fi
  return 1
}

# Picks the folder for what freeup isn't sure is safe to delete (never one that syncs); sets _freeup_base
_freeup_pick_check_dir() {
  [[ -n $_freeup_base ]] && return 0
  local base=$FREEUP_CHECK_DIR answer
  [[ -z $base && -s $_FREEUP_CONF/check_dir ]] && base=$(<$_FREEUP_CONF/check_dir)
  [[ -n $base ]] || base="$HOME/Desktop/Check before deleting"
  while _freeup_in_cloud $base; do
    print -u2 "freeup: $(_short_path $base) is synced to iCloud or another cloud folder, so it can't hold what freeup isn't sure about."
    if [[ ! -t 0 ]]; then
      print -u2 "Set a folder that isn't synced: export FREEUP_CHECK_DIR=~/'Check before deleting'"
      return 1
    fi
    read -r "answer?Folder that isn't synced [~/Check before deleting]: "
    [[ -n $answer ]] || answer="~/Check before deleting"
    base=${answer/#\~/$HOME}
    _freeup_in_cloud $base && continue
    mkdir -p $_FREEUP_CONF && print -r -- $base >$_FREEUP_CONF/check_dir
    print "✓ Saved in $(_short_path $_FREEUP_CONF/check_dir) (freeup won't ask again)"
  done
  typeset -g _freeup_base=$base
}

_freeup_check_dir() {
  print -r -- $_freeup_base/$(date +%Y-%m-%d)
}

# Moves a path into today's check folder; a name already there gets a number
_freeup_to_check() {
  local p=$1 dir dest n=2
  dir=$(_freeup_check_dir)
  mkdir -p $dir || return 1
  dest=$dir/${p:t}
  while [[ -e $dest || -L $dest ]]; do
    dest=$dir/${p:t}-$n
    (( n++ ))
  done
  mv -n -- $p $dest
}

# Last check before removing: a real path, not protected, inside a folder freeup cleans
_freeup_allowed() {
  local p=$1 root
  [[ -e $p && ! -L $p && $p/ != */../* ]] || return 1
  _freeup_protected $p && return 1
  for root in ~/Library/Caches "$HOME/Library/Application Support" ~/.yarn ~/.npm ~/.local/share/mise/installs \
      ~/.nvm/versions ~/Downloads ~/dev $(_freeup_scratch); do
    [[ $p == $root/* ]] && return 0
  done
  return 1
}

_freeup_clean() {
  if (( ! $# )); then
    print "Nothing to clean"
    return 0
  fi
  local -a items=("$@") rows picked f parts
  local i how answer
  for (( i = 1; i <= $#items; i++ )); do
    f=("${(@ps:\t:)items[i]}")
    how=delete
    [[ $f[2] == check ]] && how='check '
    rows+=("$i"$'\t'"$(printf '%8s  %s  %s  %s' "$(_freeup_size $f[5])" $how "$f[4]" "$(_short_path $f[3])")")
  done
  picked=(${(f)"$(print -l -- $rows | fzf --multi --delimiter='\t' --with-nth='2..' --no-sort --layout=reverse \
    --header='Tab: pick · Ctrl-A: all · Enter: continue (asks before removing) · Esc: cancel' \
    --bind=ctrl-a:select-all | cut -f1)"})
  if (( ! ${#picked} )); then
    print "Nothing picked, nothing removed"
    return 0
  fi

  local trashed=0 emptied=0 checked=0
  for i in $picked; do
    if [[ ${${(ps:\t:)items[i]}[2]} == check ]]; then
      _freeup_pick_check_dir || return 1
      break
    fi
  done
  print "You picked:"
  for i in $picked; do
    f=("${(@ps:\t:)items[i]}")
    case $f[2] in
      check) (( checked += f[5] )); print "  to check:      $(_freeup_size $f[5])  $(_short_path $f[3])" ;;
      truncate) (( emptied += f[5] )); print "  emptied:       $(_freeup_size $f[5])  $(_short_path $f[3])" ;;
      *) (( trashed += f[5] )); print "  to the Trash:  $(_freeup_size $f[5])  $(_short_path $f[3])" ;;
    esac
  done
  (( trashed )) && parts+=("move $(_freeup_size $trashed) to the Trash")
  (( emptied )) && parts+=("empty $(_freeup_size $emptied) of logs")
  (( checked )) && parts+=("move $(_freeup_size $checked) to $(_short_path $(_freeup_check_dir)) for you to check")
  local question=${(j:, :)parts}
  read -r "answer?${(U)question[1]}${question[2,-1]}? [y/N] "
  if [[ $answer != [yY]* ]]; then
    print "Nothing removed"
    return 0
  fi

  local before=$(_freeup_free_kb) failed=0 short
  _freeup_load_open_files
  for i in $picked; do
    f=("${(@ps:\t:)items[i]}")
    short=$(_short_path $f[3])
    # Things may have changed since the scan, so check again
    if ! _freeup_allowed $f[3] || { [[ $f[2] != truncate ]] && _freeup_in_use $f[3] }; then
      print "skipped (in use, moved or protected): $short"
      continue
    fi
    case $f[2] in
      empty) find $f[3] -mindepth 1 -maxdepth 1 -exec /usr/bin/trash {} + ;;
      rm) /usr/bin/trash $f[3] ;;
      truncate) /usr/bin/truncate -s 0 $f[3] ;;
      check) _freeup_to_check $f[3] ;;
    esac
    if (( $? == 0 )); then
      print "✓ $short"
    else
      print -u2 "✗ $short (not fully removed)"
      failed=1
    fi
  done
  print
  print "$(_freeup_size $(_freeup_free_kb)) free now (was $(_freeup_size $before))"
  if (( checked )); then
    print
    print "Not sure these are safe to delete, so they're in $(_short_path $(_freeup_check_dir)) ($(_freeup_size $checked))."
    print "Look through that folder and delete what you don't need yourself: the space frees up only then."
    open $(_freeup_check_dir) 2>/dev/null
  fi
  if (( trashed )); then
    print
    print $'\e[1m'"$(_freeup_size $trashed) is in the Trash, so the space isn't free yet. Look over the Trash, then empty it."$'\e[0m'
  fi
  return $failed
}

# Databases are named <repo>_<8-hex code>_development / _test(_N). The code sits in each
# checkout's database.yml, so a code no checkout has belongs to a deleted one.
_freeup_db() {
  local mode=$1 psql=${FREEUP_PSQL:-${commands[psql]}}
  if [[ ! -x $psql ]]; then
    print -u2 "freeup: psql not found"
    return 1
  fi
  local -a dbs dirs used known
  dbs=(${(f)"$($psql -d postgres -Atc "select pg_database_size(datname) / 1024, datname from pg_database where not datistemplate order by 1 desc")"}) || return 1

  local d y line
  dirs=(${(f)"$(_freeup_repos)"})
  for d in ${(f)"$(_freeup_repos)"}; do
    dirs+=(${(f)"$(git -C $d worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')"})
  done
  for d in ${(u)dirs}; do
    for y in $d/config/database.yml $d/test/dummy/config/database.yml; do
      [[ -f $y ]] || continue
      while IFS= read -r line; do
        [[ $line =~ "^[[:space:]]*database:[[:space:]]*[\"']?([A-Za-z0-9_-]+_[0-9a-f]{8})_(development|test)" ]] || continue
        used+=($match[1])
        known+=(${match[1]%_*})
      done <$y
    done
  done
  if (( ! ${#used} )); then
    print -u2 "freeup: found no database codes in any database.yml, so can't tell what's unused"
    return 1
  fi

  local -a copies tests devs unsure all picked
  local row kb name sum=0 answer
  for row in $dbs; do
    kb=${row%%|*} name=${row#*|}
    [[ $name =~ '^(([A-Za-z0-9_-]+)_[0-9a-f]{8})_(development|test(_[0-9]+)?)$' ]] || continue
    (( ${used[(Ie)$match[1]]} )) && continue
    # The repo is here but its database.yml shows no code: can't tell which databases it uses
    if (( ! ${known[(Ie)$match[2]]} )) && [[ -d $DEV_REPOS/$match[2] ]]; then
      (( ${unsure[(Ie)$match[2]]} )) || unsure+=($match[2])
      continue
    fi
    (( sum += kb ))
    line="$name"$'\t'"$(_freeup_size $kb)"
    case $match[3] in
      test_*) copies+=($line) ;;
      test) tests+=($line) ;;
      *) devs+=($line) ;;
    esac
  done
  (( ${#unsure} )) && print "kept (repo is here, but its database.yml has no code): $unsure"
  all=($copies $tests $devs)
  if (( ! ${#all} )); then
    print "No leftover databases"
    return 0
  fi
  print "${#all} leftover databases, $(_freeup_size $sum): ${#copies} parallel test copies, ${#tests} test, ${#devs} development"

  if [[ $mode != clean ]]; then
    print -l -- "  "${^all}
    print "Development databases can hold data you made by hand."
    print "Nothing was dropped (dry run). Pick which to drop: freeup --db -c"
    return 0
  fi
  picked=(${(f)"$(print -l -- $all | fzf --multi --no-sort --layout=reverse \
    --header='Tab: pick · type development or test to filter · Ctrl-A: all shown · Enter: continue · Esc: cancel' \
    --bind=ctrl-a:select-all | cut -f1)"})
  if (( ! ${#picked} )); then
    print "Nothing picked, nothing dropped"
    return 0
  fi
  print -l -- "  "${^picked}
  read -r "answer?Drop these ${#picked} databases for good? There's no undo. [y/N] "
  if [[ $answer != [yY]* ]]; then
    print "Nothing dropped"
    return 0
  fi
  local failed=0 db
  for db in $picked; do
    # No FORCE: Postgres refuses while something is connected
    if $psql -d postgres -qc "drop database \"$db\""; then
      print "✓ dropped $db"
    else
      failed=1
    fi
  done
  return $failed
}

# freeup --unused: things you may have forgotten, with the evidence
_freeup_unused() {
  local mode=$1 item name
  local -a items shown ignore
  [[ -s $_FREEUP_CONF/ignore ]] && ignore=(${(f)"$(<$_FREEUP_CONF/ignore)"})
  print -u2 "Looking for things you may not use (about a minute)…"
  items=(${(f)"$(_freeup_unused_scan)"})
  local hidden=0
  for item in $items; do
    name=${${(ps:\t:)item}[4]}
    if (( ${${(L)ignore}[(Ie)${(L)name}]} )); then
      (( hidden++ ))
    else
      shown+=($item)
    fi
  done
  _freeup_unused_show $shown
  (( hidden )) && print "$hidden hidden by freeup --keep (show them again: edit $(_short_path $_FREEUP_CONF/ignore))"
  if [[ $mode == clean ]]; then
    _freeup_unused_clean $shown
  else
    print "Nothing was removed (dry run). Pick what to remove: freeup --unused -c   ·   Stop suggesting one: freeup --keep NAME"
  fi
}

# Spotlight date → epoch; fails when there's none
_freeup_mdate() {
  local v=$(mdls -raw -name $2 $1 2>/dev/null)
  [[ $v == [0-9][0-9][0-9][0-9]-* ]] && date -j -f '%Y-%m-%d %H:%M:%S %z' "$v" +%s
}

# Newest change in an app's own data folders (top two levels), as an epoch
_freeup_app_data_epoch() {
  local name=$1 id=$2 newest=0 d f m
  local -a dirs=("$HOME/Library/Application Support/$name")
  [[ -n $id ]] && dirs+=("$HOME/Library/Application Support/$id" ~/Library/Caches/$id ~/Library/HTTPStorages/$id ~/Library/Preferences/$id.plist)
  for d in $dirs; do
    [[ -e $d ]] || continue
    for f in $d $d/*(N); do
      m=$(_freeup_mtime $f) && (( m > newest )) && newest=$m
    done
  done
  print $newest
}

# Command names typed in the last 90 days, from the zsh history
_freeup_typed() {
  local hist=${HISTFILE:-$HOME/.zsh_history}
  [[ -r $hist ]] || return 0
  LC_ALL=C awk -v since=$(( EPOCHSECONDS - 90 * 86400 )) '
      /^: [0-9]+:[0-9]+;/ { if (substr($0, 3) + 0 < since) next; sub(/^: [0-9]+:[0-9]+;/, ""); gsub(/[|;&()`]/, "\n"); print }' $hist |
    LC_ALL=C awk '{ i = 1; while ($i ~ /^(sudo|command|builtin|noglob|env|time|exec|[A-Za-z_]+=.*)$/) i++; n = $i; sub(/.*\//, "", n); if (n != "") print n }' |
    sort -u
}

# One line per finding: verdict, method, target, name, why, KB, how it comes back, path.
# verdict: likely (two signs agree), look (one sign), idle (projects). method: check, cask, brew, rm, show
_freeup_unused_scan() {
  local t=$'\t' app name id added last why verdict data cask
  local -a rows installed casks
  local -x HOMEBREW_NO_AUTO_UPDATE=1
  local apps_dir=${FREEUP_APPS:-/Applications}
  _freeup_load_open_files

  # Apps not opened for 30+ days
  casks=(${(f)"$(brew info --json=v2 --cask --installed 2>/dev/null | jq -r '.casks[] | .token as $t | .artifacts[]? | .app? // empty | .[]? | strings | "\(split("/") | last)\t\($t)"' 2>/dev/null)"})
  for app in $apps_dir/*.app(N) $apps_dir/*/*.app(N) ~/Applications/*.app(N); do
    name=${app:t:r}
    id=$(defaults read $app/Contents/Info CFBundleIdentifier 2>/dev/null)
    installed+=(${${(L)name}//[^a-z0-9]/} ${${(L)id}//[^a-z0-9]/})
    [[ -L $app || $id == com.apple.Safari* ]] && continue
    _freeup_in_use $app && continue
    added=$(_freeup_mdate $app kMDItemDateAdded)
    last=$(_freeup_mdate $app kMDItemLastUsedDate)
    if [[ -n $last ]]; then
      (( $(_freeup_days_ago $last) >= 30 )) || continue
      why="last opened $(date -r $last '+%e %b %Y')"
    elif [[ -n $added ]]; then
      (( $(_freeup_days_ago $added) >= 30 )) || continue
      why="not opened since it was put on this Mac on $(date -r $added '+%e %b %Y')"
    else
      continue
    fi
    verdict=look
    data=$(_freeup_app_data_epoch $name $id)
    if (( data > 0 )); then
      if (( $(_freeup_days_ago $data) >= 30 )); then
        verdict=likely
        why="$why; its data last changed $(date -r $data '+%e %b %Y')"
      else
        why="$why, but its data changed $(date -r $data '+%e %b %Y')"
      fi
    fi
    cask=${${(M)casks:#${(b)name}.app$t*}#*$t}
    if [[ -n $cask ]]; then
      rows+=("$verdict$t""cask$t$cask$t$name$t$why$t$app${t}brew install --cask $cask${t}10240")
    else
      rows+=("$verdict$t""check$t$app$t$name$t$why$t$app${t}reinstall the app${t}10240")
    fi
  done

  # Homebrew tools you haven't typed and your dotfiles don't mention
  local -a typed services gemfiles bins dylibs repos
  local leaf keg state used b word prefix=${FREEUP_BREW:-/opt/homebrew}
  typed=(${(f)"$(_freeup_typed)"})
  services=(${(f)"$(brew services list --json 2>/dev/null | jq -r '.[] | "\(.name)\t\(.status)"' 2>/dev/null)"})
  gemfiles=(~/dev/*/Gemfile(N) ~/dev/*/*/Gemfile(N))
  if (( ${#typed} )); then
    for leaf in ${(f)"$(brew leaves 2>/dev/null)"}; do
      name=${leaf:t}
      keg=${${:-$prefix/opt/$name}:A}
      [[ -d $keg ]] || continue
      _freeup_in_use $keg && continue
      state=${${(M)services:#${(b)name}$t*}#*$t}
      [[ $state == started ]] && continue
      bins=($keg/bin/*(N:t))
      dylibs=($keg/lib/*.dylib(N))
      used=
      for b in $bins $name; do
        if (( ${typed[(Ie)$b]} )) || grep -rqwF --exclude-dir=.git --exclude-dir=docs --exclude='*.md' -e $b ~/dotfiles 2>/dev/null; then
          used=1
          break
        fi
      done
      [[ -n $used ]] && continue
      verdict=likely
      why="not typed in 90 days, not in your dotfiles"
      if (( ! ${#bins} )); then
        verdict=look
        why="a library no Homebrew tool depends on; a gem or app may still use it"
      elif (( ${#dylibs} )); then
        verdict=look
        why="$why; a gem or app may still use its libraries"
      fi
      [[ $state == error ]] && why="its background service is failing; $why"
      word=${name%%(-full|@*)}
      repos=(${(f)"$(grep -lwE -- "$word" $gemfiles /dev/null 2>/dev/null)"})
      if (( ${#repos} )); then
        verdict=look
        why="$why; BUT in the Gemfile of ${(j:, :)${repos:h:t}}"
      fi
      rows+=("$verdict$t""brew$t$leaf$t$name$t$why$t$keg${t}brew install $leaf${t}10240")
    done
  fi

  # A second, Intel Homebrew on an Apple Silicon Mac
  if [[ -z $FREEUP_BREW && $(uname -m) == arm64 && -d /usr/local/Homebrew ]]; then
    rows+=("look${t}show$t/usr/local${t}Intel Homebrew${t}a second Homebrew; yours is /opt/homebrew. Needs sudo, see brew's uninstall script (--path=/usr/local)$t/usr/local/Cellar${t}not needed${t}0")
  fi

  # Data of apps that aren't installed
  local key owner i changed
  for d in "$HOME/Library/Application Support"/*(N/); do
    [[ -L $d ]] && continue
    name=${d:t}
    [[ $name =~ '^(com\.apple\.|Apple|Claude$|Arc$|CloudDocs|Caches|CrashReporter|MobileSync|AddressBook|Knowledge|FileProvider|iCloud)' ]] && continue
    key=${${(L)name}//[^a-z0-9]/}
    (( ${#key} >= 2 )) || continue
    owner=
    for i in $installed; do
      (( ${#i} >= 3 )) || continue
      if [[ $i == *$key* || $key == *$i* ]]; then
        owner=1
        break
      fi
    done
    [[ -n $owner ]] && continue
    (( $+commands[$name] )) && continue
    _freeup_in_use $d && continue
    changed=$(stat -f %m $d $d/*(N) 2>/dev/null | sort -rn | head -1)
    (( $(_freeup_days_ago $changed) >= 30 )) || continue
    rows+=("look${t}check$t$d$t$name data${t}no installed app has this name; last changed $(date -r $changed '+%e %b %Y')$t$d${t}move it back from the check folder before you delete it${t}51200")
  done

  # Background items whose program is gone
  local p prog
  for p in ~/Library/LaunchAgents/*.plist(N) /Library/LaunchAgents/*.plist(N) /Library/LaunchDaemons/*.plist(N); do
    prog=$(plutil -extract Program raw -o - $p 2>/dev/null || plutil -extract ProgramArguments.0 raw -o - $p 2>/dev/null)
    [[ $prog == /* && ! -e $prog ]] || continue
    name=${p:t:r}
    if [[ $p == $HOME/* ]]; then
      rows+=("likely${t}check$t$p$t$name${t}background item; its program is gone$t$p${t}not needed${t}0")
    else
      rows+=("likely${t}show$t$p$t$name${t}background item; its program is gone. Remove: sudo rm '$p'$t$p${t}not needed${t}0")
    fi
  done

  # Older copies of VS Code extensions
  local -a seen
  local e
  for e in ${(f)"$(print -l ~/.vscode/extensions/*(N:t) | grep -E -- '-[0-9]+\.[0-9]+' | sort -rV)"}; do
    id=${e%%-[0-9]*.[0-9]*}
    (( ${seen[(Ie)$id]} )) && rows+=("likely${t}check$t$HOME/.vscode/extensions/$e$t$e${t}older copy of a VS Code extension$t$HOME/.vscode/extensions/$e${t}not needed${t}0")
    seen+=($id)
  done

  # Projects idle 60+ days, and what can be rebuilt in them
  local g repo days changes unpushed stashes part has f
  for g in ~/dev/*/.git(N) ~/dev/*/*/.git(N); do
    repo=${g:h}
    [[ -L $repo ]] && continue
    _freeup_protected $repo && continue
    days=$(_freeup_idle_days $repo)
    (( days >= 60 )) || continue
    name=${repo:t}
    changes=$(git -C $repo status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    unpushed=$(git -C $repo log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
    stashes=$(git -C $repo stash list 2>/dev/null | wc -l | tr -d ' ')
    why="idle $days days"
    (( changes )) && why="$why; $changes uncommitted files"
    (( unpushed )) && why="$why; $unpushed commits not pushed"
    (( stashes )) && why="$why; $stashes stashes"
    (( changes + unpushed + stashes )) || why="$why; no unsaved or unpushed work"
    rows+=("idle${t}show$t$repo$t$name$t$why$t$repo${t}git clone${t}0")
    for part in .venv venv .next target; do
      [[ -d $repo/$part && ! -L $repo/$part ]] || continue
      git -C $repo check-ignore -q $repo/$part 2>/dev/null || continue
      has=
      for f in $repo/requirements*.txt(N) $repo/pyproject.toml $repo/uv.lock $repo/Pipfile $repo/package.json $repo/Cargo.toml; do
        [[ -f $f ]] && has=1
      done
      [[ -n $has ]] || continue
      _freeup_in_use $repo/$part && continue
      rows+=("idle${t}rm$t$repo/$part$t$name/$part${t}rebuildable part of an idle project$t$repo/$part${t}reinstall its packages${t}10240")
    done
  done

  (( ${#rows} )) || return 0
  local -A kb_of
  local kb r
  local -a fields
  while IFS=$t read -r kb p; do
    kb_of[$p]=$kb
  done < <(for r in $rows; do print -r -- ${${(ps:\t:)r}[6]}; done | _freeup_measure)
  for r in $rows; do
    fields=("${(@ps:\t:)r}")
    kb=${kb_of[$fields[6]]}
    [[ -n $kb ]] && (( kb >= fields[8] )) && print -r -- "${(pj:\t:)fields[1,5]}$t$kb$t$fields[7]$t$fields[6]"
  done | sort -t $t -k6,6 -rn
}

_freeup_unused_show() {
  if (( ! $# )); then
    print "Nothing looks unused"
    return 0
  fi
  local verdict sum item
  local -a rows f
  for verdict in likely look idle; do
    sum=0
    rows=()
    for item in "$@"; do
      f=("${(@ps:\t:)item}")
      [[ $f[1] == $verdict ]] || continue
      [[ $f[2] == show && $verdict == idle ]] || (( sum += f[6] ))
      rows+=("$(printf '  %8s  \e[1m%s\e[0m' "$(_freeup_size $f[6])" "$f[4]")" "$(printf '            \e[90m%s\e[0m' "$f[5]")")
    done
    (( ${#rows} )) || continue
    print
    case $verdict in
      likely) print $'\e[1m'"Likely unused: $(_freeup_size $sum)"$'\e[0m' ;;
      look) print $'\e[1m'"Worth a look (one sign only, check first): $(_freeup_size $sum)"$'\e[0m' ;;
      idle) print $'\e[1m'"Idle projects ($(_freeup_size $sum) can be rebuilt; projects themselves are never removed)"$'\e[0m' ;;
    esac
    print -l -- $rows
  done
  print
}

_freeup_unused_clean() {
  local -a items=("$@") rows picked f
  local i mark how answer
  for (( i = 1; i <= $#items; i++ )); do
    f=("${(@ps:\t:)items[i]}")
    [[ $f[2] == show ]] && continue
    mark='      '
    [[ $f[1] == look ]] && mark='CHECK '
    rows+=("$i"$'\t'"$(printf '%8s  %s %s  (%s)' "$(_freeup_size $f[6])" "$mark" "$f[4]" "$f[5]")")
  done
  if (( ! ${#rows} )); then
    print "Nothing here can be removed by freeup"
    return 0
  fi
  # No pick-all key on purpose: these are guesses
  picked=(${(f)"$(print -l -- $rows | fzf --multi --delimiter='\t' --with-nth='2..' --no-sort --layout=reverse \
    --header='Tab: pick · Enter: continue (asks before removing) · Esc: cancel · CHECK = only one sign' | cut -f1)"})
  if (( ! ${#picked} )); then
    print "Nothing picked, nothing removed"
    return 0
  fi
  for i in $picked; do
    if [[ ${${(ps:\t:)items[i]}[2]} == check ]]; then
      _freeup_pick_check_dir || return 1
      break
    fi
  done
  print "You picked:"
  for i in $picked; do
    f=("${(@ps:\t:)items[i]}")
    case $f[2] in
      check) how="to $(_short_path $(_freeup_check_dir)) for you to check" ;;
      rm) how="to the Trash" ;;
      *) how="uninstalled with Homebrew" ;;
    esac
    print "  $f[4] ($(_freeup_size $f[6])): $how. To get it back: $f[7]"
  done
  read -r "answer?Remove these ${#picked}? [y/N] "
  if [[ $answer != [yY]* ]]; then
    print "Nothing removed"
    return 0
  fi

  _freeup_load_open_files
  local apps_dir=${FREEUP_APPS:-/Applications} failed=0 brewed= checked= trashed= parent ok kind
  for i in $picked; do
    f=("${(@ps:\t:)items[i]}")
    case $f[2] in
      brew|cask)
        if _freeup_in_use $f[8]; then
          print "skipped (in use): $f[4]"
          continue
        fi
        kind=--formula
        [[ $f[2] == cask ]] && kind=--cask
        # No --force or --ignore-dependencies: Homebrew refuses if something needs it
        brew uninstall $kind $f[3] && brewed=1 ;;
      check|rm)
        if _freeup_in_use $f[3]; then
          print "skipped (in use): $f[4]"
          continue
        fi
        # Apps, launch agents and VS Code extensions sit outside freeup's usual folders
        if ! _freeup_allowed $f[3]; then
          parent=${f[3]:h}
          ok=
          if [[ -e $f[3] && ! -L $f[3] ]] && ! _freeup_protected $f[3]; then
            [[ $f[3] == *.app && ( $parent == $apps_dir || $parent == $apps_dir/* || $parent == ~/Applications ) ]] && ok=1
            [[ $parent == ~/Library/LaunchAgents || $parent == ~/.vscode/extensions ]] && ok=1
          fi
          if [[ -z $ok ]]; then
            print "skipped (moved or protected): $f[4]"
            continue
          fi
        fi
        if [[ $f[2] == rm ]]; then
          /usr/bin/trash $f[3] && trashed=1
        else
          _freeup_to_check $f[3] && checked=1
        fi ;;
    esac
    if (( $? == 0 )); then
      print "✓ $f[4]"
    else
      print -u2 "✗ $f[4] wasn't moved (an app owned by the system: move it in Finder)"
      failed=1
    fi
  done
  print "$(_freeup_size $(_freeup_free_kb)) free now."
  if [[ -n $checked ]]; then
    print "Not sure those are safe to delete, so they're in $(_short_path $(_freeup_check_dir))."
    print "Look through that folder and delete what you don't need yourself: the space frees up only then."
    open $(_freeup_check_dir) 2>/dev/null
  fi
  [[ -n $trashed ]] && print "Some of it is in the Trash, so that space isn't free yet. Look over the Trash, then empty it."
  return $failed
}

_freeup_completion() {
  _arguments -s \
    '(-c --clean)'{-c,--clean}'[pick what to remove (asks first)]' \
    '(-u --unused -d --db)'{-u,--unused}'[apps, tools and projects you may have forgotten]' \
    '*'{-k,--keep}'[never suggest this one again]:name: ' \
    '(-d --db -u --unused)'{-d,--db}'[leftover Postgres databases]' \
    '(-h --help)'{-h,--help}'[show help]'
}
