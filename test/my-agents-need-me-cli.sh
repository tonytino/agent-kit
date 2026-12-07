#!/bin/sh
# Tests for my-agents-need-me: the Stop hook, the renderer, and the manm command.
# A stub replaces the claude CLI (MANM_CLAUDE_BIN). No test calls a real model.
set -u
cd "$(dirname "$0")/.." || exit 1

root=$PWD/my-agents-need-me
fx=$PWD/test/my-agents-need-me/fixtures
fail=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-hook-test.XXXXXX") || exit 1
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
q1='{"new_items":[{"kind":"question","summary":"Choose Postgres or SQLite.","quote":"Should I use Postgres or SQLite?","source":"orchestrator"},{"kind":"unverified","summary":"Tests did not run.","quote":"TODO: tests not run","source":"subagent:ainside"}],"resolved":[],"dismissed":[]}'
q2='{"new_items":[{"kind":"outward_action","summary":"A PR was opened.","quote":"gh pr create","source":"orchestrator"}],"resolved":[],"dismissed":[]}'

# input <transcript> [jq assignments]: Stop hook input JSON.
input() {
  jq -cn --arg t "$1" '{session_id: ($t | split("/") | last | rtrimstr(".jsonl")), transcript_path: $t,
    hook_event_name: "Stop", stop_hook_active: false, last_assistant_message: ""}'"${2:+ | $2}"
}

# hook <input JSON> [VAR=value ...]: runs the Stop hook. Output in $tmp/hook.out. Exit status in $rc.
hook() {
  in=$1; shift
  rm -f "$stub/stdin.txt"
  printf '%s' "$in" | env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$@" \
    "$root/hooks/stop.sh" > "$tmp/hook.out" 2> "$tmp/hook.err"
  rc=$?
}

# silent <name>: the hook exited 0, printed nothing, and did not call the model.
silent() {
  if [ "$rc" -eq 0 ] && [ ! -s "$tmp/hook.out" ] && [ ! -e "$stub/stdin.txt" ]; then ok "$1"; else bad "$1"; fi
}
# quiet <name>: the hook exited 0 and printed nothing. The model call is allowed.
quiet() {
  if [ "$rc" -eq 0 ] && [ ! -s "$tmp/hook.out" ]; then ok "$1"; else bad "$1"; fi
}

main=$fx/sess-main.jsonl
ledger=$home/sess-main.json
respond 0 "$(so "$q1")"

# ---- Silent exits ----

hook "$(input "$main")" MANM_AUDIT=1
silent "MANM_AUDIT set: silent"
hook "$(input "$main")" MY_AGENTS_NEED_ME=off
silent "MY_AGENTS_NEED_ME=off: silent"
hook "$(input "$main" '.stop_hook_active = true')"
silent "stop_hook_active: silent"
hook "$(input "$fx/sess-trivial.jsonl")"
silent "trivial window: silent"
hook "$(input "$fx/sess-dismiss.jsonl")"
silent "trivial dismiss without open items: silent"
hook "$(input "$fx/sess-cmd.jsonl")"
silent "window of the manm command: silent"
if [ ! -e "$ledger" ]; then ok "silent exits write no ledger"; else bad "silent exits write no ledger"; fi

# ---- First audit: block with the list ----

hook "$(input "$main" '.last_assistant_message = "FINAL_ONLY_IN_HOOK_INPUT Pick a region."')"
check "block output is valid JSON" '.decision == "block" and (.reason | type) == "string"' "$tmp/hook.out"
check "reason tells the orchestrator to print verbatim" '.reason | startswith("my-agents-need-me: Output the markdown below verbatim")' "$tmp/hook.out"
check "reason contains the rendered list" '.reason | contains("## My agents need me") and contains("- **1.** Question: Choose Postgres or SQLite.") and contains("- **2.** Not verified")' "$tmp/hook.out"
has "last_assistant_message reaches the audit input" "ASSISTANT: FINAL_ONLY_IN_HOOK_INPUT Pick a region." "$stub/stdin.txt"
check "ledger records the printed window" '.printed_window_start == "2026-01-01T11:00:00.000Z"' "$ledger"
check "subagent items get the agent type" '.items[1].agent_type == "general-purpose"' "$ledger"
if [ -f "$home/sessions/sess-main" ] && [ "$(cat "$home/sessions/sess-main")" = "$main" ]; then
  ok "Stop hook records the transcript path"
else
  bad "Stop hook records the transcript path"
fi

# ---- Print once per window ----

