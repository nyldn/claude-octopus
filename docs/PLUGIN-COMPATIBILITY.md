# Plugin compatibility

Octopus integrates with coding hosts in three tiers. Tier 1 hosts (Claude Code
and Codex) load native plugin packages whose installation is checked against the
host CLI. Tier 2 hosts load static, zero-hook manifests or package keys. Some
consume the shared `portable-skills/` tree (Cursor, Factory through its isolated
`adapters/factory/` package, OpenCode/Kilo, Copilot CLI and Pi/omp); others read
host-neutral instructions synced from `portable/OCTOPUS.md` (OpenCode/Kilo,
Copilot CLI, Gemini CLI, Qwen Code, Devin and Pi/omp). Tier 3 hosts have no plugin format, so
`octopus adapt` writes a marker-delimited Octopus block into the host's rule file
and leaves the rest of that file untouched. Only Claude Code bundles lifecycle
hooks. Octopus is not a hosted ChatGPT plugin: provider execution requires local
CLIs and a filesystem.

The Factory AI Droid package under `adapters/factory/` is a lightweight
hook-free adapter (portable skills, `/octo-*` commands and `octo-*` droids).
Like `adapters/gemini/` and `adapters/devin/`, it ships no `scripts/`, so it
needs a local Octopus runtime checkout at `~/.claude-octopus/plugin`, at
`OCTOPUS_PLUGIN_ROOT`, or reachable through `octopus` on `PATH`. Its commands
resolve that runtime instead of the Droid plugin cache. The
[Factory Droid package index](../adapters/factory/README.md) lists every packaged
command and droid.

## Host adapter matrix

The table below is generated from `config/adapters.json` by
`scripts/generate-compatibility-table.mjs`; `make sync` rewrites it and
`make sync-check` fails when it drifts. Do not edit the rows by hand.

The status column is deliberately strict. `verified` means the package was
discovered and checked by that host's own CLI in this repository's test suites;
only the Tier 1 hosts qualify. `static` means the manifest, package key or rule
block is validated by contract tests (paths exist, JSON parses, no hook keys),
but nobody has confirmed native loading in that host's runtime. Treat a `static`
row as a supported layout, not as proof that the host behaves as documented.

<!-- BEGIN:ADAPTER_COMPAT_TABLE -->
| Host | Tier | Integration | Manifest / rule target | Bundled hooks | Invocation | Status |
| --- | :---: | --- | --- | :---: | --- | --- |
| Claude Code | Tier 1 | native-plugin | `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `.claude-plugin/plugin-manifest.json` | yes (`hooks/claude-hooks.json`) | `/octo:<command>` | `verified` |
| Codex CLI | Tier 1 | native-plugin | `.codex-plugin/plugin.json` | none | `$<skill>` | `verified` |
| Cursor | Tier 2 | static-manifest | `.cursor-plugin/plugin.json` | none | `/octo-<command>` | `static` |
| Factory AI Droid | Tier 2 | static-manifest | `.factory-plugin/marketplace.json`, `adapters/factory/.factory-plugin/plugin.json` | none | `/octo-<command>` | `static` |
| OpenCode / Kilo | Tier 2 | static-manifest | `opencode.json`, `.opencode/INSTALL.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| GitHub Copilot CLI | Tier 2 | static-manifest | `.github/plugin/plugin.json`, `.github/plugin/marketplace.json` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Gemini CLI | Tier 2 | static-manifest | `adapters/gemini/gemini-extension.json` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Qwen Code | Tier 2 | static-manifest | `adapters/gemini/gemini-extension.json` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Devin | Tier 2 | static-manifest | `adapters/devin/.devin-plugin/plugin.json` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Pi / omp | Tier 2 | package-key | `package.json` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Windsurf | Tier 3 | rule-file | `.windsurf/rules/octopus.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Cline | Tier 3 | rule-file | `.clinerules/octopus.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Antigravity | Tier 3 | rule-file | `GEMINI.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Goose | Tier 3 | rule-file | `.goosehints` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Kiro | Tier 3 | rule-file | `.kiro/steering/octopus.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Zed | Tier 3 | rule-file | `.rules` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Amp | Tier 3 | rule-file | `AGENTS.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Junie | Tier 3 | rule-file | `.junie/guidelines.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
| Jules | Tier 3 | rule-file | `AGENTS.md` | none | `scripts/orchestrate.sh embrace "<prompt>"` | `static` |
<!-- END:ADAPTER_COMPAT_TABLE -->

## Rule-file hosts

Windsurf, Cline, Antigravity, Goose, Kiro, Zed, Amp, Junie, and Jules can load
Octopus instructions from a project rule file. Antigravity, Goose, Kiro, and Amp
also support user scope. The adapter updates its own marked block and preserves
the surrounding instructions. These adapters ship without hooks.

Rule-file setup requires Node.js 20 or newer. If you already have an Octopus
checkout, use its path in the commands below. Otherwise, clone the repository.

```bash
git clone --depth 1 https://github.com/nyldn/claude-octopus.git "$HOME/.local/share/claude-octopus"
```

