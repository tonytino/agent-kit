#!/bin/sh
# Runs every case in test/cases.json through the block-self-bind-schedule PreToolUse hook and checks the decision.
# Then runs the runnable-commands checks further down.
# A case has: name, input (hook stdin), expect (deny, ask, or allow), and optional env.
# Hook inputs and jq programs sit in single quotes on purpose. check reads the status of the test before it.
# shellcheck disable=SC2016,SC2319
set -u
cd "$(dirname "$0")/.." || exit 1

hook=block-self-bind-schedule/hooks/guard.sh
fail=0
n=$(jq 'length' test/cases.json)
i=0
while [ "$i" -lt "$n" ]; do
  name=$(jq -r ".[$i].name" test/cases.json)
  expect=$(jq -r ".[$i].expect" test/cases.json)
  vars=$(jq -r ".[$i].env // {} | to_entries | map(\"\(.key)=\(.value)\") | join(\" \")" test/cases.json)
  # shellcheck disable=SC2086
  got=$(jq -c ".[$i].input" test/cases.json \
    | env -i PATH="$PATH" $vars "$hook" \
    | jq -rs '.[0].hookSpecificOutput.permissionDecision // "allow"')
  if [ "$got" = "$expect" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected $expect, got $got"
    fail=1
  fi
  i=$((i + 1))
done

# The hook must fail closed when jq is missing, and stay open in mode off.
if echo '{"tool_name":"Bash"}' | env -i PATH=/nonexistent "$hook" 2>/dev/null; then
  echo "FAIL missing jq: expected exit 2"; fail=1
else
  echo "ok   missing jq denies"
fi
if echo '{"tool_name":"Bash"}' | env -i PATH=/nonexistent BLOCK_SELF_BIND_SCHEDULE=off "$hook" 2>/dev/null; then
  echo "ok   missing jq with mode off allows"
else
  echo "FAIL missing jq with mode off: expected exit 0"; fail=1
fi

# The SessionStart reminder must emit valid JSON in every mode.
for mode in deny ask off; do
  if env -i PATH="$PATH" BLOCK_SELF_BIND_SCHEDULE=$mode block-self-bind-schedule/hooks/remind.sh | jq -e .systemMessage >/dev/null; then
    echo "ok   remind.sh mode $mode"
  else
    echo "FAIL remind.sh mode $mode"; fail=1
  fi
done

# runnable-commands: each case in test/runnable-commands-cases.json has name, input, expect (a command or null), and optional env.
# A command means the output names it in a fenced bash block, with the input event name. Null means no output.
# The hook must exit 0 in every case.
rc=runnable-commands/hooks/nudge.sh
cases=test/runnable-commands-cases.json
n=$(jq 'length' "$cases")
i=0
while [ "$i" -lt "$n" ]; do
  name=$(jq -r ".[$i].name" "$cases")
  vars=$(jq -r ".[$i].env // {} | to_entries | map(\"\(.key)=\(.value)\") | join(\" \")" "$cases")
  # shellcheck disable=SC2086
  out=$(jq -c ".[$i].input" "$cases" | env -i PATH="$PATH" $vars "$rc")
  code=$?
  if [ "$code" -ne 0 ]; then
    echo "FAIL rc: $name: exit $code"; fail=1
  elif jq -n -e --argjson c "$(jq -c ".[$i]" "$cases")" --arg out "$out" '
      if $c.expect == null then $out == ""
      else ($out | fromjson | .hookSpecificOutput) as $h
        | $h.hookEventName == $c.input.hook_event_name
          and ($h.additionalContext | contains("\n```bash\n" + $c.expect + "\n```\n"))
      end' >/dev/null 2>&1; then
    echo "ok   rc: $name"
  else
    echo "FAIL rc: $name: got $out"; fail=1
  fi
  i=$((i + 1))
done

# runnable-commands fails open: missing jq and malformed input print nothing and exit 0.
hint='{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"x"},"error":"Run: x auth login"}'
if out=$(echo "$hint" | env -i PATH=/nonexistent "$rc" 2>&1) && [ -z "$out" ]; then
  echo "ok   rc: missing jq is silent"
else
  echo "FAIL rc: missing jq"; fail=1
fi
for bad in 'not json' '' '[1,2]' '{"tool_name":"Bash","error":42}'; do
  if out=$(printf '%s' "$bad" | env -i PATH="$PATH" "$rc" 2>&1) && [ -z "$out" ]; then
    echo "ok   rc: malformed input '$bad'"
  else
    echo "FAIL rc: malformed input '$bad': $out"; fail=1
  fi
done

# runnable-commands nudge log. Every check uses a temporary RUNNABLE_COMMANDS_HOME, never ~/.claude.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
check() { if [ "$1" = 0 ]; then echo "ok   rc log: $2"; else echo "FAIL rc log: $2"; fail=1; fi; }
# run_rc <home> <input> [VAR=value ...]: runs the hook with the home, prints its stdout.
run_rc() {
  h=$1 in=$2
  shift 2
  printf '%s' "$in" | env -i PATH="$PATH" RUNNABLE_COMMANDS_HOME="$h" RUNNABLE_COMMANDS_FILE=test/fixtures/runnable-commands.json "$@" "$rc"
}
# last_rule <home>: the rule of the last log line.
last_rule() { tail -n 1 "$1/log.jsonl" | jq -r .rule; }

in_user='{"session_id":"sess-1","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"acme deploy"},"error":"acme: session expired SECRET-OUTPUT-1"}'
in_generic='{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"foo sync"},"error":"SECRET-OUTPUT-2\nRun: `foo auth login`"}'
in_builtin='{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"gh pr list"},"error":"SECRET-OUTPUT-3 You are not logged into any GitHub hosts."}'
in_none='{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"ls"},"error":"No such file"}'

h=$tmp/rules
run_rc "$h" "$in_user" >/dev/null
[ "$(last_rule "$h")" = user ]; check $? "user entry logs rule user"
run_rc "$h" "$in_generic" >/dev/null
[ "$(last_rule "$h")" = generic ]; check $? "generic hint logs rule generic"
run_rc "$h" "$in_builtin" >/dev/null
[ "$(last_rule "$h")" = builtin:gh ]; check $? "gh built-in logs rule builtin:gh"
jq -e -s 'length == 3 and all(.[]; (.ts | test("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$")) and (.id | test("^[0-9a-z]{6,}$"))
    and (keys == ["command","event","id","rule","session_id","trigger","ts"]))
  and .[0].session_id == "sess-1" and .[0].command == "acme login --browser" and .[0].trigger == "acme deploy"
  and .[0].event == "PostToolUseFailure" and .[1].session_id == null and .[2].command == "gh auth login"' "$h/log.jsonl" >/dev/null
