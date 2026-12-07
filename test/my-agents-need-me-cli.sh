#!/bin/sh
# Tests for my-agents-need-me: the SessionStart hook, the renderer, the manm commands, and wizard answers.
# A stub replaces the claude CLI (MANM_CLAUDE_BIN). No test calls a real model.
set -u
cd "$(dirname "$0")/.." || exit 1

root=$PWD/my-agents-need-me
fx=$PWD/test/my-agents-need-me/fixtures
fail=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-cli-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
check() {
  if jq -e "$2" "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi
}
# has <name> <fixed string> <file>
has() {
  if grep -qF -- "$2" "$3"; then ok "$1"; else bad "$1"; fi
}
# lacks <name> <fixed string> <file>
lacks() {
  if grep -qF -- "$2" "$3"; then bad "$1"; else ok "$1"; fi
}

home=$tmp/home
stub=$tmp/stub
mkdir -p "$home" "$stub"

# Stub claude CLI. Records its input. Prints $stub/response.json. Sleeps $stub/sleep seconds if set.
cat > "$stub/claude" <<EOF
#!/bin/sh
cat > "$stub/stdin.txt"
[ -f "$stub/sleep" ] && sleep "\$(cat "$stub/sleep")"
cat "$stub/response.json"
exit \$(cat "$stub/code")
EOF
chmod +x "$stub/claude"

respond() { printf '%s' "$1" > "$stub/code"; printf '%s' "$2" > "$stub/response.json"; }
so() {
  printf '{"type":"result","is_error":false,"result":"","structured_output":%s,"total_cost_usd":0.03,"duration_ms":5230,"usage":{"input_tokens":1000,"output_tokens":50,"cache_creation_input_tokens":2500,"cache_read_input_tokens":100},"modelUsage":{"claude-haiku-test":{}}}' "$1"
}
none='{"new_items":[],"resolved":[],"dismissed":[]}'

# ---- The window drops the output of this plugin ----

own=$tmp/sess-own.jsonl
jq -cn '
  {type: "user", origin: {kind: "human"}, timestamp: "2026-06-01T10:00:00.000Z", message: {role: "user", content: "OWN_PROMPT"}},
  {type: "assistant", timestamp: "2026-06-01T10:00:01.000Z", message: {role: "assistant", content: [{type: "text", text: "## My agents need me\n\n- **1.** OWN_LIST_NOISE"}]}},
  {type: "assistant", timestamp: "2026-06-01T10:00:02.000Z", message: {role: "assistant", content: [{type: "text", text: "## Audit cost\n\nOWN_COST_NOISE"}]}},
  {type: "assistant", timestamp: "2026-06-01T10:00:03.000Z", message: {role: "assistant", content: [{type: "text", text: "OWN_KEEP ## My agents need me"}]}}' > "$own"
jq -cn '{type: "assistant", timestamp: "2026-06-01T10:00:04.000Z", message: {role: "assistant", content: [{type: "text", text: "my-agents-need-me: OWN_ERROR_NOISE"}]}}' >> "$own"
"$root/lib/extract.sh" "$own" > "$tmp/own.json"
check "window drops the printed list, cost view, and error line" '.orchestrator.text | (contains("OWN_LIST_NOISE") or contains("OWN_COST_NOISE") or contains("OWN_ERROR_NOISE") | not) and contains("OWN_KEEP")' "$tmp/own.json"

# ---- SessionStart record ----

jq -cn --arg t "$fx/sess-cmd.jsonl" '{session_id: "sess-cmd", transcript_path: $t, hook_event_name: "SessionStart"}' \
  | env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" "$root/hooks/record.sh" > "$tmp/rec.out"
if [ ! -s "$tmp/rec.out" ] && [ "$(cat "$home/sessions/sess-cmd")" = "$fx/sess-cmd.jsonl" ]; then
  ok "SessionStart records the transcript path silently"
else
  bad "SessionStart records the transcript path silently"
fi
printf '{"session_id":"../x","transcript_path":"/y"}' | env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" "$root/hooks/record.sh"
if [ ! -e "$home/x" ] && [ ! -e "$home/sessions/../x" ]; then ok "record rejects bad session ids"; else bad "record rejects bad session ids"; fi

# ---- Renderer ----

