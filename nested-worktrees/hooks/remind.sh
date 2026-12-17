#!/bin/sh
# SessionStart hook. Tells the model where worktrees go. Needs no jq. Fails open and silent.
# shellcheck disable=SC2016
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"Create git worktrees inside the repository: run `git worktree add .worktrees/<name>` from the repo. Never create a sibling directory such as ../<repo>-<name>. Do not use the EnterWorktree tool. A hook denies any other location."}}' 2>/dev/null
exit 0
