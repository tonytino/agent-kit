#!/bin/sh
# Tests for my-agents-need-me: the extractor, the auditor, and the ledger.
# A stub replaces the claude CLI (MANM_CLAUDE_BIN). No test calls a real model.
set -u
cd "$(dirname "$0")/.." || exit 1

lib=$PWD/my-agents-need-me/lib
fx=$PWD/test/my-agents-need-me/fixtures
fail=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# check <name> <jq expression> <json file>: passes when the expression is true.
check() {
  if jq -e "$2" "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi
}

# extract <out file> <transcript> [VAR=value ...]
extract() {
  out=$1; f=$2; shift 2
  env -i PATH="$PATH" "$@" "$lib/extract.sh" "$f" > "$out"
}

# ---- Extractor ----

w=$tmp/main.json
extract "$w" "$fx/sess-main.jsonl" || bad "extract sess-main exits 0"
check "no cursor: the window starts at the session start" '.window_start == "2026-01-01T09:59:00.000Z" and (.orchestrator.text | startswith("USER_PROMPT: OLD_PROMPT: rename the widget\nASSISTANT: OLD_REPLY done"))' "$w"
check "window_end is the last entry time" '.window_end == "2026-01-01T11:01:05.000Z"' "$w"
check "all human prompts, in order, marked as user prompts" '.prompt_times == ["2026-01-01T10:00:00.000Z","2026-01-01T11:00:00.000Z"] and (.orchestrator.text | test("USER_PROMPT: OLD_PROMPT[^\n]*\n(.|\n)*USER_PROMPT: \\[image\\]\nLATEST_PROMPT: build the widget"))' "$w"
check "session id from the file name" '.session_id == "sess-main"' "$w"
check "meta, peer, and tool_result entries are not prompts" '.orchestrator.text | test("USER_PROMPT: (META|PEER|SUCCESS)") | not' "$w"
check "no context prompt without a cursor" '.context_prompt == null' "$w"
check "keeps assistant text" '.orchestrator.text | contains("ASSISTANT: KEEP_TEXT") and contains("KEEP_QUESTION")' "$w"
check "keeps tool_use name and input" '.orchestrator.text | contains("TOOL_USE Bash: {\"command\":\"KEEP_TOOL make build\"}")' "$w"
check "keeps error tool results" '.orchestrator.text | contains("TOOL_ERROR: KEEP_ERROR")' "$w"
check "keeps task notifications" '.orchestrator.text | contains("NOTIFICATION: <task-notification>KEEP_NOTIFICATION")' "$w"
check "drops successful tool results" '.orchestrator.text | contains("SUCCESS_NOISE") | not' "$w"
check "drops thinking" '.orchestrator.text | contains("THINKING") | not' "$w"
check "drops meta, peer, and attachment entries" '.orchestrator.text | test("META_NOISE|PEER_NOISE|ATTACHMENT_NOISE") | not' "$w"
check "caps tool input" '[.orchestrator.text | split("\n")[] | select(startswith("TOOL_USE Write"))][0] | (length < 2100) and endswith("...[cut]")' "$w"
check "not empty" '.empty == false' "$w"
check "not truncated with default budgets" '.truncated == false' "$w"
check "no cursor: includes every subagent" '[.subagents[].id] == ["abefore", "aspan", "ainside"]' "$w"
check "labels subagents from meta.json" '[.subagents[] | select(.id == "ainside")][0] | .agent_type == "general-purpose" and .description == "Research cache options"' "$w"
check "subagent without meta.json" '[.subagents[] | select(.id == "aspan")][0] | .agent_type == null and .description == null' "$w"
check "subagent keep and drop rules" '[.subagents[] | select(.id == "ainside")][0].text | contains("SUB_KEEP_TEXT") and contains("TOOL_USE Grep") and (test("SUB_SUCCESS_NOISE|SUB_THINKING") | not)' "$w"

