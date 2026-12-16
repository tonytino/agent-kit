#!/bin/sh
# Runs every case in test/cases.json through the block-self-bind-schedule PreToolUse hook and checks the decision.
# Then runs the runnable-commands checks further down.
# A case has: name, input (hook stdin), expect (deny, ask, or allow), and optional env.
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

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