respond 0 "$(so "$none")"
hook "$(input "$main" '.last_assistant_message = "KEEP_QUESTION Should I use Postgres or SQLite?"')"
quiet "same window, no new items: silent"
if [ -e "$stub/stdin.txt" ]; then ok "same window still audits"; else bad "same window still audits"; fi
if [ "$(grep -c 'KEEP_QUESTION' "$stub/stdin.txt")" -eq 1 ]; then
  ok "last message already in the transcript is not added twice"
else
  bad "last message already in the transcript is not added twice"
fi

respond 0 "$(so "$q2")"
hook "$(input "$main")"
check "new item reprints" '.decision == "block" and (.reason | contains("### New") and contains("- **3.** Visible to others") and contains("### Still open"))' "$tmp/hook.out"

# A new window with open items prints once, even with no new items.
jq '.printed_window_start = "2025-12-31T00:00:00.000Z"' "$ledger" > "$tmp/l.json" && mv "$tmp/l.json" "$ledger"
respond 0 "$(so "$none")"
hook "$(input "$main")"
check "new window with open items prints" '.decision == "block" and (.reason | contains("### New") | not)' "$tmp/hook.out"
hook "$(input "$main")"
quiet "new window prints only once"

respond 0 "$(so '{"new_items":[],"resolved":[1,2,3],"dismissed":[]}')"
jq '.printed_window_start = null | .items |= map(.window = "2026-01-01T10:00:00.000Z")' "$ledger" > "$tmp/l.json" && mv "$tmp/l.json" "$ledger"
hook "$(input "$main")"
quiet "nothing open: silent"
check "all items closed" 'all(.items[]; .status != "open")' "$ledger"

# ---- The window drops the output of this plugin ----

own=$tmp/sess-own.jsonl
jq -cn '
  {type: "user", origin: {kind: "human"}, timestamp: "2026-06-01T10:00:00.000Z", message: {role: "user", content: "OWN_PROMPT"}},
  {type: "assistant", timestamp: "2026-06-01T10:00:01.000Z", message: {role: "assistant", content: [{type: "text", text: "## My agents need me\n\n- **1.** OWN_LIST_NOISE"}]}},
  {type: "assistant", timestamp: "2026-06-01T10:00:02.000Z", message: {role: "assistant", content: [{type: "text", text: "## Audit cost\n\nOWN_COST_NOISE"}]}},
  {type: "assistant", timestamp: "2026-06-01T10:00:03.000Z", message: {role: "assistant", content: [{type: "text", text: "OWN_KEEP ## My agents need me"}]}}' > "$own"
"$root/lib/extract.sh" "$own" > "$tmp/own.json"
check "window drops the printed list and cost view" '.orchestrator.text | (contains("OWN_LIST_NOISE") or contains("OWN_COST_NOISE") | not) and contains("OWN_KEEP")' "$tmp/own.json"

# ---- Trivial window with a dismissal ----

dl=$home/sess-dismiss.json
jq -n '{session_id: "sess-dismiss", mode: "list", items: [{id: 1, kind: "question", summary: "S", quote: "Q",
  source: "orchestrator", status: "open", first_seen: "x", closed_at: null}], audits: []}' > "$dl"
respond 0 "$(so '{"new_items":[],"resolved":[],"dismissed":[1]}')"
hook "$(input "$fx/sess-dismiss.jsonl")"
if [ -e "$stub/stdin.txt" ]; then ok "trivial dismiss with open items audits"; else bad "trivial dismiss with open items audits"; fi
quiet "trivial dismiss: silent when nothing is open"
check "trivial dismiss closes the item" '.items[0].status == "dismissed" and .mode == "list"' "$dl"

# ---- Fail open ----

respond 1 'boom'
hook "$(input "$main")"
check "audit failure: systemMessage" '(.systemMessage | startswith("my-agents-need-me: ")) and (has("decision") | not)' "$tmp/hook.out"
if [ "$rc" -eq 0 ]; then ok "audit failure: exit 0"; else bad "audit failure: exit 0"; fi

respond 0 "$(so "$q1")"
hook "$(input "$main")" MANM_CLAUDE_BIN="$tmp/no-such-claude"
check "missing claude CLI: systemMessage" '.systemMessage | contains("not found")' "$tmp/hook.out"

printf '1' > "$stub/sleep"
start=$(date +%s)
hook "$(input "$main")" MANM_HOOK_TIMEOUT=0
rm -f "$stub/sleep"
check "slow audit: systemMessage" '.systemMessage | contains("longer than 0 s")' "$tmp/hook.out"
if [ $(($(date +%s) - start)) -lt 10 ]; then ok "slow audit: the hook stops it"; else bad "slow audit: the hook stops it"; fi

