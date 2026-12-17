#!/bin/sh
# Feedback loop helper for the runnable-commands hook. Used by the runnable-commands-review and runnable-commands-miss skills.
# Usage:
#   feedback.sh review                                  Markdown: new nudges, open misses, and patterns. Always exits 0.
#   feedback.sh pending                                 New nudges without a verdict, one JSON line each.
#   feedback.sh verdict <id> <right|wrong|wrong-command> [right command]
#                                                       Records a verdict in feedback.jsonl, then moves the cursor.
#   feedback.sh patterns                                Rules with two or more wrong verdicts, one JSON line each.
#   feedback.sh miss <match> <command> [when] [note]    Records a missed nudge in misses.jsonl.
#   feedback.sh misses                                  Misses that are not in the user file, one JSON line each.
#   feedback.sh add-entry <match> <command> [when]      Adds an entry to the user file. Creates the file if missing.
# Files: $RUNNABLE_COMMANDS_HOME (default ~/.claude/runnable-commands) holds log.jsonl, feedback.jsonl, misses.jsonl, cursor.json.
# The user file is $RUNNABLE_COMMANDS_FILE (default ~/.claude/runnable-commands.json).
# Errors print one line that starts with "runnable-commands:" and exit 1.
# jq programs and markdown templates sit in single quotes on purpose.
# shellcheck disable=SC2016
set -u

