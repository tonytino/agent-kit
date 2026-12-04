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
check "window starts at the last human prompt" '.window_start == "2026-01-01T11:00:00.000Z"' "$w"
check "human prompt with array content" '.prompt == "[image]\nLATEST_PROMPT: build the widget"' "$w"
check "session id from the file name" '.session_id == "sess-main"' "$w"
check "meta, peer, and tool_result entries are not prompts" '.prompt | test("META|PEER|SUCCESS") | not' "$w"
check "keeps assistant text" '.orchestrator.text | contains("ASSISTANT: KEEP_TEXT") and contains("KEEP_QUESTION")' "$w"
check "keeps tool_use name and input" '.orchestrator.text | contains("TOOL_USE Bash: {\"command\":\"KEEP_TOOL make build\"}")' "$w"
check "keeps error tool results" '.orchestrator.text | contains("TOOL_ERROR: KEEP_ERROR")' "$w"
check "keeps task notifications" '.orchestrator.text | contains("NOTIFICATION: <task-notification>KEEP_NOTIFICATION")' "$w"
check "drops successful tool results" '.orchestrator.text | contains("SUCCESS_NOISE") | not' "$w"
check "drops thinking" '.orchestrator.text | contains("THINKING") | not' "$w"
check "drops meta, peer, and attachment entries" '.orchestrator.text | test("META_NOISE|PEER_NOISE|ATTACHMENT_NOISE") | not' "$w"
check "drops entries before the window" '.orchestrator.text | test("OLD_") | not' "$w"
check "caps tool input" '[.orchestrator.text | split("\n")[] | select(startswith("TOOL_USE Write"))][0] | (length < 2100) and endswith("...[cut]")' "$w"
check "counts tool uses" '.tool_uses == 3' "$w"
check "not trivial" '.trivial == false' "$w"
check "not truncated with default budgets" '.truncated == false' "$w"
check "includes subagents in the window" '[.subagents[].id] == ["ainside", "aspan"]' "$w"
check "excludes subagents before the window" '[.subagents[].id] | index("abefore") == null' "$w"
check "labels subagents from meta.json" '.subagents[0] | .agent_type == "general-purpose" and .description == "Research cache options"' "$w"
check "subagent without meta.json" '.subagents[1] | .agent_type == null and .description == null' "$w"
check "subagent keep and drop rules" '.subagents[0].text | contains("SUB_KEEP_TEXT") and contains("TOOL_USE Grep") and (test("SUB_SUCCESS_NOISE|SUB_THINKING") | not)' "$w"
check "spanning subagent keeps task, drops early entries" '.subagents[1].text | contains("TASK: SPAN_TASK") and contains("SPAN_KEEP_TEXT") and (contains("SPAN_EARLY_NOISE") | not)' "$w"

w=$tmp/legacy.json
extract "$w" "$fx/sess-legacy.jsonl" || bad "extract sess-legacy exits 0"
check "fallback without origin picks the last real prompt" '.prompt == "LEGACY_LATEST_PROMPT fix the bug"' "$w"
check "fallback window start" '.window_start == "2026-02-01T11:00:00.000Z"' "$w"
check "fallback keeps tool use and error" '.orchestrator.text | contains("LEGACY_TOOL") and contains("TOOL_ERROR: LEGACY_ERROR")' "$w"
check "fallback ignores meta, stdout, summary, sidechain" '(.prompt + .orchestrator.text) | test("NOISE") | not' "$w"

w=$tmp/trivial.json
extract "$w" "$fx/sess-trivial.jsonl" || bad "extract sess-trivial exits 0"
check "trivial window" '.trivial == true and .tool_uses == 0 and .subagents == []' "$w"

w=$tmp/cut.json
extract "$w" "$fx/sess-main.jsonl" MANM_MAX_ORCH_CHARS=300 MANM_MAX_SUB_CHARS=60 || bad "extract with small budgets exits 0"
check "truncation flag" '.truncated == true and .orchestrator.truncated == true' "$w"
check "truncation keeps start and end" '.orchestrator.text | startswith("ASSISTANT: KEEP_TEXT") and test("chars cut") and endswith("...[cut]")' "$w"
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

audit() {
  env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$@" "$lib/audit.sh" "$fx/sess-main.jsonl" \
    > "$tmp/audit.out" 2> "$tmp/audit.err"
}

ledger=$home/sess-main.json

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"Choose Postgres or SQLite.","quote":"Should I use Postgres or SQLite?","source":"orchestrator"},{"kind":"unverified","summary":"Tests did not run in the subagent.","quote":"TODO: tests not run","source":"subagent:ainside"}],"resolved":[],"dismissed":[]}')"
if audit; then ok "audit exits 0"; else bad "audit exits 0"; fi
check "ledger created" '.session_id == "sess-main" and .mode == "list"' "$ledger"
check "items get ids 1 and 2" '[.items[] | {id, status}] == [{"id":1,"status":"open"},{"id":2,"status":"open"}]' "$ledger"
check "item fields" '.items[0] | .kind == "question" and .source == "orchestrator" and (.first_seen | type) == "string" and .closed_at == null' "$ledger"
check "audit log records usage" '.audits[0] | .model == "claude-haiku-test" and .input_tokens == 100 and .output_tokens == 20 and .cache_creation_input_tokens == 5 and .cache_read_input_tokens == 7 and .cost_usd == 0.001 and .duration_ms == 1200 and .new_items == 2 and .error == null and .window_start == "2026-01-01T11:00:00.000Z" and .truncated == false' "$ledger"
check "summary line on stdout" '.new_items == 2 and .open == 2' "$tmp/audit.out"
if grep -q '^MANM_AUDIT=1$' "$stub/env.txt"; then ok "child runs with MANM_AUDIT=1"; else bad "child runs with MANM_AUDIT=1"; fi
if grep -q '^MAX_THINKING_TOKENS=0$' "$stub/env.txt"; then ok "thinking is off by default"; else bad "thinking is off by default"; fi
if grep -q '^--strict-mcp-config$' "$stub/args.txt" && grep -qx 'haiku' "$stub/args.txt" && grep -qx -- '--json-schema' "$stub/args.txt"; then
  ok "child gets the verified flags"