hook 'not json'
check "invalid input: systemMessage" '.systemMessage | contains("not a JSON object")' "$tmp/hook.out"
hook "$(input "$tmp/missing.jsonl")"
check "missing transcript: systemMessage" '.systemMessage | contains("transcript not found")' "$tmp/hook.out"

printf '%s' "$(input "$main")" | env -i PATH=/nonexistent HOME="$tmp" /bin/sh "$root/hooks/stop.sh" > "$tmp/hook.out" 2>/dev/null
rc=$?
if [ "$rc" -eq 0 ] && jq -e '.systemMessage | contains("jq is not installed")' "$tmp/hook.out" >/dev/null; then
  ok "jq missing: systemMessage and exit 0"
else
  bad "jq missing: systemMessage and exit 0"
fi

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
has "footer: reply line" "Reply normally. To close an item, write \"dismiss N\"." "$tmp/list.md"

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

"$root/lib/render.sh" "$tmp/r.json" cost > "$tmp/cost.md" || bad "render cost exits 0"
has "cost view header" "| Time (UTC) | Model | Tokens in | Tokens out | Cost | Seconds | New items | Error |" "$tmp/cost.md"
has "cost view row" "| 2026-01-01 10:00:00 | claude-haiku-test | 3,600 | 50 | \$0.0300 | 5.2 | 2 | - |" "$tmp/cost.md"
has "cost view escapes pipes" "claude exited 1: a\\|b |" "$tmp/cost.md"
has "cost view total" "| **Total** | 3 audits | 1,003,600 | 55 | \$0.0312 | 6.1 | 4 | 1 failed |" "$tmp/cost.md"
if "$root/lib/render.sh" "$tmp/r.json" bogus >/dev/null 2>&1; then bad "unknown view fails"; else ok "unknown view fails"; fi

# ---- manm command ----

# cli [args...]: runs the command. Output in $tmp/cli.out.
cli() {
  rm -f "$stub/stdin.txt"
  env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" "$root/lib/cli.sh" "$@" > "$tmp/cli.out" 2>&1
  rc=$?
}

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"Choose a region.","quote":"Which region should I use?","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
cli --session sess-cmd
has "command prints the list" "- **1.** Question: Choose a region." "$tmp/cli.out"
has "command finds the transcript from the record" "CMD_PRIOR_PROMPT" "$stub/stdin.txt"
has "command window skips its own prompt" "CMD_QUESTION" "$stub/stdin.txt"
lacks "command prompt is not the latest prompt" "<command-message>" "$stub/stdin.txt"

cli --session sess-cmd cost
has "cost argument prints the cost view" "| **Total** | 1 audits |" "$tmp/cli.out"
if [ ! -e "$stub/stdin.txt" ]; then ok "cost view runs no audit"; else bad "cost view runs no audit"; fi

mkdir -p "$tmp/.claude/projects/p"
cp "$fx/sess-trivial.jsonl" "$tmp/.claude/projects/p/sess-trivial.jsonl"
respond 0 "$(so "$none")"
cli --session sess-trivial ""
has "command finds the transcript in the projects directory" "Nothing needs you." "$tmp/cli.out"

respond 1 'boom'
cli --transcript "$fx/sess-cmd.jsonl"
has "command shows a failed audit" "The latest audit failed" "$tmp/cli.out"
has "command still shows open items" "**1.**" "$tmp/cli.out"

cli --session sess-cmd bogus
if [ "$rc" -eq 0 ] && grep -q '^my-agents-need-me: unknown argument: bogus' "$tmp/cli.out"; then ok "unknown argument"; else bad "unknown argument"; fi
cli
has "no session" "no session id" "$tmp/cli.out"
cli --session 'a/b'
has "invalid session id" "invalid session id" "$tmp/cli.out"
cli --session sess-unknown
has "unknown session" "cannot find the transcript of session sess-unknown" "$tmp/cli.out"

# ---- Mode toggle ----

