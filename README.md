# agent-kit

Tools for building with coding agents: skills, plugins, hooks, CI actions.

| Tool | Type | Purpose |
| --- | --- | --- |
| [pr-visuals](#pr-visuals) | Skill, CLI, GitHub Action | Put before/after screenshots and videos of a web app into PR descriptions. Gate PRs with labels. |
| [block-self-bind-schedule](#block-self-bind-schedule) | Claude Code hook plugin | Deny tool calls that schedule wakeups of the current session. |
| [my-agents-need-me](#my-agents-need-me) | Claude Code plugin | Keep a list of what a session needs from you: questions, decisions, failures, outward actions. |

## Install

### Claude Code

```
/plugin marketplace add tonytino/agent-kit
/plugin install pr-visuals@agent-kit
/plugin install block-self-bind-schedule@agent-kit
/plugin install my-agents-need-me@agent-kit
```

### Other agents

[`pr-visuals/skills/pr-visuals`](pr-visuals/skills/pr-visuals) is an [Agent Skills](https://agentskills.io/specification) skill. Agents that read `SKILL.md` skills can use it. Copy or link the directory into the agent's skills directory.

The Claude plugin wrapper is for Claude Code. `block-self-bind-schedule` and `my-agents-need-me` use Claude Code hooks. They work only in Claude Code.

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

## my-agents-need-me

Requires `jq` and the `claude` CLI on the machine that runs the session. The audit is a separate `claude -p` call, so sign the CLI in with `claude auth login`.

**Problem.** You give an orchestrator agent a task and step away. It spawns subagents. When you come back, the items that need you are spread over a long transcript: questions, choices it made for you, failures it worked around, comments it posted.

**What it does.** A `Stop` hook audits the window since your last prompt, with the orchestrator and its subagents. A cheap model (Haiku, thinking off) does the audit in a separate call. The hook keeps a ledger of items per session. When an audit adds items, the orchestrator prints the list as its final message. The list also prints once in each new window while items are open. When nothing is open, the hook prints nothing.

Each item has a stable number. Reply normally to answer. Write `dismiss N` to close item N. The next audit closes items that your reply answers or dismisses.

**Ask mode.** The list is the default. In ask mode the orchestrator asks you about each open item with the AskUserQuestion tool. Each question shows the item number and summary. The orchestrator writes the options from its knowledge of the work. Every question has a "Dismiss" option, and the tool adds a free-text option. The orchestrator asks at most 4 questions per round and uses more rounds for more items. After the last round it acts on your answers as if you typed them, then shows the cost footer.

Run `/manm-ask` to start the wizard once. Run `/manm mode ask` to make the `Stop` hook use the wizard for the rest of the session. Run `/manm mode list` to go back.

The next audit closes the items that you answered or dismissed in the wizard. A "Dismiss" answer always closes the item. For other answers the audit model decides: a choice, an accept, or "fix it now" closes the item, and "tell me more" keeps it open. An item that you skip stays open, and the wizard asks about it again in the next window. When the next prompt gets no audit of its own, wizard answers still start one.

The list shows new items first, then items that are still open. Each line has the kind, a one-line summary, a short quote, and the source: the orchestrator or a subagent. A footer shows the tokens, cost, and time of the latest audit, and the session total.

| Command | Description |
| --- | --- |
| `/my-agents-need-me` | Audit the work since the last prompt, then show the list. |
| `/my-agents-need-me cost` | Show one row per audit: time, model, tokens, cost, seconds, new items, error. Then the total. |
| `/my-agents-need-me mode` | Show the mode of the `Stop` hook: `list` or `ask`. |
| `/my-agents-need-me mode ask` | Make the `Stop` hook ask about open items with AskUserQuestion, for this session. |
| `/my-agents-need-me mode list` | Make the `Stop` hook print the list, for this session. This is the default. |
| `/my-agents-need-me-ask` | Audit the work since the last prompt, then ask about each open item with AskUserQuestion. |
| `/manm`, `/manm cost`, `/manm mode [ask\|list]` | Alias. Claude Code also shows these as `/my-agents-need-me:manm`. |
| `/manm-ask` | Alias of `/my-agents-need-me-ask`. Claude Code also shows it as `/my-agents-need-me:manm-ask`. |

**Settings.** Set these in the environment that launches Claude Code.

| Variable | Default | Effect |
| --- | --- | --- |
| `MY_AGENTS_NEED_ME` | unset | `off` disables the hook. The commands still work. |
| `MANM_MODEL` | `haiku` | Model for the audit. |
| `MANM_THINKING_TOKENS` | `0` | Thinking budget for the audit model. With thinking on, one audit can take up to two minutes. |
| `MANM_HOME` | `~/.claude/my-agents-need-me` | Directory for the ledgers. |
| `MANM_MODE` | `list` | Mode of new sessions: `list` or `ask`. `/manm mode` changes it for one session. Other values give `list`. |

**Cost and wait time.** Each audit costs about $0.03 and 5 s for a 32 KB window. Small windows cost less. The stop waits for the audit. When the list prints, the orchestrator uses one more short turn. Windows without tool calls or subagents get no audit. The hook stops an audit after 100 s.

**Fails open.** The hook only reports. On an error it shows a one-line warning and lets the session stop. Examples: `jq` is missing, the CLI is not signed in, the audit times out.

**Known limits.**

- The audit model can miss items or flag noise. Read the transcript for anything important.
- A window that ends with a reply and no tool call gets no audit. Exception: a prompt that contains "dismiss" or "ignore".
- The transcript and subagent files are internal to Claude Code. A change to their format can break the extractor.
- Long windows are cut in the middle. The footer says so.
- The wizard needs AskUserQuestion. Headless `claude -p` does not have it, so in ask mode the orchestrator prints the items and the footer as a list.
- The audit links a wizard answer to an item by the "Item N" header or question prefix. Answers to other questions close no item.

## Develop

```
test/run.sh
test/my-agents-need-me.sh
test/my-agents-need-me-hook.sh
cd pr-visuals && npm ci && npm test
```

`test/run.sh` runs the `block-self-bind-schedule` cases in `test/cases.json`. The `my-agents-need-me` tests use a stub CLI and synthetic transcripts. `npm test` runs the pr-visuals unit tests and one browser test. CI runs all of them, `shellcheck`, and JSON validation.

Contributor and agent rules: [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