else
  bad "child gets the verified flags"
fi
if grep -q 'LATEST_PROMPT' "$stub/stdin.txt" && grep -q '<transcript>' "$stub/stdin.txt" && grep -q 'SUBAGENT ainside' "$stub/stdin.txt"; then
  ok "message has prompt, window, and subagents"
else
  bad "message has prompt, window, and subagents"
fi

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"  choose postgres or  SQLite. ","quote":"x","source":"orchestrator"},{"kind":"outward_action","summary":"A PR was opened.","quote":"gh pr create","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
audit MANM_MODEL=sonnet MANM_THINKING_TOKENS=2000 || bad "second audit exits 0"
check "no duplicate of an open item" '[.items[].id] == [1,2,3] and .items[2].kind == "outward_action"' "$ledger"
check "audit counts only added items" '.audits[1].new_items == 1' "$ledger"
if grep -q "^MAX_THINKING_TOKENS=2000$" "$stub/env.txt"; then ok "MANM_THINKING_TOKENS sets the thinking budget"; else bad "MANM_THINKING_TOKENS sets the thinking budget"; fi
if grep -qx 'sonnet' "$stub/args.txt"; then ok "MANM_MODEL selects the model"; else bad "MANM_MODEL selects the model"; fi
if grep -q '"id":1' "$stub/stdin.txt" && grep -q '"id":2' "$stub/stdin.txt"; then ok "message lists open items"; else bad "message lists open items"; fi

respond 0 "$(so '{"new_items":[],"resolved":[1,99],"dismissed":[2]}')"
audit || bad "same-window close audit exits 0"
check "a prompt cannot close items raised in its own window" '[.items[].status] == ["open","open","open"] and .items[0].window == "2026-01-01T11:00:00.000Z"' "$ledger"

# Marks the items as raised in an earlier window, so that the latest prompt can close them.
jq '.items |= map(.window = "2026-01-01T10:00:00.000Z")' "$ledger" > "$tmp/l.json" && mv "$tmp/l.json" "$ledger"
audit || bad "resolve audit exits 0"
check "resolve" '.items[0] | .status == "resolved" and (.closed_at | type) == "string"' "$ledger"
check "dismiss" '.items[1] | .status == "dismissed" and (.closed_at | type) == "string"' "$ledger"
check "unknown ids are ignored" '(.items | length) == 3 and .items[2].status == "open"' "$ledger"

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"Choose Postgres or SQLite.","quote":"Should I use Postgres or SQLite?","source":"orchestrator"}],"resolved":[],"dismissed":[3]}')"
audit || bad "fourth audit exits 0"
if grep -q '"id":1' "$stub/stdin.txt"; then bad "message omits closed items"; else ok "message omits closed items"; fi
check "ids are never reused" '[.items[].id] == [1,2,3,4] and .items[3].status == "open" and .items[2].status == "dismissed"' "$ledger"

# shellcheck disable=SC2016
respond 0 '{"type":"result","is_error":false,"result":"```json\n{\"new_items\":[{\"kind\":\"deviation\",\"summary\":\"Scope cut.\",\"quote\":\"skipped\",\"source\":\"subagent:aspan\"}],\"resolved\":[],\"dismissed\":[]}\n```","total_cost_usd":0.002}'
audit || bad "fenced result audit exits 0"
check "parses a fenced result without structured_output" '.items[4] | .id == 5 and .kind == "deviation" and .source == "subagent:aspan"' "$ledger"

# Failures leave items unchanged and log the error.
expect_failure() {
  name=$1; shift
  jq -c .items "$ledger" > "$tmp/items.before"
  n=$(jq '.audits | length' "$ledger")
  if audit "$@"; then bad "$name: exits non-zero"; return; fi
  jq -c .items "$ledger" > "$tmp/items.after"
  if cmp -s "$tmp/items.before" "$tmp/items.after"; then ok "$name: items unchanged"; else bad "$name: items unchanged"; fi
  check "$name: error logged" ".audits | length == $((n + 1)) and (.[-1].error | type) == \"string\" and .[-1].new_items == 0" "$ledger"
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

printf 'garbage' > "$home/sess-trivial.json"
if env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$lib/audit.sh" "$fx/sess-trivial.jsonl" >/dev/null 2>&1; then
  bad "corrupt ledger: exits non-zero"
elif [ "$(cat "$home/sess-trivial.json")" = garbage ]; then
  ok "corrupt ledger: left unchanged"
else
  bad "corrupt ledger: left unchanged"
fi

respond 0 "$(so '{"new_items":[],"resolved":[],"dismissed":[]}')"
env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$tmp/modehome" MANM_CLAUDE_BIN="$stub/claude" MANM_MODE=ask "$lib/audit.sh" "$fx/sess-main.jsonl" >/dev/null 2>&1
check "MANM_MODE sets the mode of a new ledger" '.mode == "ask"' "$tmp/modehome/sess-main.json"
env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$tmp/modehome2" MANM_CLAUDE_BIN="$stub/claude" MANM_MODE=bogus "$lib/audit.sh" "$fx/sess-main.jsonl" >/dev/null 2>&1
check "invalid MANM_MODE: list" '.mode == "list"' "$tmp/modehome2/sess-main.json"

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