ml=$home/sess-mode.json
cli --session sess-mode mode
if [ "$rc" -eq 0 ] && grep -q '^my-agents-need-me: mode is list\.' "$tmp/cli.out"; then ok "mode: list by default"; else bad "mode: list by default"; fi
if [ ! -e "$ml" ]; then ok "mode: get writes no ledger"; else bad "mode: get writes no ledger"; fi
env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_MODE=ask "$root/lib/cli.sh" --session sess-mode mode > "$tmp/cli.out" 2>&1
has "mode: MANM_MODE sets the default" "my-agents-need-me: mode is ask." "$tmp/cli.out"
cli --session sess-mode mode ask
has "mode ask: confirms" "my-agents-need-me: mode is ask." "$tmp/cli.out"
check "mode ask: creates the ledger" '.session_id == "sess-mode" and .mode == "ask" and .items == [] and .audits == []' "$ml"
cli --session sess-mode mode
has "mode: reads the ledger" "my-agents-need-me: mode is ask." "$tmp/cli.out"
cli --session sess-mode mode list
has "mode list: confirms" "my-agents-need-me: mode is list." "$tmp/cli.out"
check "mode list: stored" '.mode == "list"' "$ml"
for a in "mode bogus" "mode ask extra" "mode list list" "modes"; do
  # shellcheck disable=SC2086
  cli --session sess-mode $a
  if [ "$rc" -eq 0 ] && grep -q '^my-agents-need-me: unknown argument' "$tmp/cli.out"; then ok "mode whitelist rejects: $a"; else bad "mode whitelist rejects: $a"; fi
done
check "mode whitelist: ledger unchanged" '.mode == "list"' "$ml"
printf 'garbage' > "$home/sess-badmode.json"
cli --session sess-badmode mode ask
if grep -q 'not valid' "$tmp/cli.out" && [ "$(cat "$home/sess-badmode.json")" = garbage ]; then
  ok "mode: invalid ledger left unchanged"
else
  bad "mode: invalid ledger left unchanged"
fi
rm -f "$home/sess-badmode.json"
if [ ! -e "$stub/stdin.txt" ]; then ok "mode runs no audit"; else bad "mode runs no audit"; fi

# ---- Stop hook in ask mode ----

rm -f "$ledger"
jq -n '{session_id: "sess-main", mode: "ask", items: [], audits: []}' > "$ledger"
respond 0 "$(so "$q1")"
hook "$(input "$main")"
check "ask mode: block" '.decision == "block"' "$tmp/hook.out"
check "ask mode: reason runs the wizard" '.reason | startswith("my-agents-need-me: Follow the instructions below.") and contains("## My agents need me: ask the user") and contains("AskUserQuestion") and contains("Set the header to \"Item N\"")' "$tmp/hook.out"
check "ask mode: reason has the items" '.reason | contains("### Open items") and contains("- **1.** Question: Choose Postgres or SQLite.") and contains("- **2.** Not verified")' "$tmp/hook.out"
check "ask mode: reason has the footer" '.reason | contains("### Footer") and contains("Latest audit: ")' "$tmp/hook.out"
check "ask mode: no verbatim list instruction" '.reason | contains("Output the markdown below verbatim") | not' "$tmp/hook.out"
check "ask mode: records the printed window" '.printed_window_start == "2026-01-01T11:00:00.000Z" and .mode == "ask"' "$ledger"
respond 0 "$(so "$none")"
hook "$(input "$main")"
quiet "ask mode: once per window"
hook "$(input "$main" '.stop_hook_active = true')"
silent "ask mode: stop_hook_active: silent"

# ---- Ask command ----

respond 0 "$(so '{"new_items":[{"kind":"question","summary":"Choose a region.","quote":"Which region should I use?","source":"orchestrator"}],"resolved":[],"dismissed":[]}')"
rm -f "$home/sess-cmd.json"
cli --session sess-cmd ask
has "ask command: wizard heading" "## My agents need me: ask the user" "$tmp/cli.out"
has "ask command: instructions" "Put at most 4 questions in one call." "$tmp/cli.out"
has "ask command: dismiss option" "Make one option \"Dismiss\"." "$tmp/cli.out"
has "ask command: items" "- **1.** Question: Choose a region." "$tmp/cli.out"
has "ask command: footer" "Latest audit: " "$tmp/cli.out"
has "ask command: audits the window before its prompt" "CMD_QUESTION" "$stub/stdin.txt"
respond 0 "$(so "$none")"
cli --session sess-trivial ask
has "ask command with nothing open: the list" "Nothing needs you." "$tmp/cli.out"
lacks "ask command with nothing open: no wizard" "ask the user" "$tmp/cli.out"

# ---- No second list after a command ----