w=$tmp/after.json
env -i PATH="$PATH" "$lib/extract.sh" --after 2026-01-01T10:30:00.000Z "$fx/sess-main.jsonl" > "$w" || bad "extract --after exits 0"
check "--after drops entries at or before the cursor" '.orchestrator.text | test("OLD_") | not' "$w"
check "--after: window start and prompts" '.window_start == "2026-01-01T11:00:00.000Z" and .prompt_times == ["2026-01-01T11:00:00.000Z"]' "$w"
check "--after: the last prompt before the window is context" '.context_prompt == "OLD_PROMPT: rename the widget"' "$w"
check "--after: includes subagents by the same cursor" '[.subagents[].id] == ["aspan", "ainside"]' "$w"
env -i PATH="$PATH" "$lib/extract.sh" --after 2026-01-01T10:59:45.000Z "$fx/sess-main.jsonl" > "$w"
check "--after: spanning subagent keeps task, drops early entries" '[.subagents[] | select(.id == "aspan")][0].text | contains("TASK: SPAN_TASK") and contains("SPAN_KEEP_TEXT") and (contains("SPAN_EARLY_NOISE") | not)' "$w"
env -i PATH="$PATH" "$lib/extract.sh" --after 2026-01-01T10:00:00.000Z "$fx/sess-main.jsonl" > "$w"
check "--after is exclusive" '.prompt_times == ["2026-01-01T11:00:00.000Z"]' "$w"
env -i PATH="$PATH" "$lib/extract.sh" --from 2026-01-01T10:00:00.000Z "$fx/sess-main.jsonl" > "$w"
check "--from is inclusive" '.prompt_times == ["2026-01-01T10:00:00.000Z","2026-01-01T11:00:00.000Z"]' "$w"

w=$tmp/empty.json
env -i PATH="$PATH" "$lib/extract.sh" --after 2026-01-01T11:01:05.000Z "$fx/sess-main.jsonl" > "$w"
check "no new entries: empty window, the cursor stays" '.empty == true and .window_end == "2026-01-01T11:01:05.000Z" and .subagents == [] and .prompt_times == []' "$w"
if env -i PATH="$PATH" "$lib/extract.sh" --after x --from y "$fx/sess-main.jsonl" >/dev/null 2>&1; then
  bad "--after and --from together fail"
else
  ok "--after and --from together fail"
fi

w=$tmp/legacy.json
extract "$w" "$fx/sess-legacy.jsonl" || bad "extract sess-legacy exits 0"
check "fallback without origin finds the real prompts" '.prompt_times == ["2026-02-01T10:00:00.000Z","2026-02-01T11:00:00.000Z"] and (.orchestrator.text | contains("USER_PROMPT: LEGACY_LATEST_PROMPT fix the bug"))' "$w"
check "fallback keeps tool use and error" '.orchestrator.text | contains("LEGACY_TOOL") and contains("TOOL_ERROR: LEGACY_ERROR")' "$w"
check "fallback ignores meta, stdout, summary, sidechain" '.orchestrator.text | test("NOISE") | not' "$w"

w=$tmp/cmd.json
extract "$w" "$fx/sess-cmd.jsonl" || bad "extract sess-cmd exits 0"
check "plugin command prompts are not user prompts" '.prompt_times == ["2026-04-01T12:00:00.000Z"] and (.orchestrator.text | contains("command-") | not)' "$w"
check "the window keeps the work before the command" '.orchestrator.text | contains("CMD_QUESTION")' "$w"

w=$tmp/cut.json
extract "$w" "$fx/sess-main.jsonl" MANM_MAX_ORCH_CHARS=300 MANM_MAX_SUB_CHARS=60 || bad "extract with small budgets exits 0"
check "truncation flag" '.truncated == true and .orchestrator.truncated == true' "$w"
check "truncation keeps start and end" '.orchestrator.text | startswith("USER_PROMPT: OLD_PROMPT") and test("chars cut") and endswith("...[cut]")' "$w"
check "truncation respects the budget" '.orchestrator.text | length < 360' "$w"
check "subagent truncation" '.subagents[0].truncated == true' "$w"

if env -i PATH="$PATH" "$lib/extract.sh" "$tmp/missing.jsonl" >/dev/null 2>&1; then
  bad "missing transcript fails"
else
  ok "missing transcript fails"
fi
if env -i PATH="$PATH" MANM_MAX_ORCH_CHARS=abc "$lib/extract.sh" "$fx/sess-main.jsonl" >/dev/null 2>&1; then
  bad "bad budget fails"
else
  ok "bad budget fails"
fi

# ---- Auditor and ledger ----

home=$tmp/home
stub=$tmp/stub
mkdir -p "$home" "$stub"

