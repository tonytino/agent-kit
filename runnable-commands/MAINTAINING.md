# Maintaining runnable-commands

How to tune the hook from real use, and the decisions so far.

## Feedback loop

1. **Log.** Each nudge appends one line to `log.jsonl` in `$RUNNABLE_COMMANDS_HOME` (default `~/.claude/runnable-commands`). The line has the rule, the command, and a safe form of the `Bash` command. It never has the output.
2. **Review.** `/runnable-commands-review` shows the nudges since the last review. The user gives each one a verdict: right, wrong, wrong command, or skip. Verdicts go to `feedback.jsonl`. The cursor in `cursor.json` moves past judged nudges only, so a skipped nudge comes back next time.
3. **Miss.** `/runnable-commands-miss` records a command that the hook did not find. Misses go to `misses.jsonl`. The review lists each miss until the user file has a matching entry.
4. **Change.** The review proposes the smallest change. Nothing changes before the user approves it in that session.

`lib/feedback.sh` does the file work: list since the cursor, record a verdict, move the cursor, record a miss, list open misses, find patterns, and add a user entry. The skills hold only instructions. `test/run.sh` tests the helper.

### One-off or pattern

- One wrong verdict is a one-off. Note it. Change nothing unless the user asks.
- Two or more wrong verdicts on the same rule are a pattern. Propose a change.
- A miss is always worth a user entry if the user wants one.

### User file or public rule

- **User file** (`~/.claude/runnable-commands.json`). Use it for a CLI that is private or specific to the user, and for misses. The review adds the entry with `feedback.sh add-entry` after approval.
- **Public rule** (`hooks/nudge.jq`). Use it for a problem in a built-in or generic rule. The review describes the change and gives one negative and one positive test case. A person opens the pull request. The review never opens it.
- Never put a private CLI name, hostname, user name, or real output in this repository. Use made-up CLIs such as `acme` in tests and docs.

## Decisions

- The hook never blocks or denies a call. It only adds context.
- The hook fails open and silent. Missing `jq`, malformed input, an invalid user file, or a log that cannot be written gives no error. A failed log write still nudges.
- Only the extracted command reaches the agent. The rest of the output does not.
- The log never stores the output. It stores the `Bash` command on one line, cut to 200 characters. If the command looks like it holds a secret, the log keeps only its first word.
- The log is bounded. It keeps the last 500 lines when it passes 1000. Files are user-only.
- 0.1.1 tightened the generic rule. An unquoted command needs an instruction form, and the login word must be the second or third word. The generic rule skips the output of `Bash` calls that only show or search files.

## Known limits

- A single `Bash` line that prints file text with a signed-out phrase and also calls that CLI can fire a built-in rule. For example, `cat notes.md && gh pr list` where `notes.md` has "not logged into any GitHub hosts". The file-viewer skip applies to the generic rule only.
- A user entry cannot stop a built-in or generic rule from firing. A wrong built-in or generic nudge needs a public rule change.
- Detection is a heuristic. It can miss a command, or find one in unrelated text.

## Change log

| Version | Change | Why |
| --- | --- | --- |
| 0.1.0 | First release: generic rule, built-in rules, user entries. | Login commands were named inline, with no Run button. |
| 0.1.1 | Generic rule needs an instruction form. Skips file viewers. | The generic rule matched prose and file text. |
| 0.2.0 | Nudge log, review and miss skills, this file. | Tune the hook from real use. |
