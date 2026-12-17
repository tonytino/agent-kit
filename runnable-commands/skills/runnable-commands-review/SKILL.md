---
name: runnable-commands-review
description: 'Reviews the nudges of the runnable-commands hook since the last review. Asks the user if each nudge was right, records the verdicts, lists open misses, and proposes the smallest fix for each pattern. Use when the user runs /runnable-commands-review.'
allowed-tools: Bash("${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" *)
disable-model-invocation: true
---

!`"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" review`

If the text above does not have the heading "## runnable-commands review", output it verbatim as your whole reply and stop.

Else follow these steps. Run the helper as `"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" <command> ...`. Quote each argument in single quotes.

## 1. Ask about each new nudge

Each JSON line under "New nudges" is one nudge. `trigger` is the Bash command that gave the output. `command` is the command the hook told the agent to show. `rule` is the rule that matched: `user`, `generic`, or `builtin:<cli>`. The log has no output text. Judge from `trigger` and `command`, and from this conversation if the nudge happened in it.

Ask with AskUserQuestion. Put up to 4 nudges in one call, one question per nudge. Show `trigger`, `command`, and `rule` in the question. Give these options:

- Right: the user had to run this command.
- Wrong: the hook should not have fired.
- Wrong command: the hook should have fired with another command.
- Skip: decide later.

If AskUserQuestion is not available, show a numbered list and ask the user to reply with a verdict per number.

For "Wrong command", ask for the right command. Then record each verdict:

```
"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" verdict '<id>' right
"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" verdict '<id>' wrong
"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" verdict '<id>' wrong-command '<right command>'
```

Record nothing for Skip. A skipped nudge comes back in the next review. The helper moves the cursor past judged nudges only.

## 2. Find patterns

Run `"${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" patterns`. It lists each rule with two or more wrong verdicts. A rule with two or more wrong verdicts is a pattern. One wrong verdict is a one-off. Report one-offs, but propose no change for them unless the user asks.

## 3. Propose the smallest fix

Propose one change per pattern and per open miss. Make no change before the user approves it in this session.

- For a CLI that is private or specific to the user, or for an open miss, propose an entry for the user file (`~/.claude/runnable-commands.json`, or `$RUNNABLE_COMMANDS_FILE`): `{match, command, when}`. `match` is a short, specific regular expression for the output. `when` is a regular expression for the CLI in the Bash command. Put no secrets or personal data in it. On approval, run:

  ```
  "${CLAUDE_PLUGIN_ROOT}/lib/feedback.sh" add-entry '<match>' '<command>' '<when>'
  ```

  An entry cannot stop a built-in or generic rule from firing. For a wrong built-in or generic nudge, use the next item.

- For a problem in a built-in or generic rule, describe the rule change for a pull request to the public repository `tonytino/agent-kit`. Give one negative test case (output that must not nudge) and one positive test case (output that must still nudge) in the format of `test/runnable-commands-cases.json`. Use made-up CLI names, such as `acme`. Never put the user's private CLI names, hostnames, or output in the proposal. Do not open the pull request. Give the user the text.

## 4. Summarize

Say how many nudges got each verdict, how many you skipped, the patterns, and the changes that the user approved and you made.