# Writes a stub claude CLI that records its input and prints $stub/response.json.
cat > "$stub/claude" <<EOF
#!/bin/sh
cat > "$stub/stdin.txt"
printf '%s\n' "\$@" > "$stub/args.txt"
env > "$stub/env.txt"
cat "$stub/response.json"
exit \$(cat "$stub/code")
EOF
chmod +x "$stub/claude"

# respond <exit code> <response>
respond() { printf '%s' "$1" > "$stub/code"; printf '%s' "$2" > "$stub/response.json"; }

# so <structured output JSON>: a successful CLI result.
so() {
  printf '{"type":"result","is_error":false,"result":"","structured_output":%s,"total_cost_usd":0.001,"duration_ms":1200,"usage":{"input_tokens":100,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":7},"modelUsage":{"claude-haiku-test":{}}}' "$1"
}

# The audits run on a copy of sess-main. The tests append entries to it between audits.
work=$tmp/work
mkdir -p "$work"
cp -R "$fx/sess-main" "$fx/sess-main.jsonl" "$work/"
t=$work/sess-main.jsonl

audit() {
  rm -f "$stub/stdin.txt"
  env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$@" "$lib/audit.sh" "$t" \
    > "$tmp/audit.out" 2> "$tmp/audit.err"
}

# user <time> <text>: appends a human prompt. agent <time> <text>: appends assistant text.
user() { jq -cn --arg ts "$1" --arg c "$2" '{type: "user", origin: {kind: "human"}, timestamp: $ts, message: {role: "user", content: $c}}' >> "$t"; }
agent() { jq -cn --arg ts "$1" --arg c "$2" '{type: "assistant", timestamp: $ts, message: {role: "assistant", content: [{type: "text", text: $c}]}}' >> "$t"; }
# sent <name> <fixed string>: the audit message has the string. unsent: it does not.
sent() { if [ -f "$stub/stdin.txt" ] && grep -qF -- "$2" "$stub/stdin.txt"; then ok "$1"; else bad "$1"; fi; }
unsent() { if [ -f "$stub/stdin.txt" ] && ! grep -qF -- "$2" "$stub/stdin.txt"; then ok "$1"; else bad "$1"; fi; }

ledger=$home/sess-main.json
end1=2026-01-01T11:01:05.000Z

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"Choose Postgres or SQLite.","quote":"Should I use Postgres or SQLite?","source":"orchestrator"},{"kind":"unverified","summary":"Tests did not run in the subagent.","quote":"TODO: tests not run","source":"subagent:ainside"}],"resolved":[],"dismissed":[]}')"
if audit; then ok "audit exits 0"; else bad "audit exits 0"; fi
check "ledger created without a mode" '.session_id == "sess-main" and (has("mode") | not)' "$ledger"
check "items get ids 1 and 2" '[.items[] | {id, status}] == [{"id":1,"status":"open"},{"id":2,"status":"open"}]' "$ledger"
check "item fields" ".items[0] | .kind == \"question\" and .source == \"orchestrator\" and (.first_seen | type) == \"string\" and .closed_at == null and .raised_at == \"$end1\"" "$ledger"
check "audit log records usage and the cursor" ".audits[0] | .model == \"claude-haiku-test\" and .input_tokens == 100 and .output_tokens == 20 and .cache_creation_input_tokens == 5 and .cache_read_input_tokens == 7 and .cost_usd == 0.001 and .duration_ms == 1200 and .new_items == 2 and .error == null and .window_start == \"2026-01-01T09:59:00.000Z\" and .window_end == \"$end1\" and .truncated == false" "$ledger"
check "summary line on stdout" '.new_items == 2 and .open == 2 and .skipped == false' "$tmp/audit.out"
if grep -q '^MANM_AUDIT=1$' "$stub/env.txt"; then ok "child runs with MANM_AUDIT=1"; else bad "child runs with MANM_AUDIT=1"; fi
if grep -q '^MAX_THINKING_TOKENS=0$' "$stub/env.txt"; then ok "thinking is off by default"; else bad "thinking is off by default"; fi
if grep -q '^--strict-mcp-config$' "$stub/args.txt" && grep -qx 'haiku' "$stub/args.txt" && grep -qx -- '--json-schema' "$stub/args.txt"; then
  ok "child gets the verified flags"
else
  bad "child gets the verified flags"