cat > "$tmp/r.json" <<'EOF'
{"session_id":"s","mode":"list","items":[
{"id":1,"kind":"question","summary":"Pick A or B.","quote":"A or B?","source":"orchestrator","agent_type":null,"status":"open","first_seen":"2026-01-01T10:00:00Z","closed_at":null},
{"id":2,"kind":"unverified","summary":"Tests not run.","quote":"","source":"subagent:ab","agent_type":"general-purpose","status":"dismissed","first_seen":"2026-01-01T10:00:00Z","closed_at":"2026-01-01T11:00:00Z"},
{"id":5,"kind":"failure_worked_around","summary":"Lint | failed.","quote":"lint\nerror","source":"subagent:cd","agent_type":"Explore","status":"open","first_seen":"2026-01-01T11:00:00Z","closed_at":null},
{"id":7,"kind":"decision","summary":"Picked v2.","quote":"","source":"subagent:ef","status":"open","first_seen":"2026-01-01T11:00:00Z","closed_at":null}],
"audits":[
{"at":"2026-01-01T10:00:00Z","model":"claude-haiku-test","input_tokens":1000,"output_tokens":50,"cache_creation_input_tokens":2500,"cache_read_input_tokens":100,"cost_usd":0.03,"duration_ms":5230,"new_items":2,"error":null,"truncated":false},
{"at":"2026-01-01T11:00:00Z","model":"claude-haiku-test","input_tokens":1000000,"output_tokens":5,"cache_creation_input_tokens":null,"cache_read_input_tokens":0,"cost_usd":0.0012,"duration_ms":900,"new_items":2,"error":null,"truncated":true},
{"at":"2026-01-01T12:00:00Z","model":"haiku","input_tokens":null,"output_tokens":null,"cache_creation_input_tokens":null,"cache_read_input_tokens":null,"cost_usd":null,"duration_ms":null,"new_items":0,"error":"claude exited 1: a|b","truncated":null}]}
EOF
"$root/lib/render.sh" "$tmp/r.json" > "$tmp/list.md" || bad "render list exits 0"
has "list heading" "## My agents need me" "$tmp/list.md"
has "item number equals the ledger id" "- **5.** Failure worked around: Lint | failed. \"lint error\" (subagent Explore/cd)" "$tmp/list.md"
has "subagent without a type" "- **7.** Decision made for you: Picked v2. (subagent ef)" "$tmp/list.md"
has "orchestrator item" "- **1.** Question: Pick A or B. \"A or B?\" (orchestrator)" "$tmp/list.md"
lacks "closed items are not listed" "**2.**" "$tmp/list.md"
# The latest audit failed, so it added nothing: every open item is still open.
lacks "failed latest audit: no New section" "### New" "$tmp/list.md"
has "failed latest audit: footer" "The latest audit failed: claude exited 1: a|b." "$tmp/list.md"
has "footer: session total and audit count" "Session total: \$0.0312 over 3 audits." "$tmp/list.md"
has "footer: reply line" "Reply normally. To close an item, write \"dismiss N\". The next /manm closes it." "$tmp/list.md"

jq 'del(.audits[2])' "$tmp/r.json" > "$tmp/r2.json"
"$root/lib/render.sh" "$tmp/r2.json" > "$tmp/list2.md"
if awk '/^### New/{n=1} /^### Still open/{n=0; s=1} n && /\*\*5\.\*\*/{a=1} n && /\*\*7\.\*\*/{b=1} s && /\*\*1\.\*\*/{c=1} END{exit !(a && b && c)}' "$tmp/list2.md"; then
  ok "New and Still open split"
else
  bad "New and Still open split"
fi
has "footer: tokens in include cache, out, cost, seconds" "Latest audit: 1,000,000 tokens in (0 from cache), 5 out, \$0.0012, 0.9 s." "$tmp/list2.md"
has "footer: truncation" "The window was truncated." "$tmp/list2.md"

jq 'del(.audits[1:]) | .items[2].status = "resolved" | .items[3].status = "resolved"' "$tmp/r.json" > "$tmp/r3.json"
"$root/lib/render.sh" "$tmp/r3.json" > "$tmp/list3.md"
has "footer: cache tokens counted in" "Latest audit: 3,600 tokens in (2,600 from cache), 50 out, \$0.0300, 5.2 s. Session total: \$0.0300 over 1 audit." "$tmp/list3.md"
lacks "no truncation line" "truncated" "$tmp/list3.md"

