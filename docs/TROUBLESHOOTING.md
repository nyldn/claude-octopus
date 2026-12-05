# Troubleshooting

The most common failure is a provider that will not authenticate or is silently skipped. Start with the two built-in diagnostics, then use the per-provider table.

```bash
octopus doctor                  # local install, auth signals, versions, and configuration
octopus doctor providers --live # bounded live AGY catalog/model/dispatch check
octopus <cmd> --verbose         # per-dispatch detail: which provider, which model, why skipped
```

Inside Claude Code, invoke the same diagnostics with `/octo:skill-doctor`.
That namespaced skill preserves Claude Code's native `/doctor` command.

For model-selection questions specifically, `OCTOPUS_TRACE_MODELS=1` prints the resolution tier (env pin, session override, phase route, capability map, default) for every dispatch.

## Provider auth failures

A provider is used only when its CLI is installed AND its auth check passes. If a provider you expect is missing from banners and agent tables, it failed one of these checks.

| Provider | Availability check | Fix |
|----------|-------------------|-----|
| 🔴 Codex | `codex` on PATH, auth configured | `codex login` (ChatGPT subscription) or set `OPENAI_API_KEY` |
| 🧭 Antigravity | `agy` on PATH; opt-in live check verifies catalog, model, and dispatch | Launch plain `agy` and finish its browser sign-in, then run `octopus doctor providers --live`. There is no separate login shell subcommand. On macOS keyring errors, open Keychain Access, find the Antigravity CLI item, and allow `agy` under Access Control. See the official [install/auth](https://antigravity.google/docs/cli/install) and [troubleshooting](https://antigravity.google/docs/cli/troubleshooting) guides. |
| 🟢 Copilot | `copilot` on PATH plus one of: `COPILOT_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, `~/.copilot/config.json`, or `gh auth status` passing | `gh auth login` is the simplest path |
| 🟤 Qwen | `qwen` on PATH plus `~/.qwen/oauth_creds.json` or `QWEN_API_KEY` | Free OAuth ended 2026-04-15; set `QWEN_API_KEY` or Coding-Plan auth (`OPENAI_API_KEY` + `OPENAI_BASE_URL`) |
| ⚫ Ollama | `ollama` on PATH AND server responding at `http://localhost:11434` | `ollama serve`; a missing model is NOT auto-pulled (see below) |
| 🟣 Perplexity | `PERPLEXITY_API_KEY` set | Export the key; no CLI needed |
| 🌐 OpenRouter | Enabled in config AND `OPENROUTER_API_KEY` set | Export the key |
| 🟤 OpenCode | `opencode` on PATH, `opencode auth list` succeeds | `opencode auth login` |
| 🟪 Cursor CLI | `agent` on PATH reporting a CalVer version, plus `CURSOR_API_KEY` or an authenticated session (`agent status` says authenticated; older builds also persist `authInfo` in `~/.cursor/cli-config.json`) | `agent login` or export `CURSOR_API_KEY`; pin models with flat IDs from `agent models` (bracket overrides are rejected) |
| ⚡ Grok | `grok` on PATH plus `XAI_API_KEY` or `~/.grok/auth.json` | `grok login` or export `XAI_API_KEY` |
| 🔵 claude-sdk seat | `CLAUDE_SDK_API_KEY` set | Export an Anthropic API key; the shim exits with code 78 and "CLAUDE_SDK_API_KEY is not set" without it |

## Common non-auth failures

**"Circuit open for <provider> — skipping"** — the provider failed repeatedly this session and its circuit breaker tripped. It recovers automatically after the cooldown; to force it back immediately, start a new session or clear session state.

**Provider quota-dead**: smoke tests persist only explicit authentication or
rate-limit failures observed outside Codex or Claude Code sandboxes. Preflight
labels those entries `cached HH:MM, not re-checked`, using the provider's own
timestamp when available. A passing smoke test clears the mark; otherwise check
the provider's account or quota window before retrying. Unknown errors, timeouts,
and sandbox denials exclude the provider for the current run without creating a
persistent quota mark. Preflight labels these failures `not cached`. An unknown
failure also prevents caching a successful overall check, so the next run tests
the provider again. Timeouts retain the existing slow-provider pass-cache policy.

When a provider reports a reset that Octopus can parse, it makes that provider
eligible again one minute after the reset. Without a usable reset hint, the
mark uses the configured quota cooldown, which defaults to one hour.

**Develop rejects a fallback plan**. The fallback warning identifies the
rejected rule or subtask when available. Debug mode saves a size-limited copy
of the rejected output in a private directory under the run results.

**Sandbox denied a provider check**: `Operation not permitted` and recognized
sandbox denials identify a restriction on the check. Run preflight outside that
sandbox before treating the provider as unavailable. Smoke-test failures inside
these sandboxes are never saved as quota or authentication failures.

**"TIMEOUT EXCEEDED" on every provider in a phase**: raise the background seat budget with `--timeout SECS`. Probe-specific overrides are described below. Calls a workflow runs deliberately unbounded stay unbounded. Council seats use `--seat-timeout` or `OCTOPUS_COUNCIL_TIMEOUT_<PROVIDER>` instead. If a provider keeps exploring the repository for a narrow question, a shorter prompt that asks for decisions rather than investigation is usually faster than a larger budget.

For `probe` and `probe-single`, seats use `OCTOPUS_AGENT_TIMEOUT` first when
it contains only digits. If it is unset or nonnumeric, seats use a valid
explicit `--timeout`, then the default budget. Numeric values above
1,073,741,823 seconds are rejected. For example,
`OCTOPUS_AGENT_TIMEOUT=1200 ./scripts/orchestrate.sh probe "Research a topic"`
gives each probe seat 1,200 seconds. The probe progress watchdog uses that
same budget plus its grace period, and status rows show the selected budget.
If the environment variable is set, a timed-out probe seat recommends
increasing it. Other background workflows continue to use their `--timeout`
budget.

**Antigravity reports "Individual quota reached"**: the quota belongs to the account `agy` is signed into for headless runs, and a working interactive session does not rule it out. Run plain `agy`, check the signed-in account and plan in the startup banner and `/usage`, and use `/logout` then `/login` to switch accounts or choose an enterprise sign-in with a Cloud project. Octopus marks `agy` quota-dead until the reported reset, and grasp then uses Claude for success criteria and consensus.

**Ollama model missing, nothing downloads** — intentional. Auto-pull is fail-closed to prevent unbounded multi-GB downloads. Pull explicitly (`ollama pull <model>`) or allow it with `OCTOPUS_OLLAMA_ALLOW_PULL=true` (capped by `OCTOPUS_OLLAMA_MAX_PULL_GB`, default 20).

**A provider is installed but you want it out of the roster** — `/octo:model-config disable <provider> --session` removes it from detection and fanout for the current session; `clear-allowlist --session` restores defaults.

**Config changes not taking effect** — settings are re-read when the ConfigChange hook fires; if in doubt, check for the reload log line ("ConfigChange detected") or restart the session.

**Fable dispatch refused or empty** — possible for security-audit phrasing on `claude-fable-5-1` or preserved `claude-fable-5` pins; the plugin reroutes security passes and retries refused claude-sdk dispatches once on Opus 5 by default. Set `OCTOPUS_FABLE5_FALLBACK_MODEL` to choose the fallback. Set
`OCTOPUS_FABLE5_NO_RETRY=1` to report a refusal without another SDK dispatch.
The banner shows the retry setting and effective effort ceiling. See
`skills/blocks/fable5-prompting.md` for details. To disable all Fable guards,
set `OCTOPUS_FABLE5_MODE=off`.

**Empty results from a dispatch that "succeeded"** — check `~/.claude-octopus/results/` for the raw artifact and `~/.claude-octopus/logs/` for the dispatch log. `--verbose` on the next run shows the constructed command.

**Large provider stderr transcripts**: when stdout contains an answer and stderr
exceeds 16 KB, Octopus saves the full stderr beside the result as
`<result-name>.stderr.log`, with file mode `600`. The result includes the last
40 lines, bounded to 16 KB, and the transcript path. Runs without a usable stdout
answer keep stderr inline. If the private writer rejects the path or the
transcript exceeds its 1 MiB limit, full stderr also stays inline. Expiring a
per-agent result removes its transcript; retained synthesis reports and recent
results keep theirs.

## Workflow state recovery

If workflow initialization finds a corrupt JSON state document, it saves
the original beside `state.json` as `state.json.corrupt.<timestamp>` before
creating fresh state. Recoveries in the same second use numbered suffixes so
earlier copies remain available for inspection. If Octopus cannot prepare or
save replacement state, the original stays in place.

Octopus expects one UTF-8 JSON object in `state.json`. Workflow updates stop
when validation fails and preserve the saved file and its backup. State
queries also report an error if the file is corrupt or the path points to
a directory or broken link. Markdown export preserves the previous `STATE.md`
when JSON validation fails. If Octopus cannot complete validation during
initialization, it leaves the file in place. In that case, check that the
state file is readable and that Python 3 and `jq` are available before retrying.

`init-workflow` reports state initialization errors on stderr. Its stdout
contains the JSON response on success. If a feature workflow reports that it
cannot identify the project, check which project directory the host selected
before retrying a feature write.

If copying the current state fails during a save, Octopus leaves the saved
state and the last good `state.json.backup` in place. Check the state
directory and backup permissions before retrying. For a blocker status update,
use the exact saved blocker description. Execution-time updates take a finite
number of minutes and reject an out-of-range total.

If active blockers or workflow summary counts fail to display, inspect the
reported section in the saved state. These commands validate the relevant
records before printing results.

If a session warns that it could not refresh `STATE.md`, check whether
the report and saved state are usable. You can regenerate Markdown from the
saved JSON after correcting the error. Refreshing an existing report preserves
its ownership and access controls. If the report has multiple hard links, keep
the existing report and unlink the export path before regenerating it.

If Define, Develop, or Deliver reports malformed saved phase context,
check the relevant phase entry in the host state file. Phase context can be
text or null. Keep a copy of the saved state before correcting it.

If an increment reports an invalid workflow counter, check the saved phase
completion count or the count for the selected provider. The update preserves
the state and backup. Restore the affected count from a known-good copy
before retrying.

## Local branch merge recovery

If Finish Branch reports a failed checkout, update, or merge, follow the
recovery instructions it gives for that step. The feature branch and its
worktree are kept. Check the current Git status before retrying, especially
if a merge left conflicts.

If the feature branch moves after review, review the new tip before trying
again. If the branch moves during cleanup, Finish Branch keeps the branch
and worktree so you can review the new commits.

Finish Branch can remove a clean linked worktree when run from one of its
subdirectories. If cleanup stops, go to the reported worktree root. To find
index flags anywhere in that worktree, run `git ls-files -v` and look for
entries starting with `S` or a lowercase letter. Keep the worktree if you need
those flags, for example in a sparse checkout, or if it is locked.

Save your local work before clearing any index flags. From the worktree root,
clear an unneeded assume-unchanged flag with
`git update-index --no-assume-unchanged -- path/to/file`. Clear an unneeded
skip-worktree flag with `git update-index --no-skip-worktree -- path/to/file`.
A lowercase `s` means both flags are set. Run both commands for that path if
you no longer need either flag.

After a local merge, the linked worktree may be on the base branch. Commit edits
you want to keep on a separate branch, or back them up outside the worktree.
When backing up, preserve both staged and unstaged changes. Save the output of
`git diff --cached --binary -- path/to/file` and `git diff --binary -- path/to/file`
separately outside the worktree. A working-tree copy can miss edits that only
exist in the index. Verify both backups before restoring the tracked path.
Inspect untracked and ignored files, move any you need out of the worktree,
and remove only files you have checked and can discard. Confirm that
`git status --porcelain --untracked-files=normal --ignored` prints nothing and
that `git ls-files -v` shows no remaining index flags before retrying cleanup.
Keep a worktree with an initialized submodule if Git refuses to remove it.
Preserve submodule edits from inside the submodule itself.
If the branch operation already succeeded, resume at the Finish Branch cleanup
step.

## Learned file hints and provider history

Heuristic file hints and provider history are scoped to the current Git
worktree root, or the project directory outside Git. Hints use only existing
relative paths within that root. Patterns in
`~/.claude-octopus/.octo/patterns.jsonl` without a recorded root are ignored.
Provider histories use `.octo/providers/<project-key>/` under the Octopus
workspace. Older `.octo/providers/<provider>-history.md` files remain on disk
but are no longer read. Each worktree builds its own history from subsequent
runs.

## Session preferences and memory

SessionEnd writes `octopus-preferences.md` and `octopus-learnings.md` in the
current project's existing Claude auto-memory directory under
`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/<project-key>/memory`.
SessionStart restores preferences from `octopus-preferences.md`. Both hooks use
`CLAUDE_PROJECT_DIR`, or the working directory when it is absent, to select that
project, including punctuation in the project path.

If preferences are not restored, check that this project's memory directory
exists and its preferences file is readable. Saving these project files also
requires write access. Missing or inaccessible project storage skips these
writes without choosing another project's directory. A `memory/` folder inside
your repository is not used for session preferences. Existing repository-local
memory files are left for you to review; the hooks do not migrate or remove them.

Project paths that Claude maps to the same project key can still share a memory
directory. Octopus follows that native key convention and does not distinguish
colliding paths.

Separately, SessionEnd can write structured cross-task learnings as JSON under
`~/.claude-octopus/learnings`. This global store is shared across projects,
including when project auto-memory storage is missing. SessionStart does not
automatically read these JSON records. This store is separate from the project
preferences and Markdown session learnings described above.

## Uninstall the plugin and keep local data

Run this from a terminal:

```bash
claude plugin uninstall octo
```

If Claude reports a scope mismatch, rerun it with `--scope project`. Reload or
restart Claude Code afterward so the removed commands and hooks are no longer
active.

Plugin uninstall does not delete your data. Results and logs remain in
`~/.claude-octopus/results/` and `~/.claude-octopus/logs/`. Configuration,
preferences, and other local state remain under `~/.claude-octopus/`. Each
project's run state remains in its `.octo/` directory. You can reinstall later
and keep using this data.

## Review retained data before manual removal

Inventory retained paths before deciding what to keep:

```bash
du -sh "${HOME}/.claude-octopus" 2>/dev/null
find "${HOME}/.claude-octopus" -mindepth 1 -maxdepth 2 -print 2>/dev/null
find . -maxdepth 3 -type d -name '.octo' -prune -print
```

These commands only list paths and disk use. They do not delete anything.
Archive results, logs, or configuration that you may need. Then review the
exact paths and require an explicit confirmation before deleting them with your
shell or file manager. Avoid wildcards and broad parent directories.

Claude Octopus does not provide an automatic purge command. A purge workflow
would need its own dry run, archive option, exact-path validation, and
confirmation gate before it could safely remove retained data.

## Escalation

If `octopus doctor` is green and a workflow still fails, capture `--verbose` output plus the session log and open an issue: https://github.com/nyldn/claude-octopus/issues