From the project you want to configure, preview the Windsurf target, write the
rules, and verify them with the checkout's executable.

```bash
"$HOME/.local/share/claude-octopus/bin/octopus" adapt windsurf --project --dry-run
"$HOME/.local/share/claude-octopus/bin/octopus" adapt windsurf --project
"$HOME/.local/share/claude-octopus/bin/octopus" doctor --host windsurf
```

Use `--user` for a supported user scope. Goose and Amp use an absolute
`XDG_CONFIG_HOME` when set and fall back to `~/.config` otherwise. If the doctor
reports an outdated rule block, rerun `adapt` with the scope you installed.

## Process cancellation

Worker cancellation uses Python and native process identities. Linux requires
an interpreter build with both `os.pidfd_open` and
`signal.pidfd_send_signal`, Linux 5.3+, and readable process metadata in
`/proc`. The Python version alone does not prove those APIs are present. macOS
uses the system `libproc`
`proc_signal_with_audittoken` API, which checks the PID and its version during
signal delivery. No compiler or additional Python package is needed.

Octopus probes installed interpreters once in each parent shell and passes the
selection into worker subshells. It checks the shell's `python3` before
`/usr/bin/python3`, so Homebrew, pyenv, and other configured runtimes take
priority without triggering the macOS developer-tools shim. Set
`OCTOPUS_PYTHON` to require a specific executable; an incompatible explicit
override fails closed rather than falling back. `octopus doctor state` shows
the interpreter selected for the PID ledger.

Missing APIs, inaccessible identities and permission failures stop cleanup with
an `unverified` result. This helper never falls back to numeric PID or process-group
signals. An exited group leader alone is not proof that its former group still
belongs to Octopus. Cancellation can clean descendants it captured while the
original worker was alive, but cannot safely recover an already-orphaned group
from its numeric group ID alone. The optional owned-group tree cleanup path can
bind reparented members while their original private leader is still a verified,
stopped descendant. Incomplete enumeration refuses cleanup and resumes processes
it stopped. It never signals a numeric group ID.

Quota cleanup uses the timeout supervisor's existing ownership instead of
reconstructing its groups. It verifies the worker's registered birth identity
before freezing it, binds its direct supervision
children by native identity and parent relationship, and delivers TERM. Their
handlers clean up the private provider and timer groups, including reparented
helpers whose original leader has already exited. The native handoff waits at
most five seconds and never escalates to KILL, which could interrupt a pending
cleanup handler. It resumes only a worker it stopped. A missing child, failed
identity check, permission error or surviving supervisor reports refusal; the
quota watcher makes at most five attempts and then reports that work may remain.
This path does not require a complete global process snapshot.

Worker registration checks native cancellation support before provider dispatch.
If cleanup later fails, workflow cancellation retains the worker ledger for retry
instead of waiting indefinitely or discarding the remaining registration.

The shared helper freezes workers before enumerating descendants, retains their
identities through TERM/KILL escalation, and stops waiting once they exit.
Interrupted or failed enumeration resumes processes it stopped, using those
same identities. Native-handle tests run on Linux and macOS in CI; mocked API
boundary tests cover identity changes without attempting to force PID reuse.

