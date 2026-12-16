typeset -g _GHWATCH_INIT=${${(%):-%x}:A:h}/init.zsh
typeset -g GHWATCH_SETTINGS=${GHWATCH_SETTINGS:-$HOME/.config/ghwatch/settings.json}

ghwatch() {
  [[ $1 == (install|uninstall|log|settings|set|help) ]] && 1=--$1
  case $1 in
    -h|--help) _ghwatch_help ;;
    --install) _ghwatch_install ;;
    --uninstall)
      launchctl bootout gui/$(id -u)/local.ghwatch 2>/dev/null
      rm -f ~/Library/LaunchAgents/local.ghwatch.plist
      print "ghwatch stopped" ;;
    --log) _ghwatch_log $2 ;;
    --settings) _ghwatch_show_settings ;;
    --set) shift; _ghwatch_set "$@" ;;
    '') _ghwatch_check ;;
    *) print -u2 "ghwatch: unknown argument '$1' (ghwatch -h)"; return 1 ;;
  esac
}

_ghwatch_help() {
  print -r -- "ghwatch                    check GitHub notifications once and alert on new ones
ghwatch install            run that check every minute (launchd job local.ghwatch); uninstall stops it
ghwatch log [N]            the last N alerts (default 20); log away / log reminder: what those alerts covered
ghwatch settings           show the settings; ghwatch set key=value … changes them
Alerts when someone else (bots included):
  @-mentions you          in a comment, review or issue/PR description (\"@ Mentioned\")
  reviews your PR         \"✅ Approved\", \"🔁 Changes requested\" or \"💬 Reviewed\"
  requests your review    \"👀 Review requested\", with the PR's size
Assignments and other activity never alert (they show in ghn). Outside active time (hours, days)
alerts are held and shown as one alert when it starts again; when it ends, one alert lists what's
still unread from today. Settings: $(_short_path $GHWATCH_SETTINGS). The first run only remembers
what's there; more than 5 new alerts at once become one \"N more\" alert.
Commands work with or without dashes (ghwatch log 5, ghwatch --log 5)."
}

_ghwatch_check() {
  local cache=$GHN_CACHE etag reply body
  mkdir -p $cache
  _ghwatch_settings
  _ghwatch_quiet || _ghwatch_release
  _ghwatch_reminder

  # ETag check: GitHub answers 304 when nothing changed, which doesn't count against the rate limit
  [[ -s $cache/watch.etag ]] && etag=$(<$cache/watch.etag)
  reply=$(gh api -i "notifications?per_page=50" -H "If-None-Match: $etag" 2>/dev/null)
  [[ $reply =~ '^HTTP/[^ ]+ 304' ]] && return 0
  [[ $reply =~ '^HTTP/[^ ]+ 200' ]] || return 1
  if [[ $reply == *$'\r\n\r\n'* ]]; then
    body=${reply#*$'\r\n\r\n'}
  else
    body=${reply#*$'\n\n'}
  fi

  local data=$cache/watch.json
  print -r -- $body | _ghn_shape >$data.tmp || return 1
  mv -f $data.tmp $data
  [[ $reply =~ $'[Ee][Tt][Aa][Gg]: *([^\r\n]+)' ]] && print -r -- $match[1] >$cache/watch.etag
  [[ -s $cache/me ]] || gh api user --jq .login >$cache/me 2>/dev/null
  jq length $data >$cache/unread_count
  _ghwatch_sync $data

  # One alert per notification update; only activity since the thread's last alert counts
  local alerted=$cache/alerted first_run=0 sent=0 key id since
  [[ -f $alerted ]] || first_run=1
  touch $alerted
  for key in ${(f)"$(jq -r '.[] | "\(.id)@\(.updated_at)"' $data)"}; do
    grep -qxF -- $key $alerted && continue
    id=${key%%@*}
    since=$(grep -E "^$id@" $alerted | tail -1)
    since=${since#*@}
    print -r -- $key >>$alerted
    (( first_run )) && continue
    if (( sent >= 5 )); then
      (( ++sent ))
      continue
    fi
    _ghwatch_alert $data $id "$since" && (( ++sent ))
  done
  if (( sent > 5 )); then
    _ghwatch_deliver "$(jq -nc --arg n $(( sent - 5 )) '{thread: "ghwatch-more",
      title: "🔔 \($n) more GitHub notifications", subtitle: "", message: "Run ghn to go through them",
      url: "https://github.com/notifications"}')"
  fi
  tail -n 500 $alerted >$alerted.tmp && mv -f $alerted.tmp $alerted
  if [[ -f $cache/history.jsonl ]]; then
    tail -n 500 $cache/history.jsonl >$cache/history.tmp && mv -f $cache/history.tmp $cache/history.jsonl
  fi
  return 0
}

# Alerts for one thread, or returns 1. Activity by someone else since you last read it (or since
# its last alert), in this order: a mention (quoted "> " lines don't count), a review of your own
# PR, a request for your review
_ghwatch_alert() {
  local data=$1 id=$2 since=$3 n file me hit
  n=$(jq -c --arg id $id '.[] | select(.id == $id)' $data)
  [[ -n $n ]] || return 1
  _ghn_fetch $data $id
  file=$(_ghn_details_file $n)
  [[ -s $file && -s $GHN_CACHE/me ]] || return 1
  me=$(<$GHN_CACHE/me)

  hit=$(jq -r --argjson n "$n" --arg me "$me" --arg since "$since" \
      --arg requests $_gw_review_requests --arg mine $_gw_reviews_on_my_prs '
    def ts: if (. // "") == "" then 0 else (sub("[.][0-9]+"; "") | fromdateiso8601) end;
    def own: (.body // "") | split("\n") | map(select(test("^[[:space:]]*>") | not)) | join("\n");
    def clean: gsub("<!--[^>]*-->"; "") | gsub("<[^>]+>"; " ") | gsub("[[:space:]]+"; " ") | ltrimstr(" ");
    def link: if (.url // "") != "" then .url elif (.html // "") != "" then .html
        elif (.eid // "") != "" then "\($n.html_url)#event-\(.eid)" else $n.html_url end;
    (.subject.author // "") as $author
    | ($n.updated_at | ts) as $upd
    | ([($n.last_read_at | ts), ($since | ts)] | max) as $from
    | [(.timeline // [])[], (if (.comment.body // "") != "" then (.comment + {event: "commented"}) else empty end)]
    | unique_by((.at // "") + (.who // ""))
    | map(select((.at | ts) > $from and (.at | ts) <= $upd + 120 and .who != $me))
    | (map(select(own | test("@" + $me + "([^A-Za-z0-9-]|$)"; "i"))) | last) as $m
    | (if $mine != "true" or $author != $me then null
       else map(select(.event == "reviewed")) | last end) as $v
    | (if $requests != "true" then null
       else map(select(.event == "review_requested" and .reviewer == $me)) | last end) as $r
    | if $m != null then [$m.who, "mention", ($m | own | clean | .[0:420]), ($m | link), ""]
      elif $v != null then [$v.who, "myreview", ($v | own | clean | .[0:420]), ($v | link), ($v.state | ascii_downcase)]
      elif $r != null then [$r.who, "review", "", ($r | link), ""]
      else empty end
    | @tsv' $file 2>/dev/null)
  [[ -n $hit ]] || return 1
  local -a f=("${(@ps:\t:)hit}")
  local who=$f[1] kind=$f[2] text=$f[3] url=$f[4] state=$f[5]

  local repo where item title message size
  repo=$(jq -r '.repo_name | sub("^neeto-"; "")' <<<$n)
  where=$(jq -r '"\(.repo_name | sub("^neeto-"; ""))\(if .number != "" then "#" + .number else "" end)"' <<<$n)
  item=$(jq -r '"\(if .number != "" then "#" + .number + " " else "" end)\(.title)" | .[0:80]' <<<$n)
  title="@ Mentioned"
  message="$who: $text"
  case $kind in
    review)
      title="👀 Review requested"
      size=$(jq -r '.subject | select(.additions != null)
          | " · +\(.additions) −\(.deletions), \(.files) file\(if .files == 1 then "" else "s" end)"' $file)
      message="$who requested your review$size" ;;
    myreview)
      case $state in
        approved) title="✅ Approved"; message="$who approved your PR" ;;
        changes_requested) title="🔁 Changes requested"; message="$who requested changes" ;;
        *) title="💬 Reviewed"; message="$who reviewed your PR" ;;
      esac
      [[ -n $text ]] && message="$who: $text" ;;
  esac
  local held=false payload
  _ghwatch_quiet && held=true
  payload=$(jq -nc --arg thread "$id" --arg kind "$kind" --arg title "$title" --arg where "$where" \
      --arg msg "${message[1,400]}" --arg who "$who" --arg text "$text" --arg url "$url" \
      --argjson n "$n" --arg repo "$repo" --arg item "$item" --argjson held $held \
    '{thread: $thread, kind: $kind, title: "\($title) · \($repo)", subtitle: $item, where: $where, kind_title: $title,
      message: $msg, who: $who, text: $text, url: $url, repo: $n.repo, number: $n.number, held: $held}')
  [[ $held == false ]] && _ghwatch_deliver $payload
  jq -c '. + {at: (now | todate)}' <<<$payload >>$GHN_CACHE/history.jsonl
  [[ $held == true ]] && print -r -- $payload >>$GHN_CACHE/held.jsonl
  return 0
}

# Settings into _gw_* globals; missing keys get defaults
_ghwatch_settings() {
  local json='{}'
  [[ -s $GHWATCH_SETTINGS ]] && json=$(<$GHWATCH_SETTINGS)
  local -a v=("${(@f)$(jq -r 'def opt(k; d): if has(k) and .[k] != null then .[k] else d end;
      opt("hours"; "10:00-19:00"), opt("days"; "Mon-Fri"), opt("quiet_hours"; true), opt("review_requests"; true),
      opt("reviews_on_my_prs"; true), opt("evening_reminder"; true) | tostring' <<<$json 2>/dev/null)}")
  (( ${#v} == 6 )) || v=(10:00-19:00 Mon-Fri true true true true)
  local hours_re='^([0-9]{1,2}):([0-9]{2})-([0-9]{1,2}):([0-9]{2})$'
  [[ $v[1] =~ $hours_re ]] || [[ 10:00-19:00 =~ $hours_re ]]
  typeset -g _gw_start=$(( 10#$match[1] * 60 + 10#$match[2] )) _gw_end=$(( 10#$match[3] * 60 + 10#$match[4] ))
  typeset -g _gw_hours=$(printf '%02d:%s-%02d:%s' $(( 10#$match[1] )) $match[2] $(( 10#$match[3] )) $match[4])
  typeset -g _gw_days_text=$v[2]
  typeset -ga _gw_days=(${(f)"$(_ghwatch_days $v[2])"})
  (( ${#_gw_days} )) || _gw_days=(1 2 3 4 5)
  typeset -g _gw_quiet_hours=$v[3] _gw_review_requests=$v[4] _gw_reviews_on_my_prs=$v[5] _gw_evening_reminder=$v[6]
}

# "Mon-Fri", "Sun-Thu", "Mon,Wed,Fri", "1-5" → ISO weekday numbers (Mon 1 … Sun 7)
_ghwatch_days() {
  local -a names=(mon tue wed thu fri sat sun) out ends nums
  local part e d i
  for part in ${(s:,:)${(L)1// /}}; do
    ends=(${(s:-:)part})
    nums=()
    for e in $ends; do
      if [[ $e == [1-7] ]]; then
        nums+=($e)
      else
        i=${names[(Ie)${e[1,3]}]}
        (( i )) || return 1
        nums+=($i)
      fi
    done
    (( ${#nums} >= 1 && ${#nums} <= 2 )) || return 1
    d=$nums[1]
    out+=($d)
    while (( ${#nums} == 2 && d != nums[2] )); do
      d=$(( d % 7 + 1 ))
      out+=($d)
    done
  done
  (( ${#out} )) || return 1
  print -l ${(onu)out}
}

_ghwatch_now_minutes() {
  local -a t=(${(s: :)$(date '+%H %M')})
  print $(( 10#$t[1] * 60 + 10#$t[2] ))
}

_ghwatch_active() {
  (( ${_gw_days[(Ie)$(date +%u)]} )) || return 1
  local now=$(_ghwatch_now_minutes)
  (( now >= _gw_start && now < _gw_end ))
}

_ghwatch_quiet() {
  [[ $_gw_quiet_hours == true ]] || return 1
  ! _ghwatch_active
}

# Groups alerts into "counts" (2 mentions · 1 review request) and "repos" for one summary alert
typeset -g _GHWATCH_DIGEST='def digest: {
    counts: ([group_by(.kind)[] | {k: .[0].kind, n: length}
              | "\(.n) \((if .n == 1 then {mention: "mention", myreview: "review of your PR", review: "review request"}
                      else {mention: "mentions", myreview: "reviews of your PRs", review: "review requests"} end)[.k] // "alerts")"]
             | join(" · ")),
    repos: ([.[] | .where | split("#")[0]] | unique | join(", "))};'

# Active time again: one held alert is shown as it was; several become one alert
_ghwatch_release() {
  local held=$GHN_CACHE/held.jsonl
  [[ -s $held ]] || return 0
  mv -f $held $GHN_CACHE/away.jsonl
  local -a items=("${(@f)$(<$GHN_CACHE/away.jsonl)}")
  if (( ${#items} == 1 )); then
    _ghwatch_deliver $items[1]
    return 0
  fi
  _ghwatch_deliver "$(jq -sc "$_GHWATCH_DIGEST"' digest as $d | {thread: "ghwatch-held",
      title: "🔔 \(length) GitHub alerts while you were away", subtitle: $d.counts,
      message: "\($d.repos) · ghwatch log away", url: "https://github.com/notifications"}' $GHN_CACHE/away.jsonl)"
}

# Once a day, when active time ends: what you were alerted about today that is still unread
_ghwatch_reminder() {
  [[ $_gw_evening_reminder == true ]] || return 0
  (( ${_gw_days[(Ie)$(date +%u)]} )) || return 0
  (( $(_ghwatch_now_minutes) >= (_gw_end < 1439 ? _gw_end : 1439) )) || return 0
  local today=$(date +%Y-%m-%d) stamp=$GHN_CACHE/reminded unread payload
  [[ -s $stamp && $(<$stamp) == $today ]] && return 0
  print $today >$stamp
  [[ -s $GHN_CACHE/history.jsonl ]] || return 0
  unread=$(jq -c '[.[].id]' $GHN_CACHE/watch.json 2>/dev/null)
  jq -c --arg today $today --argjson unread "${unread:-[]}" 'select((.at | fromdate | strflocaltime("%Y-%m-%d")) == $today
      and (.kind | IN("mention", "myreview", "review")) and (.thread | IN($unread[])))' \
    $GHN_CACHE/history.jsonl 2>/dev/null | jq -sc 'unique_by(.thread) | .[]' >$GHN_CACHE/reminder.jsonl
  payload=$(jq -sc 'select(length > 0) | '"$_GHWATCH_DIGEST"' digest as $d
      | {thread: "ghwatch-reminder",
         title: "📝 \(length) GitHub item\(if length == 1 then "" else "s" end) still unread from today",
         subtitle: $d.counts, message: "\($d.repos) · ghwatch log reminder", url: "https://github.com/notifications"}' \
    $GHN_CACHE/reminder.jsonl 2>/dev/null)
  [[ -n $payload ]] && _ghwatch_deliver $payload
  return 0
}

# Threads read elsewhere drop out of the held alerts
_ghwatch_sync() {
  local unread held=$GHN_CACHE/held.jsonl
  unread=$(jq -c '[.[].id]' $1 2>/dev/null)
  [[ -n $unread && -s $held ]] || return 0
  jq -c --argjson u "$unread" 'select(.thread | IN($u[]))' $held >$held.tmp && mv -f $held.tmp $held
}

_ghwatch_deliver() {
  local title sub message
  title=$(jq -r .title <<<$1)
  sub=$(jq -r '.subtitle // ""' <<<$1)
  message=$(jq -r .message <<<$1)
  _notify "$title" "${sub:+$sub — }$message"
}

# ghwatch log [N]: the last N alerts; log away / log reminder: what those summary alerts covered
_ghwatch_log() {
  local n=$1 file=$GHN_CACHE/history.jsonl
  if [[ $n == (away|reminder) ]]; then
    file=$GHN_CACHE/$n.jsonl
    n=1000
  fi
  if [[ ! -s $file ]]; then
    print "No alerts yet"
    return 0
  fi
  [[ $n == <-> ]] || n=20
  local d=$'\e[90m' b=$'\e[1m' c=$'\e[36m' r=$'\e[0m'
  local width=$(( ${COLUMNS:-0} - 4 ))
  (( width >= 20 )) || width=96
  local at title sub msg url held
  tail -n $n $file | jq -r '[((.at // (now | todate)) | fromdate | strflocaltime("%d %b %H:%M")), .title, .subtitle,
      (if (.text // "") == "" then .message else "\(.who): \(.text)" end),
      .url, (if .held then "held (quiet hours)" else "" end)] | @tsv' |
    while IFS=$'\t' read -r at title sub msg url held; do
      print -r -- "$d$at$r  $b$title$r  $c$sub$r${held:+  $d$held$r}"
      print -r -- $msg | fold -s -w $width | sed 's/^/  /'
      print -r -- "  $d$url$r"
      print
    done
}

_ghwatch_show_settings() {
  _ghwatch_settings
  local now="outside active time"
  _ghwatch_active && now="active time now"
  print -r -- $'\e[1m'"Active time"$'\e[0m'"   $_gw_hours, $_gw_days_text "$'\e[90m'"($now)"$'\e[0m'
  printf '%-20s %s\n' quiet_hours $_gw_quiet_hours review_requests $_gw_review_requests \
    reviews_on_my_prs $_gw_reviews_on_my_prs evening_reminder $_gw_evening_reminder
  print -r -- $'\e[90m'"Change with: ghwatch set hours=09:30-18:30 days=Mon-Sat …  (in $(_short_path $GHWATCH_SETTINGS))"$'\e[0m'
}

# ghwatch set key=value …: hours (HH:MM-HH:MM or default), days (Mon-Fri, Mon,Wed,Fri…), true/false switches
_ghwatch_set() {
  local -a keys=(hours days quiet_hours review_requests reviews_on_my_prs evening_reminder)
  local json='{}' kv key val
  [[ -s $GHWATCH_SETTINGS ]] && json=$(<$GHWATCH_SETTINGS)
  if (( ! $# )); then
    print -u2 "Usage: ghwatch set key=value … (keys: $keys)"
    return 1
  fi
  for kv in "$@"; do
    key=${kv%%=*} val=${kv#*=}
    if [[ $kv != *=* ]] || (( ! ${keys[(Ie)$key]} )); then
      print -u2 "ghwatch: unknown setting '$kv' (keys: $keys)"
      return 1
    fi
    case $key in
      hours)
        if [[ $val == default ]]; then
          json=$(jq -c '.hours = null' <<<$json)
          continue
        fi
        if [[ ! $val =~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]-([01]?[0-9]|2[0-4]):[0-5][0-9]$' ]]; then
          print -u2 "ghwatch: hours must look like 09:30-18:30 (or default)"
          return 1
        fi ;;
      days)
        if ! _ghwatch_days $val >/dev/null; then
          print -u2 "ghwatch: days must look like Mon-Fri, Sun-Thu or Mon,Wed,Fri"
          return 1
        fi ;;
      *)
        if [[ $val != (true|false) ]]; then
          print -u2 "ghwatch: $key must be true or false"
          return 1
        fi
        json=$(jq -c --arg k $key --argjson v $val '.[$k] = $v' <<<$json)
        continue ;;
    esac
    json=$(jq -c --arg k $key --arg v $val '.[$k] = $v' <<<$json)
  done
  mkdir -p ${GHWATCH_SETTINGS:h}
  jq . <<<$json >$GHWATCH_SETTINGS.tmp && mv -f $GHWATCH_SETTINGS.tmp $GHWATCH_SETTINGS
  _ghwatch_show_settings
}

_ghwatch_install() {
  local label=local.ghwatch
  local plist=~/Library/LaunchAgents/$label.plist
  mkdir -p ${plist:h}
  cat >$plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/zsh</string>
        <string>-fc</string>
        <string>source $_GHWATCH_INIT; ghwatch</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StartInterval</key>
    <integer>60</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>LowPriorityIO</key>
    <true/>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/ghwatch.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/ghwatch.log</string>
</dict>
</plist>
EOF
  plutil -lint -s $plist || return 1
  launchctl bootout gui/$(id -u)/$label 2>/dev/null
  launchctl bootstrap gui/$(id -u) $plist || return 1
  print "ghwatch running every minute ($label), log: ~/Library/Logs/ghwatch.log (ghwatch uninstall stops it)"
}

_ghwatch_completion() {
  if (( CURRENT == 2 )); then
    local -a cmds=(
      'log:the last N alerts (or away / reminder)'
      'settings:show the settings and the active time'
      'set:change settings (key=value …)'
      'install:run the check every minute (launchd job)'
      'uninstall:stop the background check'
    )
    _describe command cmds
    return
  fi
  case ${words[2]#--} in
    set) compadd -- hours=10:00-19:00 hours=default days=Mon-Fri days=Mon-Sat days=Sun-Thu \
      quiet_hours={true,false} review_requests={true,false} reviews_on_my_prs={true,false} evening_reminder={true,false} ;;
    log) compadd -- away reminder 20 ;;
  esac
}