check $? "log lines have ts, id, session_id, event, rule, command, trigger"
! grep -q SECRET-OUTPUT "$h/log.jsonl"; check $? "output text never reaches the log"
[ -z "$(find "$h" "$h/log.jsonl" -prune -perm -g=r -o -prune -perm -o=r)" ] && [ -z "$(find "$h" -prune -perm -g=x -o -prune -perm -o=x)" ]
check $? "home and log are user-only"

h=$tmp/none
run_rc "$h" "$in_none" >/dev/null
[ ! -s "$h/log.jsonl" ]; check $? "no nudge, no log line"

for in in "$in_user" "$in_generic" "$in_builtin"; do
  on=$(run_rc "$tmp/same" "$in")
  off=$(run_rc "$tmp/same-off" "$in" RUNNABLE_COMMANDS_LOG=off)
  [ -n "$on" ] && [ "$on" = "$off" ]; check $? "stdout is the same with the log on and off ($(printf '%s' "$in" | jq -r .tool_input.command))"
done
[ ! -e "$tmp/same-off" ]; check $? "RUNNABLE_COMMANDS_LOG=off writes nothing"

: >"$tmp/file"
out=$(run_rc "$tmp/file/sub" "$in_builtin"); code=$?
[ "$code" = 0 ] && printf '%s' "$out" | jq -e '.hookSpecificOutput.additionalContext | contains("gh auth login")' >/dev/null
check $? "unwritable home still nudges and exits 0"
if [ "$(id -u)" != 0 ]; then
  mkdir "$tmp/ro" && chmod 500 "$tmp/ro"
  out=$(run_rc "$tmp/ro" "$in_builtin"); code=$?
  [ "$code" = 0 ] && [ -n "$out" ] && [ ! -e "$tmp/ro/log.jsonl" ]; check $? "read-only home still nudges and exits 0"
  chmod 700 "$tmp/ro"
