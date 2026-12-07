---
name: manm
description: 'Alias of my-agents-need-me. Audits the work in this Claude Code session since the last audit, then shows the list of items that need the user: questions, decisions, failures, and outward actions. Use when the user runs /manm. With the argument "cost", shows what each audit cost.'
argument-hint: "[cost]"
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/lib/cli.sh *)
disable-model-invocation: true
---

!`${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} $ARGUMENTS`

If the text above has the heading "## My agents need me: ask the user", follow the instructions under that heading. Else output the text above verbatim as your whole reply. Add no commentary. Take no other action.
