---
name: manm-ask
description: 'Alias of my-agents-need-me-ask. Audits the work since the last prompt, then asks the user about each open item with AskUserQuestion. Use when the user runs /manm-ask.'
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/lib/cli.sh *)
disable-model-invocation: true
---

!`${CLAUDE_PLUGIN_ROOT}/lib/cli.sh --session ${CLAUDE_SESSION_ID} ask`

If the text above has the heading "## My agents need me: ask the user", follow the instructions under that heading. Else output the text above verbatim as your whole reply. Add no commentary. Take no other action.
