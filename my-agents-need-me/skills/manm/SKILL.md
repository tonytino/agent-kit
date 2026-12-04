---
name: manm
description: 'Alias of my-agents-need-me. Shows the list of items in this Claude Code session that need the user: questions, decisions, failures, and outward actions. Use when the user runs /manm. With the argument "cost", shows what each audit cost.'
argument-hint: "[cost]"
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/lib/cli.sh *)
disable-model-invocation: true
---

!`${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} $ARGUMENTS`

Output the text above verbatim as your whole reply. Add no commentary. Take no other action.
