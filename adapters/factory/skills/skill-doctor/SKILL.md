---
name: skill-doctor
description: "Environment diagnostics — check providers, auth, config, hooks, scheduler, and more"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-doctor`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Environment Doctor

## First use

Start with an explicit `skill-doctor` request after installation or an update.
Report the loaded plugin version, provider readiness, and missing prerequisites.
Keep this first pass diagnostic: do not install software, change configuration,
start login flows, or run a paid provider task as a repair. Explain any proposed
repair and use the user's authorization before applying it. A readiness check
is not proof of model access, billing entitlement, or a successful provider task.

## Overview

Run environment diagnostics across 15 check categories. Doctor 2.0 identifies
misconfigured providers, stale loaded or cached plugin versions, invalid plugin
assembly, unwritable state, non-terminal run records, orphan process evidence,
broken hooks, and other issues that prevent Claude Octopus from working
correctly.

**Core principle:** Detect problems before they surface in workflows.


## When to Use

**Use this skill when:**
- Something isn't working and you're not sure why
- After installing or updating the plugin
- Before a demo or important workflow run
- Checking if providers are properly authenticated
- Verifying scheduler, hooks, or skills are correctly configured

**Do NOT use for:**
- First-time setup (use `sys-configure` — it guides configuration)
- Project workflow status (use `skill-status`)
- Debugging application code (use `skill-debug`)


## The Process

### Step 1: Resolve Plugin Root and Run Full Diagnostics

Use this resolver before running Octopus scripts. Prefer the active host root,
then the stable root or the installed CLI. Do not create or replace a stable
link while collecting diagnostics. Run this as a single Bash call.

```bash
_octo_doc_canon() {
  local d="${1:-}"
  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)
}
_octo_doc_manifest_ok() {
  local m="$1/.claude-plugin/plugin.json"
  [[ -f "$m" && -r "$m" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -se 'length == 1 and (.[0] | type == "object" and .name == "octo")' "$m" >/dev/null 2>&1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)' "$m" >/dev/null 2>&1
  else
    _octo_doc_no_parser=1
    return 1
  fi
}
_octo_doc_root_ok() {
  local d="${1:-}" c
  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \
     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" ]] || return 1
  _octo_doc_manifest_ok "$d" || return 1
  for c in scripts/metrics-tracker.sh scripts/provider-router.sh \
    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \
    scripts/lib/host-runtime.sh scripts/lib/state-root.sh \
    scripts/lib/lifecycle.sh scripts/lib/install-root.sh \
    scripts/lib/plugin-root.sh scripts/lib/hook-activation.sh \
    scripts/lib/providers.sh scripts/lib/workflows.sh \
    scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \
    scripts/doctor.sh scripts/lib/doctor.sh scripts/lib/agent-spec.sh scripts/lib/api-route.sh \
    scripts/lib/atlascloud.sh scripts/lib/cheaperinference.sh \
    scripts/lib/command-argv.sh scripts/lib/cost.sh scripts/lib/heartbeat.sh \
    scripts/lib/json-contract.sh scripts/lib/keenable.sh \
    scripts/lib/kimi-model-name.sh scripts/lib/litellm.sh scripts/lib/models.sh \
    scripts/lib/pid-ledger.sh scripts/lib/provider-allowlist.sh \
    scripts/lib/provider-failure.sh scripts/lib/provider-policy.sh \
    scripts/lib/provider-registry.sh scripts/lib/result-file.sh \
    scripts/lib/run-contract.sh scripts/lib/secure.sh scripts/lib/uberllm.sh \
    scripts/lib/usage-help.sh scripts/lib/utils.sh; do
    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1
  done
}
OCTO_PLUGIN_ROOT=""
_octo_doc_no_parser=0
for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _octo_abs="$(_octo_doc_canon "$_octo_cand")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; break; fi
done
if [[ -z "$OCTO_PLUGIN_ROOT" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if _octo_cand="$(_octo_doc_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$_octo_cand" != / ]] && ! { [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_doc_root_ok "$_octo_cand"; }; do _octo_cand="$(dirname -- "$_octo_cand")"; done
    if [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_doc_root_ok "$_octo_cand"; then OCTO_PLUGIN_ROOT="$_octo_cand"; fi
  fi
fi
if [[ -z "$OCTO_PLUGIN_ROOT" ]] && _octo_abs="$(_octo_doc_canon "${CODEX_PLUGIN_ROOT:-}")" && _octo_doc_root_ok "$_octo_abs"; then
  OCTO_PLUGIN_ROOT="$_octo_abs"
fi
if [[ -z "$OCTO_PLUGIN_ROOT" ]] && command -v octopus >/dev/null 2>&1; then
  if _octo_cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _octo_abs="$(_octo_doc_canon "$_octo_cand")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; fi
fi
if [[ -z "$OCTO_PLUGIN_ROOT" ]] && _octo_abs="$(_octo_doc_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_doc_root_ok "$_octo_abs"; then
  OCTO_PLUGIN_ROOT="$_octo_abs"
fi
if [[ -z "$OCTO_PLUGIN_ROOT" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/orchestrate.sh}"
      if _octo_abs="$(_octo_doc_canon "$_d")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path '*/nyldn-plugins/octo/*/scripts/orchestrate.sh' -type f 2>/dev/null || true)
  done
fi
if [[ -z "$OCTO_PLUGIN_ROOT" || ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]]; then
  if [[ "$_octo_doc_no_parser" == 1 ]]; then
    echo "Claude Octopus requires jq or python3 to verify the plugin manifest. Install jq or python3, then retry doctor diagnostics." >&2
  else
    echo "Claude Octopus plugin root not found. Reinstall the octo plugin, then retry doctor diagnostics." >&2
  fi
  exit 1
fi
OCTO_ROOT="$OCTO_PLUGIN_ROOT"
export OCTO_ROOT OCTO_PLUGIN_ROOT
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --verbose
```

This runs all 15 check categories and displays a formatted report. The
installation category reports a missing or mismatched stable root; it does not
repair it.

### Step 2: Filter by Category (Optional)

If the user asks about a specific area, reuse the resolver from Step 1 and
replace its final `doctor --verbose` invocation with one of these lines. These
are replacement lines, not standalone shell calls; `OCTO_PLUGIN_ROOT` must be
resolved in the same Bash call.

```bash
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor providers
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor providers --live
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor companions
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor auth
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor config
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor updates
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor state
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor smoke
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor hooks
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor scheduler
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor skills
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor conflicts
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor agents
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor recurrence
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor cache
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor installation
```

### Step 3: Check & Install Dependencies

Reuse the Step 1 resolver and replace its final invocation with the dependency
checker to find missing CLIs, statusline config, and recommended plugins:

```bash
bash "$OCTO_PLUGIN_ROOT/scripts/install-deps.sh" check
```

If the check reports missing deps, offer to install them:

```bash
bash "$OCTO_PLUGIN_ROOT/scripts/install-deps.sh" install
```

This auto-installs Codex CLI, jq, and the statusline resolver. Antigravity CLI (`agy`) setup is detected and reported with install guidance. For plugins (claude-mem, document-skills), it prints `/plugin install` commands the user must run manually.

### Step 4: Verbose or JSON Output

As above, run these as the final line of the Step 1 resolver call:

```bash
# Detailed output for troubleshooting
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --verbose

# Machine-readable output
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --json

# Combine: specific category + verbose
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor auth --verbose
```

Doctor 2.0 JSON always uses this outer contract:

```json
{
  "schema_version": "10.0",
  "summary": {"passed": 0, "warnings": 0, "failures": 0, "exit_code": 0},
  "results": []
}
```

A check with status `fail` makes both `summary.exit_code` and the process exit
code `1`, while stdout remains valid JSON. Warnings remain structured but do not
make the command fail. Unknown flags, unknown categories, and multiple category
arguments are usage errors with exit code `2`; do not retry them as full scans.

The `providers --live` variant is an explicit, bounded AGY capability check. It
uses one small real request to verify the CLI version, live model catalog and
keyring authentication, configured model, and print-mode dispatch. Do not run
it from startup hooks or routine preflight. If its catalog/auth stage fails,
tell the user to launch plain `agy` and complete the browser sign-in; AGY has no
separate login shell subcommand. On macOS keyring errors, direct them to Keychain
Access, the Antigravity CLI item, and its Access Control settings.

### Step 5: Interactive Remediation (MANDATORY for fixable issues)

After running diagnostics, if ANY fixable issues are found, you MUST use
AskUserQuestion to offer fixes. Do not just print instructions. Offer to
execute them.

Stable-root repair is bounded and requires explicit authorization. First show
the proposed change with:

```bash
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" repair --dry-run
```

Only after the user authorizes that exact repair may you run:

```bash
bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" repair --apply
```

Never recreate the stable link in the resolver or as an automatic doctor
follow-up. Cache cleanup, stale PID cleanup, login flows, package installation,
and plugin updates also require explicit confirmation.

Before each accepted repair, restate the exact target and action. Configuration
repairs must use a validated sibling temporary file and atomic rename; if any
step fails, keep the original and report the failure. Cache cleanup, stale PID
cleanup, login flows, package installation, and plugin updates always require
explicit confirmation. After repair, rerun only the affected category first,
then offer a full scan.

**RTK not installed:**

```javascript
AskUserQuestion({
  questions: [{
    question: "RTK saves 60-90% on bash output tokens. Install it now?",
    header: "Install RTK",
    multiSelect: false,
    options: [
      {label: "Install via brew (Recommended)", description: "brew install rtk — fast, macOS"},
      {label: "Install via cargo", description: "cargo install rtk-token-killer"},
      {label: "Skip", description: "Continue without RTK"}
    ]
  }]
})
```

If user chooses install, run it, then offer hook setup.

**RTK installed but hook not configured on macOS/Linux:**

On Windows Git Bash, do not offer `rtk init -g`. RTK uses CLAUDE.md injection
mode there, so report the hook check as skipped.

```javascript
AskUserQuestion({
  questions: [{
    question: "RTK is installed but the Claude Code hook isn't active. Configure it?",
    header: "RTK Hook",
    multiSelect: false,
    options: [
      {label: "Run rtk init -g (Recommended)", description: "Auto-installs Claude Code bash hook on macOS/Linux"},
      {label: "Skip", description: "I'll configure it later"}
    ]
  }]
})
```

**Missing optional providers:**

```javascript
AskUserQuestion({
  questions: [{
    question: "Some providers are missing. Install them?",
    header: "Providers",
    multiSelect: true,
    options: [
      {label: "Codex CLI", description: "npm install -g @openai/codex"},
      {label: "Antigravity CLI", description: "Install agy, then verify with agy --version && agy models"},
      {label: "Skip all", description: "Continue with available providers"}
    ]
  }]
})
```

**Auth expired:**
Offer to run the login command for the expired provider.

**Multiple fixable issues:** Batch them into a single AskUserQuestion with multiSelect where appropriate, rather than asking one at a time.


## Check Categories

| Category | What it checks |
|----------|---------------|
| `providers` | Claude Code version, Codex CLI installed, Antigravity CLI installed, Perplexity API key, Ollama local LLM (server + models), circuit breaker status, provider fallback history |
| `companions` | Optional companion tools and integrations |
| `auth` | Authentication status for each provider |
| `config` | Plugin version, install scope, feature flags, strict `claude plugin validate` result |
| `updates` | Loaded, installed, catalog, and cache versions; Claude marketplace auto-update; reload requirement |
| `state` | Project state.json, workspace and probe-cache writability, stale results, non-terminal runs, orphan and stale PID evidence |
| `smoke` | Smoke test cache, model configuration |
| `hooks` | hooks.json validity, hook scripts |
| `scheduler` | Scheduler daemon, jobs, budget gates, kill switches |
| `skills` | Skill files loaded and valid |
| `conflicts` | Conflicting plugins detection |
| `agents` | Agent definitions, worktree isolation, CLI registration, version compatibility |
| `recurrence` | Failure pattern detection — flags repeated quality gate failures, source hotspots, 48h trends |
| `cache` | Cache size, freshness, and hygiene |
| `installation` | Loaded plugin root, stable root, host-scoped install metadata, and context profile |

Software dependency installation is checked separately by
`scripts/install-deps.sh check` in Step 3, including Node.js, jq, provider CLIs,
RTK token compression, the statusline resolver, and recommended plugins.


## Interpreting Results

### Healthy Output

All checks pass — no action needed.

### Common Issues and Fixes

| Issue | Fix |
|-------|-----|
| Codex CLI not found | `npm install -g @openai/codex` or install via `codex login` |
| Antigravity CLI not found | Install `agy`, then verify with `agy --version` and `agy models` |
| Perplexity not configured | `export PERPLEXITY_API_KEY="pplx-..."` (optional) |
| Auth expired | Re-run `codex login`; for AGY, launch plain `agy` and complete its browser sign-in |
| Circuit breaker OPEN | Provider had 3+ consecutive transient failures — wait for cooldown or check provider status |
| Stale state | Delete `.octo/state.json` and re-initialize |
| Invalid hooks.json | Check `hooks.json` syntax — must be valid JSON |
| RTK not installed | Offer to install: `brew install rtk && rtk init -g` (saves 60-90% tokens). Use AskUserQuestion to offer brew vs cargo install. |
| RTK installed but hook not configured | On macOS/Linux, offer `rtk init -g`; on Windows Git Bash, report skipped because RTK uses CLAUDE.md injection mode |
| RTK gain stats unavailable | Run some bash commands first, then check `rtk gain` to see token savings |
| Conflicting plugins | Uninstall conflicting plugins or adjust scope |


## Integration with Other Skills

| Scenario | Route |
|----------|-------|
| Doctor finds missing provider | Suggest `sys-configure` to configure |
| Doctor finds stale project state | Suggest `skill-status` to review |
| Doctor finds hook errors | Guide user to fix hooks.json |
| All checks pass, user still has issues | Suggest `skill-debug` for deeper investigation |


## Context and intensity profiles

The installation report exposes two optional context settings:

- `OCTOPUS_CONTEXT_PROFILE` selects `core`, `orchestration`, or `full` context
  behavior. The `octopus profile` command reads and writes this setting.
- `OCTOPUS_HOOK_PROFILE` can override the optional context-hook profile with
  `core`, `orchestration`, or `full`.

These settings control optional context work only. They never disable safety or
lifecycle hooks. A missing or invalid hook-profile registry fails closed.

`OCTO_PROFILE` is a separate legacy intensity setting with `budget`,
`balanced`, and `quality` values. It is not an alias for either context
setting, and it must not be used to claim that safety hooks are disabled.


## Legacy intensity profile

Some older workflow paths use `OCTO_PROFILE` as an intensity setting for model
selection, phase skipping, and context verbosity. This setting is separate
from the optional context-hook profiles above.

### What the Doctor Checks

- **Context profile**: `OCTOPUS_CONTEXT_PROFILE` value, default `core`
- **Optional hook profile**: `OCTOPUS_HOOK_PROFILE` when set, otherwise the
  context profile
- **Legacy intensity**: `OCTO_PROFILE` when a legacy workflow reads it
- **Hook gating**: optional context hooks only; safety and lifecycle hooks remain
  active
- **Model hints**: which model (sonnet/opus) is recommended for each phase
- **Context verbosity**: compressed/standard/full

### Legacy intensity summary

| Dimension | budget | balanced | quality |
|-----------|--------|----------|---------|
| Models | Sonnet everywhere | Sonnet + Opus for synthesis | Opus for most phases |
| Phases | Skip discover if context given | Skip re-discovery | All phases run |
| Context | Compressed | Standard | Full inlining |

### Optional context profile summary

| Dimension | core | orchestration | full |
|-----------|------|----------------|------|
| Optional context hooks | Off | Workflow context only | All profile-managed context hooks |
| Safety and lifecycle hooks | Active | Active | Active |


## Project Tier Hint

Also report `OCTO_TIER` when set. This is a recommendation hint, not a hard policy.

| Tier | Doctor guidance |
|------|-----------------|
| `prototype` | Prefer faster checks and warn before high-cost provider fanout |
| `mvp` | Use balanced defaults and consensus on risky changes |
| `production` | Recommend full verification, security review, and stricter release gates |

If unset, show `OCTO_TIER=unset` and suggest setting it only when the project has a stable risk profile.


## Remote Session Checks

If `CLAUDE_CODE_REMOTE=true` or `OCTOPUS_REMOTE_SESSION=true`, report:

- remote session detected
- autonomous mode default active when no explicit autonomy is set
- provider probes skipped to conserve time/quota
- full HUD disabled unless `OCTOPUS_REMOTE_STATUSLINE=full`
- provider CLIs may need to be installed in the cloud setup script

Suggest `sys-configure` only for configuration guidance; do not recommend interactive provider logins inside the remote session.


## Runtime Context

The doctor checks for project-level `RUNTIME.md` — a file that provides project-specific context (API endpoints, env vars, test commands, build steps) to orchestration prompts.

### What the Doctor Checks

- **RUNTIME.md exists** in the project root (also checks `.octopus/RUNTIME.md` and `.claude-octopus/RUNTIME.md`)
- If missing, suggest creating one from the template: `cp "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/config/templates/RUNTIME.md" ./RUNTIME.md`
- If present, confirm it contains at least one populated section (not just the template defaults)

### Why It Matters

Without a `RUNTIME.md`, orchestration prompts lack project-specific details — leading to generic advice about test commands, environment variables, and build steps. A populated `RUNTIME.md` makes every workflow more accurate.


## Quick Reference

`/octo:doctor` was removed in v9.41.0 to preserve Claude Code's native `/doctor` command.
Invoke this manual skill explicitly, or run the CLI directly:

| What to say / run | Action |
|-------------------|--------|
| `skill-doctor` | Run all 15 categories inside Claude Code |
| `octopus doctor providers` | Check provider installation only |
| `octopus doctor auth --verbose` | Detailed auth status |
| `octopus doctor --json` | Machine-readable output |
| `bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor auth --verbose` | Detailed auth status when the CLI is unavailable |
| `bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --json` | Machine-readable output when the CLI is unavailable |

If the `octopus` CLI is not on `PATH`, resolve and export `OCTO_PLUGIN_ROOT`
with the Step 1 resolver, then run the equivalent `scripts/orchestrate.sh`
command directly.