fi

h=$tmp/secret
for cmd in \
  'gh pr list --token=abcdef123' \
  'curl -H \"Authorization: Bearer abc\" https://x.test' \
  'acme push --password hunter2' \
  'gh api user aGVsbG8gd29ybGQgdGhpcyBpcyBhIGxvbmcgc3RyaW5n'; do
  run_rc "$h" "{\"hook_event_name\":\"PostToolUseFailure\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$cmd\"},\"error\":\"Run: \`gh auth login\`\"}" >/dev/null
  t=$(tail -n 1 "$h/log.jsonl" | jq -r .trigger)
  [ "$t" = "${cmd%% *}" ]; check $? "secret-looking trigger keeps only the first word ($t)"
done
run_rc "$h" '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"foo sync\n  --all"},"error":"Run: `foo auth login`"}' >/dev/null
[ "$(tail -n 1 "$h/log.jsonl" | jq -r .trigger)" = "foo sync --all" ]; check $? "trigger is one line"
run_rc "$h" "{\"hook_event_name\":\"PostToolUseFailure\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"foo $(printf 'a%.0s ' $(seq 1 150))\"},\"error\":\"Run: \`foo auth login\`\"}" >/dev/null
[ "$(tail -n 1 "$h/log.jsonl" | jq -r '.trigger | length')" = 200 ]; check $? "trigger is cut to 200 characters"

h=$tmp/trim
mkdir -p "$h"
i=0
while [ "$i" -lt 1000 ]; do echo "{\"id\":\"old$i\"}"; i=$((i + 1)); done >"$h/log.jsonl"
run_rc "$h" "$in_builtin" >/dev/null
[ "$(wc -l <"$h/log.jsonl" | tr -d ' ')" = 500 ] && [ "$(last_rule "$h")" = builtin:gh ] && [ "$(head -n 1 "$h/log.jsonl" | jq -r .id)" = old501 ]
check $? "log keeps the last 500 lines when it passes 1000"

# runnable-commands feedback helper.
fb=runnable-commands/lib/feedback.sh
h=$tmp/fb
mkdir -p "$h"
fbrun() { env -i PATH="$PATH" RUNNABLE_COMMANDS_HOME="$h" RUNNABLE_COMMANDS_FILE="$tmp/user.json" "$fb" "$@"; }
fbrun review | grep -q 'no new nudges'; check $? "helper: empty home says no new nudges"
for n in 1 2 3 4 5; do
  echo "{\"ts\":\"2026-01-0${n}T00:00:00Z\",\"id\":\"e$n\",\"event\":\"PostToolUse\",\"rule\":\"generic\",\"command\":\"acme login\",\"trigger\":\"acme x\"}"
