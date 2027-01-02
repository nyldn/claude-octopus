# 🐙 Claude Octopus

<p align="center">
  <strong>Don't trust one model. Ship with consensus.</strong><br/>
  English · <a href="i18n/README.zh-CN.md">简体中文</a> · <a href="i18n/README.ja.md">日本語</a> · <a href="i18n/README.ko.md">한국어</a>
</p>

<p align="center">
  <a href="https://github.com/nyldn/claude-octopus/actions/workflows/test.yml"><img src="https://github.com/nyldn/claude-octopus/actions/workflows/test.yml/badge.svg" alt="Tests"></a>
  <img src="https://img.shields.io/badge/Version-12.3.19-blue" alt="Version 12.3.19">
  <img src="https://img.shields.io/badge/Claude_Code-v2.1.346+_required-blueviolet" alt="Requires Claude Code v2.1.346+">
  <img src="https://img.shields.io/badge/License-MIT-green" alt="MIT License">
</p>

Every AI model has blind spots. Claude Octopus supports twelve external provider integrations — Codex, Antigravity CLI, Copilot, Qwen, Ollama, Perplexity, OpenRouter, OrcaRouter, OpenCode, Cursor CLI, Grok, and Kimi Code — alongside the built-in Claude Code host, with consensus gates that flag disagreements before you ship.

**Claude-native first, Octopus for escalation.** Use Claude-native `/init`, `/review`, and `/security-review` for ordinary single-model work. Reach for Octopus (`/octo:*`) when you want 3+ model-family consensus (Claude + Codex + Antigravity + 8+ providers), adversarial PR gates, or structured multi-LLM engineering.

