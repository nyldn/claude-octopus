# Command and Usage Reference

Complete reference for all 49 Claude Octopus slash commands, CLI tools (`octopus` + `octo-compress`), plus activation rules, provider indicators, and manual-only project-lifecycle skills.

---

## Quick Reference

All slash commands use the `/octo:` namespace. The smart router command is `/octo:auto`, and the plain-language trigger remains `octo ...`.

Use `/octo:guide list` to see the registered command names in your installation.

### Smart Router

| Command | Description |
|---------|-------------|
| `/octo:auto` | Smart router — detects intent and routes to the right workflow |

### System Commands

| Command | Description |
|---------|-------------|
| `/octo:guide` | Browse installed commands without starting a provider workflow |
| `/octo:setup` | Check setup status and configure providers (aliases: `/octo:configure`, `/octo:config`, `/octo:init`, `/octo:wizard`, `/octo:sys-setup`) |
| `/octo:preflight` | Check provider readiness locally; live checks require an explicit request |
| `/octo:whats-new` | Review outstanding feature choices after an upgrade and record your selections |
| `/octo:skill-doctor` | Manually invoke fail-closed diagnostics without shadowing Claude Code's native `/doctor` |
| `/octo:model-config` | Configure provider model selection and cost modes (`budget`, `standard`, `premium`) |
| `/octo:km` | Toggle Knowledge Work mode (`on` / `off`, advanced tier) |

### Double Diamond Workflow