fi
sent "no previous audit: the window starts at the session start" "USER_PROMPT: OLD_PROMPT: rename the widget"
sent "message has the later prompt" "LATEST_PROMPT"
sent "message has the transcript" "<transcript>"
sent "message has subagents, also the early one" "SUBAGENT abefore"
sent "message has subagents in the window" "SUBAGENT ainside"

# No new entries: no model call. The ledger records a skipped audit and keeps the cursor.
audit || bad "empty window audit exits 0"
if [ ! -e "$stub/stdin.txt" ]; then ok "empty window: no model call"; else bad "empty window: no model call"; fi
check "empty window: skipped audit, cursor kept" ".audits[1] | .skipped == true and .model == null and .new_items == 0 and .error == null and .window_end == \"$end1\"" "$ledger"
check "empty window: summary line" '.skipped == true and .new_items == 0 and .open == 2' "$tmp/audit.out"

# The second window covers only what came after the first.
user 2026-01-01T12:00:00.000Z "SECOND_PROMPT keep going"
agent 2026-01-01T12:00:05.000Z "SECOND_REPLY ok"
user 2026-01-01T12:01:00.000Z "<command-message>my-agents-need-me:manm</command-message>
<command-name>/my-agents-need-me:manm</command-name>"
respond 0 "$(so '{"new_items":[{"kind":"question","summary":"  choose postgres or  SQLite. ","quote":"x","source":"orchestrator"},{"kind":"outward_action","summary":"A PR was opened.","quote":"gh pr create","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
audit MANM_MODEL=sonnet MANM_THINKING_TOKENS=2000 || bad "second audit exits 0"
sent "second window: new prompt and reply" "USER_PROMPT: SECOND_PROMPT keep going"
unsent "second window: drops what the first audit covered" "KEEP_QUESTION"
unsent "second window: drops subagents that the first audit covered" "SUBAGENT"
unsent "second window: drops the plugin command prompt" "command-"
sent "second window: the earlier prompt is context" "## Earlier user prompt
[image]
LATEST_PROMPT: build the widget"
check "second window: the cursor moves" '.audits[2].window_start == "2026-01-01T12:00:00.000Z" and .audits[2].window_end == "2026-01-01T12:01:00.000Z"' "$ledger"
check "no duplicate of an open item with the same kind and summary" '[.items[].id] == [1,2,3] and .items[2].kind == "outward_action"' "$ledger"
check "audit counts only added items" '.audits[2].new_items == 1' "$ledger"
if grep -q "^MAX_THINKING_TOKENS=2000$" "$stub/env.txt"; then ok "MANM_THINKING_TOKENS sets the thinking budget"; else bad "MANM_THINKING_TOKENS sets the thinking budget"; fi
if grep -qx 'sonnet' "$stub/args.txt"; then ok "MANM_MODEL selects the model"; else bad "MANM_MODEL selects the model"; fi
sent "message lists open items" '"id":1'

# Many prompts in one window. An earlier prompt dismisses an item.
user 2026-01-01T13:00:00.000Z "dismiss 2"
agent 2026-01-01T13:00:05.000Z "Dismissed."
user 2026-01-01T13:02:00.000Z "THIRD_PROMPT also check the logs"
agent 2026-01-01T13:02:05.000Z "THIRD_REPLY logs are clean"
respond 0 "$(so '{"new_items":[],"resolved":[1,99],"dismissed":[2]}')"
audit || bad "many prompts audit exits 0"
if [ -f "$stub/stdin.txt" ] && awk '/USER_PROMPT: dismiss 2/{a=NR} /USER_PROMPT: THIRD_PROMPT/{b=NR} END{exit !(a && b && a < b)}' "$stub/stdin.txt"; then
  ok "many prompts: all user prompts, in order"
else
  bad "many prompts: all user prompts, in order"
fi
check "an earlier prompt in the window dismisses an item" '.items[1] | .status == "dismissed" and (.closed_at | type) == "string"' "$ledger"
check "a prompt in the window resolves an item" '.items[0] | .status == "resolved" and (.closed_at | type) == "string"' "$ledger"
check "unknown ids are ignored" '(.items | length) == 3 and .items[2].status == "open"' "$ledger"

