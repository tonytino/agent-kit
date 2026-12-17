#!/bin/sh
# PostToolUse and PostToolUseFailure hook for Bash. Finds a login or auth command that the user must run.
# On a match, prints additionalContext that tells the agent to show the command in its own fenced bash block.
# Each nudge also appends one line to the nudge log. See log_nudge.
# Never blocks. Fails open and silent: on any error it prints nothing and exits 0.
set -u

[ "${RUNNABLE_COMMANDS:-}" = off ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

dir=$(dirname "$0") || exit 0

# User entries. A missing or invalid file gives an empty list.
file=${RUNNABLE_COMMANDS_FILE:-}
[ -z "$file" ] && [ -n "${HOME:-}" ] && file=$HOME/.claude/runnable-commands.json
extras='[]'
if [ -n "$file" ] && [ -f "$file" ]; then
  extras=$(jq -c '.commands | if type == "array" then . else [] end' "$file" 2>/dev/null) || extras='[]'
  [ -n "$extras" ] || extras='[]'
fi

res=$(jq -c --argjson extras "$extras" --argjson meta true -f "$dir/nudge.jq" 2>/dev/null) || exit 0
[ -n "$res" ] || exit 0
out=$(printf '%s\n' "$res" | jq -c '.output' 2>/dev/null) || exit 0
[ -n "$out" ] || exit 0
printf '%s\n' "$out"

# Appends one JSON line to $RUNNABLE_COMMANDS_HOME/log.jsonl (default ~/.claude/runnable-commands).
# Stores the rule, the command, and a safe form of the Bash command. Never stores the output.
# RUNNABLE_COMMANDS_LOG=off turns it off. Keeps the last 500 lines when the file passes 1000.
log_nudge() {
  [ "${RUNNABLE_COMMANDS_LOG:-}" = off ] && return 0
  home=${RUNNABLE_COMMANDS_HOME:-}
  if [ -z "$home" ]; then
    [ -n "${HOME:-}" ] || return 0
    home=$HOME/.claude/runnable-commands
  fi
  umask 077
  mkdir -p "$home" || return 0
  log=$home/log.jsonl
  id=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  line=$(printf '%s\n' "$res" | jq -c --arg id "$id" '
    {ts: (now | strftime("%Y-%m-%dT%H:%M:%SZ")),
     id: (if ($id | test("^[0-9a-f]{8}$")) then $id else (now * 1000000 | floor % 4294967296 | tostring) end),
     session_id, event, rule, command, trigger}') || return 0
  [ -n "$line" ] || return 0
  printf '%s\n' "$line" >>"$log" || return 0
  lines=$(wc -l <"$log" | tr -d ' ') || return 0
  if [ "$lines" -gt 1000 ]; then
    tmp=$(mktemp "$home/log.XXXXXX") || return 0
    if tail -n 500 "$log" >"$tmp"; then
      mv -f "$tmp" "$log" || rm -f "$tmp"
    else
      rm -f "$tmp"
    fi
  fi
  return 0
}
(log_nudge) >/dev/null 2>&1
exit 0
