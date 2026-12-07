# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Each tool has its own versions. They follow [SemVer](https://semver.org/). Tool tags have the form `<tool>-vX.Y.Z`. Repository changes that are not part of a tool go under a "Repository" heading.

## [Unreleased]

## [my-agents-need-me 0.1.0] - 2026-12-03

### Added
- `my-agents-need-me` plugin. Keeps a per-session list of items that need the user: questions, decisions, deviations, unverified work, failures worked around, outward actions, dropped promises, and resolved conflicts.
- Commands `/my-agents-need-me` and the alias `/manm`. They audit the work since the last successful audit, then print the list. The argument `cost` shows the cost of each audit.
- Commands `/my-agents-need-me-ask` and the alias `/manm-ask`. They audit like `/manm`, then ask about each open item with AskUserQuestion and act on the answers.
- Extractor. The window starts after the last successful audit, or at the session start. It holds the orchestrator, its subagents, and all user prompts in order. It leaves out the commands of this plugin and their output.
- Auditor. A separate `claude -p` call with Haiku and thinking off. Settings `MANM_MODEL`, `MANM_THINKING_TOKENS`, `MANM_HOME`. An empty window gets no model call. A failed audit does not move the window.
- `dismiss N` in a normal reply closes item N at the next audit. Only a prompt or a wizard answer after the audit raised an item can close it.
- A wizard answer closes the item it names. A "Dismiss" answer always closes the item. A skipped item stays open.
- Duplicate check. A new item with the same quote as an open item, or a quote that contains it, is not added. Kind and source do not matter.
- `SessionStart` hook. Records the transcript path of the session for the commands. It makes no model call.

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
[my-agents-need-me 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/my-agents-need-me-v0.1.0
[pr-visuals 0.2.0]: https://github.com/tonytino/agent-kit/releases/tag/pr-visuals-v0.2.0
[pr-visuals 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/pr-visuals-v0.1.0
[block-self-bind-schedule 0.2.0]: https://github.com/tonytino/agent-kit/compare/v0.1.0...v0.2.0
[block-self-bind-schedule 0.1.0]: https://github.com/tonytino/agent-kit/releases/tag/v0.1.0