done >"$h/log.jsonl"
[ "$(fbrun pending | jq -r .id | tr '\n' ' ')" = "e1 e2 e3 e4 e5 " ]; check $? "helper: pending lists every entry with no cursor"
fbrun review | grep -q '### New nudges (5)'; check $? "helper: review lists new nudges"
fbrun verdict e1 right >/dev/null && fbrun verdict e3 wrong >/dev/null
[ "$(jq -r .id "$h/cursor.json")" = e1 ]; check $? "helper: cursor stops before an entry without a verdict"
[ "$(fbrun pending | jq -r .id | tr '\n' ' ')" = "e2 e4 e5 " ]; check $? "helper: pending skips judged entries"
fbrun verdict e2 wrong-command 'acme auth login' >/dev/null
[ "$(jq -r .id "$h/cursor.json")" = e3 ]; check $? "helper: cursor moves past each judged entry"
jq -e -s 'length == 3 and .[2].verdict == "wrong-command" and .[2].right_command == "acme auth login" and .[2].rule == "generic"' "$h/feedback.jsonl" >/dev/null
check $? "helper: verdicts append to feedback.jsonl"
[ "$(fbrun patterns | jq -r '"\(.rule) \(.wrong)"')" = "generic 2" ]; check $? "helper: two wrong verdicts on a rule make a pattern"
! fbrun verdict nope right >/dev/null; check $? "helper: unknown id fails"
! fbrun verdict e4 maybe >/dev/null; check $? "helper: unknown verdict fails"
! fbrun verdict e4 wrong-command >/dev/null; check $? "helper: wrong-command needs the right command"
[ "$(wc -l <"$h/feedback.jsonl" | tr -d ' ')" = 3 ]; check $? "helper: failed verdicts write nothing"
# The cursor entry was trimmed from the log: fall back to its timestamp.
grep -v '"e[123]"' "$h/log.jsonl" >"$h/log.tmp" && mv "$h/log.tmp" "$h/log.jsonl"
[ "$(fbrun pending | jq -r .id | tr '\n' ' ')" = "e4 e5 " ]; check $? "helper: pending uses the cursor timestamp when the entry is gone"

fbrun miss 'acme: expired' 'acme login' '^acme\b' 'from a test' >/dev/null
! fbrun miss '([' 'acme login' >/dev/null; check $? "helper: miss with an invalid regex fails"
! fbrun miss 'x' "$(printf 'a\nb')" >/dev/null; check $? "helper: miss with a two-line command fails"
jq -e -s 'length == 1 and .[0].match == "acme: expired" and .[0].when == "^acme\\b" and .[0].note == "from a test" and (.[0].ts | type) == "string"' "$h/misses.jsonl" >/dev/null
check $? "helper: miss appends ts, match, command, when, note"
[ "$(fbrun misses | jq -r .command)" = "acme login" ]; check $? "helper: misses lists a miss that is not in the user file"
fbrun review | grep -q '### Open misses'; check $? "helper: review lists open misses"
fbrun add-entry 'acme: expired' 'acme login' '^acme\b' >/dev/null
jq -e '.commands == [{"match":"acme: expired","command":"acme login","when":"^acme\\b"}]' "$tmp/user.json" >/dev/null
check $? "helper: add-entry creates the user file"
[ -z "$(fbrun misses)" ]; check $? "helper: misses hides a miss that is in the user file"
fbrun add-entry 'acme: expired' 'acme login' '^acme\b' >/dev/null && fbrun add-entry 'widget locked' 'widget unlock' >/dev/null
jq -e '(.commands | length) == 2 and .commands[1] == {"match":"widget locked","command":"widget unlock"}' "$tmp/user.json" >/dev/null
check $? "helper: add-entry keeps entries and skips duplicates"
printf '{"other": 1, "commands": [{"match": "a", "command": "b"}]}' >"$tmp/user.json"
fbrun add-entry 'c' 'd' >/dev/null
jq -e '.other == 1 and (.commands | length) == 2' "$tmp/user.json" >/dev/null; check $? "helper: add-entry keeps other keys"
printf 'not json' >"$tmp/user.json"
! fbrun add-entry 'c' 'd' >/dev/null && [ "$(cat "$tmp/user.json")" = "not json" ]; check $? "helper: add-entry leaves an invalid file alone"

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
