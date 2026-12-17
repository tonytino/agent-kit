# agent-kit

Tools for building with coding agents: skills, plugins, hooks, CI actions.

| Tool | Type | Purpose |
| --- | --- | --- |
| [pr-visuals](#pr-visuals) | Skill, CLI, GitHub Action | Put before/after screenshots and videos of a web app into PR descriptions. Gate PRs with labels. |
| [block-self-bind-schedule](#block-self-bind-schedule) | Claude Code hook plugin | Deny tool calls that schedule wakeups of the current session. |
| [nested-worktrees](#nested-worktrees) | Claude Code hook plugin | Keep every git worktree at `<repo>/.worktrees/<name>`. |
| [runnable-commands](#runnable-commands) | Claude Code hook plugin | Make the agent show a login command that you must run in its own fenced bash block. |

## Install

### Claude Code

```
/plugin marketplace add tonytino/agent-kit
/plugin install pr-visuals@agent-kit
/plugin install block-self-bind-schedule@agent-kit
/plugin install nested-worktrees@agent-kit
/plugin install runnable-commands@agent-kit
```

### Other agents

[`pr-visuals/skills/pr-visuals`](pr-visuals/skills/pr-visuals) is an [Agent Skills](https://agentskills.io/specification) skill. Agents that read `SKILL.md` skills can use it. Copy or link the directory into the agent's skills directory.

The Claude plugin wrapper is for Claude Code. `block-self-bind-schedule`, `nested-worktrees`, and `runnable-commands` are Claude Code hooks. They work only in Claude Code.

## pr-visuals

**Problem.** Reviewers cannot see a UI change from a diff. Agents open PRs without screenshots, or with screenshots of the whole app.

**What it does.** An agent writes a scenarios block into the PR body. The block lists only the pages and flows that the PR changes. pr-visuals opens each one on the before URL and the after URL with Playwright. It writes a before/after table of screenshots, and links to optional videos, into the PR body.

**Labels control it.** Nothing runs automatically.

| Label | Description |
| --- | --- |
| `visuals:none` | No UI impact. The pr-visuals check passes. |
| `visuals:generate` | Capture before/after visuals into the PR body. The job removes this label. |
| `visuals:still-valid` | The visuals still match this commit. Use after changes that do not affect the UI. The job removes this label. |

The `pr-visuals-check` status passes when one of these is true:

- The PR has `visuals:none`.
- A capture for the head commit has no failed after-side cells.
- `visuals:still-valid` confirmed the head commit, and the last capture has no failed after-side cells.

**Parts.**

- Skill: [`SKILL.md`](pr-visuals/skills/pr-visuals/SKILL.md). Tells the agent when and how to add visuals.
- CLI: commands `check`, `generate`, `still-valid`, `capture`, `render`, and `publish`. The CLI is not on your PATH. Run it as `node <clone>/pr-visuals/cli/pr-visuals.mjs`.
- GitHub Action: [`pr-visuals/action.yml`](pr-visuals/action.yml). Pin it to a commit of a `pr-visuals-vX.Y.Z` tag.

**Set up CI.** Follow [`references/ci.md`](pr-visuals/skills/pr-visuals/references/ci.md). It also covers the trust model, security, and the `pr-visuals` branch. Examples: [`examples/`](pr-visuals/examples).

**Use without CI.** The skill describes a local path. The agent runs `capture` and `publish`, then pastes the block into the PR body. This needs Node.js 22 or later, Playwright Chromium, and push access to the repository.

## block-self-bind-schedule

Requires `jq` on the machine that runs the session.

**Problem.** An agent can schedule its own session to wake later, for example an hourly "check-in" while it watches a pull request. Each wake resends the full conversation. On a long session this drains usage with no benefit over a reactive subscription.

**What it does.** A `PreToolUse` hook denies these calls:

| Tool | Denied when |
| --- | --- |
| `send_later` | Always. |
| `create_trigger` | No `persistent_session_id` and no `create_new_session_on_fire: true`, or `persistent_session_id` is the current session. |
| `update_trigger` | It sets `enabled: true`, `cron_expression`, or `run_once_at`. |
| `CronCreate` | Always. |
| `ScheduleWakeup` | Always, except `stop: true`. |

The MCP tools match on any server name. Triggers that spawn a fresh session or target a different session pass. So do rename, prompt, and disable updates.

A `SessionStart` hook reminds you what is blocked and tells the model not to try.

The hook fails closed. If `jq` is missing or the policy errors, the call is denied and the reason names the fix.

### Change the mode

Set `BLOCK_SELF_BIND_SCHEDULE` in the environment that launches Claude Code, then restart it. The model cannot change this from inside a session.

| Value | Effect |
| --- | --- |
| unset or `deny` | Deny the calls above. Default. |
| `ask` | Prompt you to approve each call. Sessions that cannot prompt deny. |
| `off` | Allow everything. |

## nested-worktrees

Requires `git` 2.31 or later and `jq` on the machine that runs the session.

**Problem.** Agents create worktrees as sibling directories such as `~/src/<repo>-<suffix>`. They look like separate repositories.

**What it does.** Every worktree lives inside its repository at `<main-repo-root>/.worktrees/<name>`. This applies to every repository. There is no override and no mode.

A `PreToolUse` hook on `Bash` and `EnterWorktree` denies:

| Call | Denied when |
| --- | --- |
| `git worktree add <path>` | `<path>` is not inside `<main-repo-root>/.worktrees/`. |
| `git worktree move <worktree> <new-path>` | `<new-path>` is not inside `<main-repo-root>/.worktrees/`. |
| `EnterWorktree` | Always. It creates worktrees in `.claude/worktrees/`. |

The deny reason names the corrected path, for example `<main-repo-root>/.worktrees/<basename>`.

The hook finds `git worktree` in compound commands (`&&`, `||`, `;`, `|`, newlines), after git global options such as `-C <dir>`, and in `bash -c` strings. It tracks a literal `cd` and `pushd`, skips heredoc bodies (unless the heredoc feeds a shell), and sees through wrappers such as `sudo`, `env`, `timeout`, and `nice`. It resolves relative paths against the hook working directory, a literal `cd`, and each `-C`. It finds the main repository root from a linked worktree too. Other worktree subcommands, such as `list` and `remove`, pass.

The hook fails closed. It denies a worktree add or move when it cannot determine the target or the repository. Examples: a shell variable or `$(...)` in the path or in `-C`, a `cd` with a dynamic target, `cd -`, or a missing directory earlier in the command line, `--git-dir`, `GIT_DIR`, a bare repository, a directory that is not a git repository, or a missing `jq`. The reason asks for a plain form: `git -C <absolute repo path> worktree add <absolute repo path>/.worktrees/<name>`. The hook never denies a command that has no worktree add or move.

A `SessionStart` hook adds the convention to the model context.

Add `.worktrees/` to the repository `.gitignore` or to your global ignore file.

**Log.** Each deny appends one JSON line to `~/.claude/nested-worktrees/log.jsonl`: `ts`, `tool`, `cwd`, `command` (at most 500 characters), `reason`, `target`, and `root`. `NESTED_WORKTREES_HOME` sets another directory. The log keeps the last 500 lines when it passes 1000. A log failure never changes the decision.

How to maintain the hook: [nested-worktrees/MAINTAINING.md](nested-worktrees/MAINTAINING.md).

## runnable-commands

Requires `jq` on the machine that runs the session.

**Problem.** A command fails because you must log in first. The output says, for example, `Run: gh auth login`. The agent then tells you "run `gh auth login`" inside a sentence. Some apps show a Run button only on a fenced code block that holds one shell command.

**What it does.** `PostToolUse` and `PostToolUseFailure` hooks read the output of each `Bash` call. If the output asks you to run a login command, the hook adds context for the agent. It tells the agent not to run the command, to show it in its own fenced `bash` block with no `$` prompt, and to say what to do after.

The hook never blocks or denies a call. It fails open: if `jq` is missing, the input is malformed, or the user file is invalid, it prints nothing.

The hook finds a command in this order. The first match wins.

1. User entries. See [Add your own commands](#add-your-own-commands).
2. Generic hint. A line such as `Run: <cmd>`, `Try: <cmd>`, `please run <cmd>`, `by running <cmd>`, or ``run `<cmd>` ``. The command must have a `login`, `auth`, `signin`, or `sign-in` word.
   - A command in backticks or quotes can follow any `run`, `try`, or `execute`.
   - A command without backticks or quotes needs an instruction form: a colon after the verb, `please` or `by` before it, or the verb at the start of a sentence or clause. The login word must be the second or third word. This rule skips prose such as "has to run something himself".
   - The rule skips the output of a `Bash` call that only shows or searches files, such as `cat`, `grep`, `rg`, `sed`, `jq`, or `git show`. That output is file text, not a message from a CLI.
3. Built-in rules. The `Bash` command must call the CLI, and the output must signal missing auth.

| CLI | Output signal | Command |
| --- | --- | --- |
| `gh` | `not logged into any GitHub hosts` | `gh auth login` |
| `gcloud` | `do not currently have an active account selected`, `Reauthentication failed` | `gcloud auth login` |
| `npm` | `ENEEDAUTH` | `npm login` |
| `op` | `not currently signed in` | `op signin` |
| `aws` | `SSO session associated with this profile has expired`, `Token has expired and refresh failed` | `aws sso login` |
| `aws` | `Unable to locate credentials` | `aws configure` |
| `docker` | `unauthorized: authentication required`, `no basic auth credentials` | `docker login` |

The hook drops a command that is not one plain line, that starts with a common English word, that has parentheses, commas, or unbalanced quotes, that is only a help command, or that has an argument that looks like a secret, such as `--token=...` or a long opaque string. It sends only the command to the agent, never the rest of the output.

### Add your own commands

Put entries for your own CLIs in `~/.claude/runnable-commands.json`. Set `RUNNABLE_COMMANDS_FILE` to use another path.

```json
{
  "commands": [
    {
      "match": "acme: session expired",
      "command": "acme login --browser",
      "when": "^acme\\b"
    }
  ]
}
```

| Field | Required | Description |
| --- | --- | --- |
| `match` | Yes | Regular expression. Matches the `Bash` output. Case-insensitive. |
| `command` | Yes | The command to show. One line. |
| `when` | No | Regular expression. Matches the `Bash` command. Case-insensitive. Without it, the entry applies to every command. |

The hook skips an entry with an invalid regular expression.

### Turn it off

Set `RUNNABLE_COMMANDS=off` in the environment that launches Claude Code, then restart it.

### Tune it

The hook logs each nudge, so you can check it and fix it over time.

Each nudge appends one JSON line to `~/.claude/runnable-commands/log.jsonl`:

```json
{"ts":"2026-12-16T18:04:11Z","id":"5b8a96c3","session_id":"...","event":"PostToolUseFailure","rule":"builtin:gh","command":"gh auth login","trigger":"gh pr list"}
```

| Field | Description |
| --- | --- |
| `ts` | UTC time of the nudge. |
| `id` | Short ID of the nudge. |
| `session_id` | Claude Code session ID, or `null`. |
| `event` | `PostToolUse` or `PostToolUseFailure`. |
| `rule` | The rule that matched: `user`, `generic`, or `builtin:<cli>`. |
| `command` | The command the hook told the agent to show. |
| `trigger` | The `Bash` command that gave the output. One line, at most 200 characters. |

Commands (the `/` menu can also show them as `/runnable-commands:<name>`):

- `/runnable-commands-review` asks about each nudge since the last review: right, wrong, wrong command, or skip. It records the verdicts, lists open misses, and proposes the smallest fix. It changes nothing before you approve.
- `/runnable-commands-miss` records a command that the hook missed. It offers to add an entry to `~/.claude/runnable-commands.json`. The agent can also start it when you say "that should have been a runnable block".

Settings:

| Variable | Effect |
| --- | --- |
| `RUNNABLE_COMMANDS_LOG=off` | Turn off the log. The hook still nudges. |
| `RUNNABLE_COMMANDS_HOME` | Directory for `log.jsonl`, `feedback.jsonl`, `misses.jsonl`, and `cursor.json`. Default `~/.claude/runnable-commands`. |

**Privacy.** The files stay on your machine. The log never holds the output of a command. If the `Bash` command looks like it holds a secret, such as `--token=`, `Authorization:`, or a long opaque string, the log keeps only its first word. The directory and files are readable only by you. The log keeps the last 500 lines when it passes 1000.

How to maintain the hook: [runnable-commands/MAINTAINING.md](runnable-commands/MAINTAINING.md).

**Limits.** Detection is a heuristic. It can miss a command, or find one in unrelated text.

## Develop

```
test/run.sh
test/nested-worktrees.sh
cd pr-visuals && npm ci && npm test
```

`test/run.sh` runs the `block-self-bind-schedule` cases in `test/cases.json` and the `runnable-commands` cases in `test/runnable-commands-cases.json`. `test/nested-worktrees.sh` runs the `nested-worktrees` cases in `test/nested-worktrees-cases.json` against real temporary git repositories. `npm test` runs the pr-visuals unit tests and one browser test. CI runs both, `shellcheck`, and JSON validation.

Contributor and agent rules: [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
