typeset -g _GHN_SRC=${${(%):-%x}:A}
typeset -g GHN_CACHE=${GHN_CACHE:-$HOME/.cache/ghn}

ghn() {
  local -a o_all o_help
  zparseopts -D -F -- a=o_all -all=o_all h=o_help -help=o_help || return 1
  if (( ${#o_help} )); then
    print -r -- "ghn       unread notifications        ghn -a   include read ones (shown dimmed)
Keys:  j/k move · Space select · Ctrl+A select all · Ctrl+R mark read · Ctrl+X mark done
       Enter open the exact comment or event in the browser (and mark read) · / search, Esc back · q or Esc quit
The pane on the right shows the activity the notification is about (the comment that
mentioned you, the review request, the assignment, the merge…) and what else is new since you
last read it (fetched in the background, so moving through the list is instant)."
    return 0
  fi

  mkdir -p $GHN_CACHE
  local data=$GHN_CACHE/notifications.json all=false
  (( ${#o_all} )) && all=true

  print -u2 "Fetching notifications…"
  _ghn_rows $data $all >$GHN_CACHE/rows.txt || return 1
  if [[ ! -s $GHN_CACHE/rows.txt ]]; then
    print "ghn: no unread notifications (ghn -a shows read ones too)"
    return 0
  fi
  ( _ghn_prefetch $data ) >/dev/null 2>&1 &!

  local lib="zsh -fc 'source $_GHN_SRC;"
  local reload="reload($lib _ghn_rows $data $all' 2>/dev/null)"
  local normal='rebind(j,k,space,q)+change-prompt(ghn> )'
  fzf --ansi --multi --height=90% --layout=reverse --border --with-shell='/bin/bash -c' \
    --delimiter='\t' --with-nth=1 --prompt='ghn> ' --no-sort \
    --header=$'j/k move     Space select   Ctrl+A all\nEnter open   Ctrl+R read    Ctrl+X done\n/ search     Esc back       q quit' \
    --preview="$lib _ghn_preview $data \"\$1\"' _ {2} 2>/dev/null" \
    --preview-window='right,55%,wrap,border-left' \
    --bind='shift-up:preview-up,shift-down:preview-down' \
    --bind='j:down,k:up,space:toggle,q:abort,ctrl-a:toggle-all' \
    --bind='/:unbind(j,k,space,q)+change-prompt(search> )' \
    --bind="esc:transform:[ \"\$FZF_PROMPT\" = 'search> ' ] && echo '$normal' || echo abort" \
    --bind="ctrl-r:execute-silent($lib _ghn_mark read \"\$@\"' _ {+2})+clear-multi+$reload" \
    --bind="ctrl-x:execute-silent($lib _ghn_mark done \"\$@\"' _ {+2})+clear-multi+$reload" \
    --bind="enter:execute-silent(for id in {+2}; do open \"\$($lib _ghn_link $data \"\$1\"' _ \"\$id\")\"; done; $lib _ghn_mark read \"\$@\"' _ {+2})+clear-multi+$reload" \
    --bind='start:rebind(j,k,space,q)' <$GHN_CACHE/rows.txt >/dev/null
  return 0
}

# Fetches notifications into $1 and prints one row each: "label<TAB>id<TAB>browser url". $2=true includes read ones.
_ghn_rows() {
  local data=$1 all=$2 json query states
  [[ -s $GHN_CACHE/me ]] || gh api user --jq .login >$GHN_CACHE/me 2>/dev/null
  json=$(gh api "notifications?all=$all&per_page=50" 2>/dev/null)
  if [[ -z $json ]]; then
    print -u2 "ghn: couldn't fetch notifications (is gh logged in? try: gh auth status)"
    return 1
  fi
  print -r -- $json | _ghn_shape >$data || return 1

  # Open / closed / merged / draft for every PR and issue, in one GraphQL request
  query=$(jq -r '
    [to_entries[] | select(.value.number != "" and (.value.type | IN("PullRequest", "Issue")))
     | (.value.repo | split("/")) as $r
     | "n\(.key): repository(owner: \"\($r[0])\", name: \"\($r[1])\") { issueOrPullRequest(number: \(.value.number)) { __typename ... on PullRequest { state isDraft } ... on Issue { state stateReason } } }"]
    | if length == 0 then "" else "query { " + join(" ") + " }" end' $data)
  if [[ -n $query ]]; then
    states=$(gh api graphql -f query=$query 2>/dev/null)
    if [[ -n $states ]]; then
      print -r -- $states | jq --slurpfile d $data '
        (.data // {}) as $s
        | $d[0] | to_entries | map(.value + {state: (
            ($s["n\(.key)"].issueOrPullRequest // null) as $x
            | if $x == null then ""
              elif $x.isDraft then "draft"
              elif $x.state == "MERGED" then "merged"
              elif $x.state == "CLOSED" and $x.stateReason == "NOT_PLANNED" then "not planned"
              else ($x.state | ascii_downcase) end)})' >$data.tmp 2>/dev/null && mv -f $data.tmp $data
    fi
  fi

  [[ $all == false ]] && jq length $data >$GHN_CACHE/unread_count 2>/dev/null

  jq -r '
    def why: {review_requested: " review", mention: " mention", team_mention: " team",
        comment: " comment", author: " author", assign: " assigned", state_change: " state",
        ci_activity: " ci", subscribed: " watching", manual: " subscribed",
        security_alert: " security", approval_requested: " approval"}[.] // " \(.)";
    def state_col: (. // "") as $st
        | ({open: "\u001b[32m", merged: "\u001b[35m", closed: "\u001b[31m", "not planned": "\u001b[31m", draft: "\u001b[90m"}[$st] // "")
          + ($st + "           " | .[0:11]) + "\u001b[0m";
    def ago: (now - (.updated_at | fromdateiso8601)) as $s
        | if $s < 3600 then "\($s / 60 | floor)m" elif $s < 86400 then "\($s / 3600 | floor)h"
          else "\($s / 86400 | floor)d" end;
    .[] | (if .unread then "" else "\u001b[90m" end) as $dim
    | "\($dim)\(.reason | why | . + "            " | .[0:12])\u001b[0m \(.state | state_col) \u001b[36m\(.repo_name | sub("^neeto-"; ""))\(if .number != "" then "#" + .number else "" end)\u001b[0m\($dim)  \(.title)  \u001b[90m\(ago)\u001b[0m\t\(.id)\t\(.html_url)"' $data
}

# Marks threads read (PATCH) or done (DELETE: removed from the inbox): _ghn_mark read|done ID…
_ghn_mark() {
  local method=PATCH id
  [[ $1 == done ]] && method=DELETE
  for id in "${@:2}"; do
    [[ $id == <-> ]] || continue
    gh api -X $method notifications/threads/$id >/dev/null 2>&1
  done
}

_ghn_details_file() {
  local n=$1 stamp
  stamp=$(jq -r '.updated_at | gsub("[^0-9]"; "")' <<<$n)
  print -r -- $GHN_CACHE/$(jq -r .id <<<$n)-$stamp.v3.json
}

# Details for one notification, cached by id and update time: the PR or issue's state, its
# timeline (last 100 events) and the comment the notification links to, if any
_ghn_fetch() {
  local data=$1 id=$2 n file api latest tmp is_thread=false
  local -a pids
  n=$(jq -c --arg id $id '.[] | select(.id == $id)' $data)
  [[ -n $n ]] || return 1
  file=$(_ghn_details_file $n)
  [[ -s $file ]] && return 0
  mkdir -p $GHN_CACHE
  api=$(jq -r '.api_url // empty' <<<$n)
  latest=$(jq -r '.latest_url // empty' <<<$n)
  tmp=$file.$$
  if [[ -n $api ]]; then
    gh api $api --jq '{state, merged, draft, author: .user.login,
        head: (.head.sha // null), additions, deletions, files: .changed_files,
        opened: {event: "opened", who: (.user.login // ""), at: (.created_at // ""),
                 body: ((.body // "") | .[0:3000]), html: (.html_url // "")}}' >$tmp.s 2>/dev/null &
    pids+=($!)
  fi
  if [[ $latest =~ '/comments/[0-9]+$' ]]; then
    gh api $latest --jq '{who: .user.login, at: .created_at, body: ((.body // "") | .[0:3000]), url: .html_url}' >$tmp.c 2>/dev/null &
    pids+=($!)
  fi
  # PRs and issues share the issue timeline
  if [[ $api =~ '^(https://api\.github\.com/repos/[^/]+/[^/]+)/(pulls|issues)/([0-9]+)$' ]]; then
    is_thread=true
    gh api "$match[1]/issues/$match[3]/timeline?per_page=100" --jq '
        [.[] | select(.event | IN("subscribed", "unsubscribed", "mentioned") | not) | {
          event,
          html: (.html_url // ""), eid: ((.id // "") | tostring),
          who: (.actor.login // .user.login // .author.name // ""),
          at: (.created_at // .submitted_at // .committer.date // ""),
          body: ((.body // "") | .[0:3000]),
          state: (.state // ""),
          message: ((.message // "") | split("\n")[0]),
          label: (.label.name // ""),
          assignee: (.assignee.login // ""),
          reviewer: (.requested_reviewer.login // .requested_team.name // ""),
          ref: (if .source.issue then "\(.source.issue.repository.name // "")#\(.source.issue.number) \(.source.issue.title // "")" else "" end),
          commit: ((.commit_id // "") | .[0:7]),
          rename: (.rename.to // "")
        }]' >$tmp.t 2>/dev/null &
    pids+=($!)
  fi
  (( ${#pids} )) && wait $pids
  local subject='{}' comment='{}' timeline='[]'
  [[ -s $tmp.s ]] && subject=$(<$tmp.s)
  [[ -s $tmp.c ]] && comment=$(<$tmp.c)
  [[ -s $tmp.t ]] && timeline=$(<$tmp.t)
  rm -f $tmp.s $tmp.c $tmp.t
  jq -n --argjson s "$subject" --argjson t "$timeline" --argjson c "$comment" --argjson thread $is_thread \
    '{subject: ($s | del(.opened)),
      timeline: ((if $thread and ($s.opened.at // "") != "" then [$s.opened] else [] end) + $t),
      comment: $c}' >$file.tmp 2>/dev/null && mv -f $file.tmp $file
}

_ghn_prefetch() {
  local data=$1 id i=0
  for id in ${(f)"$(jq -r '.[].id' $data)"}; do
    _ghn_fetch $data $id &
    (( ++i % 6 == 0 )) && wait
  done
  wait
}

_ghn_preview() {
  local data=$1 id=$2 n file
  local b=$'\e[1m' d=$'\e[90m' c=$'\e[36m' y=$'\e[33m' r=$'\e[0m'
  n=$(jq -c --arg id $id '.[] | select(.id == $id)' $data)
  [[ -n $n ]] || return 0

  print -r -- "$b$(jq -r .title <<<$n)$r"
  print -r -- "$c$(jq -r '"\(.repo)\(if .number != "" then "#" + .number else "" end) · \(.type)"' <<<$n)$r"
  print -r -- "$d$(jq -r '"Why: \(.reason | gsub("_"; " ")) · \(if .unread then "unread" else "read" end) · \(.updated_at | sub("T"; " ") | sub("Z"; " UTC"))"' <<<$n)$r"
  print

  _ghn_fetch $data $id
  file=$(_ghn_details_file $n)
  if [[ ! -s $file ]]; then
    print -r -- "$d(couldn't load details)$r"
    return 0
  fi
  jq -r '.subject | select(.state != null)
      | "State: \(if .merged then "merged" elif .draft then "draft" else .state end)\(if .author then " · by " + .author else "" end)"' $file

  local -a result=("${(@f)$(_ghn_analyze $data $id)}") trigger f
  local line body tab=$'\t'
  print
  print -r -- "${b}Why you got this$r"
  line=${(M)result:#TRIGGER${tab}*}
  trigger=("${(@ps:\t:)line}")
  if [[ -n $trigger[3] ]]; then
    printf '%s%-4s%s %s%s%s %s%s%s\n' $d "$trigger[2]" $r $c "$trigger[3]" $r $y "$trigger[4]" $r
    line=${(M)result:#BODY${tab}*}
    if [[ -n $line ]]; then
      # Bot comments are often HTML: keep line breaks, drop the tags
      body=$(jq -r '
        gsub("<!--(.|\n)*?-->"; "") | gsub("<br\\s*/?>"; "\n") | gsub("</t[dh]>"; "   ") | gsub("</tr>"; "\n")
        | gsub("</?(div|p|b|strong|i|em|span|a|img|table|tr|td|th|thead|tbody|details|summary|sub|sup|h[1-6])[^>]*>"; "")' <<<${line#BODY${tab}})
      print -r -- $body | bat -l md --style=plain --color=always --paging=never 2>/dev/null || print -r -- $body
    elif [[ -n $trigger[5] ]]; then
      print -r -- $trigger[5]
    fi
  else
    print -r -- "$d(couldn't find the exact event: see it on GitHub with Enter)$r"
  fi

  local -a new=(${(M)result:#NEW${tab}*})
  if (( ${#new} )); then
    print
    print -r -- "${b}Also new since you last read$r"
    for line in $new; do
      f=("${(@ps:\t:)line}")
      printf '%s%-4s%s %s%s%s %s%s%s %s\n' $d "$f[2]" $r $c "$f[3]" $r $y "$f[4]" $r "$f[5]"
    done
  fi
}

# The activity a notification is about, as tab-separated lines for the pane and Enter:
#   TRIGGER <age> <who> <what> <short text> · BODY <json text> · LINK <exact url> · NEW <age> <who> <what> <text>
_ghn_analyze() {
  local data=$1 id=$2 n file me
  n=$(jq -c --arg id $id '.[] | select(.id == $id)' $data)
  [[ -n $n ]] || return 1
  _ghn_fetch $data $id
  file=$(_ghn_details_file $n)
  if [[ ! -s $file ]]; then
    print -r -- "LINK"$'\t'"$(jq -r .html_url <<<$n)"
    return 0
  fi
  [[ -s $GHN_CACHE/me ]] && me=$(<$GHN_CACHE/me)
  jq -r --argjson n "$n" --arg me "$me" '
    def ts: if (. // "") == "" then 0 else (sub("[.][0-9]+"; "") | fromdateiso8601) end;
    def ago: (now - (. | ts)) as $s
        | if $s < 3600 then "\($s / 60 | floor)m" elif $s < 86400 then "\($s / 3600 | floor)h"
          else "\($s / 86400 | floor)d" end;
    def short: (if .event | IN("commented", "opened") then .body
        elif .event == "reviewed" then ((.state | ascii_downcase | gsub("_"; " ")) + (if .body != "" then ": " + .body else "" end))
        elif .event == "committed" then .message
        elif .event | IN("labeled", "unlabeled") then .label
        elif .event | IN("assigned", "unassigned") then (if .assignee == $me then "you" else .assignee end)
        elif .event | IN("review_requested", "review_request_removed") then (if .reviewer == $me then "you" else .reviewer end)
        elif .event == "cross-referenced" then .ref
        elif .event == "referenced" then (if .commit != "" then "in commit " + .commit else "" end)
        elif .event == "renamed" then .rename
        else "" end)
        | gsub("<!--[^>]*-->"; "") | gsub("<[^>]+>"; " ") | gsub("[[:space:]]+"; " ") | .[0:160];
    ($n.updated_at | ts) as $upd
    | ($n.last_read_at | ts) as $read
    | (.timeline // []) as $t
    | [$t[] | select((.at | ts) <= $upd + 120)] as $before
    | (if (.comment.body // "") != "" then (.comment + {event: "commented"})
       elif $n.reason | IN("mention", "team_mention") then
         ([$before[] | select(.body | test("@" + $me + "([^A-Za-z0-9-]|$)"; "i"))] | last)
       elif $n.reason == "review_requested" then
         ([$before[] | select(.event == "review_requested" and .reviewer == $me)] | last)
       elif $n.reason == "assign" then
         ([$before[] | select(.event == "assigned" and .assignee == $me)] | last)
       elif $n.reason == "state_change" then
         ([$before[] | select(.event | IN("closed", "reopened", "merged"))] | last)
       else ($before | last) end) as $trigger
    | (if $trigger == null then "TRIGGER\t\t\t\t" else
        "TRIGGER\t\($trigger.at | ago)\t\($trigger.who)\t\($trigger.event | gsub("_"; " "))\t\($trigger | short)" end),
      (if $trigger != null and ($trigger.body // "") != "" then "BODY\t" + ($trigger.body | @json) else empty end),
      ("LINK\t" + (if $trigger == null then $n.html_url
          elif ($trigger.url // "") != "" then $trigger.url
          elif ($trigger.html // "") != "" then $trigger.html
          elif ($trigger.eid // "") != "" then "\($n.html_url)#event-\($trigger.eid)"
          else $n.html_url end)),
      ([$t[] | select((.at | ts) > $read and (.at | ts) <= $upd + 120)
             | select($trigger == null or .at != $trigger.at or .who != $trigger.who)]
       | reverse | .[0:10][] | "NEW\t\(.at | ago)\t\(.who)\t\(.event | gsub("_"; " "))\t\(short)")
    ' $file 2>/dev/null
}

# Enter: the exact comment, review or event a notification is about (else the PR or issue page)
_ghn_link() {
  local data=$1 id=$2 link tab=$'\t'
  link=${(M)${(f)"$(_ghn_analyze $data $id)"}:#LINK${tab}*}
  link=${link#LINK${tab}}
  [[ -n $link ]] || link=$(jq -r --arg id $id '.[] | select(.id == $id) | .html_url' $data)
  print -r -- $link
}

# The notifications API list (stdin) → ghn's rows (ghwatch uses this too)
_ghn_shape() {
  jq 'map({
      id, reason, unread, updated_at, last_read_at,
      type: .subject.type, title: .subject.title,
      api_url: .subject.url, latest_url: .subject.latest_comment_url,
      repo: .repository.full_name, repo_name: .repository.name,
      number: ((.subject.url // "") | capture("/(?<n>[0-9]+)$").n // ""),
      html_url: (if .subject.url == null then "https://github.com/\(.repository.full_name)/actions"
          else (.subject.url | sub("api.github.com/repos"; "github.com") | sub("/pulls/"; "/pull/")
                | sub("/commits/"; "/commit/") | sub("/releases/[0-9]+$"; "/releases")) end)
    })'
}

_ghn_completion() {
  _arguments -s \
    '(-a --all)'{-a,--all}'[include read notifications (dimmed)]' \
    '(-h --help)'{-h,--help}'[show help]'
}
