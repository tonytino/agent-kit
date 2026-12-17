# Maintaining nested-worktrees

How the hook works, how to tune it from real use, and the decisions so far.

## Purpose

Every git worktree lives at `<main-repo-root>/.worktrees/<name>`. The hook denies any other location, in every repository.

## Layout

```
.claude-plugin/plugin.json
hooks/hooks.json   PreToolUse on Bash and EnterWorktree, SessionStart
hooks/guard.sh     The guard. Bash, no separate jq file.
hooks/remind.sh    SessionStart reminder. POSIX sh.
```

Tests: `test/nested-worktrees.sh` and `test/nested-worktrees-cases.json`. The script builds real temporary git repositories, including a linked worktree, a bare repository, and a symlink.

## How the guard works

1. Fast path. The hook looks only at the tool name and at the text after the `"tool_input"` key. It never looks at `cwd` or the transcript path. If that text does not hold the word `worktree`, the hook exits 0 with no output. This needs no `jq`, so a session inside `.worktrees/` stays on the fast path. A `Bash` command without the word also exits 0.
2. Read the fields with one `jq` call. A last line `.` keeps an empty `cwd` or command from collapsing.
3. Tokenize the command in bash: quotes, backslashes, comments, redirections, `$`, globs, `~`. Split at `&&`, `||`, `;`, `|`, `&`, newlines, and parentheses. A `$(...)` or backtick part is one word, and the word is dynamic. A word with an expansion is dynamic.
4. Skip heredoc bodies. A body is text, so a worktree add inside it is not a command. If the heredoc feeds a shell (`bash`, `sh`, `zsh`, `dash`, `ksh` without `-c`), the body is a script and the hook checks it. The body of an unquoted heredoc can hold `$(...)`. The hook checks those parts. A here-string (`<<<`) is not a heredoc.
5. Track the directory. `cd` and `pushd` with a literal target move the effective directory. A subshell `( ... )` restores it at `)`. A dynamic target, `cd -`, a bare `cd`, `popd`, a target that does not exist, and a `cd` in a pipeline, in the background, or before `||` make the directory unsure.
6. For each simple command, skip assignments, shell keywords, and wrappers with their options: `env`, `command`, `builtin`, `exec`, `time`, `nohup`, `noglob`, `sudo`, `doas`, `timeout`, `nice`, `ionice`, `caffeinate`, `stdbuf`. Follow `bash -c`, `eval`, and `$(...)` parts as more commands to check.
7. For `git ... worktree add|move`, read the git global options (`-C`, `-c`, `--git-dir`, and others) and the subcommand options. Pick the target path. Only the path and `-C` must be static. A dynamic value for `-b`, `-B`, `--reason`, or the commit-ish is fine.
8. Resolve the target to an absolute path. Resolve symlinks in the part that exists. Collapse `.` and `..` in the rest.
9. Find the main root with `git rev-parse --path-format=absolute --git-common-dir`. The root is the parent of `.git`.
10. Allow only a target below `<root>/.worktrees/`. Deny everything else.

Undeterminable: a dynamic path or `-C`, an unsure directory with no absolute `-C`, `--git-dir`, `--work-tree`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, no path, an unknown working directory, a directory that is not in a git repository, a bare repository, a common directory that is not named `.git` (for example a submodule), a wrapper or command word that cannot be parsed while the command holds `worktree` and then `add` or `move`, and any internal error. The hook denies these when the command has a worktree add or move.

## Decisions

| Decision | Reason |
| --- | --- |
| The location is `.worktrees/`, not `.claude/worktrees/`. | Worktrees are not specific to Claude. |
| A hard block. No override variable, no `ask` or `off` mode. | No case for a worktree elsewhere is known. A knob invites the agent to ask for it. |
| It applies to every repository on the machine. | One convention. Sibling worktrees look like separate repositories. |
| `EnterWorktree` is denied. | There is one convention. The built-in tool creates `.claude/worktrees/`. |
| The guard fails closed. | A guard that fails open lets the wrong location through. |
| The fast path never denies. | The hook runs on every `Bash` call. A command with no worktree add or move has nothing to check. |
| A target below `.worktrees/` at any depth passes. | `.worktrees/feat/x` is a valid name. |
| `guard.sh` is bash, with no `guard.jq`. | Tokenizing shell in POSIX sh is unreasonable. `jq` only reads the input and writes the output. The script works on bash 3.2, the macOS default: no associative arrays, no `mapfile`. |
| The reminder uses no `jq`. | It is a static message. It fails open and silent. |
| Heredoc bodies are skipped, except for a heredoc that feeds a shell. | A body is text. Notes, commit messages, and PR bodies often describe the denied command. |
| A literal `cd` is tracked. Anything else about a `cd` is unsure. | `cd <dir> && git worktree add .worktrees/x` is the common real form. A guess would break the fail-closed rule. |
| Wrappers are skipped with their options. If they cannot be parsed, the hook denies. | A wrapper such as `sudo` must not hide git. |
| The fast path ignores `cwd`. | The intended layout puts the session cwd inside `.worktrees/`. The word would send every call down the slow path, and with no `jq` it would deny every call. |
| The hook never runs `git -c` options from the command. | A `-c` option can run a program. The hook runs `git rev-parse` only with `-C`. |

## Known limits

- The hook timeout is 10 seconds. If the hook times out, Claude Code lets the call proceed. The only realistic cause is a hung `git rev-parse` on a stalled mount.
- `xargs`, `find -exec`, `watch`, git aliases, shell functions, scripts, and Makefile targets that call `git worktree add` are not seen.
- A `cd` into a symlinked directory followed by `..` resolves the physical parent. A shell resolves the logical parent.
- A target inside a linked worktree that sits in `<root>/.worktrees/` passes. For example `<root>/.worktrees/a/.worktrees/x`.
- A path or option with an unquoted `*`, `?`, `[`, or `{` is dynamic. For example `.worktrees/z@{u}`. The hook denies it as undeterminable.
- The fast path reads the text after the `"tool_input"` key. If a key with the word `worktree` follows it, the hook takes the slow path. With no `jq` it denies.
- A dynamic command word, such as `$GIT worktree add ../x`, is denied as undeterminable when the words after it are `worktree` and then `add` or `move`.
- The log keeps the first 500 characters of the command. A command can hold a secret. The log is user-only and local.

## Feedback loop

1. Read the log: `jq -s '.[] | {ts, command, reason}' ~/.claude/nested-worktrees/log.jsonl`. `NESTED_WORKTREES_HOME` moves it.
2. For each deny, ask if the command really put a worktree outside `<root>/.worktrees/`. A wrong deny is a command that did not do that. Look at `target` and `root` to see how the hook read it.
3. For a wrong deny, add a case to `test/nested-worktrees-cases.json` with `expect: "allow"`. Run `test/nested-worktrees.sh` and see it fail. Fix `guard.sh` and see it pass.
4. For a wrongly allowed command, add a case with `expect: "deny"` and fix the same way.
5. Never put a private path, repository name, or real command in the repository. Use made-up names in cases.
6. Add a row to the change log.

## Change log

| Version | Change | Why |
| --- | --- | --- |
| 0.1.0 | First release: guard for `git worktree add` and `move`, `EnterWorktree` deny, reminder, log. | Agents created sibling worktrees that look like separate repositories. |
