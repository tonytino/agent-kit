#!/bin/sh
# Prints the audit window of a Claude Code session as one JSON object.
# Usage: extract.sh [--after <time> | --from <time>] <transcript.jsonl>
# --after: the window holds the entries after this time. --from: the entries at or after this time.
# With neither, the window holds the whole session. The window includes subagent entries by the same rule.
# The window drops the prompts that run the commands of this plugin, and the output of these commands.
# window_end is the cursor for the next window: the last entry time that the window covers.
set -u

die() { echo "my-agents-need-me: $1" >&2; exit 1; }
usage="usage: extract.sh [--after <time> | --from <time>] <transcript.jsonl>"

command -v jq >/dev/null 2>&1 || die "jq is not installed"
after=""
from=""
while [ $# -gt 0 ]; do
  case $1 in
    --after) [ $# -ge 2 ] || die "$usage"; after=$2; shift 2 ;;
    --from) [ $# -ge 2 ] || die "$usage"; from=$2; shift 2 ;;
    --) shift; break ;;
    -*) die "$usage" ;;
    *) break ;;
  esac
done
[ $# -eq 1 ] || die "$usage"
[ -z "$after" ] || [ -z "$from" ] || die "$usage"
transcript=$1
[ -f "$transcript" ] || die "transcript not found: $transcript"
lib=$(cd "$(dirname "$0")" && pwd) || die "cannot find the lib directory"
cmdre=$(cat "$lib/command-prompt.re") || die "cannot read $lib/command-prompt.re"
# Entries after this time can still change while the extractor reads. The cursor stays at or before it.
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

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

# run <mode> <budget> <id> <meta file> <transcript>
run() {
  jq -nR -L "$lib" -f "$lib/extract.jq" \
    --arg mode "$1" --argjson budget "$2" --arg id "$3" --rawfile metaraw "$4" \
    --arg after "$after" --arg from "$from" --arg cmdre "$cmdre" \
    --arg sid "$sid" --argjson tcap "$tcap" --argjson ecap "$ecap" --argjson pcap "$pcap" \
    "$5"
}

run main "$orch" "" /dev/null "$transcript" > "$tmp/main.json" || die "cannot read $transcript"

: > "$tmp/subs.jsonl"
if [ -d "$subdir" ]; then
  for f in "$subdir"/agent-*.jsonl; do
    [ -f "$f" ] || continue
    id=$(basename "$f" .jsonl)
    id=${id#agent-}
    meta=${f%.jsonl}.meta.json
    [ -f "$meta" ] || meta=/dev/null
    run sub "$sub" "$id" "$meta" "$f" >> "$tmp/subs.jsonl" || die "cannot read $f"
  done
fi

jq -L "$lib" --slurpfile subs "$tmp/subs.jsonl" --arg after "$after" --arg now "$now" 'include "common";
  ($subs | sort_by(.first_ts // "")) as $s
  | ([.last_ts, $s[].last_ts] | map(strings) | max_by(ts_key)) as $seen
  | {
      session_id,
      window_start,
      # The next window starts after this time. With no new entries, the cursor stays.
      window_end: (if $seen == null then (if $after == "" then null else $after end)
                   else [$seen, $now] | min_by(ts_key) end),
      empty: (.orchestrator.text == "" and ($s | length) == 0),
      truncated: (.truncated or any($s[]; .truncated)),
      prompt_times,
      context_prompt,
      orchestrator,
      subagents: [$s[] | del(.last_ts)],
      answers
    }' "$tmp/main.json" || die "cannot build the window"
