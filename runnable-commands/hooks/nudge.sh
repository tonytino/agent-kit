#!/bin/sh
# PostToolUse and PostToolUseFailure hook for Bash. Finds a login or auth command that the user must run.
# On a match, prints additionalContext that tells the agent to show the command in its own fenced bash block.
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

out=$(jq -c --argjson extras "$extras" -f "$dir/nudge.jq" 2>/dev/null) || exit 0
[ -n "$out" ] && printf '%s\n' "$out"
exit 0
