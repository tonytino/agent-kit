#!/bin/sh
# SessionStart hook. Records session_id -> transcript_path under MANM_HOME/sessions/.
# The manm command uses the record to find the transcript of the current session.
# Input: hook JSON on stdin. Makes no model call. Fails open and silent: prints nothing and always exits 0.
set -u

[ "${MANM_AUDIT+set}" = set ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat) || exit 0
sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null) || exit 0
path=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null) || exit 0
printf '%s' "$sid" | grep -Eq '^[A-Za-z0-9_-]+$' || exit 0
[ -n "$path" ] || exit 0

dir=${MANM_HOME:-$HOME/.claude/my-agents-need-me}/sessions
mkdir -p "$dir" 2>/dev/null || exit 0
new=$(mktemp "$dir/$sid.XXXXXX" 2>/dev/null) || exit 0
if printf '%s\n' "$path" > "$new" && mv "$new" "$dir/$sid"; then
  exit 0
fi
rm -f "$new"
exit 0
