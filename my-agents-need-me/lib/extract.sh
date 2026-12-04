#!/bin/sh
# Prints the audit window of a Claude Code session as one JSON object.
# Usage: extract.sh [--last-message <file>] [--skip-prompt <regex>] <transcript.jsonl>
# The window starts at the last human prompt. It includes the subagents that ran in the window.
# --last-message: the final assistant message. The window gets it when the transcript lacks it.
# --skip-prompt: prompts that match the regex do not start a window.
# "answers" lists the AskUserQuestion answers in the whole transcript. The audit uses them to close items.
set -u

die() { echo "my-agents-need-me: $1" >&2; exit 1; }
usage="usage: extract.sh [--last-message <file>] [--skip-prompt <regex>] <transcript.jsonl>"

command -v jq >/dev/null 2>&1 || die "jq is not installed"
last=/dev/null
skip=""
while [ $# -gt 0 ]; do
  case $1 in
    --last-message) [ $# -ge 2 ] || die "$usage"; last=$2; shift 2 ;;
    --skip-prompt) [ $# -ge 2 ] || die "$usage"; skip=$2; shift 2 ;;
    --) shift; break ;;
    -*) die "$usage" ;;
    *) break ;;
  esac
done
[ $# -eq 1 ] || die "$usage"
[ -f "$last" ] || [ "$last" = /dev/null ] || die "last message file not found: $last"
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

# run <mode> <budget> <start> <id> <meta file> <last message file> <skip regex> <transcript>
run() {
  jq -nR -f "$lib/extract.jq" \
    --arg mode "$1" --argjson budget "$2" --arg start "$3" --arg id "$4" --rawfile metaraw "$5" \
    --rawfile last "$6" --arg skip "$7" \
    --arg sid "$sid" --argjson tcap "$tcap" --argjson ecap "$ecap" --argjson pcap "$pcap" \
    "$8"
}

run main "$orch" "" "" /dev/null "$last" "$skip" "$transcript" > "$tmp/main.json" || die "cannot read $transcript"
start=$(jq -r '.window_start // ""' "$tmp/main.json") || die "cannot read the window start"

: > "$tmp/subs.jsonl"
if [ -d "$subdir" ]; then
  for f in "$subdir"/agent-*.jsonl; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .jsonl)
    id=${id#agent-}
    meta=${f%.jsonl}.meta.json
    [ -f "$meta" ] || meta=/dev/null
    run sub "$sub" "$start" "$id" "$meta" /dev/null "" "$f" >> "$tmp/subs.jsonl" || die "cannot read $f"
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
      last_message_added,
      prompt,
      orchestrator,
      subagents: $s,
      answers
    }' "$tmp/main.json" || die "cannot build the window"