# cmdwin <file> <command text>: a transcript whose last prompt is a command of this plugin.
cmdwin() {
  jq -cn --arg c "$2" '
    {type: "user", origin: {kind: "human"}, timestamp: "2026-08-01T10:00:00.000Z", message: {role: "user", content: "CW_PROMPT"}},
    {type: "assistant", timestamp: "2026-08-01T10:00:01.000Z", message: {role: "assistant", content: [{type: "tool_use", id: "c1", name: "Bash", input: {command: "make"}}]}},
    {type: "user", origin: {kind: "human"}, timestamp: "2026-08-01T10:01:00.000Z", message: {role: "user", content: $c}},
    {type: "assistant", timestamp: "2026-08-01T10:01:01.000Z", message: {role: "assistant", content: [{type: "tool_use", id: "c2", name: "AskUserQuestion", input: {questions: [{question: "Pick one?", header: "Pick", multiSelect: false, options: []}]}}]}}' > "$1"
}
respond 0 "$(so "$q1")"
for c in "my-agents-need-me:manm-ask|/my-agents-need-me:manm-ask" "my-agents-need-me:my-agents-need-me-ask|/my-agents-need-me:my-agents-need-me-ask" \
  "manm-ask|/manm-ask" "my-agents-need-me:manm|/my-agents-need-me:manm"; do
  m=${c%%|*}; n=${c#*|}
  cmdwin "$tmp/sess-cw.jsonl" "<command-message>$m</command-message>
<command-name>$n</command-name>
<command-args>mode ask</command-args>"
  jq -n '{session_id: "sess-cw", mode: "ask", items: [{id: 1, kind: "question", summary: "S", quote: "Q", source: "orchestrator", status: "open", first_seen: "x", closed_at: null}], audits: []}' > "$home/sess-cw.json"
  hook "$(input "$tmp/sess-cw.jsonl")"
  silent "window of $n: silent"
done
"$root/lib/extract.sh" "$tmp/sess-cw.jsonl" > "$tmp/cw.json"
check "extract: other AskUserQuestion calls stay TOOL_USE lines" '.orchestrator.text | contains("TOOL_USE AskUserQuestion: ") and (contains("WIZARD") | not)' "$tmp/cw.json"
if jq -e --arg re "$(cat "$root/lib/command-prompt.re")" '"<command-message>my-agents-need-me:manm-asking</command-message>" | test($re) | not' -n >/dev/null; then
  ok "command regex: no partial name match"
else
  bad "command regex: no partial name match"
fi

# ---- Wizard answers close items ----

wiz=$fx/sess-wizard.jsonl
wl=$home/sess-wizard.json
# wizard_ledger: items 1 to 4 open. The audit raised them before the wizard. Item 4 was raised after its answer.
wizard_ledger() {
  jq -n '{session_id: "sess-wizard", mode: "ask", printed_window_start: null, audits: [], items: [
    {id: 1, kind: "question", summary: "Choose Postgres or SQLite.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:05:00Z", closed_at: null, window: "2026-07-01T10:00:00.000Z"},
    {id: 2, kind: "unverified", summary: "Tests did not run.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:05:00Z", closed_at: null, window: "2026-07-01T10:00:00.000Z"},
    {id: 3, kind: "outward_action", summary: "A PR was opened.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:05:00Z", closed_at: null, window: "2026-07-01T10:00:00.000Z"},
    {id: 4, kind: "question", summary: "Pick a region.", quote: "", source: "orchestrator", status: "open", first_seen: "2026-07-01T10:30:00Z", closed_at: null, window: "2026-07-01T10:00:00.000Z"}]}' > "$wl"
}

"$root/lib/extract.sh" "$wiz" > "$tmp/wiz.json"
check "extract: answers from toolUseResult" '[.answers[] | select(.ids == [1])][0] | .answer == "Postgres" and .header == "Item 1" and .ts == "2026-07-01T10:12:00.000Z"' "$tmp/wiz.json"
check "extract: answers from the result text" '[.answers[] | select(.ids == [4])][0].answer == "us-east"' "$tmp/wiz.json"
check "extract: skipped question has no answer" '[.answers[] | select(.ids == [3])] == []' "$tmp/wiz.json"
check "extract: answers come from outside the window" '.trivial == true and .prompt == "WIZ_NEXT thanks"' "$tmp/wiz.json"
"$root/lib/extract.sh" --skip-prompt 'WIZ_NEXT|^<command-' "$wiz" > "$tmp/wiz2.json"
check "extract: ANSWER lines in the window" '.orchestrator.text | contains("ANSWER: Item 1: Choose Postgres or SQLite. => Postgres") and contains("ANSWER: Item 4: Pick a region. => us-east")' "$tmp/wiz2.json"
check "extract: wizard call is one WIZARD line" '.orchestrator.text | contains("WIZARD: asked the user about open items 1, 2, 3") and (contains("TOOL_USE AskUserQuestion") | not)' "$tmp/wiz2.json"
check "extract: drops the success result text" '.orchestrator.text | contains("WIZ_SUCCESS_NOISE") or contains("You can now continue") | not' "$tmp/wiz2.json"

