#!/bin/sh
# Audits the window of a Claude Code session since the last successful audit with a cheap model, and updates the ledger.
# Usage: audit.sh <transcript.jsonl>
# Ledger: ${MANM_HOME:-$HOME/.claude/my-agents-need-me}/<session_id>.json
# The window starts where the last successful audit ended, else at the session start.
# An empty window gets no model call. The ledger records a skipped audit.
# On failure the ledger items and the cursor stay unchanged. The audit log records the error. Exit status is 1.
set -u

# Recursion guard. The audit model runs with MANM_AUDIT=1.
[ "${MANM_AUDIT+set}" = set ] && exit 0

die() { echo "my-agents-need-me: $1" >&2; exit 1; }

usage="usage: audit.sh <transcript.jsonl>"
command -v jq >/dev/null 2>&1 || die "jq is not installed"
case ${1:-} in -*) die "$usage" ;; esac
[ $# -eq 1 ] || die "$usage"
transcript=$1
lib=$(cd "$(dirname "$0")" && pwd) || die "cannot find the lib directory"

sid=$(basename "$transcript" .jsonl)
printf '%s' "$sid" | grep -Eq '^[A-Za-z0-9_-]+$' || die "invalid session id: $sid"
home=${MANM_HOME:-$HOME/.claude/my-agents-need-me}
ledger=$home/$sid.json
model=${MANM_MODEL:-haiku}
bin=${MANM_CLAUDE_BIN:-claude}
# Thinking budget for the audit model. With thinking on, one audit takes up to two minutes.
thinking=${MANM_THINKING_TOKENS:-0}
printf '%s' "$thinking" | grep -Eq '^[0-9]+$' || die "MANM_THINKING_TOKENS is not a number: $thinking"

mkdir -p "$home" || die "cannot create $home"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-audit.XXXXXX") || die "cannot create a temp directory"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM

if [ -f "$ledger" ]; then
  jq -e 'type == "object" and (.items | type) == "array" and (.audits | type) == "array"' \
    "$ledger" >/dev/null 2>&1 || die "ledger is not valid, left unchanged: $ledger"
  cp "$ledger" "$tmp/ledger.json" || die "cannot read $ledger"
else
  jq -n --arg sid "$sid" '{session_id: $sid, items: [], audits: []}' > "$tmp/ledger.json"
fi

# Replaces null or invalid JSON files with null, so that ledger.jq can read them.
nullify() {
  for f in "$@"; do
    jq -e . "$f" >/dev/null 2>&1 || echo null > "$f"
  done
}

# update_ledger <error> [skipped]: writes the ledger atomically.
update_ledger() {
  nullify "$tmp/window.json" "$tmp/cli.json" "$tmp/out.json"
  new=$(mktemp "$ledger.XXXXXX") || return 1
  if jq -L "$lib" -f "$lib/ledger.jq" \
    --slurpfile out "$tmp/out.json" --slurpfile cli "$tmp/cli.json" --slurpfile window "$tmp/window.json" \
    --arg error "$1" --arg skipped "${2:-}" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg model "$model" \
    "$tmp/ledger.json" > "$new" && mv "$new" "$ledger"; then
    return 0
  fi
  rm -f "$new"
  return 1
}

# fail <message>: logs the error in the ledger and exits 1.
fail() {
  msg=$(printf '%s' "$1" | tr '\n' ' ' | cut -c1-300)
  rm -f "$tmp/out.json"
  update_ledger "$msg" || echo "my-agents-need-me: cannot write $ledger" >&2
  die "$msg"
}

firstline() { [ -f "$1" ] && head -n 1 "$1" | cut -c1-200; }

# summary: one JSON line on stdout.
summary() {
  jq -c --arg ledger "$ledger" '{
    session_id,
    new_items: .audits[-1].new_items,
    skipped: (.audits[-1].skipped == true),
    open: ([.items[] | select(.status == "open")] | length),
    ledger: $ledger
  }' "$ledger"
}

after=$(jq -r -L "$lib" 'include "common"; cursor.after // ""' "$tmp/ledger.json") || die "cannot read the cursor in $ledger"
from=$(jq -r -L "$lib" 'include "common"; cursor.from // ""' "$tmp/ledger.json") || die "cannot read the cursor in $ledger"
if [ -n "$after" ]; then
  set -- --after "$after"
elif [ -n "$from" ]; then
  set -- --from "$from"
else
  set --
fi

"$lib/extract.sh" "$@" "$transcript" > "$tmp/window.json" 2> "$tmp/extract.err" \
  || fail "extract failed: $(firstline "$tmp/extract.err")"

if jq -e '.empty' "$tmp/window.json" >/dev/null 2>&1; then
  echo null > "$tmp/cli.json"
  echo null > "$tmp/out.json"
  update_ledger "" true || die "cannot write $ledger"
  summary
  exit 0
fi

jq -r -L "$lib" -f "$lib/message.jq" --slurpfile ledger "$tmp/ledger.json" "$tmp/window.json" > "$tmp/message.txt" \
  || fail "cannot build the audit message"

command -v "$bin" >/dev/null 2>&1 || fail "claude CLI not found: $bin"
rubric=$(cat "$lib/rubric.md") || fail "cannot read the rubric"
schema=$(jq -c . "$lib/schema.json") || fail "cannot read the schema"

# Without --strict-mcp-config and --setting-sources "", user MCP tools overflow the prompt.
env -i HOME="$HOME" PATH="$PATH" USER="${USER:-}" MANM_AUDIT=1 MAX_THINKING_TOKENS="$thinking" \
  "$bin" -p --model "$model" --output-format json --no-session-persistence \
  --tools "" --strict-mcp-config --setting-sources "" \
  --system-prompt "$rubric" --json-schema "$schema" \
  < "$tmp/message.txt" > "$tmp/cli.json" 2> "$tmp/cli.err"
rc=$?

if ! jq -e 'type == "object"' "$tmp/cli.json" >/dev/null 2>&1; then
  if [ "$rc" -ne 0 ]; then
    fail "claude exited $rc: $(firstline "$tmp/cli.err")"
  fi
  fail "claude returned invalid JSON"
fi
if [ "$rc" -ne 0 ] || jq -e '.is_error == true' "$tmp/cli.json" >/dev/null; then
  fail "model call failed (exit $rc): $(jq -r '.result // .subtype // "unknown error" | tostring' "$tmp/cli.json" | head -n 1 | cut -c1-200)"
fi

jq -e -f "$lib/parse.jq" "$tmp/cli.json" > "$tmp/out.json" 2>/dev/null \
  || fail "model output failed validation"

update_ledger "" || die "cannot write $ledger"
summary
