#!/bin/sh
# Runs every case in test/nested-worktrees-cases.json through the nested-worktrees PreToolUse hook.
# A case has: name, tool (default Bash), cwd, command (Bash) or input (other tools), expect (allow or deny), and optional reason_has.
# Strings may hold placeholders. @TMP@ is the temporary directory as typed. @PTMP@ is its physical path.
# @WTDIR@ is a directory under @REPO@/.worktrees. @REPO@/sub is a subdirectory.
# @REPO@, @LINKED@, @SPACE@, @BARE@, @PLAIN@ are real repositories and directories under @TMP@. @PREPO@ and @PSPACE@ are physical.
# Every check uses a temporary log directory, never ~/.claude.
# NW_TEST_BASH=/bin/bash runs the hook under that bash.
# Hook inputs and jq programs sit in single quotes on purpose.
# shellcheck disable=SC2016,SC2319
set -u
cd "$(dirname "$0")/.." || exit 1
root=$(pwd)
hook=$root/nested-worktrees/hooks/guard.sh
remind=$root/nested-worktrees/hooks/remind.sh
cases=$root/test/nested-worktrees-cases.json
fail=0

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
ptmp=$(cd "$tmp" && pwd -P)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }

# Real repositories: one with a linked worktree, one in a path with a space, one bare, and a symlink.
mkdir -p "$tmp/home" "$tmp/plain" "$tmp/my repos"
g init -q "$tmp/repo" && g -C "$tmp/repo" commit -q --allow-empty -m init
g -C "$tmp/repo" worktree add -q "$tmp/linked" -b linked
g init -q "$tmp/my repos/repo" && g -C "$tmp/my repos/repo" commit -q --allow-empty -m init
g init -q --bare "$tmp/bare.git"
ln -s "$tmp/repo" "$tmp/link-to-repo"
mkdir -p "$tmp/repo/sub" "$tmp/repo/.worktrees/a"

# run_hook <input-json> [VAR=value ...]: prints stdout, returns the exit code.
run_hook() {
  in=$1
  shift
  printf '%s' "$in" | env -i PATH="$PATH" HOME="$tmp/home" NESTED_WORKTREES_HOME="$tmp/log" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null "$@" ${NW_TEST_BASH:+"$NW_TEST_BASH"} "$hook"
}
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }

n=$(jq 'length' "$cases")
i=0
while [ "$i" -lt "$n" ]; do
  c=$(jq -c --arg i "$i" --arg tmp "$tmp" --arg ptmp "$ptmp" '
    def sub_all: if type == "string" then
        split("@PTMP@") | join($ptmp) | split("@PREPO@") | join($ptmp + "/repo")
        | split("@PSPACE@") | join($ptmp + "/my repos/repo")
        | split("@WTDIR@") | join($tmp + "/repo/.worktrees/a") | split("@REPO@") | join($tmp + "/repo") | split("@LINKED@") | join($tmp + "/linked")
        | split("@SPACE@") | join($tmp + "/my repos/repo") | split("@BARE@") | join($tmp + "/bare.git")
        | split("@PLAIN@") | join($tmp + "/plain") | split("@TMP@") | join($tmp)
      else . end;
    .[$i | tonumber] | walk(sub_all)' "$cases")
  name=$(printf '%s' "$c" | jq -r .name)
  expect=$(printf '%s' "$c" | jq -r .expect)
  in=$(printf '%s' "$c" | jq -c '{tool_name: (.tool // "Bash"), cwd: .cwd, tool_input: (if .command then {command} else .input end)}')
  out=$(run_hook "$in")
  code=$?
  got=$(printf '%s' "$out" | jq -rs '.[0].hookSpecificOutput.permissionDecision // "allow"')
  if [ "$code" -ne 0 ]; then
    echo "FAIL $name: exit $code"; fail=1
  elif [ "$got" != "$expect" ]; then
    echo "FAIL $name: expected $expect, got $got: $out"; fail=1
  elif ! printf '%s' "$out" | jq -e --argjson c "$c" '
      ($c.reason_has // []) as $want | if $want == [] then true
      else .hookSpecificOutput.permissionDecisionReason as $r | all($want[]; . as $w | $r | contains($w)) end' >/dev/null 2>&1 \
      && [ "$expect" = deny ]; then
    echo "FAIL $name: reason lacks the expected text: $out"; fail=1
  else
    echo "ok   $name"
  fi
  i=$((i + 1))
done

repo_in() { jq -cn --arg d "$tmp/repo" --arg c "$1" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}'; }

# The hook fails closed on malformed input and missing jq. The fast path needs neither.
out=$(run_hook "worktree {not json" 2>/dev/null); code=$?
[ "$code" = 0 ] && printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null
check $? "malformed input that mentions a worktree denies"
out=$(run_hook 'not json'); code=$?
[ "$code" = 0 ] && [ -z "$out" ]; check $? "malformed input without the word worktree allows"
mkdir "$tmp/nojq" && ln -s "$(command -v git)" "$tmp/nojq/git" && ln -s "$(command -v cat)" "$tmp/nojq/cat"
out=$(printf '%s' "$(repo_in 'git worktree add .worktrees/x')" | env -i PATH="$tmp/nojq" /bin/bash "$hook" 2>&1); code=$?
[ "$code" = 2 ]; check $? "missing jq denies with exit 2 when the input mentions a worktree"
out=$(printf '%s' "$(repo_in 'ls')" | env -i PATH="$tmp/nojq" /bin/bash "$hook" 2>&1); code=$?
[ "$code" = 0 ] && [ -z "$out" ]; check $? "missing jq allows a command that does not mention a worktree"

# Fast path: cwd under .worktrees does not matter, with or without jq.
wt_in() { jq -cn --arg d "$tmp/repo/.worktrees/a" --arg c "$1" '{tool_name: "Bash", cwd: $d, transcript_path: "/x/-worktrees-/t.jsonl", tool_input: {command: $c}}'; }
mkdir -p "$tmp/nojq-cat" && ln -s "$(command -v cat)" "$tmp/nojq-cat/cat"
out=$(wt_in 'ls' | env -i PATH="$tmp/nojq-cat" /bin/bash "$hook" 2>&1); code=$?
[ "$code" = 0 ] && [ -z "$out" ]; check $? "ls from a .worktrees cwd, no jq: allowed, no output"
out=$(wt_in 'git worktree add ../sib' | env -i PATH="$tmp/nojq" /bin/bash "$hook" 2>&1); code=$?
[ "$code" = 2 ]; check $? "worktree add from a .worktrees cwd, no jq: exit 2"
out=$(wt_in 'ls' | env -i PATH="$tmp/nojq" /bin/bash "$hook" 2>&1); code=$?
[ "$code" = 0 ] && [ -z "$out" ]; check $? "ls from a .worktrees cwd with git on the path only: allowed, no output"

# Deny log.
rm -rf "$tmp/log"
run_hook "$(repo_in 'git worktree add .worktrees/ok')" >/dev/null
run_hook "$(repo_in 'ls')" >/dev/null
[ ! -e "$tmp/log/log.jsonl" ]; check $? "allow writes no log line"
run_hook "$(repo_in 'git worktree add ../x')" >/dev/null
run_hook '{"tool_name":"EnterWorktree","cwd":"/x","tool_input":{}}' >/dev/null
jq -e -s --arg root "$ptmp/repo" --arg cwd "$tmp/repo" '
  length == 2
  and all(.[]; (.ts | test("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$")) and (keys == ["command","cwd","reason","root","target","tool","ts"]))
  and .[0].tool == "Bash" and .[0].cwd == $cwd and .[0].command == "git worktree add ../x"
  and .[0].target == ($root | sub("/repo$"; "/x")) and .[0].root == $root
  and (.[0].reason | contains($root + "/.worktrees/x"))
  and .[1].tool == "EnterWorktree" and .[1].target == null and .[1].root == null' "$tmp/log/log.jsonl" >/dev/null
check $? "each deny writes one line with ts, tool, cwd, command, reason, target, root"
[ -z "$(find "$tmp/log" "$tmp/log/log.jsonl" -prune -perm -g=r -o -prune -perm -o=r)" ]; check $? "log directory and file are user-only"

# Empty fields stay empty in the log.
rm -rf "$tmp/log2"
run_hook '{"tool_name":"EnterWorktree","tool_input":{}}' NESTED_WORKTREES_HOME="$tmp/log2" >/dev/null
jq -e -s 'length == 1 and .[0].tool == "EnterWorktree" and .[0].cwd == "" and .[0].command == ""' "$tmp/log2/log.jsonl" >/dev/null
check $? "log record keeps an empty cwd and command empty"
rm -rf "$tmp/log2"
run_hook '{"tool_name":"Bash","cwd":"","tool_input":{"command":"git worktree add .worktrees/x"}}' NESTED_WORKTREES_HOME="$tmp/log2" >/dev/null
jq -e -s 'length == 1 and .[0].tool == "Bash" and .[0].cwd == "" and .[0].command == "git worktree add .worktrees/x"' "$tmp/log2/log.jsonl" >/dev/null
check $? "log record keeps an empty cwd empty for a Bash deny"

# A log failure never changes the decision.
bad=$(run_hook "$(repo_in 'git worktree add ../x')")
: >"$tmp/file"
other=$(run_hook "$(repo_in 'git worktree add ../x')" NESTED_WORKTREES_HOME="$tmp/file/sub"); code=$?
[ "$code" = 0 ] && [ -n "$bad" ] && [ "$bad" = "$other" ]; check $? "unwritable log directory gives the same deny"
if [ "$(id -u)" != 0 ]; then
  mkdir "$tmp/ro" && chmod 500 "$tmp/ro"
  other=$(run_hook "$(repo_in 'git worktree add ../x')" NESTED_WORKTREES_HOME="$tmp/ro"); code=$?
  [ "$code" = 0 ] && [ "$bad" = "$other" ] && [ ! -e "$tmp/ro/log.jsonl" ]; check $? "read-only log directory gives the same deny"
  chmod 700 "$tmp/ro"
fi

# The log stays bounded.
h=$tmp/trim
mkdir -p "$h"
j=0
while [ "$j" -lt 1000 ]; do echo "{\"id\":\"old$j\"}"; j=$((j + 1)); done >"$h/log.jsonl"
run_hook "$(repo_in 'git worktree add ../x')" NESTED_WORKTREES_HOME="$h" >/dev/null
[ "$(wc -l <"$h/log.jsonl" | tr -d ' ')" = 500 ] && [ "$(tail -n 1 "$h/log.jsonl" | jq -r .tool)" = Bash ]
check $? "log keeps the last 500 lines when it passes 1000"

# The SessionStart reminder prints valid JSON with additionalContext and no systemMessage.
out=$(env -i PATH=/nonexistent "$remind"); code=$?
[ "$code" = 0 ] && printf '%s' "$out" | jq -e '.hookSpecificOutput.hookEventName == "SessionStart"
  and (.hookSpecificOutput.additionalContext | contains("git worktree add .worktrees/<name>") and contains("EnterWorktree"))
  and (has("systemMessage") | not)' >/dev/null
check $? "remind.sh prints additionalContext and works without jq"

[ "$fail" -eq 0 ] && echo "all passed"
exit "$fail"