say() { printf 'runnable-commands: %s\n' "$1"; }
die() { say "$1"; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is not installed"

home=${RUNNABLE_COMMANDS_HOME:-}
if [ -z "$home" ]; then
  [ -n "${HOME:-}" ] || die "HOME is not set. Set RUNNABLE_COMMANDS_HOME."
  home=$HOME/.claude/runnable-commands
fi
user_file=${RUNNABLE_COMMANDS_FILE:-}
if [ -z "$user_file" ]; then
  [ -n "${HOME:-}" ] || die "HOME is not set. Set RUNNABLE_COMMANDS_FILE."
  user_file=$HOME/.claude/runnable-commands.json
fi
log=$home/log.jsonl
feedback=$home/feedback.jsonl
misses=$home/misses.jsonl
cursor=$home/cursor.json
umask 077

# Prints the valid JSON objects of a JSON lines file as one array. A missing file gives [].
slurp() {
  if [ -f "$1" ]; then
    jq -R 'try fromjson catch empty | objects' "$1" 2>/dev/null | jq -cs '.' 2>/dev/null || echo '[]'
  else
    echo '[]'
  fi
}

cursor_json() {
  if [ -f "$cursor" ]; then
    jq -c 'if type == "object" and (.id | type) == "string" then . else null end' "$cursor" 2>/dev/null || echo null
  else
    echo null
  fi
}

user_entries() {
  if [ -f "$user_file" ]; then
    jq -c '.commands | if type == "array" then . else [] end' "$user_file" 2>/dev/null || echo '[]'
  else
    echo '[]'
  fi
}

# jq: the index of the first log entry after the cursor. Falls back to the timestamp when the cursor entry was trimmed.
start_def='def start($log; $cur):
  if $cur == null then 0
  else ([range(0; $log | length) | select($log[.].id == $cur.id)] | first) as $i
    | if $i != null then $i + 1
      else ([range(0; $log | length) | select(($log[.].ts // "") > ($cur.ts // ""))] | first) // ($log | length)
      end
  end;'

pending() {
  jq -nc --argjson log "$(slurp "$log")" --argjson fb "$(slurp "$feedback")" --argjson cur "$(cursor_json)" "$start_def"'
    ([$fb[].id] | unique) as $judged
    | $log[start($log; $cur):][]
    | select((.id | type) == "string")
    | . as $e | select(any($judged[]; . == $e.id) | not)'
}

open_misses() {
  jq -nc --argjson m "$(slurp "$misses")" --argjson u "$(user_entries)" '
    $m[] | . as $x
    | select([$u[] | objects | select(.match == $x.match and .command == $x.command)] | length == 0)'
}

patterns() {
  jq -nc --argjson fb "$(slurp "$feedback")" '
    [$fb[] | select(.verdict == "wrong" or .verdict == "wrong-command")]
    | group_by(.rule)[]
    | select(length >= 2)
    | {rule: .[0].rule, wrong: length,
       verdicts: (group_by(.verdict) | map({key: .[0].verdict, value: length}) | from_entries),
       commands: ([.[].command] | unique)}'
}

# Writes stdin to $1 through a temporary file in the same directory.
write_file() {
  tmp=$(mktemp "$1.XXXXXX") || return 1
  if cat >"$tmp" && mv -f "$tmp" "$1"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Moves the cursor past each entry after it that has a verdict. Stops at the first entry without one.
advance() {
  new=$(jq -nc --argjson log "$(slurp "$log")" --argjson fb "$(slurp "$feedback")" --argjson cur "$(cursor_json)" "$start_def"'
    ([$fb[].id] | unique) as $judged
    | reduce $log[start($log; $cur):][] as $e ({cur: $cur, open: true};
        if .open and ($e.id | type) == "string" and any($judged[]; . == $e.id)
        then .cur = {id: $e.id, ts: $e.ts}
        else .open = false
        end)
    | .cur') || return 1
  [ "$new" = null ] && return 0
  printf '%s\n' "$new" | write_file "$cursor"
}

# Exits with an error unless $1 is a valid regular expression of at most 200 characters on one line.
check_regex() {
  jq -ne --arg r "$1" '$r | length > 0 and length <= 200 and (test("[\\n\\r]") | not) and (try ("" | test($r; "i") | true) catch false)' >/dev/null \
    || die "$2 must be a valid regular expression of at most 200 characters on one line"
}

check_command() {
  jq -ne --arg c "$1" '$c | length > 0 and length <= 200 and (test("[\\n\\r]") | not)' >/dev/null \
    || die "command must be one line of 1 to 200 characters"
}

sub=${1:-review}
[ $# -gt 0 ] && shift

case $sub in
  review)
    p=$(pending 2>/dev/null) || p=""
    m=$(open_misses 2>/dev/null) || m=""
    pt=$(patterns 2>/dev/null) || pt=""
    if [ -z "$p" ] && [ -z "$m" ]; then
      say "no new nudges and no open misses since the last review. Log: $log"
      exit 0
    fi
    printf '## runnable-commands review\n\n'
    if [ -n "$p" ]; then
      printf '### New nudges (%s)\n\nOne JSON line each. The hook never stores the output, only the command it found and the Bash command (trigger).\n\n```json\n%s\n```\n\n' \
        "$(printf '%s\n' "$p" | wc -l | tr -d ' ')" "$p"
    else
      printf '### New nudges\n\nNone.\n\n'
    fi
    if [ -n "$m" ]; then
      printf '### Open misses\n\nRecorded misses that are not in `%s` yet.\n\n```json\n%s\n```\n\n' "$user_file" "$m"
    fi
    if [ -n "$pt" ]; then
      printf '### Patterns so far\n\nRules with two or more wrong verdicts, before this review.\n\n```json\n%s\n```\n' "$pt"
    fi
    exit 0
    ;;
  pending) pending ;;
  patterns) patterns ;;
  misses) open_misses ;;
  verdict)
    [ $# -ge 2 ] || die "usage: feedback.sh verdict <id> <right|wrong|wrong-command> [right command]"
    id=$1 verdict=$2 correct=${3:-}
    case $verdict in
      right | wrong) [ -z "$correct" ] || die "only wrong-command takes a right command" ;;
      wrong-command) [ -n "$correct" ] || die "wrong-command needs the right command"; check_command "$correct" ;;
      *) die "verdict must be right, wrong, or wrong-command" ;;
    esac
    entry=$(jq -nc --argjson log "$(slurp "$log")" --arg id "$id" '[$log[] | select(.id == $id)] | last') || die "cannot read the log"
    [ "$entry" != null ] || die "no log entry with id $id"
    line=$(jq -nc --argjson e "$entry" --arg v "$verdict" --arg c "$correct" '
      {ts: (now | strftime("%Y-%m-%dT%H:%M:%SZ")), id: $e.id, verdict: $v, rule: $e.rule, command: $e.command, trigger: $e.trigger}
      + (if $c != "" then {right_command: $c} else {} end)') || die "cannot build the verdict"
    mkdir -p "$home" || die "cannot create $home"
    printf '%s\n' "$line" >>"$feedback" || die "cannot write $feedback"
    advance || die "recorded the verdict, but cannot move the cursor"
    say "recorded $verdict for $id"
    ;;
  miss)
    [ $# -ge 2 ] || die "usage: feedback.sh miss <match> <command> [when] [note]"
    match=$1 cmd=$2 when=${3:-} note=${4:-}
    check_regex "$match" match
    check_command "$cmd"
    [ -z "$when" ] || check_regex "$when" when
    line=$(jq -nc --arg m "$match" --arg c "$cmd" --arg w "$when" --arg n "$note" '
      {ts: (now | strftime("%Y-%m-%dT%H:%M:%SZ")), match: $m, command: $c, when: (if $w == "" then null else $w end), note: $n}') \
      || die "cannot build the miss"
    mkdir -p "$home" || die "cannot create $home"
    printf '%s\n' "$line" >>"$misses" || die "cannot write $misses"
    say "recorded the miss in $misses"
    ;;
  add-entry)
    [ $# -ge 2 ] || die "usage: feedback.sh add-entry <match> <command> [when]"
    match=$1 cmd=$2 when=${3:-}
    check_regex "$match" match
    check_command "$cmd"
    [ -z "$when" ] || check_regex "$when" when
    if [ -f "$user_file" ]; then
      jq -e '.commands | type == "array"' "$user_file" >/dev/null 2>&1 \
        || die "$user_file is not valid JSON with a commands array. Fix it by hand. It was not changed."
      current=$(cat "$user_file") || die "cannot read $user_file"
    else
      mkdir -p "$(dirname "$user_file")" || die "cannot create the directory of $user_file"
      current='{"commands": []}'
    fi
    updated=$(printf '%s\n' "$current" | jq --arg m "$match" --arg c "$cmd" --arg w "$when" '
      ({match: $m, command: $c} + (if $w == "" then {} else {when: $w} end)) as $new
      | if any(.commands[]; type == "object" and .match == $m and .command == $c) then .
        else .commands += [$new] end') || die "cannot build the new file"
    printf '%s\n' "$updated" | jq -e '.commands | type == "array"' >/dev/null 2>&1 || die "the new file is not valid. $user_file was not changed."
    printf '%s\n' "$updated" | write_file "$user_file" || die "cannot write $user_file"
    jq -e '.commands | type == "array"' "$user_file" >/dev/null 2>&1 || die "$user_file is not valid after the write. Check it by hand."
    say "added the entry to $user_file"
    ;;
  *) die "unknown command: $sub" ;;
esac
exit 0
