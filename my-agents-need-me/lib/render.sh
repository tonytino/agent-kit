#!/bin/sh
# Prints a ledger as markdown.
# Usage: render.sh <ledger.json> [list|cost|ask]
set -u

die() { echo "my-agents-need-me: $1" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is not installed"
[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: render.sh <ledger.json> [list|cost|ask]"
ledger=$1
view=${2:-list}
case $view in
  list | cost | ask) ;;
  *) die "unknown view: $view" ;;
esac
lib=$(cd "$(dirname "$0")" && pwd) || die "cannot find the lib directory"
[ -f "$ledger" ] || die "ledger not found: $ledger"

jq -r -f "$lib/render.jq" --arg view "$view" --rawfile wizard "$lib/wizard.md" "$ledger" || die "cannot render $ledger"