jq '.items |= map(.status = "resolved")' "$tmp/r.json" > "$tmp/r4.json"
"$root/lib/render.sh" "$tmp/r4.json" > "$tmp/list4.md"
has "nothing open" "Nothing needs you." "$tmp/list4.md"

jq 'del(.audits[2]) | .audits += [{at: "2026-01-01T13:00:00Z", model: null, window_end: "x", new_items: 0, error: null, skipped: true}]' "$tmp/r.json" > "$tmp/r5.json"
"$root/lib/render.sh" "$tmp/r5.json" > "$tmp/list5.md"
lacks "skipped latest audit: no New section" "### New" "$tmp/list5.md"
has "skipped latest audit: footer line" "No new activity since the latest audit. No model call ran." "$tmp/list5.md"
has "skipped latest audit: totals count real audits" "Latest audit: 1,000,000 tokens in (0 from cache), 5 out, \$0.0012, 0.9 s. Session total: \$0.0312 over 2 audits." "$tmp/list5.md"
lacks "skipped latest audit: no stale truncation line" "truncated" "$tmp/list5.md"
"$root/lib/render.sh" "$tmp/r5.json" cost > "$tmp/cost5.md"
has "cost view leaves out skipped audits" "| **Total** | 2 audits |" "$tmp/cost5.md"

"$root/lib/render.sh" "$tmp/r.json" cost > "$tmp/cost.md" || bad "render cost exits 0"
has "cost view header" "| Time (UTC) | Model | Tokens in | Tokens out | Cost | Seconds | New items | Error |" "$tmp/cost.md"
has "cost view row" "| 2026-01-01 10:00:00 | claude-haiku-test | 3,600 | 50 | \$0.0300 | 5.2 | 2 | - |" "$tmp/cost.md"
has "cost view escapes pipes" "claude exited 1: a\\|b |" "$tmp/cost.md"
has "cost view total" "| **Total** | 3 audits | 1,003,600 | 55 | \$0.0312 | 6.1 | 4 | 1 failed |" "$tmp/cost.md"
if "$root/lib/render.sh" "$tmp/r.json" bogus >/dev/null 2>&1; then bad "unknown view fails"; else ok "unknown view fails"; fi

jq -cn '{session_id: "sess-x", transcript_path: "/y"}' | env -i PATH=/nonexistent HOME="$tmp" MANM_HOME="$tmp/nojq" /bin/sh "$root/hooks/record.sh" > "$tmp/rec.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$tmp/rec.out" ] && [ ! -e "$tmp/nojq" ]; then ok "record without jq: silent, exit 0"; else bad "record without jq: silent, exit 0"; fi

# ---- manm command ----

# cli [args...]: runs the command. Output in $tmp/cli.out.
cli() {
  rm -f "$stub/stdin.txt"
  env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$root/lib/cli.sh" "$@" > "$tmp/cli.out" 2>&1
  rc=$?
}
region='{"new_items":[{"kind":"question","summary":"Choose a region.","quote":"Which region should I use?","source":"orchestrator"}],"resolved":[],"dismissed":[]}'

respond 0 "$(so "$region")"
cli --session sess-cmd
has "command prints the list" "- **1.** Question: Choose a region." "$tmp/cli.out"
has "command prints the cost footer" "Latest audit: 3,600 tokens in" "$tmp/cli.out"
has "command finds the transcript from the record" "CMD_PRIOR_PROMPT" "$stub/stdin.txt"
has "command window has the work before the command" "CMD_QUESTION" "$stub/stdin.txt"
lacks "command prompt is not a user prompt" "<command-message>" "$stub/stdin.txt"

# A second command with no new work: no model call, no duplicate, nothing new.
cli --session sess-cmd
if [ ! -e "$stub/stdin.txt" ]; then ok "second command with no new work: no model call"; else bad "second command with no new work: no model call"; fi
has "second command: the item is still open" "- **1.** Question: Choose a region." "$tmp/cli.out"
lacks "second command: nothing new" "### New" "$tmp/cli.out"
has "second command: says so" "No new activity since the latest audit." "$tmp/cli.out"
check "second command: no duplicate" '(.items | length) == 1' "$home/sess-cmd.json"