API references: [Python PID handles](https://docs.python.org/3/library/os.html#os.pidfd_open),
[PID-handle signaling](https://docs.python.org/3/library/signal.html#signal.pidfd_send_signal),
and [Apple's audit-token signaling implementation](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c).

## Durable event, run-contract and installation receipt locking

Event-lock acquisition, durable run-contract writes and installation receipt
transactions require `python3` on PATH. Lock
admission uses its kernel `os.mkdir` result instead of trusting a directory
utility's success status. Existing directories remain contention; unavailable
Python or other creation errors stop durable writes with an infrastructure
failure. No additional Python package is needed. Optional event logging keeps
its existing best-effort unlocked fallback when a lock cannot be acquired.

Workflow JSON state also requires `python3` on PATH. A kernel lock on the state
directory serializes each read, modify, and write operation. Writers time out
if the lock stays busy and publish complete state through an atomic rename.

## Claude Code

The Octopus 12 plugin for Claude Code requires version 2.1.346 or later.
Update Claude Code before updating the plugin on an older version. The manifest loads the lifecycle hooks and
the status band as separate entries.

The read-only status band displays workflow phase, recorded spend and budget,
and cached provider health. Use `band_enabled=false` in the Claude Code plugin
settings to hide it.

To inspect a particular Claude Code session from a terminal, set
`CLAUDE_PLUGIN_DATA` to that installation's Octopus data directory and pass
the host session ID with `--session-id`. This works when the shell lacks the
plugin environment variables and keeps the fallback to `~/.claude-octopus`.
If `octopus` is on your PATH, use it directly. With a plugin-only install,
use `bin/octopus` from the Octopus installation directory recorded in Claude
Code's `plugins/installed_plugins.json`.

```bash
CLAUDE_PLUGIN_DATA='/path/to/octopus-data' \
  /path/to/installed/octopus/bin/octopus band-state --json --session-id 'SESSION_ID'
```

Use `--state-dir` for a single-directory inspection. It limits state-file
lookup to that directory, including files for recorded spend and saved budget.

If you use the legacy Octopus status line, run `octopus statusline migrate`
to preview the change. The command uses `~/.claude/settings.json` by default.
For a custom Claude Code profile, set the same `CLAUDE_CONFIG_DIR` in the
terminal or pass `--settings '/path/to/settings.json'`. Check the settings
path in the preview. While Claude Code is idle, repeat the command with the
same profile selection and add `--apply` to back up the file and remove the
legacy Octopus entry. Use `--mode legacy` to repair an old Octopus plugin
cache path and keep the legacy status line.

Claude Code plugin settings also support autonomy, cost mode, providers, hook
profile, and telemetry options.

Architecture, TDD, debugging, and prototype skills remain explicit-only. Routine
architecture, TDD, and debugging run on the current Claude host unless the user
requests `--peer-review` or a multi-model workflow. `/octo:setup` uses a separate
revisioned resume receipt and leaves browser login to the user.

`.claude-plugin/plugin.json` retains the `octo` namespace and its explicit
command/skill paths. Claude Code automatically discovers native copies in
`skills/`; manifest paths add to that scan rather than replacing it. Codex
adaptations live in `codex-skills/`, outside Claude's automatic scan. Council,
starter-pack entries and the verification alias remain available in both hosts.
Claude Code loads lifecycle hooks from `hooks/claude-hooks.json` through the
`hooks` field in `.claude-plugin/plugin.json`. Skills
use `disable-model-invocation: true` to keep provider workflows explicitly
invoked. Native plugin and marketplace validation passes; Claude's warning
that root `CLAUDE.md` is not loaded as plugin context is expected. Runtime
instructions belong in skills and hooks, not that maintainer file.

## Codex

Start with [the Codex getting-started guide](CODEX-START.md) for setup checks,
workflow selection, and provider account costs.

Generated Codex skills carry `policy.allow_implicit_invocation: false` for the
same methods. Shared references, notices, setup helpers, and routing-preview
helpers ship in the package. Native discovery proves installation only; it does
not prove provider login, model entitlement, billing mode, or hosted ChatGPT
directory eligibility.

`.codex-plugin/plugin.json` retains `claude-octopus`, points to `./codex-skills/`, and
uses relative icon paths. The Codex plugin intentionally bundles zero hooks and
the repository omits root `hooks/hooks.json`, so Codex does not auto-discover
Claude Code's hook manifest or ask users to review and reapprove hooks across
plugin updates. See [OpenAI's package contract](https://developers.openai.com/plugins/build/plugins)
and [hook runtime](https://learn.chatgpt.com/docs/hooks).

Careful mode asks for confirmation in Claude Code. If a user explicitly wires
`hooks/careful-check.sh` or `hooks/freeze-check.sh` into local Codex hooks
(`~/.codex/hooks.json` or `.codex/hooks.json`), set `OCTOPUS_HOST=codex` in the
hook command when invoking from outside the Codex plugin cache so careful mode
always emits Codex's enforced `deny` decision rather than Claude's unsupported
`ask` decision (Codex runtime markers such as `CODEX_THREAD_ID`,
`CODEX_SESSION_ID`, `CODEX_SANDBOX`, and `CODEX_PLUGIN_ROOT` also trigger
`deny`). Freeze mode checks all Add/Update/Delete/Move paths in Codex
`apply_patch` calls. Both guards parse JSON structurally and need Python 3;
when active, they fail closed if the helper or input cannot be validated.
These are opt-in guardrails, not a sandbox for arbitrary shell commands.

Every Codex skill also declares `policy.allow_implicit_invocation: false` in
`agents/openai.yaml`. This is Codex's documented invocation control, distinct
from Claude's frontmatter. Explicit skill mentions still work. See
[OpenAI's skill metadata](https://learn.chatgpt.com/docs/build-skills).

The separate trees are checked through package assembly and host-specific skill
registration controls. Native catalog discovery, installed invocation, hooks and
provider execution are separate acceptance checks; a static contract pass does
not establish live model behavior.

The bundled OpenAI plugin-creator ingestion validator rejects the shared
Claude frontmatter's explicit-invocation flag and the nested starter/block
layout. That validator targets public-directory ingestion; a successful Codex
runtime installation does not imply eligibility for OpenAI's universal public
directory. Do not remove invocation safeguards merely to satisfy that separate
submission contract. A hosted distribution would need its own package and
execution architecture; see [OpenAI's Claude plugin migration guide](https://developers.openai.com/plugins/guides/submit-claude-plugin).

## MCP and other editors

The root `.mcp.json` is intentionally empty: MCP is opt-in. Configure the server
using [IDE integration](IDE-INTEGRATION.md) and supply per-call `project_root`
as described in [the v11 migration guide](MIGRATING-V11.md). Do not advertise
unconfigured servers or translate Claude's camel-case MCP configuration into a
Codex bundled-server manifest without checking Codex's schema.
