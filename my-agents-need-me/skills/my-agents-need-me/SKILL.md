---
name: my-agents-need-me
description: 'Shows the list of items in this Claude Code session that need the user: questions, decisions, failures, and outward actions. It audits the work since the last prompt first. Use when the user runs /my-agents-need-me. With the argument "cost", shows what each audit cost.'
argument-hint: "[cost]"
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/lib/cli.sh *)
disable-model-invocation: true
---

!`${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} $ARGUMENTS`

Output the text above verbatim as your whole reply. Add no commentary. Take no other action.