cli --session sess-cmd cost
has "cost argument prints the cost view" "| **Total** | 1 audits |" "$tmp/cli.out"
if [ ! -e "$stub/stdin.txt" ]; then ok "cost view runs no audit"; else bad "cost view runs no audit"; fi

mkdir -p "$tmp/.claude/projects/p"
cp "$fx/sess-trivial.jsonl" "$tmp/.claude/projects/p/sess-trivial.jsonl"
respond 0 "$(so "$none")"
cli --session sess-trivial ""
has "command finds the transcript in the projects directory" "Nothing needs you." "$tmp/cli.out"

# A failed audit: the list shows the error and the earlier items.
mkdir -p "$tmp/c"
cf=$tmp/c/sess-cmdf.jsonl
cp "$fx/sess-cmd.jsonl" "$cf"
respond 0 "$(so "$region")"
cli --transcript "$cf"
jq -cn '{type: "assistant", timestamp: "2026-04-01T12:06:00.000Z", message: {role: "assistant", content: [{type: "text", text: "MORE_WORK"}]}}' >> "$cf"
respond 1 'boom'
cli --transcript "$cf"
has "command shows a failed audit" "The latest audit failed" "$tmp/cli.out"
has "command still shows open items" "**1.**" "$tmp/cli.out"

for a in bogus mode "mode ask" "mode list"; do
  # shellcheck disable=SC2086
  cli --session sess-cmd $a
  if [ "$rc" -eq 0 ] && grep -q '^my-agents-need-me: unknown argument: ' "$tmp/cli.out"; then ok "unknown argument: $a"; else bad "unknown argument: $a"; fi
done
if [ ! -e "$stub/stdin.txt" ]; then ok "unknown argument runs no audit"; else bad "unknown argument runs no audit"; fi
check "mode writes nothing to the ledger" 'has("mode") | not' "$home/sess-cmd.json"
cli
has "no session" "no session id" "$tmp/cli.out"
cli --session 'a/b'
has "invalid session id" "invalid session id" "$tmp/cli.out"
cli --session sess-unknown
has "unknown session" "cannot find the transcript of session sess-unknown" "$tmp/cli.out"

# ---- Ask command ----

respond 0 "$(so "$region")"
rm -f "$home/sess-cmd.json"
cli --session sess-cmd ask
has "ask command: wizard heading" "## My agents need me: ask the user" "$tmp/cli.out"
has "ask command: instructions" "Put at most 4 questions in one call." "$tmp/cli.out"
has "ask command: dismiss option" "Make one option \"Dismiss\"." "$tmp/cli.out"
has "ask command: items" "- **1.** Question: Choose a region." "$tmp/cli.out"
has "ask command: footer" "Latest audit: " "$tmp/cli.out"
has "ask command: audits the work before its prompt" "CMD_QUESTION" "$stub/stdin.txt"
rm -f "$home/sess-trivial.json"
respond 0 "$(so "$none")"
cli --session sess-trivial ask
has "ask command with nothing open: the list" "Nothing needs you." "$tmp/cli.out"
lacks "ask command with nothing open: no wizard" "ask the user" "$tmp/cli.out"

# ---- Command prompts ----

cw=$tmp/sess-cw.jsonl
jq -cn '
  {type: "user", origin: {kind: "human"}, timestamp: "2026-08-01T10:00:00.000Z", message: {role: "user", content: "CW_PROMPT"}},
  {type: "assistant", timestamp: "2026-08-01T10:00:01.000Z", message: {role: "assistant", content: [{type: "tool_use", id: "c1", name: "Bash", input: {command: "make"}}]}},
  {type: "assistant", timestamp: "2026-08-01T10:01:01.000Z", message: {role: "assistant", content: [{type: "tool_use", id: "c2", name: "AskUserQuestion", input: {questions: [{question: "Pick one?", header: "Pick", multiSelect: false, options: []}]}}]}}' > "$cw"