# A prompt that comes before the audit raised the item cannot close it.
jq '.items[2].raised_at = "2026-01-01T15:00:00.000Z"' "$ledger" > "$tmp/l.json" && mv "$tmp/l.json" "$ledger"
user 2026-01-01T14:00:00.000Z "dismiss 3"
respond 0 "$(so '{"new_items":[],"resolved":[],"dismissed":[3]}')"
audit || bad "early prompt audit exits 0"
check "a prompt before the item was raised cannot close it" '.items[2].status == "open"' "$ledger"
user 2026-01-01T15:30:00.000Z "dismiss 3 please"
audit || bad "late prompt audit exits 0"
check "a prompt after the item was raised closes it" '.items[2].status == "dismissed"' "$ledger"
if grep -q '"id":1' "$stub/stdin.txt"; then bad "message omits closed items"; else ok "message omits closed items"; fi

# Duplicates: the same quote with another kind and source, quotes that contain each other, and repeats in one audit.
agent 2026-01-01T16:00:00.000Z "The subagent said: I have not re-requested review on the PR."
respond 0 "$(so '{"new_items":[{"kind":"action_needed","summary":"Re-request review on the PR.","quote":"I have not re-requested review on the PR.","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
audit || bad "duplicate setup audit exits 0"
check "ids are never reused" '[.items[].id] == [1,2,3,4] and .items[3].status == "open"' "$ledger"
agent 2026-01-01T16:10:00.000Z "RELAY_MARK"
respond 0 "$(so '{"new_items":[{"kind":"decision","summary":"Review was re-requested for you.","quote":"I have not re-requested review on the PR.","source":"subagent:ainside"},{"kind":"question","summary":"Re-request review?","quote":"\"i have NOT re-requested  review on the PR\"","source":"subagent:aspan"},{"kind":"unverified","summary":"Logs not checked.","quote":"Note: I have not re-requested review on the PR. Logs pending.","source":"orchestrator"},{"kind":"unverified","summary":"Cache not tested.","quote":"cache tests skipped for now","source":"orchestrator"},{"kind":"failure_worked_around","summary":"Cache tests failed and were skipped.","quote":"cache tests skipped for now","source":"subagent:aspan"},{"kind":"deviation","summary":"Short.","quote":"ok","source":"orchestrator"},{"kind":"dropped_promise","summary":"Other short.","quote":"ok then","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
audit || bad "duplicate audit exits 0"
check "same quote with another kind and source: no new item" '[.items[] | select(.quote | test("re-requested"; "i"))] | length == 1' "$ledger"
check "duplicates in one audit: added once" '[.items[] | select(.quote == "cache tests skipped for now")] | length == 1' "$ledger"
check "short quotes match only when equal" '[.items[] | select(.quote == "ok" or .quote == "ok then")] | length == 2' "$ledger"
check "duplicate audit counts only added items" '.audits[-1].new_items == 3' "$ledger"

agent 2026-01-01T17:00:00.000Z "FENCE_MARK"
# shellcheck disable=SC2016
respond 0 '{"type":"result","is_error":false,"result":"```json\n{\"new_items\":[{\"kind\":\"deviation\",\"summary\":\"Scope cut.\",\"quote\":\"skipped the docs\",\"source\":\"subagent:aspan\"}],\"resolved\":[],\"dismissed\":[]}\n```","total_cost_usd":0.002}'
audit || bad "fenced result audit exits 0"
check "parses a fenced result without structured_output" '.items[-1] | .kind == "deviation" and .source == "subagent:aspan"' "$ledger"

# Failures leave items and the cursor unchanged and log the error.
agent 2026-01-01T18:00:00.000Z "FAIL_WINDOW_MARK"
cursor_of() { jq -c -L "$lib" 'include "common"; cursor' "$ledger"; }
cursor_before=$(cursor_of)
expect_failure() {
  name=$1; shift
  jq -c .items "$ledger" > "$tmp/items.before"
  n=$(jq '.audits | length' "$ledger")
  if audit "$@"; then bad "$name: exits non-zero"; return; fi
  jq -c .items "$ledger" > "$tmp/items.after"
  if cmp -s "$tmp/items.before" "$tmp/items.after"; then ok "$name: items unchanged"; else bad "$name: items unchanged"; fi
  check "$name: error logged" ".audits | length == $((n + 1)) and (.[-1].error | type) == \"string\" and .[-1].new_items == 0" "$ledger"
  if [ "$(cursor_of)" = "$cursor_before" ]; then ok "$name: cursor unchanged"; else bad "$name: cursor unchanged"; fi
  if [ "$(wc -l < "$tmp/audit.err")" -eq 1 ]; then ok "$name: one-line stderr"; else bad "$name: one-line stderr"; fi
}

respond 1 'boom'
expect_failure "CLI exit 1"
respond 1 '{"type":"result","is_error":true,"result":"Not logged in. Please run /login","total_cost_usd":0}'
expect_failure "auth error"
check "auth error text logged" '.audits[-1].error | contains("Not logged in")' "$ledger"
respond 0 'not json'
expect_failure "invalid CLI JSON"
respond 0 "$(so '{"new_items":[{"kind":"bogus","summary":"x","quote":"y","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
expect_failure "invalid kind"
respond 0 "$(so '{"new_items":[{"kind":"question","summary":"x","quote":"y","source":"someone"}],"resolved":[],"dismissed":[]}')"
expect_failure "invalid source"
respond 0 '{"type":"result","is_error":false,"result":"I found nothing."}'
expect_failure "prose result"
expect_failure "missing CLI" MANM_CLAUDE_BIN="$tmp/no-such-claude"
check "missing CLI error text" '.audits[-1].error | contains("not found")' "$ledger"

respond 0 "$(so '{"new_items":[],"resolved":[],"dismissed":[]}')"
audit || bad "audit after failures exits 0"
sent "a failed audit keeps the cursor: the next window has its entries" "FAIL_WINDOW_MARK"
unsent "a failed audit keeps the cursor: the next window starts after the last success" "FENCE_MARK"

printf 'garbage' > "$home/sess-trivial.json"
if env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$lib/audit.sh" "$fx/sess-trivial.jsonl" >/dev/null 2>&1; then
  bad "corrupt ledger: exits non-zero"
elif [ "$(cat "$home/sess-trivial.json")" = garbage ]; then
  ok "corrupt ledger: left unchanged"
else
  bad "corrupt ledger: left unchanged"
fi

# A ledger from an older version: mode and printed_window_start, no window_end, items with window.
old=$tmp/oldhome
mkdir -p "$old"
jq -n '{session_id: "sess-main", mode: "ask", printed_window_start: "2026-01-01T11:00:00.000Z",
  items: [{id: 1, kind: "question", summary: "S", quote: "Q", source: "orchestrator", agent_type: null, status: "open",
    first_seen: "2026-01-01T10:30:00Z", closed_at: null, audit: 0, window: "2026-01-01T10:00:00.000Z"}],
  audits: [{at: "2026-01-01T10:30:00Z", model: "haiku", window_start: "2026-01-01T10:00:00.000Z", new_items: 1, error: null},
    {at: "2026-01-01T11:30:00Z", model: "haiku", window_start: "2026-01-01T11:00:00.000Z", new_items: 0, error: null},
    {at: "2026-01-01T11:40:00Z", model: "haiku", window_start: "2026-01-01T11:30:00.000Z", new_items: 0, error: "boom"}]}' > "$old/sess-main.json"
