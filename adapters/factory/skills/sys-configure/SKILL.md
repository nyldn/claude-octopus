---
name: sys-configure
description: "Configure Claude Octopus — redirects to /octo:setup interactive wizard"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file and that also contains any helper script required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/safe-gh-comment.sh`, or `scripts/lib/refinement-pair.py`): `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>` and `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS). Skip any candidate that is unset or missing a required file and continue to the next. Then `export OCTO_ROOT` to that verified path (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` (inside the skills directory) and `portable/OCTOPUS.md`.

> Portable skill identifier: `sys-configure`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Configuration to setup redirect

This skill delegates configuration to `${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when running in Factory Droid, or `commands/setup.md` otherwise. Read and follow that workflow; do not invoke this skill recursively.

Setup uses a separate, private resume receipt. It rechecks readiness before
trusting a recorded stage, leaves interrupted human login incomplete, and marks
the receipt complete only after strict configuration persistence and readback.
The user runs browser-opening authentication in their own terminal. Remote
sessions never open it automatically.

**Action:** If `DROID_PLUGIN_ROOT` is set, read `${DROID_PLUGIN_ROOT}/commands/octo-setup.md`; otherwise export `OCTOPUS_PLUGIN_ROOT="${OCTO_ROOT:?}"` and read `${OCTO_ROOT}/commands/setup.md`, then follow the interactive setup wizard for the requested configuration:
- Provider installation and auth
- RTK token optimization
- Work mode selection
- First-run onboarding

Do NOT duplicate setup logic here. Read
the selected setup command (`${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when `DROID_PLUGIN_ROOT` is set, otherwise `${OCTO_ROOT}/commands/setup.md`) and follow it only because
the user explicitly invoked this configuration skill.
