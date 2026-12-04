#!/bin/sh
# The my-agents-need-me and manm commands.
# Usage: cli.sh [--session <id>] [--transcript <file>] [list|cost]
#   list (default): audits the current window, then prints the list.
#   cost: prints one row per audit and the total.
# Prints markdown on stdout. Prints errors on stdout as one line, so the skill shows them. Always exits 0.
set -u

say() { printf 'my-agents-need-me: %s\n' "$1"; exit 0; }
usage="usage: manm [cost]"

command -v jq >/dev/null 2>&1 || say "jq is not installed"
lib=$(cd "$(dirname "$0")" && pwd) || say "cannot find the lib directory"
manm_home=${MANM_HOME:-$HOME/.claude/my-agents-need-me}
# Matches the prompt that the my-agents-need-me and manm skills write to the transcript.
manm_command_re=$(cat "$lib/command-prompt.re") || say "cannot read $lib/command-prompt.re"

sid=""
transcript=""
view=list
while [ $# -gt 0 ]; do
  case $1 in
    --session) [ $# -ge 2 ] || say "$usage"; sid=$2; shift 2 ;;
    --transcript) [ $# -ge 2 ] || say "$usage"; transcript=$2; shift 2 ;;
    '' | list) view=list; shift ;;
    cost) view=cost; shift ;;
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
"$lib/render.sh" "$ledger" list 2>&1
exit 0