respond 0 "$(so '{"new_items":[],"resolved":[],"dismissed":[1]}')"
rm -f "$stub/stdin.txt"
if env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$old" MANM_CLAUDE_BIN="$stub/claude" "$lib/audit.sh" "$fx/sess-main.jsonl" > "$tmp/audit.out" 2>&1; then
  ok "old ledger: audit exits 0"
else
  bad "old ledger: audit exits 0"
fi
sent "old ledger: the window starts at the window start of the last successful audit" "USER_PROMPT: [image]"
unsent "old ledger: entries before it are not in the window" "USER_PROMPT: OLD_PROMPT"
check "old ledger: a prompt after first_seen closes an old item" '.items[0].status == "dismissed"' "$old/sess-main.json"
check "old ledger: the new audit has a cursor" ".audits[-1].window_end == \"$end1\" and .audits[-1].error == null" "$old/sess-main.json"

rm -f "$stub/stdin.txt"
if env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$tmp/guard" MANM_CLAUDE_BIN="$stub/claude" MANM_AUDIT=1 "$lib/audit.sh" "$fx/sess-main.jsonl" \
  && [ ! -e "$tmp/guard" ] && [ ! -e "$stub/stdin.txt" ]; then
  ok "recursion guard exits 0 and does nothing"
else
  bad "recursion guard exits 0 and does nothing"
fi

if [ -z "$(find "$home" -name '*.json.*')" ]; then ok "no temp ledger files left"; else bad "no temp ledger files left"; fi

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
