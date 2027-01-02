# What's New in Claude Octopus

[← Back to README](../README.md) · [Full Changelog](../CHANGELOG.md) · [V10 Migration Guide](V10-MIGRATION.md) · [V11 Migration Guide](MIGRATING-V11.md)

This page archives the detailed release highlights moved out of the top of `README.md` so the main README stays concise and scannable.

---

## Release Highlights

| Version | Highlights |
|---------|------------|
| **v12.3.20** | Writing Plans presents the plan before asking how to proceed. Discover credits the host that wrote the synthesis. The done-criteria hook recognizes numbered tasks written one per line. |
| **v12.3.19** | Refine cancellation stops both judges, including one still starting. Design Lineage keeps saved designs on their Git branch and can list legacy filenames. Develop detects changes consistently across locales. The Codex hook recognizes non-interactive commands with root options. |
| **v12.3.17** | Finish Branch runs the checkout's tests before review, even from a subdirectory. Spec reports provider readiness and stops before saving state or preparing a feature when neither Codex nor Antigravity is ready. |
| **v12.3.16** | Staged Review verifies that spec compliance and code quality use the same diff. It checks both required sections of the saved intent contract before spec compliance. |
| **v12.3.15** | Develop pins the checkpoint to the commit read at the start of the checkpoint step. Quick Mode saves summaries in the checkout root and includes the full task file list from any subdirectory. |
| **v12.3.14** | Doc Sync checks the original checkout, branch, and commit before staging or committing. Develop checks the timestamp before creating a checkpoint or recording completion. |
| **v12.3.12** | The Define and Deliver skills reject saved decisions that are neither a list of objects nor null. Blinded Debate waits for a nonblank moderator note for every round before showing advisor responses. |
| **v12.3.11** | Define stops before phase discussion if it cannot read saved state, validate saved decisions, or record its phase. Design Shotgun credits each variant to the provider that returned it and uses a single direction when fewer than three routes qualify. |
| **v12.3.10** | Quick Mode, task checkpoints, and Doc Sync keep file names literal in commit steps. Spec stops before preparing a feature or starting research if it cannot load workflow state or record its phase. |
| **v12.3.9** | Develop stops before saving workflow state if it cannot read the synthesis. Task checkpoints commit only the files you confirm and preserve unrelated staged work. Provider dispatch stops if Octopus cannot read the active allowlist. |
| **v12.3.8** | Finish Branch reviews against the repository's default branch, including remapped Git refs. Ship audits the delivery branch from its common ancestor with the target and displays the verified report. Develop and Deliver stop when workflow state cannot initialize. Embrace can resume reading the saved Deliver report. Council can ground quotes in plain evidence directories. Staged Review keeps commit reviews on the selected revision if HEAD moves. |
| **v12.3.5** | Design Lineage keeps saved designs on their exact Git branches. Quick Mode commits staged deletions and renames without including unrelated edits. [Recover a design history linked across branches](../skills/skill-design-lineage/SKILL.md#recover-a-cross-branch-link-from-an-older-octopus-version). |
| **v12.3.2** | Audit works on hosts without task tools. Rollback stops before saving a checkpoint if the clock read fails. Ship summaries count resolved issues from the saved issue table. Resume keeps looking for a handoff after a host state lookup fails. |
| **v12.3.1** | Council's refreshed benchmark data ships with GitHub installs. The npm and npx setup commands use GitHub tags. Staged Review uses one snapshot across both stages and keeps requested Git paths literal. |
| **v12.3.0** | Providers that keep timing out, stalling or hitting temporary errors go on a five-minute cooldown. A finished or crashed YAML workflow no longer blocks the next one. MCP clients can tell read-only tools from workflows that run external providers. Optional context warnings now cover 65% and 75% as well as 80%. |
| **v12.2.5** | Resume keeps looking after a handoff read fails. Design Lineage reports files it cannot search without stalling. Factory keeps satisfaction scores tied to the saved holdout evaluation. |
| **v12.2.4** | Careful mode detects destructive commands in long input. Define keeps project state and the roadmap tied to its validated report. The UberLLM seat uses the current MartLLM endpoint. Local issue IDs stay unique past 999. |
| **v12.2.3** | Discover commands stop before research if workflow state cannot initialize. Design Lineage returns up to ten matches and reports when it cannot access saved designs. |
| **v12.2.2** | Resume uses the first readable session handoff. The Discover skill stops if it cannot load or recover prior workflow state. Successful recovery archives malformed state and starts fresh. The Antigravity guide explains how to list and select models. |
| **v12.2.1** | Quick Mode keeps same-second summaries, Design Lineage restores the current revision after older files are edited, and Windows JSON state saves retry temporary `EPERM` errors from renames. |
| **v12.2.0** | Claude Opus 5.6 and Sonnet 5.6 are the default Claude CLI models when the Claude Code that runs the work is v2.1.354 or later (detected Bedrock and version-manager shims use earlier models; the changelog explains how to stay on 5.5), Opus seats use your saved Opus model, and Council prices long Codex requests at the long-input rate when a single-turn Codex session confirms their sizes. |
| **v12.1.2** | Claude Opus 5.6 and Sonnet 5.6 are available in the model picker, saved GPT-5.3-Codex-Spark settings run GPT-5.6 Luna if your Codex allowlist permits it (replace Spark yourself in explicit pins), and Windows process handling, Discover, Parallel and task resume are more reliable. |
| **v12.1.1** | Context Detection honors the runtime work mode, research quote and number checks ignore stale snapshots, and Parallel stops when it cannot prepare dependency instructions. |
| **v12.1.0** | Loop self-regulation, workflow cost projections, standardized research reports, review divide/chain modes, flexible `/octo:refine` budgets, cloud setup, and plugin extension points. |
| **v11.36.2** | Security hardening across scheduler confinement, cross-provider credential isolation, prompt fencing, and hot-path guard/boot/cache/cost optimization. |
| **v11.x** | Codex plugin ships zero bundled hooks; GPT-6.2 Sol / GPT-6.1 Terra / Claude Opus 5.5 / Sonnet 5.5 frontier defaults; Claude Code native `userConfig` and Mod status band (`octopus band-state`); strict `project_root` MCP contract; Factory NUL-byte / holdout / satisfaction hardening; Parallel wave cancellation and Design Lineage isolation; native Windows Node 20+ runtime and `PreToolUse` safety guard. |
| **v10.x** | Durable execution contract, fail-closed contribution validation, Doctor 2.0, Provider Registry 2.0, process-tree cancellation evidence, and opt-in eval routing. |
| **v9.50** | Claude Code 2026 compatibility layer: `.claude-plugin/routines.json`, SubagentStop quality/cost gate, `/octo:usage`, `worktree.bgIsolation` opt-out, `claude-sdk` Opus 5 1M-context seat, starter skills pack, and `/plugin browse` manifest. |
| **v9.41** | `/octo:council` promoted to first-class workflow: 3/5/7-persona multi-LLM deliberation with goal modes, adversarial/red-team styles, benchmark-aware routing, quorum + critical-veto gates, budget preflight, and gated worktree handoff. |
| **v9** | Up to 10 external provider integrations (expanded to 12 in v11), structured debates, explicit-only activation by default, agent summary tables, provider-aware prompt preflight, research breadth modes, circuit breakers, `bin/octopus` CLI, and multi-host compatibility. |
| **v8** | Multi-LLM code review with inline PR comments, parallel workstreams in isolated git worktrees, automatic reaction engine for CI failures, specialized personas, and Dark Factory autonomous pipeline. |
| **v7** | Double Diamond workflow (Discover → Define → Develop → Deliver), multi-provider dispatch, quality gates, consensus scoring, and configurable sandbox modes. |

---

## v11.x Detailed Engineering Notes

### Zero-Hook Codex Packaging & Multi-Host Portability
- The Codex plugin ships with zero bundled hooks, so plugin updates no longer trigger Codex hook review and reapproval prompts.
- Claude Code loads lifecycle hooks explicitly from `hooks/claude-hooks.json`, and `octopus doctor updates` documents recovery steps for legacy local Codex hooks.
- Cursor (`.cursor-plugin/plugin.json`), Factory AI Droid (`adapters/factory/`), OpenCode (`opencode.json`), GitHub Copilot CLI (`.github/plugin/`), Gemini CLI (`adapters/gemini/`), and Devin (`adapters/devin/`) all ship hook-free adapters.

### Frontier Model Roster & Explicit-Only Escalations
- Default roster: **Claude Opus 5.5** leads architecture, planning, security reasoning, and final judgment; **GPT-6.2 Sol** is the independent implementation/review peer (with **GPT-6.1 Terra** as fallback); **Claude Sonnet 5.5** is the standard Claude seat.
- **Claude Fable 5.1** and **GPT-6 Astra** remain explicit-only premium escalations (`OCTOPUS_OPUS_MODEL=claude-fable-5-1`, `OCTOPUS_CODEX_MODEL=gpt-6-astra`, or `/octo:model-config tier premium ...`) with strict cost, security-reroute, and effort-clamp guards.
- See [Model Routing Strategy](MODEL-ROUTING-STRATEGY.md) and run `/octo:model-config` to inspect or override active pins.

### Factory, Parallel, Council, and Workflow Hardening
- **Dark Factory (`[experimental]`)**: rejects specs containing NUL bytes before provider dispatch; verifies saved spec integrity before scoring, scenario generation, implementation, and retries; shows cost confirmation before dispatch (skipped in non-TTY / `--ci` runs); preserves at least one visible scenario at high holdout ratios; validates satisfaction scorecards and per-scenario headings before publishing reports.
- **Parallel & Worktrees**: monitors launcher exit status after starting waves, cancels active siblings on failure while retaining evidence, validates dependency lists before plan review, and isolates Design Lineage across checkouts sharing a directory slug.
- **Council & Debate**: supports native Claude seat prompt-cache isolation (`docs/COUNCIL.md#claude-seat-prompt-caching`), records usage even on seat errors, expands thin advisor replies once before synthesis, and retries Develop review corrections on another allowed provider if a seat becomes unavailable before edits.
- **State Recovery & Durability**: preserves separate recovery backups within the same second, reports failed state writes before emitting summaries, checks validated Deliver reports before marking completion or posting PR summaries, and honors provider-reported quota resets before retrying.

---

## Upgrade Notes

### Upgrading to v11
- In v11, MCP workflow tools and `octopus_status` require an absolute `project_root` parameter on every call. See [V11 Migration Guide](MIGRATING-V11.md).
- On Claude Code `v2.1.346+`, native `userConfig` fields and the read-only Mod status band (`hooks/claude-band.json`) are supported alongside legacy statusline migration (`octopus statusline migrate --dry-run`).

### Upgrading from v9.x to v10+
- V10 introduced durable execution contracts, fail-closed contribution validation, Doctor 2.0, Provider Registry 2.0, process-tree cancellation evidence, and opt-in eval routing.
- Automation consuming `octopus doctor --json` must handle exit code `1` (findings present) while retaining the valid JSON body; invalid arguments exit `2`. See [V10 Migration Guide](V10-MIGRATION.md).
- To restore pre-frontier role mappings on older setups, set `OCTOPUS_LEGACY_ROLES=1`.

For the complete commit-by-commit release history, see [CHANGELOG.md](../CHANGELOG.md).
