#!/bin/sh
# Stop hook. Audits the window since the last human prompt. Shows the list of items that need the user.
# Input: Stop hook JSON on stdin.
# Output: {"decision":"block","reason":...} or nothing. In list mode the reason tells the orchestrator to print the list.
# In ask mode it tells the orchestrator to ask about each open item with AskUserQuestion.
# This hook only reports, so it fails open. On an error it prints a systemMessage and exits 0.
set -u

[ "${MANM_AUDIT+set}" = set ] && exit 0
[ "${MY_AGENTS_NEED_ME:-}" = off ] && exit 0

if ! command -v jq >/dev/null 2>&1; then
  printf '%s\n' '{"systemMessage":"my-agents-need-me: jq is not installed. The audit did not run."}'
  exit 0
fi

# warn <message>: shows a one-line warning to the user and allows the stop.
warn() {
  jq -cn --arg m "my-agents-need-me: $(printf '%s' "$1" | tr '\n' ' ' | cut -c1-300)" '{systemMessage: $m}'
  exit 0
}

hooks=$(cd "$(dirname "$0")" && pwd) || warn "cannot find the hooks directory"
lib=$hooks/../lib
manm_home=${MANM_HOME:-$HOME/.claude/my-agents-need-me}
# Matches the prompts that the skills of this plugin write to the transcript.
manm_command_re=$(cat "$lib/command-prompt.re") || warn "cannot read $lib/command-prompt.re"

input=$(cat) || warn "cannot read the hook input"
printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1 || warn "hook input is not a JSON object"
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active == true')" = true ] && exit 0
transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty')
[ -n "$transcript" ] || warn "hook input has no transcript_path"
[ -f "$transcript" ] || warn "transcript not found: $transcript"

printf '%s' "$input" | "$hooks/record.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-stop.XXXXXX") || warn "cannot create a temp directory"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 0' INT TERM
printf '%s' "$input" | jq -j '.last_assistant_message // "" | tostring' > "$tmp/last.txt" \
  || warn "cannot read last_assistant_message"

firstline() { head -n 1 "$1" 2>/dev/null | cut -c1-200; }

"$lib/extract.sh" --last-message "$tmp/last.txt" "$transcript" > "$tmp/window.json" 2> "$tmp/extract.err" \
  || warn "$(firstline "$tmp/extract.err")"

# A command of this plugin ran in this window. It showed the list, ran the wizard, or set the mode.
jq -e --arg re "$manm_command_re" '(.prompt // "") | test($re)' "$tmp/window.json" >/dev/null && exit 0

sid=$(basename "$transcript" .jsonl)
ledger=$manm_home/$sid.json

# A trivial window gets no audit. Exception: items are open, and the user dismissed items or answered the wizard.
if jq -e '.trivial' "$tmp/window.json" >/dev/null; then
  jq -e 'any(.items[]?; .status == "open")' "$ledger" >/dev/null 2>&1 || exit 0
  if ! jq -e '(.prompt // "") | test("\\b(dismiss|ignore)\\b"; "i")' "$tmp/window.json" >/dev/null; then
    jq -e -L "$lib" --slurpfile w "$tmp/window.json" 'include "answers";
      any(.items[]; .status == "open" and (answers_for($w[0].answers?) | length) > 0)' "$ledger" >/dev/null 2>&1 || exit 0
  fi
fi

# Runs the audit with a time limit, so that the hook timeout does not cancel the hook first.
limit=${MANM_HOOK_TIMEOUT:-100}
case $limit in '' | *[!0-9]*) warn "MANM_HOOK_TIMEOUT is not a number: $limit" ;; esac
"$lib/audit.sh" --last-message "$tmp/last.txt" "$transcript" > "$tmp/audit.out" 2> "$tmp/audit.err" &
pid=$!
(
  sleep "$limit" &
  echo $! > "$tmp/sleep.pid"
  wait $!
  : > "$tmp/timeout"
  pkill -TERM -P "$pid"
  sleep 3
  kill -KILL "$pid"
) >/dev/null 2>&1 &
watchdog=$!
wait "$pid"
rc=$?
kill "$watchdog" 2>/dev/null
[ -s "$tmp/sleep.pid" ] && kill "$(cat "$tmp/sleep.pid")" 2>/dev/null
[ -e "$tmp/timeout" ] && warn "the audit took longer than $limit s and was stopped"
[ "$rc" -eq 0 ] || warn "$(firstline "$tmp/audit.err")"
[ -f "$ledger" ] || warn "ledger not found: $ledger"

# Shows the list when the audit added items, or when items are open and no list was shown in this window.
show=$(jq -r '
  (.audits[-1] // {}) as $a
  | if ([.items[] | select(.status == "open")] | length) == 0 then "no"
    elif ($a.new_items // 0) > 0 then "yes"
    elif .printed_window_start != $a.window_start then "yes"
    else "no" end' "$ledger") || warn "cannot read $ledger"
[ "$show" = yes ] || exit 0

mode=$(jq -r 'if .mode == "ask" then "ask" else "list" end' "$ledger") || warn "cannot read $ledger"
list=$("$lib/render.sh" "$ledger" "$mode" 2> "$tmp/render.err") || warn "$(firstline "$tmp/render.err")"

# Records the window, so that the list shows once per window.
new=$(mktemp "$ledger.XXXXXX") || warn "cannot write $ledger"
if jq '.printed_window_start = .audits[-1].window_start' "$ledger" > "$new" && mv "$new" "$ledger"; then
  :
else
  rm -f "$new"
fi

if [ "$mode" = ask ]; then
  jq -cn --arg list "$list" '{
    decision: "block",
    reason: ("my-agents-need-me: Follow the instructions below.\n\n" + $list)
  }'
else
  jq -cn --arg list "$list" '{
    decision: "block",
    reason: ("my-agents-need-me: Output the markdown below verbatim as your final message. Add nothing. Take no other action. Then stop.\n\n" + $list)
  }'
fi
