typeset -g _PRS_SRC=${${(%):-%x}:A}

prs() {
  local -a o_authored o_review o_help
  zparseopts -D -F -- a=o_authored -authored=o_authored r=o_review -review=o_review h=o_help -help=o_help || return 1
  if (( ${#o_help} )); then
    print -r -- "prs        open PRs that involve you (authored, assigned, mentioned, commented)
           plus PRs waiting for your review: same as github.com/pulls/involves
prs -a     only ones you authored        prs -r     only review requests
In the list: Enter open in a worktree (wt -p) · Ctrl+O check out in $(_short_path $DEV_REPOS)/<repo>
             Ctrl+B open in browser · Ctrl+D lumen diff · Tab switches to j/k, / back to typing
Each row: CI status, the PR author; [review] = your review is requested
CI: ✓ passed  ✗ failed  ⏳ running  · none
Right pane: title, repo, author, branch, review state, size, labels, CI checks, description
            (Shift+↑/↓ scrolls it)"
    return 0
  fi

  local query='query($involves:String!,$review:String!){
    viewer{login}
    involves: search(query:$involves,type:ISSUE,first:100){nodes{...pr}}
    review: search(query:$review,type:ISSUE,first:50){nodes{...pr}}}
  fragment pr on PullRequest{number title url body isDraft createdAt updatedAt author{login}
    repository{nameWithOwner name} headRefName baseRefName
    additions deletions changedFiles reviewDecision labels(first:10){nodes{name}}
    commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:100){nodes{__typename
      ... on CheckRun{name status conclusion detailsUrl}
      ... on StatusContext{context state targetUrl}}}}}}}}'

  # One object per PR, newest first: who (mine/review/involved), ci (overall) and every check
  local jq_prs='
    def bucket: if .__typename == "CheckRun" then
          (if .status != "COMPLETED" then "pending"
           elif .conclusion == "SUCCESS" then "pass"
           elif (.conclusion | IN("SKIPPED", "NEUTRAL")) then "skipping"
           elif .conclusion == "CANCELLED" then "cancel"
           else "fail" end)
        else
          (if .state == "SUCCESS" then "pass"
           elif (.state | IN("PENDING", "EXPECTED")) then "pending"
           else "fail" end)
        end;
    .data.viewer.login as $me
    | ([.data.review.nodes[].url]) as $asked
    | [(.data.involves.nodes + .data.review.nodes)[] | select(.url)]
    | unique_by(.url) | sort_by(.updatedAt) | reverse
    | map(. + {
        who: (if .author.login == $me then "mine" elif (.url | IN($asked[])) then "review" else "involved" end),
        ci: (.commits.nodes[0].commit.statusCheckRollup.state // "NONE"),
        checks: ([(.commits.nodes[0].commit.statusCheckRollup.contexts.nodes // [])[]
            | {b: bucket, name: ((.name // .context // "?") | sub("^ci/neeto-ci/"; "")),
               link: (.detailsUrl // .targetUrl // "")}]
          | sort_by({fail: 0, pending: 1, cancel: 2, skipping: 3, pass: 4}[.b], .name))
      } | del(.commits))
    | map(select($filter == "" or $filter == .who))'

  # One row per PR, in the same order as the JSON, so fzf's {n} indexes it
  local jq_rows='
    def mark: if . == "SUCCESS" then "\u001b[32m✓\u001b[0m"
        elif . == "FAILURE" or . == "ERROR" then "\u001b[31m✗\u001b[0m"
        elif . == "PENDING" or . == "EXPECTED" then "\u001b[33m⏳\u001b[0m"
        else "\u001b[90m·\u001b[0m" end;
    .[] | "\(.ci | mark) \u001b[36m\((.author.login // "ghost") | . + "                " | .[0:16])\u001b[0m  \(if .who == "review" then "\u001b[33m[review]\u001b[0m " else "" end)\(.repository.name | sub("^neeto-"; ""))#\(.number)  \(if .isDraft then "\u001b[90m[draft]\u001b[0m " else "" end)\(.title)\t\(.repository.nameWithOwner)\t\(.number)\t\(.url)\t\(.repository.name)"'

  local filter=''
  (( ${#o_authored} )) && filter=mine
  (( ${#o_review} )) && filter=review

  print -u2 "Fetching PRs…"
  local data=$(mktemp -t prs)
  if ! gh api graphql \
      -f involves='is:open is:pr involves:@me archived:false sort:updated-desc' \
      -f review='is:open is:pr review-requested:@me archived:false sort:updated-desc' \
      -f query=$query 2>/dev/null | jq --arg filter "$filter" $jq_prs >$data || [[ ! -s $data ]]; then
    rm -f $data
    print -u2 "prs: couldn't fetch PRs (is gh logged in? try: gh auth status)"
    return 1
  fi
  local -a rows=("${(@f)$(jq -r $jq_rows $data)}")
  rows=(${rows:#})
  if (( ! ${#rows} )); then
    rm -f $data
    print "prs: no matching open PRs"
    return 0
  fi

  local -a pick=("${(@f)$(printf '%s\n' $rows | fzf --ansi --height=90% --layout=reverse --border --with-shell='/bin/bash -c' \
    --delimiter='\t' --with-nth=1 --prompt='pr> ' \
    --header=$'Enter worktree     Ctrl+O check out\nCtrl+B browser     Ctrl+D lumen diff\nTab j/k mode       Shift+↑↓ scroll details' \
    --bind='ctrl-b:execute-silent(open {4})' \
    --preview="zsh -fc 'source $_PRS_SRC; _prs_preview \"\$1\" \"\$2\"' _ $data {n}" \
    --preview-window='right,55%,wrap,border-left' \
    --bind='shift-up:preview-up,shift-down:preview-down' \
    --expect=ctrl-d,ctrl-o \
    --bind='start:unbind(j,k,/)' \
    --bind='tab:rebind(j,k,/)+change-prompt(j/k> )' \
    --bind='/:unbind(j,k,/)+change-prompt(pr> )' \
    --bind='j:down,k:up')}")
  rm -f $data
  # --expect: line 1 is the key pressed (empty for Enter), line 2 the chosen row
  [[ -n $pick[2] ]] || return 0
  local key=$pick[1]
  local -a f=("${(@ps:\t:)pick[2]}")
  local dir=$DEV_REPOS/$f[5]

  if [[ $key == ctrl-d ]]; then
    [[ -d $dir/.git ]] && cd $dir
    lumen diff --pr $f[4]
    return
  fi
  if [[ $key != ctrl-o ]]; then
    wt -p $f[4]
    return
  fi
  if [[ ! -d $dir/.git ]]; then
    print -u2 "prs: $f[5] isn't cloned in $(_short_path $DEV_REPOS); opening it in the browser"
    open $f[4]
    return 0
  fi
  cd $dir
  gh pr checkout $f[3]
}

# Details pane: the PR at index $2 (0-based) in the JSON file $1 that prs fetched
_prs_preview() {
  local file=$1 index=$2 pr key value
  local b=$'\e[1m' d=$'\e[90m' c=$'\e[36m' n=$'\e[0m'
  pr=$(jq -c ".[$index]" $file)

  print -r -- "$b$(jq -r .title <<<$pr)$n"
  print -r -- "$c$(jq -r '"\(.repository.nameWithOwner)#\(.number)\(if .isDraft then "  [draft]" else "" end)"' <<<$pr)$n"
  print
  jq -r '
    def ago: (now - fromdateiso8601) / 86400 | floor
      | if . == 0 then "today" elif . == 1 then "1 day ago" else "\(.) days ago" end;
    "Author\t\(.author.login // "ghost")",
    "Branch\t\(.headRefName) → \(.baseRefName)",
    "Review\t\(.reviewDecision // "none" | ascii_downcase | gsub("_"; " "))",
    "Size\t+\(.additions) −\(.deletions) in \(.changedFiles) file\(if .changedFiles == 1 then "" else "s" end)",
    "Opened\t\(.createdAt | ago) · updated \(.updatedAt | ago)",
    (if (.labels.nodes | length) > 0 then "Labels\t\(.labels.nodes | map(.name) | join(", "))" else empty end),
    "URL\t\(.url)"' <<<$pr | while IFS=$'\t' read -r key value; do
      printf '%s%-9s%s %s\n' $d "$key" $n "$value"
    done

  print
  print -r -- "${b}CI checks$n"
  jq -r '.checks[] | [.b, .name, .link] | @tsv' <<<$pr | _prs_checks
  print -r -- "${d}Click a check name to open its job$n"

  print
  print -r -- "${b}Description$n"
  local body=$(jq -r '.body // "" | gsub("<!--(.|\n)*?-->"; "") | gsub("\r"; "")' <<<$pr)
  if [[ -z ${body//[[:space:]]/} ]]; then
    print -r -- "${d}(no description)$n"
  else
    print -r -- $body | bat -l md --style=plain --color=always --paging=never 2>/dev/null || print -r -- $body
  fi
}

# CI check rows from stdin (bucket<TAB>name<TAB>link, already sorted); each name links to its job
_prs_checks() {
  local -a rows
  local line bucket name link width=0
  while IFS= read -r line; do
    [[ -n $line ]] && rows+=($line)
  done
  if (( ! ${#rows} )); then
    print "No CI checks on this PR"
    return 0
  fi
  for line in $rows; do
    name=${${(ps:\t:)line}[2]}
    (( ${#name} > width )) && width=${#name}
  done
  for line in $rows; do
    IFS=$'\t' read -r bucket name link <<<$line
    case $bucket in
      fail) printf '\e[31m✗ ' ;;
      pending) printf '\e[33m⏳' ;;
      pass) printf '\e[32m✓ ' ;;
      *) printf '\e[90m· ' ;;
    esac
    printf '\e[0m'
    if [[ -n $link ]]; then
      printf ' \e]8;;%s\e\\%s\e]8;;\e\\\n' "$link" "$name"
    else
      printf " %-${width}s\n" "$name"
    fi
  done
}

_prs_completion() {
  _arguments -s \
    '(-a --authored -r --review)'{-a,--authored}'[only PRs you authored]' \
    '(-r --review -a --authored)'{-r,--review}'[only PRs waiting for your review]' \
    '(-h --help)'{-h,--help}'[show help]'
}