for c in "my-agents-need-me:manm-ask|/my-agents-need-me:manm-ask" "my-agents-need-me:my-agents-need-me-ask|/my-agents-need-me:my-agents-need-me-ask" \
  "manm-ask|/manm-ask" "my-agents-need-me:manm|/my-agents-need-me:manm" "my-agents-need-me|/my-agents-need-me"; do
  m=${c%%|*}; n=${c#*|}
  jq -cn --arg c "<command-message>$m</command-message>
<command-name>$n</command-name>
<command-args>cost</command-args>" '{type: "user", origin: {kind: "human"}, timestamp: "2026-08-01T10:02:00.000Z", message: {role: "user", content: $c}}' > "$tmp/cmdline.jsonl"
  cat "$cw" "$tmp/cmdline.jsonl" > "$tmp/sess-cw2.jsonl"
  "$root/lib/extract.sh" "$tmp/sess-cw2.jsonl" > "$tmp/cw.json"
  check "prompt of $n is not a user prompt" '.prompt_times == ["2026-08-01T10:00:00.000Z"] and (.orchestrator.text | contains("command-") | not)' "$tmp/cw.json"
done
check "extract: other AskUserQuestion calls stay TOOL_USE lines" '.orchestrator.text | contains("TOOL_USE AskUserQuestion: ") and (contains("WIZARD") | not)' "$tmp/cw.json"
jq -cn '{type: "user", origin: {kind: "human"}, timestamp: "2026-08-01T10:03:00.000Z", message: {role: "user", content: "<command-message>other-plugin:deploy</command-message>"}}' >> "$tmp/sess-cw2.jsonl"
"$root/lib/extract.sh" "$tmp/sess-cw2.jsonl" > "$tmp/cw.json"
check "commands of other plugins are user prompts" '.orchestrator.text | contains("USER_PROMPT: <command-message>other-plugin:deploy")' "$tmp/cw.json"
if jq -e --arg re "$(cat "$root/lib/command-prompt.re")" '"<command-message>my-agents-need-me:manm-asking</command-message>" | test($re) | not' -n >/dev/null; then
  ok "command regex: no partial name match"
else
  bad "command regex: no partial name match"
fi

# ---- Wizard answers close items ----

wiz=$fx/sess-wizard.jsonl
wl=$home/sess-wizard.json
# wizard_ledger: the /manm-ask audit covered the work up to the command. Items 1 to 3 come from it.
# Item 4 was raised after its answer.
wizard_ledger() {
  jq -n '{session_id: "sess-wizard", audits: [{at: "2026-07-01T10:10:05Z", window_start: "2026-07-01T10:00:00.000Z", window_end: "2026-07-01T10:10:01.000Z", new_items: 3, error: null}], items: [
    {id: 1, kind: "question", summary: "Choose Postgres or SQLite.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:10:05Z", closed_at: null, raised_at: "2026-07-01T10:10:01.000Z"},
    {id: 2, kind: "unverified", summary: "Tests did not run.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:10:05Z", closed_at: null, raised_at: "2026-07-01T10:10:01.000Z"},
    {id: 3, kind: "outward_action", summary: "A PR was opened.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:10:05Z", closed_at: null, raised_at: "2026-07-01T10:10:01.000Z"},
    {id: 4, kind: "question", summary: "Pick a region.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:13:35Z", closed_at: null, raised_at: "2026-07-01T10:13:30.000Z"}]}' > "$wl"
}
# wizard_audit <transcript>
wizard_audit() {
  rm -f "$stub/stdin.txt"
  env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$root/lib/audit.sh" "$1" > /dev/null 2>&1
}

"$root/lib/extract.sh" "$wiz" > "$tmp/wiz.json"
check "extract: answers from toolUseResult" '[.answers[] | select(.ids == [1])][0] | .answer == "Postgres" and .header == "Item 1" and .ts == "2026-07-01T10:12:00.000Z"' "$tmp/wiz.json"
check "extract: answers from the result text" '[.answers[] | select(.ids == [4])][0].answer == "us-east"' "$tmp/wiz.json"
check "extract: skipped question has no answer" '[.answers[] | select(.ids == [3])] == []' "$tmp/wiz.json"
check "extract: ANSWER lines in the window" '.orchestrator.text | contains("ANSWER: Item 1: Choose Postgres or SQLite. => Postgres") and contains("ANSWER: Item 4: Pick a region. => us-east")' "$tmp/wiz.json"
check "extract: wizard call is one WIZARD line" '.orchestrator.text | contains("WIZARD: asked the user about open items 1, 2, 3") and (contains("TOOL_USE AskUserQuestion") | not)' "$tmp/wiz.json"
check "extract: drops the success result text" '.orchestrator.text | contains("WIZ_SUCCESS_NOISE") or contains("You can now continue") | not' "$tmp/wiz.json"
"$root/lib/extract.sh" --after 2026-07-01T10:12:30.000Z "$wiz" > "$tmp/wiz2.json"
check "extract: answers come only from the window" '[.answers[].ids[]] == [4]' "$tmp/wiz2.json"