# The next prompt has a trivial window. The wizard answers make the hook audit it.
wizard_ledger
respond 0 "$(so '{"new_items":[],"resolved":[1,3,4],"dismissed":[]}')"
hook "$(input "$wiz")"
if [ -e "$stub/stdin.txt" ]; then ok "trivial window with wizard answers audits"; else bad "trivial window with wizard answers audits"; fi
has "message lists the wizard answers" '{"item":1,"question":"Item 1: Choose Postgres or SQLite.","answer":"Postgres"}' "$stub/stdin.txt"
lacks "message omits answers given before the item" '"item":4' "$stub/stdin.txt"
check "wizard answer resolves the item" '.items[0] | .status == "resolved" and (.closed_at | type) == "string"' "$wl"
check "wizard dismiss closes the item" '.items[1].status == "dismissed"' "$wl"
check "earlier window: the model can close an item with no answer" '.items[2].status == "resolved"' "$wl"
check "earlier window: the model can close item 4" '.items[3].status == "resolved"' "$wl"

# The same window that raised the items: only wizard answers can close them.
wizard_ledger
respond 0 "$(so '{"new_items":[],"resolved":[1,3,4],"dismissed":[]}')"
env -i PATH="$PATH" HOME="$tmp" MANM_HOME="$home" MANM_CLAUDE_BIN="$stub/claude" \
  "$root/lib/audit.sh" --skip-prompt 'WIZ_NEXT|^<command-' "$wiz" > /dev/null 2>&1 || bad "same-window wizard audit exits 0"
check "same window: answered item resolves" '.items[0].status == "resolved"' "$wl"
check "same window: dismiss closes without the model" '.items[1].status == "dismissed"' "$wl"
check "same window: skipped item stays open" '.items[2].status == "open"' "$wl"
check "same window: answer before the item does not close it" '.items[3].status == "open"' "$wl"

# A failed audit closes nothing, also with a dismiss answer.
wizard_ledger
respond 1 'boom'
hook "$(input "$wiz")"
check "failed audit: wizard answers close nothing" 'all(.items[]; .status == "open")' "$wl"

# No answers after the items: a trivial window stays silent.
wizard_ledger
jq '.items |= map(.first_seen = "2026-07-01T11:00:00Z")' "$wl" > "$tmp/l.json" && mv "$tmp/l.json" "$wl"
hook "$(input "$wiz")"
silent "trivial window with old answers only: silent"

# Hook path: the hook blocked in the same window, and the wizard ran in the stop_hook_active turn.
# The next prompt has a trivial window. The audit closes the answered items. Skipped items print once.
wizard_ledger
jq '.printed_window_start = "2026-07-01T10:00:00.000Z"' "$wl" > "$tmp/l.json" && mv "$tmp/l.json" "$wl"
respond 0 "$(so '{"new_items":[],"resolved":[1],"dismissed":[]}')"
hook "$(input "$wiz")"
check "hook path: answered items closed" '.items[0].status == "resolved" and .items[1].status == "dismissed"' "$wl"
check "hook path: skipped items stay open" '.items[2].status == "open" and .items[3].status == "open"' "$wl"
check "hook path: wizard asks again about skipped items only" '.decision == "block" and (.reason | contains("**3.**") and contains("**4.**") and (contains("**1.**") or contains("**2.**") | not))' "$tmp/hook.out"

# ---- Plugin files ----

for s in my-agents-need-me manm; do
  f=$root/skills/$s/SKILL.md
  # shellcheck disable=SC2016
  if grep -qx "name: $s" "$f" && grep -qF '${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} $ARGUMENTS' "$f"; then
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
check "hooks.json: Stop hook with timeout and status message" '.hooks.Stop[0].hooks[0] | .timeout == 120 and (.statusMessage | length) > 0 and (.command | endswith("/hooks/stop.sh"))' "$root/hooks/hooks.json"

if [ -z "$(find "$home" -name '*.json.*')" ]; then ok "no temp ledger files left"; else bad "no temp ledger files left"; fi

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