| Command | Phase | Description |
|---------|-------|-------------|
| `/octo:embrace` | All | Full 4-phase Double Diamond workflow |
| `/octo:discover` | Discover | Multi-AI research and exploration |
| `/octo:define` | Define | Requirements clarification and scope |
| `/octo:develop` | Develop | Multi-AI implementation |
| `/octo:deliver` | Deliver | Validation and quality assurance |
| `/octo:plan` | Pre-flight | Strategic plan builder (doesn't execute) |

### Research & Knowledge

| Command | Description |
|---------|-------------|
| `/octo:research` | Deep research with multi-source synthesis |
| `/octo:brainstorm` | Creative thought partner brainstorming session |
| `/octo:council` | Persona-based multi-LLM council with budget, quorum, veto, and implementation gates |
| `/octo:debate` | AI Debate Hub — council preset for structured cross-critique debates across Claude and available external providers |
| `/octo:prd` | Write an AI-optimized PRD with 100-point scoring |
| `/octo:prd-score` | Score an existing PRD against the framework |
| `/octo:spec` | NLSpec authoring from multi-AI research |

### Code Quality & Review

| Command | Description |
|---------|-------------|
| `/octo:review` | Enhanced multi-LLM review for escalated code review and PR comment posting (use `--staged` for two-stage staged review) |
| `/octo:staged-review` | Equivalent to `/octo:review --staged` — two-stage review: spec compliance then code quality |
| `/octo:security` | Enhanced multi-LLM or adversarial security audit with OWASP coverage |
| `/octo:debug` | Reproduce a symptom and verify the fix on the current host; optional `--peer-review` |
| `/octo:tdd` | Observe failing and passing tests on the current host; optional `--peer-review` |

Octopus includes the methods below. See
[workflow methods](WORKFLOW-METHODS.md) for the full contracts and
[Unreleased](../CHANGELOG.md#unreleased) for release status.

```text
/octo:debug "Reproduce the checkout timeout and verify the fix"
/octo:tdd "Reject expired invitations at the public API"
/octo:tdd --peer-review "Check the test design for invitation expiry"
/octo:plan "Compare two interfaces for the notification service"
```

For architecture and prototypes, explicitly select the architecture or
`skill-prototype` skill from the host's skill menu. The prototype method is a
skill, not an additional standalone command. `--peer-review` is a workflow
instruction; it is not an `orchestrate.sh` command-line flag.

### Parallel & Orchestration

| Command | Description |
|---------|-------------|
| `/octo:parallel` | Team of Teams — decompose compound tasks across independent Claude instances |
| `/octo:factory` | Dark Factory Mode — spec-in, software-out autonomous pipeline |
| `/octo:multi` | Council preset forcing multi-provider parallel execution for any task |
| `/octo:loop` | Iterative execution with conditions until goals are met |
| [`/octo:refine`](REFINEMENT.md) | Improve an artifact with Claude and Codex judges; see the guide for review-only mode and budget controls |
| `/octo:quick` | Quick execution without full workflow overhead |

### Content & Docs

| Command | Description |
|---------|-------------|
| `/octo:docs` | Document delivery with export to PPTX, DOCX, PDF |
| `/octo:deck` | Slide deck generator from briefs or research |
| `/octo:pipeline` | Content analysis pipeline — extract patterns from URLs |
| `/octo:meta-prompt` | Generate optimized prompts using meta-prompting techniques |
| `/octo:extract` | Design system & product reverse-engineering from codebases or live products |
| `/octo:design-ui-ux` | Full UI/UX design workflow with BM25 design intelligence |

### Monitoring & Scheduling

| Command | Description |
|---------|-------------|
| `/octo:sentinel` | GitHub-aware work monitor — triage issues, PRs, and CI failures |
| `/octo:schedule` | Manage scheduled workflow jobs (wizard, dashboard, enable/disable) |
| `/octo:scheduler` | Manage the scheduler daemon (start/stop/status) |

### Safety (`guard` family)

`careful`, `freeze`, and `unfreeze` are grouped under `/octo:guard` (all in the `advanced` tier).

| Command | Description |
|---------|-------------|
| `/octo:guard` | Activate both careful mode and freeze mode together (primary safety entry point) |
| `/octo:careful` | Sub-control of `guard`: activate destructive command warnings for the session |
| `/octo:freeze` | Sub-control of `guard`: restrict file edits to a specific directory boundary |
| `/octo:unfreeze` | Sub-control of `guard`: remove freeze mode edit restriction |

### Session & Insights

| Command | Description |
|---------|-------------|
| `/octo:usage` | Report recorded provider, skill, and MCP usage with estimated costs (pass `--view costs` for cost focus) |
| `/octo:retro` | Generate engineering retrospectives from git history with trends |
| `/octo:history` | Query past workflow results — filter by workflow type, date, or provider |
| `/octo:resume` | Resume a previous agent by ID — continue an interrupted task |
| `/octo:discipline` | Toggle discipline mode — auto-invoke verification and review checks |
| `octopus agent-summary` | Show the current multi-provider run status table |
| `octopus status --run RUN_ID --json` | Read a schema-versioned v10 run manifest without provider calls |
| `octopus explain --run RUN_ID` | Explain contribution, degradation, skip, or failure decisions from durable artifacts |

Ask the Status skill for progress in the current checkout. It reads the project
dashboard when available and falls back to the saved workflow, phase, and
blockers when project persistence is disabled.

### Retired commands (removed in v12.0.0)

Seven deprecated alias commands passed their `v11.36.0` removal window and were removed in `v12.0.0` (recorded under `removed_in_v12` in `config/command-compatibility.json`):

| Retired command | Replacement |
|-----------------|-------------|
| `budget-mode` | `/octo:model-config cost-mode budget` |
| `standard-mode` | `/octo:model-config cost-mode standard` |
| `premium-mode` | `/octo:model-config cost-mode premium` |
| `costs` | `/octo:usage --view costs` |
| `dev` | `/octo:km off` |
| `ladder` | `/octo:refine` |
| `octo` | `/octo:auto` |

### CLI Tools (v9.19.0+)

Plugin executables available as bare commands (CC v2.1.91+). Also usable via full path on older CC versions.

| Command | Description |
|---------|-------------|
| `octopus doctor` | Run Octopus environment diagnostics |
| `octopus version` | Show plugin version |
| `octopus session` | Show current session info |
| `octopus fleet` | Show provider fleet status |
| `octopus state-path` | Print the checkout-specific workflow `state.json` path resolved by `OCTOPUS_WORKFLOW_STATE_DIR`, `CLAUDE_PLUGIN_DATA`, `CLAUDE_OCTOPUS_WORKSPACE`, or the default host workspace |
| `octopus agent-summary` | Show which providers ran, degraded, failed, timed out, or contributed usable output |
| `octopus guide [topic]` | Find commands from the installed manifest without starting a workflow |
| `octopus capabilities --json` | Show static provider readiness and registered capabilities without provider calls |
| `octopus doctor installation` | Check the loaded root, stable root, host-scoped install state, and context profile without changing them |
| `octopus cache-check --json` | Validate active, newest, stale, and stable Claude and Codex plugin roots |
| `octopus repair --dry-run` | Explain a bounded stable-root repair; use `--apply` only after explicit authorization |
| `octopus security-audit --json` | Run offline checks against the installed plugin files |
| `octopus handoff export --json` | Export a redacted workflow summary for inspection; it is not imported runtime state |
| `octopus profile [core\|orchestration\|full]` | Show or set optional context-hook behavior |
| `octopus install-state [show\|record]` | Inspect metadata or explicitly record the current host installation |
| `octo-compress` | Pipe verbose output for token savings: `npm install 2>&1 \| octo-compress` |
| `octo-compress json` | Force JSON array/object compression |
| `octo-compress logs` | Force log compression (head+tail) |
| `octo-compress html` | Force HTML tag stripping |
| `octo-compress stats` | Show compression savings for current session |
| `octo-compress config` | Show compression configuration |

### Project Lifecycle (Skill-Based)

These are manual-only plugin skills, not standalone `/octo:*` commands. Choose
one explicitly from the host's skill menu or start an Octopus workflow that
loads it as a source; ordinary natural-language prompts do not activate them.

| Feature | Example request after explicit selection | Description |
|---------|-----------------|-------------|
| Status | "show status", "where am I" | Project progress dashboard |
| Resume | "resume", "continue", "pick up where I left off" | Restore context from previous session |
| Ship | "ship", "finalize", "I'm done" | Finalize project with Multi-AI validation |
| Issues | "add issue", "show issues" | Track blockers and bugs across sessions |
| Rollback | "rollback", "revert", "restore checkpoint" | Restore from git checkpoint |

---

## Command and Skill Tiers

Two configuration files organize commands and skills into tiers. Every registered command and skill keeps working; tiers govern guide visibility and deprecation schedules.

**Command tiers** (`config/command-compatibility.json`, schema 2):

| Tier | Count | Meaning |
|------|-------|---------|
| Core | 10 | Flagship primary workflows: `/octo:setup`, `/octo:auto`, `/octo:review`, `/octo:council`, `/octo:research`, `/octo:embrace`, `/octo:plan`, `/octo:security`, `/octo:model-config`, and `/octo:usage` |
| Supported | 19 | Maintained coding & workflow commands such as `/octo:debate` (council preset), `/octo:debug`, `/octo:tdd`, `/octo:refine`, and `/octo:prd` |
| Advanced | 20 | Power-user, safety (`guard` family: `careful`, `freeze`, `unfreeze`), presets (`multi`, `staged-review`), and non-coding side quests (`deck`, `docs`, `km`, `extract`, `pipeline`) — all remain functional for existing users |
| Deprecated | 0 | All 7 v10/v11.34 aliases were retired in `v12.0.0` (see `removed_in_v12`) |

**Command presets & groupings:**
- `debate` and `multi` are council presets — use `/octo:council` as the primary multi-model panel command.
- `staged-review` is equivalent to `review --staged` — use `/octo:review` as the primary code-review command.
- `careful`, `freeze`, and `unfreeze` are grouped under `/octo:guard`.
- Non-coding side quests (`deck`, `docs`, `km`, `extract`, `pipeline`) are demoted to `tiers.advanced` so the primary picker stays focused on software engineering.

**Skill tiers** (`config/skill-tiers.json`, schema 1):

| Tier | Count | Meaning |
|------|-------|---------|
| Public | 12 | Standalone skills shown by `octopus guide --skills` |
| Backing | 27 | Skills that implement an `/octo:*` command; the file maps each one to its command |
| Internal | 25 | Helper skills used inside workflows; hidden from `octopus guide --skills` while remaining registered for workflows, explicit invocation, `octopus guide --all-skills`, and MCP `octopus_list_skills` |

Run `octopus guide --skills` to list public skills, or `octopus guide --all-skills --json` to list every registered skill with its tier and backing command. `scripts/validate-plugin-assembly.py` checks that the skill tiers cover every registered skill exactly once.

---

## Smart Router

### `/octo:auto`

Explicit single entry point with natural language intent detection. Analyzes the
request supplied to `/octo:auto` and routes to the optimal workflow.

**Default invocation:** `/octo:auto <request>`

Plain-prompt routing is disabled on install. Completing `/octo:setup` persists
`auto_router_mode=suggest`, so Octopus names a matching command but never
dispatches a provider on its own; a profile that never ran setup stays fully
dormant. `OCTOPUS_AUTO_ROUTER_MODE` overrides the stored preference in either
direction (`off` to silence suggestions, `invoke` to load matched routes), and
an `auto_router_mode` value already present in
`~/.claude-octopus/preferences.json` is never overwritten by setup.

**Usage:**
```
/octo:auto research OAuth authentication patterns
/octo:auto build user authentication system
/octo:auto validate src/auth.ts
/octo:auto should we use Redis or Memcached?
/octo:auto create a complete e-commerce platform
```

**Routing table:**

| Intent | Keywords | Routes To |
|--------|----------|-----------|
| Research | research, investigate, explore, analyze | `/octo:discover` |
| Build (specific) | build X, create Y, implement Z | `/octo:develop` |
| Build (vague) | build, create, make (no clear target) | `/octo:plan` |
| Validate | validate, review, check, audit, verify | `/octo:review` |
| Council | council, panel, advise, priority, implementation plan | `/octo:council` |
| Debate | should, vs, or, compare, versus, which | `/octo:debate` |
| Specify | spec, specify, requirements, nlspec | `/octo:spec` |
| Parallel | parallel, decompose, work packages, multi-instance | `/octo:parallel` |
| Lifecycle | end-to-end, complete, full, entire, whole | `/octo:embrace` |

**Confidence levels:**
- `>80%` — Auto-routes with notification
- `70–80%` — Shows suggestion, asks for confirmation
- `<70%` — Lists options, asks to clarify

**Alias and fuzzy matching:**
- Setup aliases such as `/octo:configure`, `/octo:config`, `/octo:init`, `/octo:install`, `/octo:settings`, and `/octo:wizard` resolve to `/octo:setup`.
- Common shortcut aliases resolve before routing: `/octo:cost` -> `/octo:usage` and `/octo:optimize` -> `/octo:auto`.
- `/octo:usage` provides the full recorded-usage report and supports `--view costs` for the cost-focused view.
- Mistyped explicit `/octo:*` commands return close matches and write the event to `~/.claude-octopus/alias-log.tsv`.

Additional compatibility spellings resolve as follows. Use the registered target
name when choosing a command from the installed guide.

| Compatibility names after `/octo:` | Registered target |
|---|---|
| `configure`, `config`, `init`, `install`, `settings`, `wizard`, `octopus-configure`, `sys-setup` | `/octo:setup` |
| `ex`, `extr` | `/octo:extract` |
| `cost` | `/octo:usage` |
| `optimize`, `optimise`, `router`, `smart` | `/octo:auto` |
| `co-research`, `co-discover` | `/octo:discover` |

**Router promotion:** Prompts that name multiple concrete options, such as "Redis or DynamoDB" or "Option A vs Option B", are promoted to `/octo:debate` so the answer gets structured multi-model scoring instead of a single-model response.

---

## System Commands

### `/octo:setup`

Check setup status and configure AI providers.

**Aliases:** `/octo:configure`, `/octo:config`, `/octo:init`, `/octo:install`, `/octo:settings`, `/octo:wizard`, `/octo:octopus-configure`, `/octo:sys-setup`

**Usage:**
```
/octo:setup
```

**What it does:**
- Reads the shared provider-readiness report
- Runs the read-only installation health and cache checks during troubleshooting and completion
- Provides installation instructions for missing providers
- Verifies provider readiness without claiming that installation alone proves authentication

**Example output:**
```
Claude Octopus Setup Status

Providers:
  Codex CLI: ready
  Antigravity CLI: ready

You're all set! Try: /octo:auto research OAuth patterns
```

**Troubleshooting:** If setup cannot find the plugin or a local check fails,
rerun `/octo:setup`. Setup prints the read-only installation health report. For
a shell-only report, run `octopus doctor installation` and
`octopus cache-check --json`. If a stable-root repair is proposed, inspect
`octopus repair --dry-run` and authorize `octopus repair --apply` separately.

---

### `/octo:preflight`

Check provider readiness before a workflow. The default check reads local
installation, safe configuration metadata, and known quota state without
contacting provider services.

```text
/octo:preflight
/octo:preflight --live
```

Request `--live` explicitly for bounded live provider checks. Explain failures
using the readiness report's reason and remediation. A provider blocked by a
sandbox may need the check repeated outside that sandbox. Use `/octo:setup` to
configure missing providers.

### `/octo:whats-new`

Review feature choices added since installation that still need your decision.

```text
/octo:whats-new
```

Only features marked as requiring a decision are offered. The command asks for
each choice and records your answers, including a choice to keep the default.
Choices are stored in `~/.claude-octopus/state.json` by default and shared by
repositories using the same state directory. Set `OCTOPUS_STATE_DIR` to use
another state directory. Features with missing prerequisites are listed as
blocked. Nothing is applied without your selection, and recorded choices are
not asked again. If there are no outstanding choices, the command reports that
there is nothing new to decide.

### Doctor diagnostics

Run fail-closed environment diagnostics across 15 check categories.

Octopus intentionally leaves `/octo:doctor` unregistered so Claude Code's
native `/doctor` remains available. Invoke `/octo:skill-doctor` inside Claude
Code, or use the exact CLI commands below when you need arguments or JSON.

**Usage:**
```
/octo:skill-doctor              # Run all checks inside Claude Code
octopus doctor                  # Run all checks from a shell
octopus doctor providers        # Check provider installation only
octopus doctor providers --live # Run a bounded live AGY catalog/model/dispatch probe
octopus doctor auth --verbose   # Detailed auth status
octopus doctor config           # Install source/path, version, build SHA when available, and Claude Code feature flags
octopus doctor skills           # Skill loading plus modern plugin capability notes
octopus doctor installation     # Loaded root, stable root, install state, and profile
octopus doctor --json           # Machine-readable Doctor 2.0 output
```

**Check categories:**

| Category | What it checks |
|----------|---------------|
| `providers` | Claude Code version, Codex CLI, Antigravity CLI, and other configured providers |
| `companions` | Optional companion-tool installation and readiness |
| `auth` | Authentication status for each provider |
| `config` | Plugin version, install scope, feature flags |
| `updates` | Loaded, installed, catalog, and cached plugin version drift |
| `state` | Project state, writable cache, stale run records, and orphan process evidence |
| `smoke` | Smoke test cache, model configuration |
| `hooks` | hooks.json validity, hook scripts |
| `scheduler` | Scheduler daemon, jobs, budget gates, kill switches |
| `skills` | Skill files loaded and valid |
| `conflicts` | Conflicting plugin detection |
| `agents` | Agent definitions and platform projections |
| `recurrence` | Repeated-failure and recovery evidence |
| `cache` | Active and stale plugin-cache versions |
| `installation` | Loaded plugin root, stable root, host-scoped install metadata, and context profile |

Doctor returns `0` for passes and warnings, `1` when one or more checks fail,
and `2` for invalid options, unknown categories, or multiple category
arguments. With `--json`, a diagnostic failure still leaves a valid
`schema_version: "10.0"` report on stdout; capture the exit status separately
instead of discarding the report under shell `errexit`.

`octopus doctor providers --live` is opt-in because it sends one small real AGY
request. It checks the installed version, live `agy models` catalog and keyring
authentication, the configured model against that catalog, and a bounded
print-mode response. Normal doctor and startup checks do not spend provider
quota or trigger interactive authentication.

**Modern Claude Code checks:** On Claude Code v2.1.126+, Doctor reports which newer runtime capabilities Octopus can safely use. Current checks cover gateway model discovery opt-in, reserved MCP server names, experimental manifest key placement, `skillOverrides`, plugin zip archives, `--plugin-url`, stream-json plugin load errors, force-synchronized output, and package-manager auto-update prompts.

These are advisory unless they identify a concrete misconfiguration. For example, `gateway-model-discovery` warns only when `ANTHROPIC_BASE_URL` is set without `CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY=1`, and `mcp-workspace-reserved` warns only when a settings file defines `mcpServers.workspace`.

**Provider contract audit:**

```bash
bash scripts/helpers/audit-provider-contracts.sh
```

Use this release gate when provider auth, setup guidance, version floors, or provider docs change. It checks that provider states remain `available|missing|degraded`, qwen OAuth validation fails closed, stale free-tier guidance does not reappear, and provider checks can emit opt-in lifecycle events.

**Opt-in event stream:**

```bash
OCTO_EVENT_LOG=auto bash scripts/helpers/check-providers.sh
OCTO_EVENT_LOG=/tmp/octo-events.jsonl bash scripts/helpers/check-providers.sh
```

When enabled, provider checks append JSONL `provider.status` records without changing stdout. Leave `OCTO_EVENT_LOG` unset for normal behavior.

**Flags:**

| Flag | Description |
|------|-------------|
| `--verbose`, `-v` | Show detailed output for each check |
| `--json` | Output results as JSON |

---

### `/octo:model-config`

Configure which AI models are used across Claude Octopus workflows.

**Usage:**
```
/octo:model-config                          # View current config
/octo:model-config show phases              # Show per-phase routing table
/octo:model-config codex gpt-6.2-sol        # Set frontier Codex model
/octo:model-config codex gpt-6.1-terra      # Set balanced Codex model
/octo:model-config agy default                 # Use Antigravity's service-selected model
/octo:model-config providers                 # Show provider allowlist
/octo:model-config disable codex --session   # Stop using Codex in this session
/octo:model-config allow claude agy --session  # Use only Claude + Antigravity in this session
/octo:model-config clear-allowlist --session # Restore default provider availability
/octo:model-config cost-mode budget         # Use cheaper models
/octo:model-config cost-mode standard       # Select the configured standard tier
/octo:model-config cost-mode premium        # Use best models
/octo:model-config tier premium claude claude-fable-5-1  # Bounded Fable judgment escalation
/octo:model-config tier premium codex gpt-6-astra        # Bounded Astra judgment escalation
/octo:model-config trace                    # Debug model resolution
/octo:model-config reset                    # Reset to defaults
```

**Cost modes:**

| Mode | Codex | Claude | Antigravity | Best for |
|------|-------|--------|-------------|----------|
| `budget` | GPT-5.6 Luna | Haiku 4.5 | Fast service tier | High-volume, quick feedback |
| `standard` | GPT-6.2 Sol | Sonnet 5.6 on Claude Code v2.1.354+, Sonnet 5.5 on v2.1.284+, Sonnet 5 on v2.1.197+, otherwise Sonnet 4.6 | Service-selected default | Default — frontier coding/quality |
| `premium` | GPT-6.2 Sol | Opus 5.6, with Opus 5.5 and Opus 5 fallbacks | Service-selected default | Critical decisions and premium Claude judgment |

Quick toggles persist the selected mode in
`~/.claude-octopus/config/providers.json`. Configure a provider target for any
tier with `/octo:model-config tier <mode> <provider> <model-or-capability>`.
An explicit `OCTOPUS_COST_MODE` environment variable still takes precedence.

Fable 5.1 and GPT-6 Astra remain explicit-only. Assigning either to its
provider's Premium tier enables one architecture or strategy escalation per
run; it does not replace the tier's version-gated Opus default or GPT-6.2 Sol seats.
Astra also requires Codex CLI v0.153.1 or newer. The configured
`OCTOPUS_MAX_COST_USD` ceiling must cover a conservative projected list-price
estimate for the prompt, or the dispatch stays on Sol. Budget and Standard tiers, phase routes, role
routes, fallbacks, councils, review fleets, security work, and implementation
continue to reject these models.

**Per-phase routing:** Different models can be configured for Discover, Define, Develop, and Deliver phases. Use `show phases` to view the current routing table.

**Role-based defaults:** `architect`, `strategist`, and `security-reviewer` use Opus 5.6 on Claude Code v2.1.354+, Opus 5.5 on v2.1.280+ and Opus 5 on v2.1.219+ (then 4.8/4.7/4.6 fallback); `code-reviewer` and `implementer` use GPT-6.2 Sol; `synthesizer` uses Sonnet 5.6 on Claude Code v2.1.354+, Sonnet 5.5 on v2.1.284+, Sonnet 5 on v2.1.197+, and Sonnet 4.6 on older hosts. See [the routing strategy](MODEL-ROUTING-STRATEGY.md). Opt out with `OCTOPUS_LEGACY_ROLES=1`.

---

### `/octo:km`

Toggle between Dev Work mode and Knowledge Work mode.

The slash command saves the project preference in `.claude/claude-octopus.local.md`.

**Usage:**
```
/octo:km          # Enable Knowledge Work mode
/octo:km on       # Enable Knowledge Work mode explicitly
/octo:km off      # Return to Dev Work mode
```

Context Detection reads the runtime override from the Octopus workspace.
Runtime status shows the commands for switching or clearing the override.
In your project directory, set `OCTO_ROOT` to the absolute path of the installed plugin.

```bash
bash "${OCTO_ROOT:?}/scripts/orchestrate.sh" km status  # Read the override without writing state
bash "${OCTO_ROOT:?}/scripts/orchestrate.sh" km on      # Force Knowledge context
bash "${OCTO_ROOT:?}/scripts/orchestrate.sh" km off     # Force Development context
bash "${OCTO_ROOT:?}/scripts/orchestrate.sh" km auto    # Resume automatic detection
```

**Modes:**

| Mode | Focus | Best For |
|------|-------|----------|
| Dev Work (default) | Code, tests, debugging | Software development |
| Knowledge Work | Research, strategy, UX | Consulting, research, product work |

---

## Double Diamond Workflow

### `/octo:embrace`

Full Double Diamond workflow — all 4 phases in sequence.

**Usage:**
```
/octo:embrace complete authentication system
/octo:embrace e-commerce platform with payments and inventory
```

**What it does:**
1. **Discover** 🔍 — Multi-AI research: patterns, trade-offs, prior art
2. **Define** 🎯 — Requirements clarification: scope, constraints, acceptance criteria
3. **Develop** 🛠️ — Multi-AI implementation with quality gates (75% threshold)
4. **Deliver** ✅ — Validation, go/no-go recommendation, PR comment posting

**Multi-LLM debate gates** at each phase transition — optional Claude plus available-provider deliberation before moving forward.

Shows visual indicator: 🐙 (all phases)

Embrace requires a verified delivery report before it marks Deliver complete.
If report identity validation fails, keep the invocation marker and run the
printed verification retry. If full readback fails after identity validation,
retry with the printed report path and original digest. Keep the invocation
marker until readback succeeds.

**Note:** Mandatory compliance means Claude cannot skip this workflow for tasks it judges "too simple." The user controls when to use `/octo:embrace`.

---

### `/octo:discover`

Discovery phase — Multi-AI research and exploration.

**Usage:**
```
/octo:discover OAuth authentication patterns
/octo:discover microservices vs monolith trade-offs
```

**What it does:**
- Parallel research using Codex CLI + Antigravity CLI
- Passes the complete research question, including line breaks, to each probe provider
- Relevance-aware synthesis with quality ranking (v8.49.0+)
- Minority opinion preservation — surfaces dissenting views
- Saves a local run manifest and source ledger so interrupted research can be resumed
- Carries the current report path across shell calls and shows the full path with the findings
- Saves long findings in workflow state for the next phase
- Mechanically checks cited source IDs, quoted text, numeric claims, and source independence
- Applies bounded public-HTTPS fetching with redirect and response-size checks
- Shows visual indicator: 🐙 🔍

**Natural language triggers:**
- `octo research X`
- `octo explore Y`
- `octo investigate Z`

When invoked as a skill (`flow-discover`), Discover stops before research starts
if saved workflow state cannot be loaded or recovered. If recovery succeeds, the
skill archives the malformed state file and continues with fresh state.
The standalone `discover`, `research`, and `probe` commands also stop before
starting research if workflow state cannot initialize. A `--dry-run` preview
remains available so you can inspect the planned research before fixing the state path.

---

### `/octo:define`

Definition phase — Clarify requirements and scope with multi-AI consensus.

**Usage:**
```
/octo:define requirements for user authentication
/octo:define scope of the payment system refactor
```

**What it does:**
- Multi-AI consensus on problem definition
- Identifies success criteria, constraints, and non-goals
- Credits the provider that wrote the consensus in the report and summary
- Requires the validated report to remain readable before recording completion
- Optional multi-LLM debate gate before finalizing
- Shows visual indicator: 🐙 🎯

**Natural language triggers:**
- `octo define requirements for X`
- `octo clarify scope of Y`
- `octo scope out Z feature`

Define stops before phase discussion when it cannot load workflow state,
read valid saved decisions, or record its phase. Correct the reported
state error before retrying.

---

### `/octo:develop`

Development phase — Multi-AI implementation with quality gates.

**Usage:**
```
/octo:develop user authentication system
/octo:develop REST API for order management
```

**What it does:**
- Generates implementation from multiple AI perspectives
- Context-aware quality injection based on detected subtype:
  - **frontend-ui**: accessibility, self-containment, BM25 design intelligence
  - **cli-tool**: exit codes, help text, argument validation
  - **api-service**: input validation, auth requirements
  - **infra**, **data**, **general**: domain-appropriate criteria
- Applies 75% quality gate threshold
- Shows visual indicator: 🐙 🛠️

The direct command stops before implementation when workflow state cannot
initialize. The `flow-develop` skill checks phase selection and reads saved
decisions and context before advancing the phase. If a read fails, the
previous phase stays recorded. Retry after resolving the state error.

**Natural language triggers:**
- `octo build X`
- `octo implement Y`
- `octo create Z`

---

### `/octo:deliver`

Delivery phase — Validation, quality assurance, and PR comment posting.

**Usage:**
```
/octo:deliver authentication implementation
/octo:deliver src/api/
```

**What it does:**
- Multi-AI validation and review
- Reference integrity gate (checks for broken file references)
- Quality scores with go/no-go recommendation
- **Auto-posts review findings as PR comments** when an open PR is detected (v8.44.0+)
- Shows visual indicator: 🐙 ✅

The direct command stops before validation when workflow state cannot
initialize. The `flow-deliver` skill stops if phase selection fails or it cannot
read valid saved context. Before recording the phase or starting validation,
the skill checks that saved decisions are a list of objects or null. Correct
the reported state error before retrying.

Deliver records a SHA-256 digest when it validates the report. It checks the
report again before saving completion or preparing a PR summary. If the report
changed or became unavailable, restore the original report and validating
installation before retrying the failed step.

When you request shipping, project state must record the Deliver phase.
If it records a different phase, Deliver stops and preserves that state.

Finish Branch runs the project's tests from the checkout root, even when started
in a subdirectory. If it cannot detect a test suite, use the project's documented
test command before continuing to review.

Finish Branch reviews against origin's advertised default using the configured
fetch mapping. If the lookup is unavailable, it reports the cached or local
ref used for review. Before creating a PR or merging locally, it verifies the
current target against the reviewed comparison. Fetch the default branch and
review again when the comparison cannot be verified.

For branch wrap-up, Discard stops if the local checkout or deletion fails.
Deleting the branch from `origin` requires separate confirmation.

When delivery runs documentation sync, the doc-sync commit contains only the
files changed during that run. Files with pre-existing edits are skipped.
Unrelated staged changes stay in the index, including when Doc Sync commits a
documentation deletion or rename. Doc Sync scans up to 30 regular Markdown
files in the project root and one level of subdirectories. It reports when
eligible files were skipped and stops before editing if discovery fails.

Doc Sync reads committed changes. On a feature branch, it compares against the
merge base with the fetched default branch advertised by `origin`. It reads the
remote branch name without fetching or prompting. If the lookup is unavailable,
it reports the cached or local ref it uses. If the selected default has no
common history with the feature branch, Doc Sync stops before editing.
Doc Sync checks the original checkout, branch, and commit before staging or
committing. If any changes, rerun Doc Sync from the intended checkout.
If the current branch has an open pull request, Doc Sync adds a documentation
summary to the description. A repeat run updates the same section. If Doc Sync
detects that the description changed while it was working, it asks you to retry.

**Natural language triggers:**
- `octo validate X`
- `octo audit Z`

---

### `/octo:plan`

Intelligent plan builder — creates strategic execution plans without executing them.

**Usage:**
```
/octo:plan build a real-time chat system
/octo:plan migrate our monolith to microservices
```

**What it does:**
- Captures comprehensive intent via 5 structured questions (goal, knowledge level, constraints, timeline, success criteria)
- Analyzes requirements and generates a weighted execution strategy
- Saves every plan and intent contract to a unique resolved run directory: `<project-root>/.octo/plans/<run-id>/` in a project, or `~/.claude-octopus/sessions/<session-id>/plans/<run-id>/` elsewhere. It never writes loose artifacts into `~/.claude/`.
- Records task allocation and escalation decisions in the intent contract, including when the task is assigned to a human
- Offers to execute immediately with `/octo:embrace` or save for later

**When to use:** When you want to think through a complex task before committing to execution. Use `/octo:embrace` to execute a plan.

---

## Research & Knowledge

### `/octo:research`

Deep research with multi-provider fanout, visible provider status, and attributed synthesis.
Research reports available, unready, unavailable, and unknown providers
and stops if the readiness check fails. It presents the verified synthesis for
the current run and stops if the report changes before it can be read.

**Usage:**
```
/octo:research microservices patterns
/octo:research OAuth 2.0 vs API key authentication
/octo:research --breadth=light Redis vs Memcached
/octo:research --breadth=exhaustive OAuth 2.0 in microservices
```

**What it does:**
- Parses `--breadth=light|standard|exhaustive` and maps it to a dynamic research fleet
- Runs multi-AI research across available providers such as Claude, Codex, Antigravity, Copilot, Qwen, OpenCode, Ollama, Perplexity, OpenRouter, and WebFetch/WebSearch where configured
- Applies provider-aware prompt-size preflight before dispatch, using `OCTOPUS_OVERSIZE_STRATEGY=summarize|truncate|fail`
- Renders an agent summary table before synthesis so failed, degraded, or timed-out providers are visible
- Synthesizes findings into actionable, structured insights with provider attribution and disagreement notes

**Breadth modes:**

| Breadth | Typical Fleet | Time Budget | Best For |
|---------|---------------|-------------|----------|
| `light` | Claude + Codex | ~60s | Quick technical checks |
| `standard` | Claude + available providers such as Codex and Antigravity | ~180s | Default research and trade-offs |
| `exhaustive` | Claude + available providers + Perplexity/OpenRouter/Web where configured | ~360s | High-stakes or broad ecosystem research |

If no breadth is provided, Octopus uses `OCTOPUS_RESEARCH_BREADTH` when set, otherwise it defaults to standard or asks when the query is underspecified.

---

### `/octo:brainstorm`

Creative thought partner brainstorming session — Solo or Multi-AI Team mode.

**Usage:**
```
/octo:brainstorm
/octo:brainstorm my approach to customer onboarding
```

**Modes:** When invoked, you'll be asked to choose a mode:

| Mode | What happens | Cost |
|------|-------------|------|
| **Solo** | Claude-only thought partner — fast, focused, interactive | Claude Code subscription only |
| **Team** | Multi-AI brainstorm — Claude plus available external providers provide diverse perspectives | Uses external provider credits/subscriptions where applicable |

**How to toggle multi:** When you run `/octo:brainstorm`, a mode selector appears before the session starts. Select **Team** to activate multi-LLM brainstorming.

**Solo mode:**
- Structured exploration using four breakthrough techniques: Pattern Spotting, Paradox Hunting, Naming the Unnamed, Contrast Creation
- Guided questioning — one question at a time
- Challenges generic claims until insights become specific
- Collaboratively names discovered concepts
- Exports session with breakthroughs summary

**Team mode:**
- Dispatches parallel queries to available providers:
  - 🔴 Codex CLI — Technical feasibility and implementation angles
- 🧭 Antigravity CLI — Lateral thinking and ecosystem connections
  - 🔵 Claude — Synthesis, pattern naming, and moderation
- Provider-attributed results (for example 🔴 🟡 🧭 🔵)
- Cross-perspective synthesis: convergence, divergence, and strongest ideas
- Interactive challenge and building on the best ideas
- Multi-perspective breakthroughs export

**Visual indicator (Team mode):**
```
🐙 CLAUDE OCTOPUS ACTIVATED — Multi-AI Brainstorm
🔴 Codex CLI — Technical feasibility and implementation angles
🧭 Antigravity CLI — Lateral thinking and ecosystem connections
🔵 Claude — Synthesis, pattern naming, and moderation
```

---

### `/octo:debate`

Council preset (`AI Debate Hub`) — structured debates between Claude and available external providers such as Codex, Antigravity, OpenCode, and OpenRouter. For general multi-model panels with personas, budget caps, and veto gates, prefer `/octo:council`.

**Usage:**
```
/octo:debate Redis vs Memcached for caching
/octo:debate -r 3 Should we use GraphQL or REST
/octo:debate -d adversarial Review auth.ts security
```

**Options:**

| Flag | Description |
|------|-------------|
| `-r N`, `--rounds N` | Number of debate rounds (default: 2) |
| `-d STYLE`, `--debate-style STYLE` | `quick`, `thorough`, `adversarial`, `collaborative` |
| `--mode MODE` | `cross-critique` or `blinded`. In blinded mode, the moderator saves a nonblank independent analysis for every round before reading advisor responses. |

**What it does:**
- Claude, Antigravity CLI, and Codex CLI debate the topic
- Claude acts as both participant and moderator
- Anti-sycophancy gate prevents consensus from forming too easily
- Requests one elaboration for a low-scoring answer. A passing elaboration replaces the original reply.
- Uses accepted replies in final synthesis in both modes and in moderator analysis in cross-critique mode.
  Blinded analysis uses the notes saved before advisors respond.
- Reports incomplete rounds when fewer than two providers have accepted answers
- Produces synthesis with concrete recommendation

**Natural language triggers:**
- `octo debate X vs Y`
- `run a debate about Z`
- `I want agy and codex to review X`

---

### `/octo:council`

Persona-based multi-LLM council for advice, decision support, planning, and gated implementation.

**Usage:**
```
/octo:council --depth quick --goal advice "Should we use Redis here?"
/octo:council --goal decision --domain architecture "Should this service stay monolithic?"
/octo:council --goal implement --implement plan-only "Refactor the auth flow"
/octo:council --dry-run --members 7 --persona finance-analyst "Review this pricing strategy"
```

**Options:**

| Flag | Description |
|------|-------------|
| `--goal advice\|decision\|plan\|implement\|review` | Council outcome |
| `--domain auto\|architecture\|product\|security\|business\|research\|docs` | Persona recommendation domain |
| `--style balanced\|adversarial\|implementation\|executive\|red-team` | Council discussion style |
| `--depth quick\|standard\|deep` | Member count, rounds, and default budget |
| `--members auto\|3\|5\|7` | Explicit council size; overrides depth member preset |
| `--persona <name>[,<name>]` | Pin specific personas into the roster |
| `--implement never\|after-approval\|plan-only` | Implementation gate behavior |
| `--worktree auto\|on\|off` | Worktree preference for later implementation handoff |
| `--benchmark auto\|on\|off` | BullshitBench snapshot routing signal |
| `--providers auto\|claude,codex,agy,opencode,openrouter` | Provider allowlist |
| `--max-cost <usd>` | Hard USD cost cap |
| `--simulate` | Explicit single-model simulation mode; never used implicitly |
| `--single-model` | Alias for `--simulate` |
| `--research-first` | Gather local/current research evidence before provider fanout |
| `--corpus-mode off\|append\|require` | Whether findings, synthesis, and plans must be retained in a project corpus |
| `--dry-run` | Preview roster, providers, quorum, and cost without provider fanout |
| `--json` | Print `summary.json` to stdout |
| `--output-dir <path>` | Relocate council artifacts |

**What it does:**
- Runs through the real Octopus runner by default; single-model simulation must be explicit and is recorded in `summary.json`
- Selects a persona roster from the existing Octopus persona library
- Scores seats with role fit, availability, provider diversity, cost, preference, and BullshitBench signal
- Enforces provider diversity for standard/deep runs when another provider organization is available
- Writes `research.md` before fanout when `--research-first` is set, injects it into council prompts, and records the artifact in `summary.json`
- Writes a durable corpus entry when `--corpus-mode append|require` has a detected corpus workspace
- Estimates cost before dispatch and before each additional phase, aborting before the next phase would exceed `--max-cost`
- Runs independent advice, cross-critique, and deep-mode revision artifacts
- Writes `config.json`, `responses/`, `critiques/`, `revisions/`, `synthesis.md`, and `summary.json`
- Detects role-gated `VETO: critical` and structured critical-risk artifact declarations before implementation
- Requires explicit Gate A/B approval before any implementation handoff

**Natural language triggers:**
- `octo council this architecture decision`
- `ask a council whether we should build or buy`
- `get a panel recommendation and implementation plan`

---

### `/octo:prd`

Write an AI-optimized PRD using multi-AI orchestration and 100-point scoring framework.

**Usage:**
```
/octo:prd user authentication system
/octo:prd real-time notifications feature
```

**What it does:**
1. Clarification phase — target users, core problem, success criteria, constraints
2. Runs research with available Codex and Antigravity CLIs in temporary workspaces.
   Antigravity research requires CLI 1.1.12 or later. If neither seat returns
   evidence, the command falls back to at most two web searches.
3. Generates structured PRD with sequential phases, explicit non-goals, FR codes, P0/P1/P2 priorities
4. Scores against 100-point AI-optimization framework
5. Saves to file

---

### `/octo:prd-score`

Score an existing PRD against the 100-point AI-optimization framework.

**Usage:**
```
/octo:prd-score path/to/PRD.md
```

**Scoring categories:**

| Category | Points | What it measures |
|----------|--------|-----------------|
| AI-Specific Optimization | 25 | Sequential phases, explicit non-goals, structured format |
| Traditional PRD Core | 25 | Problem statement, goals, personas, technical specs |
| Implementation Clarity | 30 | Functional requirements, NFRs, architecture |
| Completeness | 20 | Edge cases, error handling, success metrics |

---

### `/octo:spec`

NLSpec authoring — structured specification from multi-AI research.

**Usage:**
```
/octo:spec user authentication system
/octo:spec real-time chat with presence indicators
```

**What it does:**
- Question-first approach to understand scope
- Multi-AI research (Claude + Antigravity + Codex) on the domain
- Generates structured NLSpec: behaviors, actors, constraints, acceptance criteria
- Completeness validation with scoring
- Gives a fresh reader the draft to flag missing references, unclear requirements, or first-step questions
- Saves specification file for downstream workflows (e.g., `/octo:factory`)

Spec shows the readiness of Codex and Antigravity. If the readiness check fails
or neither provider is ready, Spec stops before recording the phase, preparing
feature files, or starting research. Run `/octo:setup` before retrying.

Spec also stops before feature preparation or provider research if it cannot
load workflow state or record its phase. Fix the reported state error and
retry Spec.

**When to use:** Starting a new project from scratch, defining requirements before implementation, creating a specification for handoff.

---

## Code Quality & Review

### `/octo:review`

Enhanced multi-LLM review with comprehensive quality assessment and PR comment posting.

**Use Claude-native `/review` for ordinary review requests.** Use `/octo:review` when you want multiple model opinions, provider diversity, or stricter escalation.

**Usage:**
```
/octo:review auth.ts
/octo:review src/components/
/octo:review                    # Review recent changes
```

**What it does:**
- Comprehensive code quality analysis
- Security vulnerability detection
- Architecture review and best practices enforcement
- **Auto-posts findings as PR comment** when an open PR exists on the current branch (v8.44.0+) — asks first in standalone mode, auto-posts during automated workflows

---

### `/octo:staged-review`

Equivalent to `review --staged`: two-stage review pipeline validating spec compliance first, then code quality. Use `/octo:review` as the flagship review entry point.

**Usage:**
```
/octo:staged-review
/octo:staged-review src/auth/
```

**Stages:**
1. **Stage 1 — Spec Compliance**: Validates against intent contract (resolved plan directory's `session-intent.md`; see `/octo:plan`)
2. **Gate check**: Stage 1 must pass before Stage 2 runs
3. **Stage 2 — Code Quality**: Stub detection and quality review
4. **Combined report**: Unified verdict with PR comment posting when applicable

Stage 1 checks that the saved intent contract is readable. Both
`Success Criteria` and `Boundaries` need text beyond empty list markers.
Write concrete success criteria and state explicitly when there are no
boundaries. Use the code review skill for a code-quality review alone.

Staged Review saves the admitted diff in a private directory and verifies it
before Stage 2 gives the same snapshot to the local reviewer and each available
external reviewer. An external review stays incomplete if the input exceeds
the provider's prompt limit or the provider fails to return an answer. If you
stage more changes, run Staged Review again.

At snapshot admission, commit scope resolves HEAD once and compares that
commit with its first parent, or with the empty tree if it is a root commit.
Later changes to HEAD leave the admitted snapshot intact.

Working-tree scope uses Git's active index, including an alternate index set
with `GIT_INDEX_FILE`. If Git cannot list a selected path, the review stops
before admitting the snapshot. If the selected scope contains paths marked
`skip-worktree` or `assume-unchanged`, the review stops. Preserve local edits
first. If you use sparse checkout, bring the selected paths into the working
tree. Clear any remaining flags in the same active index as the review, then
retry. Use the command that matches the flag on each affected path.

Working-tree review also stops when a submodule in the selected scope has
uncommitted changes. Review those changes inside the submodule. An explicit
path limits the check to the paths in scope.

```bash
git update-index --no-skip-worktree -- path/to/file
git update-index --no-assume-unchanged -- path/to/file
```

**When to use:** After completing a feature with a defined spec, before merging. More thorough than `/octo:review`.

---

### `/octo:security`

Enhanced multi-LLM or adversarial security audit with OWASP compliance and vulnerability detection.

**Use Claude-native `/security-review` for ordinary security review requests.** Use `/octo:security` when you want escalated OWASP analysis, provider diversity, or adversarial validation.

**Usage:**
```
/octo:security auth.ts
/octo:security src/api/
```

**What it does:**
- OWASP Top 10 vulnerability scanning
- Authentication and authorization review
- Input validation and injection checks
- Red team analysis (adversarial testing)

---

### Deep supply-chain review

Run the `octopus-security-audit` skill in Deep mode to check local Claude Code
and Codex installations. It lists plugin and marketplace metadata paths and
flags skill files whose contents match `exec`, `eval`, or `bash -c` patterns.
Review custom skill directories and linked skills separately.

---

### `/octo:debug`

Systematic debugging with methodical root cause investigation.

**Usage:**
```
/octo:debug failing test in auth.spec.ts
/octo:debug TypeError in payment processor
```

**What it does:**
1. **Investigate** — Gather evidence, reproduce the issue
2. **Analyze** — Root cause identification
3. **Hypothesize** — Form and rank theories
4. **Implement** — Fix with verification

---

### `/octo:tdd`

Test-driven development with red-green-refactor discipline.

**Usage:**
```
/octo:tdd implement user registration
/octo:tdd add password validation
```

**What it does:**
- **Red**: Write failing test first
- **Green**: Minimal code to make it pass
- **Refactor**: Improve while keeping tests green

---

## Parallel & Orchestration

### `/octo:parallel`

Team of Teams — decompose compound tasks across independent Claude instances.

**Usage:**
```
/octo:parallel build a full authentication system with OAuth, RBAC, and audit logging
/octo:parallel create CI/CD pipeline with testing, linting, and deployment stages
```

In Codex, invoke the installed `$flow-parallel` skill for the same workflow.

**What it does:**
- Validates the Work Breakdown Structure before launching workers. Parallel stops
  when the plan is missing, unreadable, or invalid, or when a work package lacks
  its instructions or launch script. A malformed dependency list stops the
  workflow before it sends the plan to an outside reviewer. Parallel uses the
  package IDs in the saved plan to check launch files and summarize results.
- Parallel starts workers with a 12-second stagger and checks launcher exit
  status after starting the wave. If it detects a failure, it cancels any active
  siblings, keeps their logs and output, and stops before starting dependent work.
  Inspect the retained evidence before retrying.
- Stops before dispatch when packages without an ordering dependency claim
  overlapping output paths. Give the packages distinct outputs or declare a
  dependency to order dispatch. New package branches start at the saved base
  commit. A retry can reuse the package's worktree or branch and retain earlier
  package commits. Dependent workers receive the first 4,000 bytes of each
  dependency's `output.md` as text. Include essential context in the dependent
  package's instructions and reconcile overlapping file changes by hand.
- Each work package runs as a separate `claude -p` process with its own git worktree (v8.44.0+)
- Worktrees with uncommitted changes or ignored files are retained. The
  worker's `agent.log` records the path and why cleanup kept it.
- Each worker explicitly loads the Octopus plugin, including workers started
  from Codex. If Parallel cannot verify the plugin directory, it marks the
  package failed before creating its worktree.
- Parallel execution with staggered launch
- Agents tracked in registry with PR lifecycle management (v8.44.0+)
- Reaction engine auto-handles CI failures and review comments (v8.45.0+)
- Aggregates results into unified output

**When to use:** Compound tasks with 3+ independent components where parallel execution and full plugin capabilities per component are needed.

---

### `/octo:factory`

Dark Factory Mode — spec-in, software-out autonomous pipeline.

**Usage:**
```
/octo:factory --spec path/to/spec.nlspec
```

**What it does:**
1. Asks 3 clarifying questions: spec path, satisfaction target, cost confirmation
2. Parses the NLSpec file
3. Generates test scenarios with available providers
4. Runs the full embrace workflow
5. Evaluates against holdout test suite with available-provider blind review
6. Scores against satisfaction target
7. Repeats if target not met (up to configured limit)
8. Produces final delivery report

The Factory command and skill ask for explicit cost approval before provider
dispatch. Choose the non-interactive approval option to run with `--ci`.

Each Factory invocation writes its evidence to a separate run directory.
The command and skill show the report and scores from that invocation. Factory
stops before parsing the spec if it cannot create the directory. It records
startup evidence before scoring and stops if it cannot write that evidence.
The maturity check, scoring, scenario generation and implementation use the
saved specification.
Edits to the original file take effect on the next run.
Factory stops before contacting providers if the saved specification contains
reserved dispatch markers.
When the CLI prompts for cost approval, it does so before the first provider
request. Declining stops the run before specification scoring. Factory skips
the prompt when stdin is not a terminal or when you pass `--ci`.
Scenario generation sends the complete saved specification to each provider
that can fit its prompt. If no provider can generate scenarios, Factory stops
before implementation. It also stops before splitting the scenarios if the
saved list is missing or differs from what generation returned.
Satisfaction scoring requires the complete saved specification, including on
retries. It stops if the specification is missing, unreadable, blank or contains
reserved dispatch markers. It skips evaluators that cannot fit the full prompt
and stops if none can score it.
Specification quality scoring sends the complete saved spec to the evaluator.
Factory skips an evaluator whose context budget cannot fit the full prompt.
Scoring requires a successful evaluator and one score from 0 to 1 for each of
the 12 specification dimensions. Factory rejects incomplete or invalid
scorecards and stops if it cannot save a valid scorecard.

Factory requires at least two structured scenarios with usable bodies before
implementation, including an independent holdout. Factory rounds the configured
holdout ratio and keeps at least one scenario in each group. A holdout ratio of
95% on five scenarios holds out four. The Factory report records the requested
ratio. The scenario files record the resulting counts. Use headings such as
`### Scenario 1: example`. Factory stops before writing either scenario split
or starting implementation if a heading lacks a valid numeric ID. A scenario
heading starts at the beginning of a line with exactly three hashes and one
space before `Scenario`. Factory also rejects level-two scenario headings.
Factory skips scenario generator responses that exceed the output cap.
It stops before implementation if no provider returns a complete scenario list.
Before splitting, Factory checks that the saved scenario list matches the
generated scenarios. It stops before implementation if that list is missing or
has changed. The initial Embrace prompt includes the complete saved
specification and the full visible scenario split. Before implementation,
Factory checks that both saved splits match what the splitter produced. It
stops if either split is missing or changed, or if the visible split exceeds
8,000 characters. Repeated generated cases stop the run before implementation.
Factory keeps the original scenarios in `scenarios-all.md` so you can inspect
them and rerun with distinct cases. Factory retries after a `FAIL`
verdict on the weighted satisfaction score, within the configured retry limit.
The retry limit is a non-negative decimal integer. Factory rejects values above
`9007199254740991` before scoring so the saved limit and the retry loop agree.
The retry passes the complete specification and an excerpt from the holdout
results into Embrace. For both runs, the YAML runtime builds implementation
requests from up to 8,000 bytes of the preceding Define output. Octopus checks
each prepared provider prompt against its context budget and skips that dispatch
if the prompt is too large.
Failed providers cannot supply scenario evidence. Implementation, evaluation,
and evidence-write failures stop the run. Holdouts with multiple scenarios
require one verdict per scenario. Factory checks the saved holdout against
the original split before each evaluation, including after remediation.
Factory assigns each verdict to the nearest preceding `### Scenario N` reply
heading that starts at the beginning of its line. The match ignores letter case.
When a reply includes verdicts, coverage validation fails if a line starts
with `### Scenario` and lacks a valid numeric ID. Indented headings and
level-two headings such as `## Notes` or `## Scenario 99` leave the previous
attribution in place. In a single-scenario holdout, a
verdict with no preceding scenario heading is assigned to the only scenario.
Duplicate verdicts or verdicts attributed to unexpected IDs stop scoring.
If the dispatcher caps an evaluator reply, Factory discards it and tries the
next evaluator. If all evaluators fail, Factory publishes no new holdout
result or score.
After the evaluator returns, Factory checks that the saved holdout still
matches the evaluated copy. A mismatch stops the run before fallback or
publication. Factory averages the validated verdicts
before weighing the holdout score. Any evaluator summary must agree with that
average within the rounding tolerance. Scenario text can quote the
empty-holdout diagnostic. A single-scenario holdout can
also use a score from 0 to 1. Final scoring preserves that validated value,
including zero.

Factory rejects saved specifications that contain NUL bytes before contacting
a provider. The maturity check uses the saved specification from the current
run. Factory checks that copy before quality scoring, scenario
generation, and the first implementation. If the saved copy is missing or
its contents changed, Factory stops before starting the next phase. The same
check before a retry keeps the previous attempt's evidence available for inspection.
Factory also rechecks the saved specification after implementation or
remediation before dispatching the holdout tests. After each holdout evaluator
returns, Factory checks the saved specification against the original snapshot.
A missing or changed copy stops fallback and publication of that attempt's
result. Any archived evidence from a prior attempt remains available.
Satisfaction scoring checks the saved copy again and grades the bytes it
verified. A change during satisfaction evaluation stops scoring before fallback.
Before writing the report, Factory checks the saved specification again. If it
changed after scoring, Factory keeps the score and holdout evidence and leaves
the run incomplete.

Satisfaction scoring requires one value from 0 to 1 for each dimension. Failed or
empty evaluator calls try the existing fallback. Truncated responses and missing,
duplicate or malformed dimension scores stop the run before it saves a score.
Factory compares the recorded weighted score with the target before assigning a
verdict. A remediation retry invalidates the previous attempt's score before
changing or re-evaluating source.
Factory keeps the previous holdout response in `holdout-results-before-retry-N.md`.
Factory writes the current `holdout-results.md` only after it validates the
evaluation's score and any scenario verdicts. A rejected evaluation is saved in
`holdout-rejected.md` for diagnosis.
If the previous holdout response is missing, unreadable, blank, or cannot be
archived, Factory stops before dispatching a retry and preserves the previous
attempt's score.

Factory checks the saved scorecard against the current run's target, holdout
score, composite score, and verdict. The weighted breakdown must also agree
with the composite score. Before writing the final report, Factory requires
a valid scorecard and the current session record. If recording completion
fails after the report is saved, the report stays in the run folder.

The final report also requires the saved holdout scenarios to match the
scenarios used for evaluation. A missing or changed file leaves the run
incomplete and its existing evidence available for inspection.

**Cost:** ~20–30 agent calls (~$0.50–2.00). Requires confirmation before starting.

**Requires:** A spec file (create one with `/octo:spec`). Works in Claude-only mode if external providers unavailable.

---

### `/octo:multi`

Council preset that forces multi-provider parallel execution for any task (manual override mode). Prefer `/octo:council` for structured multi-model panels.

**Usage:**
```
/octo:multi analyze the security of this authentication flow
/octo:multi review these architectural trade-offs
```

**What it does:**
- Asks for intent and cost confirmation before proceeding
- Runs the task in parallel across Claude plus available external providers
- Synthesizes perspectives into a unified response

**Cost:** May use external API credits or provider subscriptions. Confirms before running.

**When to use:** High-stakes decisions, cross-checking important work, comparing model perspectives. For most tasks, the router (`/octo:auto` or `octo ...`) or specific workflow commands are better.

---

### `/octo:loop`

Iterative execution with conditions until goals are met.

**Usage:**
```
/octo:loop "run tests and fix issues" --max 5
/octo:loop "optimize performance until < 100ms"
/octo:loop "keep improving until all lint errors are resolved"
```

**What it does:**
- Executes a task iteratively
- Checks exit condition after each iteration
- Stops when condition is met or max iterations reached
- Reports progress and final outcome

---

### `/octo:quick`

Quick execution mode — ad-hoc tasks without full workflow overhead.

**Usage:**
```
/octo:quick fix typo in README
/octo:quick update Next.js to v15
/octo:quick remove console.log statements
/octo:quick add error handling to login function
```

**What it does:**
1. Directly implements the change
2. Creates an atomic commit
3. Records the decision and estimated execution time
4. Generates a summary

If a state write fails, Quick Mode preserves the task commit and stops before
writing the summary. Fix the error and resume at the failed write with the
same commit SHA.

**Skips:** Research, planning, multi-AI validation.

**Cost:** Claude only — no external provider costs.

**When to escalate:** If the task becomes complex, use `/octo:discover` for research or `/octo:embrace` for full workflow.

---

## Content & Docs

### `/octo:docs`

Document delivery with export to PPTX, DOCX, and PDF formats.

**Usage:**
```
/octo:docs create API documentation
/octo:docs export report.md to PPTX
/octo:docs write architecture guide as DOCX
```

**Supported formats:**
- DOCX (Word)
- PPTX (PowerPoint)
- PDF

---

### `/octo:deck`

Slide deck generator from briefs, research, or topic descriptions.

**Usage:**
```
/octo:deck investor pitch for AI-powered logistics startup
/octo:deck quarterly business review for engineering leadership
/octo:deck technical deep-dive on our microservices migration
```

**Pipeline:**
1. **Brief** — Clarify audience, slide count, and tone
2. **Research** — Optional context gathering (or bring your own content)
3. **Outline** — Slide-by-slide structure for your approval
4. **PPTX** — Rendered PowerPoint file

Add `--red-team` for a stakeholder objection pass before outline approval.
The readiness check uses your confirmed deck question and allowed provider
list. Advisor calls require your consent.

**Tip:** Run `/octo:discover [topic]` first for research-heavy presentations, then pipe the output to `/octo:deck`.

---

### `/octo:pipeline`

Content analysis pipeline — extract patterns and anatomy guides from URLs.

**Usage:**
```
/octo:pipeline https://example.com/great-article
/octo:pipeline https://url1.com https://url2.com https://url3.com
```

**What it does:**
1. Fetches and validates content from URLs
2. Deconstructs patterns: structure, psychology, mechanics
3. Synthesizes findings into a reusable anatomy guide
4. Generates interview questions and saves them in the session as
   `content-interview-{timestamp}.md`

---

### `/octo:meta-prompt`

Generate optimized prompts using proven meta-prompting techniques.

**Usage:**
```
/octo:meta-prompt
/octo:meta-prompt create a code review checklist
/octo:meta-prompt design a user onboarding flow
```

**What it does:**
- Applies Task Decomposition for complex tasks
- Assigns Specialized Experts for each subtask
- Builds in Iterative Verification steps
- Enforces No Guessing (explicit uncertainty disclaimers)
- Generates a structured prompt with role definition, phases, expert assignments, verification checkpoints, and output format

---

### `/octo:extract`

Design system & product reverse-engineering — extract tokens, components, architecture, and PRDs from codebases or live products.

**Usage:**
```
/octo:extract src/components/
/octo:extract https://example.com
/octo:extract design-system.pdf
```

**What it extracts:**
- Design tokens (colors, typography, spacing, shadows)
- Component inventory and API patterns
- Architecture patterns and data flows
- PRD-style feature documentation

**Supports:** Codebase directories, live URLs (via browser), PDF files (with page selection for large PDFs).

---

### `/octo:design-ui-ux`

Full UI/UX design workflow with BM25 design intelligence and optional Figma integration.

**Usage:**
```
/octo:design-ui-ux design a dashboard for analytics
/octo:design-ui-ux pick colors for a fintech app
/octo:design-ui-ux create component specs for the checkout flow
/octo:design-ui-ux review this Figma and create dev specs
```

**Modes:**

| Intent | Mode |
|--------|------|
| "design a [product/screen]" | Full 4-phase Double Diamond design workflow |
| "pick colors for X" | Quick BM25 palette search |
| "review this Figma" | Figma context pull + spec generation |
| "create component specs" | Focused component spec generation |

**Tools used:**
- 🔍 BM25 Design Intelligence — Style, palette, typography, and UX pattern databases
- 🔵 Claude (ui-ux-designer persona) — Design synthesis and specification
- 🎨 Figma MCP — Design context when a Figma URL is provided
- 🧩 shadcn MCP — Component suggestions when available

**Design Shotgun** starts variant dispatch when at least three distinct
provider routes are ready, permitted by the allowlist, and able to receive the
approved brief in isolation. Each displayed variant is credited to the route
that returned it. The comparison board appears when at least two usable
variants return. If only one returns, use that direction. If no usable
variants return or fewer than three routes qualify, develop one direction
from the design research.

**Multi-LLM design critique**: Between Define and Develop, the host and any
available external reviewers allowed by the current provider allowlist review
the proposed design. If no external reviewer is eligible, the host can do the
review alone. Address the findings before generating tokens or components.

---

## Monitoring & Scheduling

### `/octo:sentinel`

GitHub-aware work monitor — triages issues, PRs, and CI failures.

**Usage:**
```
/octo:sentinel              # One-time triage scan
/octo:sentinel --watch      # Continuous monitoring
```

**What it monitors:**

| Source | Filter | Action |
|--------|--------|--------|
| Issues | `octopus` label | Classifies by task type → workflow recommendation |
| PRs | Review requested | Recommends `/octo:review` |
| CI runs | Failed status | Recommends `/octo:debug` |

**What it does:**
- Reads GitHub state (issues, PRs, CI runs)
- Classifies and recommends workflows
- Writes findings to `.octo/sentinel/triage-log.md`
- Fires the reaction engine after triage (v8.45.0+) — auto-forwards CI failures and review comments to agents
- **Never** auto-executes any workflow

**Requirements:**
- `OCTOPUS_SENTINEL_ENABLED=true` must be set
- `gh` CLI installed and authenticated

---

### `/octo:schedule`

Manage scheduled workflow jobs — add, list, enable, disable, remove, view logs.

**Usage:**
```
/octo:schedule                          # Dashboard — show all jobs
/octo:schedule add a daily security scan at 9am
/octo:schedule enable <job-id>
/octo:schedule disable <job-id>
/octo:schedule remove <job-id>
/octo:schedule logs [job-id]
```

**Natural language:** Describe what you want scheduled in plain English. The guided wizard collects schedule, workflow, and budget.

**What you get:**
- Job dashboard with status, last run, next run, daily spend
- Budget gates — jobs stop when daily spend limit is reached
- Kill switches — emergency stop per-job or all-jobs

---

### `/octo:scheduler`

Manage the Claude Octopus scheduled workflow runner daemon.

**Usage:**
```
/octo:scheduler             # Show status (default)
/octo:scheduler start       # Start the daemon
/octo:scheduler stop        # Stop the daemon
/octo:scheduler emergency-stop  # Kill all jobs immediately
```

**What it shows on status:**
- Whether the daemon is running and for how long
- Number of active jobs
- Current daily spend
- Kill switch status

**Note:** Add jobs with `/octo:schedule`, not this command. This command manages the daemon process only.

---

## Safety (`guard` family)

`/octo:careful`, `/octo:freeze`, and `/octo:unfreeze` are grouped under `/octo:guard`.

### `/octo:careful`

Activate destructive command warnings for the current session.

**Usage:**
```
/octo:careful
```

**What it does:**
- Adds a PreToolUse safety net on Bash commands
- Warns before destructive commands, requiring confirmation
- Session-scoped — resets when the session ends

**Detected patterns:**

| Pattern | Example |
|---------|---------|
| Recursive delete | `rm -rf` (except safe targets: node_modules, dist, .next, build, coverage) |
| Database drop | `DROP TABLE`, `DROP DATABASE`, `TRUNCATE` |
| Force push | `git push --force`, `git push -f` |
| Hard reset | `git reset --hard` |
| Discard changes | `git checkout .`, `git restore .` |
| Container/cluster | `kubectl delete`, `docker rm -f`, `docker system prune` |

**Kill switch:** Careful mode asks for confirmation before the destructive commands above. Set `OCTO_CAREFUL_MODE=off` to disable these checks.

**Deactivation:** Automatic at session end, or remove the state file manually.

---

### `/octo:freeze`

Restrict Edit and Write operations to a specific directory boundary.

**Usage:**
```
/octo:freeze src/auth
/octo:freeze ./packages/core
/octo:freeze /absolute/path/to/module
```

**What it does:**
- Blocks Edit/Write to files **outside** the specified directory
- Accepts Codex patches with blank context lines when the edits stay within the boundary
- Read, Bash, Glob, Grep remain unrestricted (investigation is not blocked)
- Session-scoped

**Deactivation:** `/octo:unfreeze`

---

### `/octo:guard`

Activate both careful mode and freeze mode in a single command.

**Usage:**
```
/octo:guard src/auth
/octo:guard ./packages/core
```

**What it does:**
- Enables destructive command warnings (same as `/octo:careful`)
- Enables edit boundary enforcement (same as `/octo:freeze <dir>`)

**Recommended** for focused work in sensitive codebases.

**Deactivation:** `/octo:unfreeze` removes the edit boundary; careful mode remains active until session end.

---

### `/octo:unfreeze`

Remove the edit boundary set by `/octo:freeze` or `/octo:guard`.

**Usage:**
```
/octo:unfreeze
```

**What it does:**
- Removes directory restriction on Edit/Write operations
- Does **not** deactivate careful mode (destructive command warnings stay active if enabled)

---

## Session & Insights

### Session Auto-Titling (v9.21.0+, CC v2.1.94+)

When you invoke any `/octo:` command, the session is automatically titled "Octopus: /octo:review" (etc.) for easier identification in `/resume`. Only the first `/octo:` command per session sets the title — subsequent commands don't overwrite. If you `/rename` the session, auto-titling is suppressed. Disable with `OCTOPUS_AUTO_TITLE=false`.

---

### `/octo:usage`

Show recorded provider, skill, and MCP usage with estimated costs. Pass `--view costs` for the cost-focused view (replaces the retired `costs` command).

**Usage:**
```
/octo:usage
/octo:usage --view costs
/octo:usage --view costs --format json
```

**What it shows:**
- Per-provider token usage and estimated cost
- Per-skill and per-MCP-server attribution
- Per-workflow cost breakdown (`--view costs`)
- Totals across the selected workspace's recorded usage

The helper reads `usage/*.jsonl` and saved `results/**/summary.json` artifacts
under `~/.claude-octopus`, or the workspace selected by `OCTOPUS_WORKSPACE`.
Costs are usage-based estimates, not verified billing or a forecast for a
proposed run.

---

### `octopus agent-summary`

Show the current run's provider status table from `~/.claude-octopus/runs/<run-id>/agents.jsonl`.

**Usage:**
```
octopus agent-summary
octopus summary
```

**What it shows:**
- Provider/agent name, one row per seat: a provider with several seats in a run, such as probe perspectives, gets a row for each
- Status: `ok`, `degraded`, `failed`, `timeout`, or `cancelled`
- Output token count and duration
- Failure or degradation reason, including oversize prompt handling
- Whether synthesis will continue or abort when `OCTOPUS_REQUIRE_ALL=true`

Multi-provider commands call this automatically before synthesis when a run ledger is available.

---

### Parallel dispatch output claim recovery

Parallel dispatch normally uses Python-backed output claims that can detect
exited owners. When Python locking is unavailable or the caller already owns
descriptor 7, the executor warns that it is using a shell claim. An interrupted
shell claim stays reserved because the fallback cannot prove its owner exited.
Before recovering it, stop the owning invocation and verify all its workers and
provider processes have exited. Inspect the exact claim directory named in the
warning and confirm its `owner` file contains only `fallback`. Remove that one
`owner` file, then remove its now-empty claim directory with `rmdir`. Preserve
the result file; a newly admitted retry clears stale output itself. Never remove
claims belonging to a live or unknown owner, or use a wildcard to clear claims.
If interruption left that exact directory empty with no `owner` file, remove
only the empty directory with `rmdir`, after the same process-exit checks.
Normal Python-backed cleanup retires the complete claim atomically. If retiring
it fails, its owner record and owner lock remain available for a later retry.
A Python-backed owner record also names the seat dispatched for its result file
and any stale seats inherited from exited owners, each with the run and the
result path spelling that dispatched it. Reclaiming the claim cancels those
seats' `running` status in that run, so a task ID that maps to the same result
file is not blocked by an exited owner's seat, and another run sharing the
results directory keeps its own seats. A reclaim interrupted before that
cancellation passes the seats on to the next owner.
If the task already has a durable execution contract in the same run, use a new
task ID for the next attempt. Reusing that seat reports
`contract-seat-unavailable` and preserves its saved result and completion marker.
A concurrent dispatch of the same task ID with another agent reports the same
reason while the first dispatcher is still admitting the seat.

---

### `octopus status --run` and `octopus explain --run`

Inspect a completed, interrupted, or degraded v10 run without rerunning a
provider or probing authentication.

```bash
octopus status --run RUN_ID --json
octopus status --run latest
octopus explain --run RUN_ID
```

Each run writes `~/.claude-octopus/runs/<run-id>/run.json` atomically and updates
`runs/latest` only after the complete snapshot exists. The manifest contains
requested and resolved provider/model/effort, source and worktree attribution,
process cleanup, timing and token metrics, artifact paths, the full seat
transition timeline, terminal reasons, contribution counts, and phase rollups.
Unknown or corrupt runs return nonzero. These commands are artifact-only: they
do not invoke provider CLIs, authentication checks, or repair actions.

---

### `/octo:retro`

Generate data-driven engineering retrospectives from git history.

**Usage:**
```
/octo:retro              # Last 7 days (default)
/octo:retro 24h          # Last 24 hours
/octo:retro 14d          # Last 14 days
/octo:retro 30d          # Last 30 days
```

**What it does:**
- Mines git history for commit patterns, contributor breakdown, and hotspots
- Identifies AI-assisted commits vs manual commits
- Surfaces session analysis and trends
- Generates a structured retrospective report

---

### `/octo:history`

Query past workflow results from the persistent run store.

**Usage:**
```
/octo:history                    # Last 10 runs
/octo:history 20                 # Last 20 runs
/octo:history discover           # Filter by workflow type
/octo:history 7d                 # Filter by time window
```

**What it shows:**
- Workflow type, timestamp, duration, and provider usage
- Filterable by workflow name, time window, or count
- Requires at least one previous multi-AI workflow run to populate the store

**Data source:** `~/.claude-octopus/runs/run-log.jsonl`

---

### `/octo:resume`

Recover a repository feature or continue a Claude agent by ID.

**Usage**
```
/octo:resume
/octo:resume specs/001-export/spec.md
/octo:resume <agent-id> "fix the failing test in auth.ts"
```

Resume looks for saved project state at the checkout root, including when you
start in a subdirectory. Supply a feature directory or its saved spec path when
the checkout contains multiple features. Resume uses the saved plan for
implementation when available. It preserves an optional follow-up prompt.
The session handoff lists up to five hyphen bullets in file order from sections
with unindented level-two headings. It recognizes `Pending`, `Tasks`, or
`Remaining` at the start of the heading text when the name is followed by a
space, a tab, or the end of the line. Checked tasks and bullets under nested
headings count toward the limit. When restoring saved project state, Resume
separately displays recent entries from the `## History` section.

To continue an explicit Claude agent ID, use a host with Agent Teams and
`SendMessage`, and select `--timeout 0` for native continuation. Check
`/octo:sentinel` or `~/.claude-octopus/results/` to find an agent ID.

---

### `/octo:discipline`

Toggle discipline mode — automatic verification, brainstorming, and review gates.

**Usage:**
```
/octo:discipline on       # Enable auto-invoke discipline checks
/octo:discipline off      # Disable (manual invoke only)
/octo:discipline status   # Show current state
```

**Gates (when enabled):**

| Gate | Trigger | What it does |
|------|---------|-------------|
| Brainstorm | Before writing any code | Ensures approach has been discussed/planned |
| Verification | Before claiming "done" or committing | Runs actual verification, requires evidence |
| Review | After completing non-trivial changes | Auto-invokes spec compliance + code quality review |
| Response | When receiving review feedback | Verifies feedback against actual code before implementing |
| Investigation | On any bug, error, or test failure | Root cause investigation before proposing fixes |
| Context | At task start | Detects dev vs knowledge work mode |
| Decision | When comparing options | Structured comparison with criteria and scores |
| Intent | Before creative/writing tasks | Locks in goal and audience first |

**Persists across sessions** via `~/.claude-octopus/config/discipline.conf`.

---

## Project Lifecycle (Skill-Based)

These lifecycle skills are manual-only. Choose the plugin-scoped skill from the
host's slash or skill menu, or let an explicitly started Octopus workflow load
it as a source. Ordinary natural-language prompts do not auto-activate them.

### `Status`

Show where you are in the workflow and what to do next. Status uses the
installed plugin to read `.octo/STATE.md` in the current project. If state
cannot be read, it reports the error before displaying a dashboard.

**Invocation:** Select the skill explicitly; example requests include "show status", "where am I", "what's next", "progress", and "what have I been working on".

**Output:**
- Current phase and position
- Roadmap progress with checkmarks
- Active blockers
- Suggested next action

---

### `Resume`

Pick up where you left off from a previous session.

**Invocation:** Skill-based — triggered by: "resume", "continue", "pick up where I left off", "what was I doing", "restore session"

**Behavior:**
1. Reads the first readable session handoff, including older saved copies
2. Uses the installed project-state helper to read `.octo/STATE.md` when available
3. Loads context using adaptive tier
4. Shows restoration summary and suggests the next action

---

### `Ship`

Package and finalize completed work for delivery.

**Invocation:** Skill-based — triggered by: "ship", "deliver", "finalize", "I'm done", "complete the project"

**Behavior:**
1. Verifies project is ready (all phases complete)
2. Runs Multi-AI security audit with Claude plus available external providers
3. Captures lessons learned and reports zero if there are no saved lesson headings
4. Archives project state
5. Verifies the saved state archive and creates the shipped checkpoint
6. Marks the project state as shipped

Ship audits the committed changes from the common ancestor of the delivery
branch and its target. Fetch full history before auditing diverged branches
from a shallow checkout. Ship checks for sparse checkout, skip-worktree and
assume-unchanged before dispatch and before accepting the report. Preserve any
local edits before clearing those settings.

Ship displays the report it validated for that audit. If the report changes
or cannot be read, rerun the audit before finalizing.

If the state update fails after tagging, preserve the archive and tag. Retry
using the same inputs and the printed `CHECKPOINT_TAG_OBJECT` to update state
without duplicating shipment history.

---

### `Issues`

Track blockers, bugs, and gaps across sessions.

**Invocation:** Skill-based — triggered by: "add issue", "show issues", "track this problem", "what issues do we have"

**Subcommands (via natural language):**
- List all open issues
- Add new issue: `add <description>`
- Resolve: `resolve <id>`
- Show details: `show <id>`

**Issue ID format:** `ISS-YYYYMMDD-NNN`

The skill creates `.octo/ISSUES.md` from the installed template on first use
and preserves an existing ledger. Pass the exact ID from Open Issues to
`resolve` to move that issue into the Resolved table.

**Severity levels:** critical, high, medium, low

---

### `Rollback`

Roll back to a previous checkpoint via git.

**Invocation:** Skill-based — triggered by: "rollback", "revert", "undo", "go back to", "restore checkpoint"

**Usage:** "rollback to checkpoint X", "list checkpoints", "revert last change"

**Safety:**
- Creates a pre-rollback checkpoint automatically
- Preserves LESSONS.md (never rolled back)
- Requires explicit confirmation before destructive action

---

## Visual Indicators

When Claude Octopus activates external CLIs, you'll see visual indicators:

| Indicator | Meaning | Provider |
|-----------|---------|----------|
| 🐙 | Multi-AI mode active | Multiple providers |
| 🔴 | Codex CLI executing | OpenAI (your OPENAI_API_KEY) |
| 🧭 | Antigravity CLI executing | Google Antigravity access |
| 🟣 | Perplexity Sonar search | Your PERPLEXITY_API_KEY |
| 🟢 | Qwen or Copilot executing | Qwen API-key/Coding-Plan auth or GitHub Copilot subscription |
| 🟠 | OpenCode/OpenRouter provider executing | Local/OpenRouter configuration |
| 🌐 | Web research source | WebFetch/WebSearch or configured web provider |
| 🔵 | Claude subagent | Included with Claude Code |

**Rule of thumb:**
- `/octo:*` commands and `octo ...` natural-language requests can activate external providers
- Simple file reads, git commands, shell commands, and small edits stay Claude-only
- `/octo:multi` is the manual override when you want all providers on a task that would normally stay single-model

**Example:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider research mode
🔍 Discover Phase: Researching authentication patterns

Providers:
🔴 Codex CLI - Technical implementation analysis
🧭 Antigravity CLI - Ecosystem and community research
🔵 Claude - Strategic synthesis

Agent run summary
Provider               | Status      | Tokens | Time | Reason
codex                  | ok          |   4200 |  18s | -
agy                    | degraded    |   1800 |  61s | prompt summarized before dispatch
```

---

## Natural Language Triggers

Instead of slash commands, you can use natural language with the `octo` prefix:

| You Say | Equivalent Command |
|---------|--------------------|
| `octo research OAuth patterns` | `/octo:discover OAuth patterns` |
| `octo build user auth` | `/octo:develop user auth` |
| `octo review my code` | `/octo:review` |
| `octo debate X vs Y` | `/octo:debate X vs Y` |
| `octo plan a new feature` | `/octo:plan new feature` |
| `octo spec out the chat system` | `/octo:spec chat system` |
| `run this with all providers: review auth.ts` | `/octo:multi "review auth.ts"` |

**Reliable activators:**
- `octo research ...`, `octo discover ...`, `/octo:discover ...`
- `octo define ...`, `octo scope ...`, `/octo:define ...`
- `octo build ...`, `octo implement ...`, `/octo:develop ...`
- `octo review ...`, `octo validate ...`, `/octo:review ...`
- `/octo:multi ...` or "run this with all providers ..." for forced parallel mode
- `/octo:configure`, `/octo:config`, `/octo:init`, and `/octo:wizard` for setup
- Mistyped explicit `/octo:*` commands show close matches instead of failing silently

**Usually Claude-only:**
- "read `file.ts`", "show git status", "find all routes", "fix this typo"
- factual questions or small edits that do not benefit from multi-provider orchestration

**Why `octo`?** Common words like "research" or "review" may conflict with Claude's built-in behaviors. The `octo` prefix ensures reliable activation.

**Need a quick shortcut?** The most common wrappers are still `/octo:research`, `/octo:review`, and `/octo:security`; they are regular commands, not a separate doc set.

---

## See Also

- **[Documentation Guide](./README.md)** — Pick the right doc quickly
- [CLI tools](#cli-tools-v9190): Direct CLI usage
- **[README](../README.md)** — Main documentation
