# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Each tool has its own versions. They follow [SemVer](https://semver.org/). Tool tags have the form `<tool>-vX.Y.Z`. Repository changes that are not part of a tool go under a "Repository" heading.

## [Unreleased]

## [nested-worktrees 0.1.0] - 2026-12-16

### Added
- `nested-worktrees` plugin. Every git worktree lives at `<main-repo-root>/.worktrees/<name>`, in every repository.
- `PreToolUse` hook on `Bash` denies `git worktree add` and `git worktree move` with any other target. The reason names the corrected path. It reads compound commands, git global options such as `-C`, `bash -c` strings, heredocs, a literal `cd`, and wrappers such as `sudo` and `timeout`.
- The hook fails closed. It denies a worktree add or move when it cannot determine the target or the repository, for example with a shell variable in the path, an earlier `cd`, a bare repository, or a missing `jq`.
- `PreToolUse` hook on `EnterWorktree` always denies. The reason points to `git worktree add .worktrees/<name>`.
- `SessionStart` reminder adds the convention to the model context.
- Deny log in `~/.claude/nested-worktrees/log.jsonl`. `NESTED_WORKTREES_HOME` sets another directory.
- `nested-worktrees/MAINTAINING.md` with decisions and the feedback loop.
- Tests in `test/nested-worktrees.sh`.

## [runnable-commands 0.2.0] - 2026-12-16

### Added
- Nudge log. Each nudge appends one JSON line to `~/.claude/runnable-commands/log.jsonl`: `ts`, `id`, `session_id`, `event`, `rule`, `command`, and `trigger`. `rule` is `user`, `generic`, or `builtin:<cli>`. `trigger` is the Bash command on one line, cut to 200 characters. If it looks like it holds a secret, the log keeps only its first word. The log never holds the output.
- The log keeps the last 500 lines when it passes 1000 lines. The directory and files are user-only.
- `RUNNABLE_COMMANDS_LOG=off` turns the log off. `RUNNABLE_COMMANDS_HOME` sets another directory.
- `/runnable-commands-review` skill. Asks if each nudge since the last review was right, records verdicts in `feedback.jsonl`, lists open misses, and proposes the smallest fix for each pattern.
- `/runnable-commands-miss` skill. Records a missed command in `misses.jsonl` and offers to add a user entry.
- `runnable-commands/lib/feedback.sh` helper for the skills.
- `runnable-commands/MAINTAINING.md` with the feedback loop and decisions.

### Changed
- Logging does not change the hook output. If the log cannot be written, the hook still nudges and exits 0.

## [runnable-commands 0.1.1] - 2026-12-16

### Fixed
- The generic rule matched prose. For example, "has to run something himself (acme login, any auth command)" gave the command `something himself (acme login`.
- An unquoted command needs an instruction form: a colon after the verb (`Run: cmd`), `please` or `by` before it (`please run cmd`, `by running cmd`), or the verb at the start of a sentence or clause. A quoted command can follow any `run`, `try`, or `execute`.
- In an unquoted command, the login keyword must be the second or third word.
- The hook drops a command that starts with a common English word, such as `something`, `it`, or `any`, or that has parentheses, brackets, braces, commas, `!`, `*`, `?`, `#`, or unbalanced quotes.
- The generic rule skips output of a `Bash` call that only shows or searches files, such as `cat`, `grep`, `rg`, `sed`, `jq`, or `git show`. Built-in rules and user entries still apply.

## [runnable-commands 0.1.0] - 2026-12-16

### Added
- `runnable-commands` plugin. `PostToolUse` and `PostToolUseFailure` hooks on `Bash` find a login or auth command that the user must run. They tell the agent to show it in its own fenced bash block.
- Generic rule for `Run:`, `Try:`, and `please run` hints whose command has `login`, `auth`, `signin`, or `sign-in`.
- Built-in rules for `gh`, `gcloud`, `npm`, `op`, `aws`, and `docker`.
- User entries in `~/.claude/runnable-commands.json`. `RUNNABLE_COMMANDS_FILE` sets another path.
- `RUNNABLE_COMMANDS=off` turns the hook off.
- Tests in `test/run.sh`.

## [pr-visuals 0.2.0] - 2026-11-20

### Added
- Config key `darkMode`. When `true`, each scenario and viewport gets an after (dark) cell in an After (dark) column. It captures the after URL with `prefers-color-scheme: dark`. Its failures count as after-side failures. It adds one capture per scenario and viewport.
- Upgrade: pr-visuals 0.1.0 rejects `darkMode`. Pin the action to `pr-visuals-v0.2.0` and merge first. Then set `darkMode` and merge. CI reads the config from the PR base branch, so it applies to PRs after the config change merges.
- The manifest records `darkMode`, so `render` and `publish` show the After (dark) column.

### Changed
- Before and after cells always capture with the `light` color scheme.

## Repository - 2026-11-05

### Changed
- The repository and marketplace name is `agent-kit`. Run `/plugin marketplace add tonytino/agent-kit`, then reinstall each plugin with `@agent-kit`, for example `/plugin install block-self-bind-schedule@agent-kit`. Old repository URLs redirect.
- CI pins GitHub Actions to full commit SHAs.

### Added
- `AGENTS.md` with repository rules, and `CLAUDE.md` that imports it.
- CI job that runs the pr-visuals tests.

## [pr-visuals 0.1.0] - 2026-11-05

### Added
- `pr-visuals` skill, CLI, and GitHub Action. Put before/after Playwright screenshots and videos of a web app into PR descriptions.
- Labels `visuals:none`, `visuals:generate`, and `visuals:still-valid`, and the `pr-visuals-check` status.

## [block-self-bind-schedule 0.2.0] - 2026-09-11

### Added
- Deny `create_trigger` when `persistent_session_id` is the current session.
- Deny `update_trigger` calls that re-arm a schedule.
- Deny `CronCreate` and `ScheduleWakeup`.
- `BLOCK_SELF_BIND_SCHEDULE` environment variable with modes `deny`, `ask`, and `off`.
- `SessionStart` reminder for the user and the model.
- Tests, CI, LICENSE, CHANGELOG.

### Changed
- Match `send_later`, `create_trigger`, and `update_trigger` on any MCP server name.
- Fail closed when `jq` is missing or the policy errors.
- Shorter deny reasons and descriptions.

## [block-self-bind-schedule 0.1.0] - 2026-09-09

### Added
- `block-self-bind-schedule` plugin. Denies `send_later` and self-bind `create_trigger`.

[Unreleased]: https://github.com/tonytino/agent-kit/commits/main
[nested-worktrees 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/nested-worktrees-v0.1.0
[runnable-commands 0.2.0]: https://github.com/tonytino/agent-kit/releases/tag/runnable-commands-v0.2.0
[runnable-commands 0.1.1]: https://github.com/tonytino/agent-kit/releases/tag/runnable-commands-v0.1.1
[runnable-commands 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/runnable-commands-v0.1.0
[pr-visuals 0.2.0]: https://github.com/tonytino/agent-kit/releases/tag/pr-visuals-v0.2.0
[pr-visuals 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/pr-visuals-v0.1.0
[block-self-bind-schedule 0.2.0]: https://github.com/tonytino/agent-kit/compare/v0.1.0...v0.2.0
[block-self-bind-schedule 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/v0.1.0