> Independent open-source project (`@nyldn/octopus`) — not affiliated with, endorsed by, or sponsored by Anthropic.
> 🆕 Looking for detailed release history? Read **[What's New](docs/WHATS-NEW.md)** or the full **[CHANGELOG](CHANGELOG.md)**.

![OctoBench Multi-Model Consensus Benchmark](assets/octobench-hero.svg)

*Self-reported, unverified live 24-task blind A/B benchmark (Opus-synthesized from `claude-sonnet-5-5` + `gpt-6.2-sol` + `gemini-4-neon`, dual-judge scored by `gpt-6.3-astra` + `claude-opus-5-5`: 88.1% vs 81.1%, +7.0 pts; offline `--stub` harness also included). See [docs/BENCHMARKS.md](docs/BENCHMARKS.md).*

---

## Quickstart

Install the Claude Code plugin, or install the `octopus` command from GitHub to set up several hosts. Option 2 prints the commands that turn Octopus on in each host; run those too. Run Option 2 again to update.

```bash
# Option 1 — Claude Code plugin marketplace (inside Claude Code: /plugin install octo@nyldn-plugins)
claude plugin marketplace add https://github.com/nyldn/plugins.git && claude plugin install octo@nyldn-plugins

# Option 2 — Cross-host CLI and installer, newest stable version from GitHub (Node 20+ and Git)
npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup
# Preview first without installing: npx "github:nyldn/claude-octopus#semver:*" install --dry-run
```

You need **zero** external providers to start — Claude is built in, and each additional CLI or API key activates automatically once detected.

- **Dormant by default:** Every command and skill uses explicit manual invocation (`/octo:*`). Ordinary prompts never auto-dispatch paid providers unless you opt in to natural language routing (`OCTOPUS_AUTO_ROUTER_MODE=suggest|invoke`) or call `/octo:auto`.
- **Visual Indicators & transparency:** Launches show a 🐙 banner and provider markers (🔴 🧭 🟣 🔵) so you always know which models ran. Flags like `--dry-run`, `--verbose`, and `--quality` keep runs auditable.
- **Native Windows (Node 20+) & POSIX:** Linux, macOS, and native Windows (`bin/octopus.cmd`, Node 20+ `runtime/hooks/guard.mjs`) run natively — see [Using Claude Code from Windows](#using-claude-code-from-windows) for WSL setup and generated wrappers for Octopus script entry points. Verify installation health anytime with `octopus doctor`, `octopus cache-check --json`, or `octopus repair --dry-run`.
- **Lean hook-free starter:** Need zero shell hooks for security-conscious teams or hook-free hosts? Use [`config/starter-hook-free-manifest.json`](config/starter-hook-free-manifest.json) (10 core commands, `"hooks": {}`) or run `octopus install --hook-free --apply` (preview: `npx "github:nyldn/claude-octopus#semver:*" install --hook-free --dry-run`).
- **Runtime compatibility:** Claude Code **v2.1.346+** is the minimum supported runtime; the current plugin tracks 186 Claude Code capability flags through **Claude Code v2.1.354**.

<details>
<summary>Other hosts: Codex CLI, Cursor, Factory AI Droid, OpenCode, and MCP Server</summary>

- **Codex CLI (zero bundled hooks):** `codex plugin marketplace add https://github.com/nyldn/plugins.git && codex plugin add claude-octopus@nyldn-plugins` (invoke via `$skill-doctor`, `$flow-parallel`, etc.).
- **Cursor IDE (hook-free native plugin):** Load `.cursor-plugin/plugin.json` or install from Cursor Marketplace (`/octo-setup`, `/octo-review`, `/octo-council`).
- **Factory AI Droid (hook-free adapter):** `droid plugin marketplace add https://github.com/nyldn/claude-octopus.git && droid plugin install claude-octopus@nyldn-plugins`.
- **OpenCode / Kilo & Rule-File Hosts:** `octopus adapt opencode --user` (also supports Windsurf, Cline, Antigravity, Goose, Kiro, Zed, Amp, Junie, Jules — see [docs/PLUGIN-COMPATIBILITY.md](docs/PLUGIN-COMPATIBILITY.md)).
- **Standalone MCP Server:** Build `mcp-server/` (`npm install && npm run build`) to expose 12 Octopus tools (`octopus_embrace`, `octopus_review`, `octopus_council`, etc.) to any MCP client.

</details>

---

## 3 Flagship Workflows

### 1. `/octo:review` & Turnkey GitHub PR Consensus Gate
Cross-check code and pull requests across Claude, Codex, and Antigravity before merge — catching logic bugs, security gaps, and edge cases any single model misses.

```bash
/octo:review --staged                       # Local multi-model adversarial diff review
```

Drop the turnkey multi-model consensus gate directly into GitHub Actions so PRs require multi-family model agreement before merge — see **[docs/PR-GATE.md](docs/PR-GATE.md)**:

```yaml
# .github/workflows/octo-pr-gate.yml (see docs/PR-GATE.md for full setup)
- name: Multi-Model Consensus PR Gate
  uses: nyldn/claude-octopus/.github/actions/octo-pr-gate@v12.0.0
  with:
    findings-path: "./pr-findings"
    threshold-pct: "75"
```

### 2. `/octo:council` — Multi-LLM Persona Deliberation
Convene a structured 3/5/7-seat panel across independent model families with goal modes (`advice`, `decision`, `plan`, `implement`, `review`), quorum rules, critical-veto gates, and budget ceilings.

```bash
/octo:council --goal decision --style adversarial "Should we split auth into its own service?"
/octo:council --goal implement --implement plan-only "Migrate session store to Redis"
```

### 3. `/octo:embrace` & `octopus map` — Consensus-Gated Delivery
Run the full Double Diamond lifecycle (Discover → Define → Develop → Deliver) with 75% consensus gates between phases. Set `OCTOPUS_EMBRACE_REPO_MAP=1` to include `octopus map` structural metadata from Git-tracked files in the selected project's debate review prompts. After an isolated develop run, the delivery map covers that run's worktree, including new files that Git does not ignore. `OCTOPUS_REPO_MAP=0` also disables maps for Embrace.

```bash
octopus map --budget 4000                   # Compact structural codebase map for multi-model context
/octo:embrace "Add OAuth2 PKCE login flow"  # Full 4-phase workflow with quality & consensus gates
```

---

## 10 Commands That Matter Most

Octopus ships **31 specialized personas**, **49 commands**, and **64 skills** ([complete command reference](docs/COMMAND-REFERENCE.md) · [All 64 skills](docs/COMMAND-REFERENCE.md)). Start with these ten:

| Command | Purpose |
|---------|---------|
| `/octo:setup` | Detect installed providers, auth status, and configure cost/routing defaults |
| `/octo:embrace <task>` | Full 4-phase lifecycle (Discover → Define → Develop → Deliver) with consensus gates |
| `/octo:review [target]` | Multi-model adversarial code and PR review with finding consolidation |
| `/octo:council <topic>` | Multi-LLM persona panel with quorum, critical-veto, and budget controls |
| `/octo:debate <a vs b>` | Structured multi-provider debate with 75% agreement synthesis |
| `/octo:research <query>` | Attributed multi-provider research (`--breadth=light\|standard\|exhaustive`) |
| `/octo:security` | Multi-model OWASP vulnerability audit and prioritized remediation |
| `/octo:debug <issue>` | Root-cause debugging with optional second-opinion escalation |
| `/octo:tdd <feature>` | Test-driven red-green-refactor workflow with verification gates |
| `/octo:auto <goal>` | Natural language intent router that picks the right workflow without guessing |

*Inspect provider attribution with `octopus agent-summary`, check token/spend records with `/octo:usage`, or run `octopus doctor` for offline diagnostics.*

### Essential CLI Commands (`@nyldn/octopus`)

| CLI Command | Purpose |
|-------------|---------|
| `octopus install --host auto [--hook-free] [--apply]` | Cross-host setup planner and stable plugin-root installer (preview: `npx "github:nyldn/claude-octopus#semver:*" install --dry-run`) |
| `octopus map [--budget 4000]` | Generate a compact structural codebase map for multi-model context |
| `octopus doctor [--json]` | Offline diagnostics for plugin root, providers, and host state |
| `octopus repair --dry-run \| --apply` | Inspect or repair the stable `~/.claude-octopus/plugin` link |
| `octopus capabilities --json` | Machine-readable provider readiness and host interface report |
| `octopus agent-summary` | Show which providers contributed, degraded, or failed on the last run |

---

## How It Works

### Why 3+ Model-Family Consensus?

Single-model reviews share correlated blind spots. Octopus dispatches independent model families in parallel (for example **Claude** + **Codex** + **Antigravity**), collects attributed verdicts, and applies a **75% consensus gate** before advancing:

- **Cross-family fault detection:** Disagreements between model families surface directly in review and council reports instead of silently passing.
- **Fail-closed attribution:** Every run records which providers actually contributed, degraded, or timed out (`octopus agent-summary`).
- **Budget & escalation controls:** Set `OCTOPUS_MAX_COST_USD` or `/octo:model-config` cost modes (`budget`, `standard`, `premium`) to cap spend before dispatch.

### Four Phases: Discover, Define, Develop, Deliver

| Phase | Command | What happens |
|-------|---------|-------------|
| Phase 1: Discover | `/octo:discover` | Parallel multi-AI research (`probe`) with saved synthesis for downstream phases |
| Phase 2: Define | `/octo:define` | Requirements clarification and architecture framing (`grasp`) with consensus |
| Phase 3: Develop | `/octo:develop` | Scoped implementation (`tangle`) with quality gates and isolated worktrees |
| Phase 4: Deliver | `/octo:deliver` | Adversarial validation (`ink`), security review, and go/no-go consensus scoring |

For a plan on its own, Writing Plans presents the draft and waits for you to choose an execution step. See [Writing Plans and draft storage](skills/skill-writing-plans/SKILL.md#plan-storage).

### How 12 External Providers Work Together

Claude Octopus coordinates twelve external provider integrations alongside the built-in Claude Code host (with twelve external providers checking the host's work and a 75% consensus gate):

| Provider | Primary Role | Auth / Cost Notes |
|----------|-------------|-------------------|
| 🔵 Claude (Opus 5.6 / Sonnet 5.6) | Architecture, security reasoning, orchestration, final synthesis | Built into Claude Code (optional `claude-sdk` 1M-context seat) |
| 🔴 Codex (GPT-6.2 Sol / 6.1 Terra) | Independent implementation, edge-case hunting, adversarial review | `codex login` (ChatGPT sub) or `OPENAI_API_KEY` |
| 🧭 Antigravity CLI (`agy`) | Google Antigravity cross-family review and research seat | Local `agy` auth (included with existing subscriptions) |
| 🟢 Copilot · 🟪 Cursor CLI (`agent`) | Zero-extra-cost subscription review, debate, and council seats | Existing Copilot / Cursor subscriptions |
| 🟣 Perplexity · 🌐 OpenRouter · 🐋 OrcaRouter | Live web/CVE research and 100+ policy-routed model fallbacks | API keys (`PERPLEXITY_API_KEY`, `OPENROUTER_API_KEY`, etc.) |
| 🟤 Qwen · 🟠 OpenCode · ⚡ Grok · 🌙 Kimi Code · ⚫ Ollama | Alternate frontier coding seats plus free offline local LLMs | API key / local auth; Ollama runs free locally |

### 31 Specialist Personas

Explicit workflows select from all 31 personas (for example, `security-auditor` in `/octo:security` or `ui-ux-designer` in `/octo:design-ui-ux`). Ordinary prompts never delegate to Octopus personas on keyword match.

Categories span Software Engineering, Specialized Development, Documentation & Communication, Research & Strategy, Business & Compliance, and Creative & Design.

### Open Ecosystem & Hook-Free Standards

Octopus aligns with the **Agent Plugins v1.0.0** open `plugin.json` specification and ships hook-free adapters for Codex, Cursor, Factory AI Droid, GitHub Copilot CLI, OpenCode, and `skills.sh`. Teams requiring zero shell hooks on Claude Code can deploy [`config/starter-hook-free-manifest.json`](config/starter-hook-free-manifest.json). See **[docs/MARKETPLACE-SUBMISSIONS.md](docs/MARKETPLACE-SUBMISSIONS.md)** for submission checklists across Cursor Marketplace, `claude-plugins-official`, `openai/plugins`, and `skills.sh`.

<details>
<summary>Release roster, model defaults, pricing assumptions, and comparison</summary>

<!-- BEGIN CURRENT RELEASE -->
> 🆕 **v12.3.19 — Refine cancels both judges, Design Lineage preserves branches and legacy filenames, Develop handles locale differences, and Codex hooks recognize root options.**
>
> **Default roster:** Claude Opus 5.6 leads architecture, planning, security reasoning, and final judgment; GPT-6.2 Sol is the independent implementation/review peer; Claude Sonnet 5.6 is the standard Claude seat; Claude Code before v2.1.354, detected Amazon Bedrock setups and Codex hosts use earlier Claude defaults; Fable 5.1 remains an opt-in judgment escalation. Existing model pins and provider configuration still win, except for `providers.claude.opus` saved as `claude-opus-5`, which setup wrote (pin it with `OCTOPUS_OPUS_MODEL`) and the saved Codex model migration that `/octo:model-config` describes; it also lists the settings and files you must update yourself. See [the routing strategy](docs/MODEL-ROUTING-STRATEGY.md).
<!-- END CURRENT RELEASE -->

[Finish Branch](skills/skill-finish-branch/SKILL.md) runs tests from the checkout root before review, including when started from a subdirectory. [Spec](docs/COMMAND-REFERENCE.md#octospec) shows provider readiness and stops before creating feature files or updating workflow state if neither Codex nor Antigravity is ready.

[Staged Review](docs/COMMAND-REFERENCE.md#octostaged-review) checks the saved diff before reusing it for code quality review. Spec compliance requires text beyond list markers under both Success Criteria and Boundaries in the saved intent contract. Review uncommitted submodule changes inside the submodule.
[Ship](docs/COMMAND-REFERENCE.md#ship) audits the delivery branch from its common ancestor with the target. It checks the saved report before displaying its findings and stops if Git settings can hide local edits.
[Doc Sync](skills/skill-doc-sync/SKILL.md) checks the checkout, branch, and commit before staging or committing documentation edits. It leaves unrelated staged work in the index.
The [`flow-develop` skill](skills/flow-develop/SKILL.md) checks the timestamp before creating its completion checkpoint. It reads saved decisions and context before advancing the phase and requires a readable synthesis before saving implementation state.
[Task Management](skills/skill-task-management/SKILL.md) checkpoints the files you confirm and preserves unrelated staged work.
Octopus stops provider dispatch when it cannot read your active provider allowlist.

<!-- BEGIN CURRENT MODEL DEFAULTS -->
- Current fresh configurations use **GPT-6.2 Sol** for Codex implementation/review, **Claude Opus 5.6** for premium Claude work, and **Claude Sonnet 5.6** for the standard Claude seat. Claude Code before v2.1.354, detected Amazon Bedrock setups and Codex hosts use earlier Claude defaults. Some saved Codex model settings, including GPT-5.6 Sol and Terra pins (retiring 2026-12-23), move to current models; `/octo:model-config` lists which fields migrate and which settings, files and models you must update yourself. `OCTOPUS_LEGACY_ROLES=1` restores the pre-frontier role mapping.
<!-- END CURRENT MODEL DEFAULTS -->

| Version | Best Features |
|---------|--------------|
| **v12.3.19** (new) | Refine cancels both judges, Design Lineage preserves branches and legacy filenames, Develop handles locale differences, and Codex hooks recognize root options. |
| **v9** | Up to 10 external provider integrations (Codex, Antigravity CLI, Copilot, Qwen, Ollama, Perplexity, OpenRouter, OrcaRouter, OpenCode, and Grok) — expanded to 12 in v11. See [What's New](docs/WHATS-NEW.md). |

| | Claude Code alone | [Superpowers](https://github.com/obra/superpowers) | Claude Octopus |
|---|---|---|---|
| **Core idea** | One model, your prompts | Structured methodology for one agent | Built-in Claude plus up to 12 external integrations cross-checking each other |
| **Providers** | Claude only | Claude only | Claude host; Codex, Antigravity CLI, Copilot, Qwen, Ollama, Perplexity, OpenRouter, OrcaRouter, OpenCode, Cursor CLI, Grok, and Kimi Code |
| **Consensus gates** | No | No | Yes — 75% agreement threshold across model families |

**Pricing & explicit-only escalations:** API rate cards checked 2026-11-26 ([GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol) $2/$10, [Sonar Pro](https://docs.perplexity.ai/docs/getting-started/pricing) $3/$15 plus $6–$14/1K request fee, Opus 5.6 $4/$20 per MTok, checked 2026-12-22). OAuth/subscription seats (Codex via ChatGPT, Antigravity, and Copilot) bill nothing extra; Ollama is free. Long-context and provider-specific rate rules can increase costs on large runs — check `/octo:usage`. Explicit-only Fable 5.1 host pins require Claude Code v2.1.255 or newer (`CLAUDE_SDK_API_KEY` + `claude-agent` for the independent SDK seat); Exact model-qualified Fable security seats fail closed.

</details>

**Trust & Uninstall:** `claude plugin uninstall octo` removes the plugin and its hooks but **does not delete** retained local artifacts in `~/.claude-octopus/results/`, `~/.claude-octopus/logs/`, `~/.claude-octopus/`, or project state in `.octo/`. See [uninstall and retained-data guidance](docs/TROUBLESHOOTING.md#uninstall-the-plugin-and-keep-local-data). Optional persistent memory companions such as [agentmemory](https://github.com/rohitg00/agentmemory) can be configured via `OCTOPUS_MEMORY_BACKEND=agentmemory`.

---

## Claude Code Web and Remote Sessions

Remote sessions remain dormant unless explicitly enabled with `OCTOPUS_REMOTE_SESSION=true` alongside your chosen autonomy mode (see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) for session handoff and `/octo:resume`).

### Using Claude Code from Windows

Node 20+ runtime commands (`octopus doctor`, `octopus map`, `octopus install`, `runtime/hooks/guard.mjs`) run natively on Windows via `bin/octopus.cmd`. Full Bash orchestration workflows (`scripts/orchestrate.sh`) require WSL2 on Windows (`wsl --install`, then install Claude Code and Octopus inside WSL).

---

## Documentation

- **[OctoBench Benchmarks](docs/BENCHMARKS.md)** — Multi-model consensus benchmark scores & methodology
- **[GitHub PR Consensus Gate](docs/PR-GATE.md)** — Turnkey multi-model CI review workflow
- **[Cloud Environment Setup](docs/CLOUD-SETUP.md)** — Multi-LLM setup script (`scripts/cloud-setup.sh`) for Claude Code cloud sessions
- **[Documentation Guide](docs/README.md)** · **[Command Reference](docs/COMMAND-REFERENCE.md)** · **[What's New](docs/WHATS-NEW.md)**
- **[Architecture](docs/ARCHITECTURE.md)** · **[Agents & Personas](docs/AGENTS.md)** (All 31 personas) · **[Providers](docs/PROVIDERS.md)**
- **[Marketplace Submissions](docs/MARKETPLACE-SUBMISSIONS.md)** — Agent Plugins v1.0.0, Cursor, `claude-plugins-official`, `openai/plugins`, `skills.sh`
- **[Installation Health](docs/INSTALLATION-HEALTH.md)** · **[Troubleshooting](docs/TROUBLESHOOTING.md)** · **[Privacy](docs/PRIVACY.md)** · **[Security](SECURITY.md)** · **[Changelog](CHANGELOG.md)**

---

## Attribution

Selected workflow methods adapt patterns from [mattpocock/skills](https://github.com/mattpocock/skills) (MIT — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)), [wolverin0/claude-skills](https://github.com/wolverin0/claude-skills) (AI Debate Hub, MIT), [obra/superpowers](https://github.com/obra/superpowers) (discipline & two-stage review patterns, MIT), [nextlevelbuilder/ui-ux-pro-max-skill](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill) (BM25 design intelligence, MIT), and the [UK Design Council](https://www.designcouncil.org.uk/our-resources/the-double-diamond/) (Double Diamond).

---

## Contributing

See [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md), [docs/REPOSITORY.md](docs/REPOSITORY.md), and join [r/ClaudeOctopus](https://www.reddit.com/r/ClaudeOctopus/). Report bugs at [GitHub Issues](https://github.com/nyldn/claude-octopus/issues).

## License

MIT — see [LICENSE](LICENSE).
