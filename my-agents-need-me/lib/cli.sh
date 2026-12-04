#!/bin/sh
# The my-agents-need-me and manm commands, and their -ask variants.
# Usage: cli.sh [--session <id>] [--transcript <file>] [list | cost | ask | mode [ask|list]]
#   list (default): audits the current window, then prints the list.
#   cost: prints one row per audit and the total.
#   ask: audits the current window, then prints instructions to ask about each open item with AskUserQuestion.
#   mode: prints the mode of the Stop hook. mode ask or mode list sets it for this session.
# Prints markdown on stdout. Prints errors on stdout as one line, so the skill shows them. Always exits 0.
set -u

say() { printf 'my-agents-need-me: %s\n' "$1"; exit 0; }
usage="usage: manm [cost | mode [ask|list]]"

command -v jq >/dev/null 2>&1 || say "jq is not installed"
lib=$(cd "$(dirname "$0")" && pwd) || say "cannot find the lib directory"
manm_home=${MANM_HOME:-$HOME/.claude/my-agents-need-me}
# Matches the prompts that the skills of this plugin write to the transcript.
manm_command_re=$(cat "$lib/command-prompt.re") || say "cannot read $lib/command-prompt.re"

sid=""
transcript=""
view=list
mode=""
while [ $# -gt 0 ]; do
  case $1 in
    --session) [ $# -ge 2 ] || say "$usage"; sid=$2; shift 2 ;;
    --transcript) [ $# -ge 2 ] || say "$usage"; transcript=$2; shift 2 ;;
    '' | list) view=list; shift ;;
    cost) view=cost; shift ;;
    ask) view=ask; shift ;;
    mode)
      view=mode; shift
      case ${1:-} in
        ask | list) mode=$1; shift ;;
      esac
      [ $# -eq 0 ] || say "unknown argument: $1. $usage"
      ;;
    *) say "unknown argument: $1. $usage" ;;
  esac
done

# Finds the transcript of a session: the record that the hooks write, else the Claude Code projects directory.
find_transcript() {
  rec=$manm_home/sessions/$1
  if [ -f "$rec" ]; then
    p=$(head -n 1 "$rec")
    [ -f "$p" ] && { printf '%s\n' "$p"; return 0; }
  fi
  for p in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/"$1".jsonl; do
    [ -f "$p" ] && { printf '%s\n' "$p"; return 0; }
  done
  return 1
}

if [ -n "$transcript" ]; then
  [ -f "$transcript" ] || say "transcript not found: $transcript"
  [ -n "$sid" ] || sid=$(basename "$transcript" .jsonl)
fi
[ -n "$sid" ] || say "no session id. Pass --session <id> or --transcript <file>."
printf '%s' "$sid" | grep -Eq '^[A-Za-z0-9_-]+$' || say "invalid session id: $sid"
ledger=$manm_home/$sid.json

# The mode of a new ledger: MANM_MODE when it is ask or list, else list.
default_mode() { case ${MANM_MODE:-} in ask | list) echo "$MANM_MODE" ;; *) echo list ;; esac; }

# describe <mode>: one line about the mode.
describe() {
  if [ "$1" = ask ]; then
    say "mode is ask. The Stop hook asks about open items with AskUserQuestion. To print the list, run /manm mode list."
  fi
  say "mode is list. The Stop hook prints the list. To ask with AskUserQuestion, run /manm mode ask."
}

if [ "$view" = mode ]; then
  if [ -f "$ledger" ]; then
    jq -e 'type == "object" and (.items | type) == "array" and (.audits | type) == "array"' "$ledger" >/dev/null 2>&1 \
      || say "ledger is not valid, left unchanged: $ledger"
  fi
  if [ -z "$mode" ]; then
    [ -f "$ledger" ] || describe "$(default_mode)"
    describe "$(jq -r 'if .mode == "ask" then "ask" else "list" end' "$ledger")"
  fi
  mkdir -p "$manm_home" 2>/dev/null || say "cannot create $manm_home"
  new=$(mktemp "$ledger.XXXXXX") || say "cannot write $ledger"
  if [ -f "$ledger" ]; then
    jq --arg m "$mode" '.mode = $m' "$ledger" > "$new"
  else
    jq -n --arg sid "$sid" --arg m "$mode" '{session_id: $sid, mode: $m, items: [], audits: []}' > "$new"
  fi
  # shellcheck disable=SC2181
  if [ $? -ne 0 ] || ! mv "$new" "$ledger"; then
    rm -f "$new"
    say "cannot write $ledger"
  fi
  describe "$mode"
fi

if [ "$view" = cost ]; then
  [ -f "$ledger" ] || say "no audits yet for session $sid"
  "$lib/render.sh" "$ledger" cost 2>&1
  exit 0
fi

if [ -z "$transcript" ]; then
  transcript=$(find_transcript "$sid") || say "cannot find the transcript of session $sid. Pass --transcript <file>."
fi

# The window skips the prompt that runs this command, so the audit covers the work before it.
if err=$("$lib/audit.sh" --skip-prompt "$manm_command_re" "$transcript" 2>&1 >/dev/null); then
  :
else
  [ -f "$ledger" ] || say "$(printf '%s' "${err:-the audit failed}" | head -n 1)"
  # The footer shows errors that the ledger logged. Shows the others here.
  jq -e --arg e "$err" '(.audits[-1].error // "") as $l | $l != "" and ($e | contains($l))' "$ledger" >/dev/null 2>&1 \
    || printf 'my-agents-need-me: %s\n\n' "$(printf '%s' "${err:-the audit failed}" | head -n 1)"
fi
"$lib/render.sh" "$ledger" "$view" 2>&1
exit 0
