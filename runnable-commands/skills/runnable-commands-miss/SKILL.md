---
name: runnable-commands-miss
description: 'Records a login or auth command that the runnable-commands hook missed, and offers to add a user entry so it fires next time. Use when the user runs /runnable-commands-miss, or says a command should have been a runnable block, for example "that should have been a runnable block" or "the hook missed that login command".'
argument-hint: "[note]"
allowed-tools: Bash("${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" *)
---

The runnable-commands hook missed a command that the user had to run. Record the miss.

## 1. Find the call

Find the most recent `Bash` call in this conversation that failed or that asked for a login or auth step. If you cannot find one, ask the user which output it was. Do not guess.

## 2. Propose an entry

Propose these fields:

- `match`: a short, specific regular expression for the output, for example `acme: session expired`. Case-insensitive. Use a fixed phrase from the CLI's message. Do not include secrets, tokens, user names, email addresses, hostnames, account IDs, or paths with personal names.
- `command`: the command the user had to run. One line.
- `when`: a regular expression for the CLI in the Bash command, for example `^acme\b` or `(^|\s)acme(\s|$)`.
- `note`: one short line. Use the argument if the user gave one: $ARGUMENTS

Show the four fields to the user and ask for approval. Change them if the user asks.

## 3. Record it

On approval, run:

```
"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" miss '<match>' '<command>' '<when>' '<note>'
```

Quote each argument in single quotes. If the helper prints an error, fix the field and ask again.

## 4. Offer the user entry

Ask if the user wants the entry in `~/.claude/runnable-commands.json` now, so the hook fires next time. On yes, run:

```
"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" add-entry '<match>' '<command>' '<when>'
```

The helper creates the file with `{"commands": []}` if it is missing, keeps the existing entries, and checks that the file is valid JSON after the write. On no, say that `/runnable-commands-review` lists the miss until it is in the file.