# The next audit starts at the cursor. Its window has the wizard calls, the answers, and the next prompt.
wizard_ledger
respond 0 "$(so '{"new_items":[],"resolved":[1,3,4],"dismissed":[]}')"
wizard_audit "$wiz" || bad "wizard audit exits 0"
has "message lists the wizard answers" '{"item":1,"question":"Item 1: Choose Postgres or SQLite.","answer":"Postgres"}' "$stub/stdin.txt"
lacks "message omits answers given before the item" '"item":4' "$stub/stdin.txt"
lacks "the window starts at the cursor" "USER_PROMPT: WIZ_PROMPT" "$stub/stdin.txt"
check "wizard answer resolves the item" '.items[0] | .status == "resolved" and (.closed_at | type) == "string"' "$wl"
check "wizard dismiss closes the item" '.items[1].status == "dismissed"' "$wl"
check "a later prompt lets the model close an item with no answer" '.items[2].status == "resolved"' "$wl"
check "a later prompt lets the model close item 4" '.items[3].status == "resolved"' "$wl"

# The wizard without a later prompt: only wizard answers can close items.
head -n 11 "$wiz" > "$tmp/sess-wizard.jsonl"
wizard_ledger
respond 0 "$(so '{"new_items":[],"resolved":[1,3,4],"dismissed":[]}')"
wizard_audit "$tmp/sess-wizard.jsonl" || bad "wizard audit without a prompt exits 0"
check "no prompt: answered item resolves" '.items[0].status == "resolved"' "$wl"
check "no prompt: dismiss closes without the model" '.items[1].status == "dismissed"' "$wl"
check "no prompt: skipped item stays open" '.items[2].status == "open"' "$wl"
check "no prompt: answer before the item does not close it" '.items[3].status == "open"' "$wl"

# A failed audit closes nothing, also with a dismiss answer.
wizard_ledger
respond 1 'boom'
wizard_audit "$wiz"
check "failed audit: wizard answers close nothing" 'all(.items[]; .status == "open")' "$wl"

# ---- Plugin files ----

for s in my-agents-need-me manm; do
  f=$root/skills/$s/SKILL.md
  # shellcheck disable=SC2016
  if grep -qx "name: $s" "$f" && grep -qx 'argument-hint: "\[cost\]"' "$f" \
    && grep -qF '${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} $ARGUMENTS' "$f"; then
    ok "skill $s runs the command"
  else
    bad "skill $s runs the command"
  fi
done
for s in my-agents-need-me-ask manm-ask; do
  f=$root/skills/$s/SKILL.md
  # shellcheck disable=SC2016
  if grep -qx "name: $s" "$f" && grep -qx 'disable-model-invocation: true' "$f" \
    && grep -qF '${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} ask`' "$f"; then
    ok "skill $s runs the ask command"
  else
    bad "skill $s runs the ask command"
  fi
done
if grep -rqiw 'mode' "$root/skills"; then bad "skills do not mention a mode"; else ok "skills do not mention a mode"; fi
check "hooks.json: no Stop hook" '.hooks | has("Stop") | not' "$root/hooks/hooks.json"
check "hooks.json: only the SessionStart record hook" '(.hooks | keys) == ["SessionStart"] and (.hooks.SessionStart[0].hooks[0].command | endswith("/hooks/record.sh"))' "$root/hooks/hooks.json"
if [ ! -e "$root/hooks/stop.sh" ]; then ok "no stop.sh"; else bad "no stop.sh"; fi

if [ -z "$(find "$home" -name '*.json.*')" ]; then ok "no temp ledger files left"; else bad "no temp ledger files left"; fi

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
