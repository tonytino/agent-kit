---
name: my-agents-need-me-ask
description: 'Audits the work in this Claude Code session since the last audit, then asks the user about each open item with AskUserQuestion: questions, decisions, failures, and outward actions. Use when the user runs /my-agents-need-me-ask.'
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/lib/cli.sh *)
disable-model-invocation: true
---

!`${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} ask`

If the text above has the heading "## My agents need me: ask the user", follow the instructions under that heading. Else output the text above verbatim as your whole reply. Add no commentary. Take no other action.
