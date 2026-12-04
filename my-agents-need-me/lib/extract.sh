#!/bin/sh
# Prints the audit window of a Claude Code session as one JSON object.
# Usage: extract.sh <transcript.jsonl>
# The window starts at the last human prompt. It includes the subagents that ran in the window.
set -u

die() { echo "my-agents-need-me: $1" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is not installed"
[ $# -eq 1 ] || die "usage: extract.sh <transcript.jsonl>"
transcript=$1
[ -f "$transcript" ] || die "transcript not found: $transcript"
lib=$(cd "$(dirname "$0")" && pwd) || die "cannot find the lib directory"

int() {
  case $2 in
    '' | *[!0-9]*) die "$1 must be a positive integer" ;;
  esac
  [ "$2" -gt 0 ] || die "$1 must be a positive integer"
}
orch=${MANM_MAX_ORCH_CHARS:-150000}; int MANM_MAX_ORCH_CHARS "$orch"
sub=${MANM_MAX_SUB_CHARS:-30000}; int MANM_MAX_SUB_CHARS "$sub"
tcap=${MANM_MAX_TOOL_INPUT_CHARS:-2000}; int MANM_MAX_TOOL_INPUT_CHARS "$tcap"
ecap=${MANM_MAX_ERROR_CHARS:-500}; int MANM_MAX_ERROR_CHARS "$ecap"
pcap=${MANM_MAX_PROMPT_CHARS:-20000}; int MANM_MAX_PROMPT_CHARS "$pcap"

sid=$(basename "$transcript" .jsonl)
subdir=$(dirname "$transcript")/$sid/subagents

tmp=$(mktemp -d "${TMPDIR:-/tmp}/manm-extract.XXXXXX") || die "cannot create a temp directory"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM

# run <mode> <budget> <start> <id> <meta file> <transcript>
run() {
  jq -nR -f "$lib/extract.jq" \
    --arg mode "$1" --argjson budget "$2" --arg start "$3" --arg id "$4" --rawfile metaraw "$5" \
    --arg sid "$sid" --argjson tcap "$tcap" --argjson ecap "$ecap" --argjson pcap "$pcap" \
    "$6"
}

run main "$orch" "" "" /dev/null "$transcript" > "$tmp/main.json" || die "cannot read $transcript"
start=$(jq -r '.window_start // ""' "$tmp/main.json") || die "cannot read the window start"

: > "$tmp/subs.jsonl"
if [ -d "$subdir" ]; then
  for f in "$subdir"/agent-*.jsonl; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .jsonl)
    id=${id#agent-}
    meta=${f%.jsonl}.meta.json
    [ -f "$meta" ] || meta=/dev/null
    run sub "$sub" "$start" "$id" "$meta" "$f" >> "$tmp/subs.jsonl" || die "cannot read $f"
  done
fi

jq --slurpfile subs "$tmp/subs.jsonl" '
  ($subs | sort_by(.first_ts // "")) as $s
  | {
      session_id,
      window_start,
      trivial: (.tool_uses == 0 and ($s | length) == 0),
      truncated: (.truncated or any($s[]; .truncated)),
      tool_uses,
      prompt,
      orchestrator,
      subagents: $s
    }' "$tmp/main.json" || die "cannot build the window"
