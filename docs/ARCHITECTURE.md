# Architecture: Models, Providers, and Execution Flow

This document explains how Claude Octopus orchestrates multiple AI providers and the execution flow of each workflow.

---

## Overview

Claude Octopus coordinates **twelve external AI integrations** alongside its built-in Claude host to give you multi-perspective analysis. The diagram shows the representative execution path; the full roster follows it.

```
    +------------------+
    |   Claude Code    |  <-- Orchestrator (you talk to this)
    +--------+---------+
             |
    +--------v---------+
    | Claude Octopus   |  <-- Plugin coordinates providers
    +--------+---------+
             |
  +--+---+---+---+---+--+
  |  |   |   |   |   |  |
+-v--+ +-v-+ +v+ +v+ +v-+  +--v--+  +-v----+
|Cdx | |Gem| |Cl| |Pp| |OR|  |Ollma|  |Coplt |
|CLI | |CLI| |AI| |API |API|  |local|  |aspir.|
+----+ +---+ +--+ +--+ +--+  +-----+  +------+
  Core and optional providers are auto-detected at runtime.
```

---

## Provider → Model Mapping

| Provider | CLI Tool | Underlying Model | Cost Source |
|----------|----------|------------------|-------------|
| **Codex CLI** | `codex exec --model gpt-6.2-sol` | GPT-6.2 Sol, GPT-6.1 Terra, GPT-5.6 Luna | ChatGPT OAuth or your `OPENAI_API_KEY` |
| **Antigravity CLI** | `agy --print --sandbox` | `default`/`agy/default`, or an exact label from `agy models` | Your Antigravity CLI auth |
| **Claude** | Built-in | Claude Sonnet 5.6 / Opus 5.6, with 5.5 and 5 fallbacks | Your Claude Code subscription or API account |
| **Perplexity** | API-only | Sonar Pro / Sonar | Your `PERPLEXITY_API_KEY` |
| **OpenRouter** | API-only | 100+ models (GLM-5, Kimi K2.5, DeepSeek R1, etc.) | Your `OPENROUTER_API_KEY` |
| **OrcaRouter** | API-only | Namespaced Claude models via an OpenAI-compatible gateway | Your `ORCAROUTER_API_KEY` |
| **Ollama** *(optional)* | `ollama run <model>` | Local models (llama3.3, mistral, etc.) | Free (local) |
| **Copilot** *(optional)* | `copilot -p` | GitHub models (Claude/GPT/Google models) | GitHub Copilot subscription |
| **Qwen** *(optional)* | `qwen -p` | Qwen3-Coder | `QWEN_API_KEY` or Coding-Plan auth |
| **OpenCode** *(optional)* | `opencode run` | Multi-provider router | Your OpenCode auth |
| **Cursor CLI** *(optional)* | `agent -p --mode ask\|plan` for read-only roles; `agent -p --force` for implementers | `auto` (Cursor's pick) or any flat ID from `agent models` (Composer, GPT-5.6, Claude, Gemini, Grok) | Cursor subscription (`agent login`) or `CURSOR_API_KEY` |
| **Grok** *(optional)* | `grok -p` (standalone xAI CLI) | Grok models | Your `XAI_API_KEY` or `grok login` |
| **Kimi Code** *(optional)* | `kimi -p` | Model alias selected from Kimi Code `config.toml` | Provider credential or OAuth login configured in Kimi Code |

> **Note:** Models are as of July 2026. The orchestrate.sh script uses the latest supported models. Only Claude is required — all others are optional and auto-detected.

### Role → Model Mapping (v9.29+)

Role defaults follow the accepted [frontier model routing strategy](./MODEL-ROUTING-STRATEGY.md).

| Role                 | Default Model         | Why                                                                 |
|----------------------|-----------------------|---------------------------------------------------------------------|
| `architect`          | Claude Opus 5.6       | Architecture, planning, product and UI judgment                     |
| `strategist`         | Claude Opus 5.6       | Premium arbitration, architecture tradeoffs                         |
| `security-reviewer`  | Claude Opus 5.6       | Adversarial reasoning                                               |
| `code-reviewer`      | GPT-6.2 Sol           | Independent edge-case and implementation review                     |
| `reviewer` (alias)   | → `code-reviewer`     | Back-compat for v9.28 callers                                       |
| `implementer`        | GPT-6.2 Sol           | Terminal-heavy execution, iterative patch/test loops                |
| `implementer-heavy`  | Claude Opus 5.6       | Opt-in only; greenfield / large refactors / UI-heavy builds         |
| `synthesizer`        | Claude Sonnet 5.6     | Standard aggregator price/quality                                   |
| `researcher`         | Antigravity           | Independent broad research + synthesis                              |

Opus 5.6 and Sonnet 5.6 require Claude Code v2.1.354+; earlier hosts use Opus 5.5 (v2.1.280+) and Sonnet 5.5 (v2.1.284+), then Opus 5 (v2.1.219+) and Sonnet 5 (v2.1.197+), then Opus 4.8/4.7/4.6.

**Opt-out:** `OCTOPUS_LEGACY_ROLES=1` restores the preserved pre-frontier mapping (GPT-5.5 for architect/reviewer/implementer, Sonnet 4.6 for synthesis, and Opus 4.6 for strategy).

**Fallback behavior:** Fallback depends on the entrypoint. For persona spawns, `resolve_persona_spawn_target()` in `scripts/lib/agents.sh` can select an available configured `fallback_cli`. If neither configured CLI is available, it returns the primary for normal dispatch to report the failure. If the availability helper is not loaded, it returns the primary without checking availability. For task routing, `get_tiered_agent()` delegates to `get_fallback_agent()` in `scripts/lib/model-resolver.sh`. That helper returns a verified available candidate, or reports an error and returns nonzero when none is available. Its fallback-selection debug notice requires verbose mode.

Role-level fallback for the defaults above, notice logging across callers, and final workflow validation verdicts still need end-to-end verification against [PRODUCT.md's fail-loud dispatch requirement](../PRODUCT.md#design-principles). These helper behaviors alone do not establish that a requested multi-model dispatch executed or passed validation.

### What Each Provider Excels At

| Provider | Strengths | Best For |
|----------|-----------|----------|
| **Codex (OpenAI, GPT-6.2 Sol)** | Edge-case hunting, terminal execution, patch/test loops | Code review (`code-reviewer`), default implementation (`implementer`) |
| **Antigravity (Google)** | Research synthesis, documentation, broad knowledge | Ecosystem research, best practices, alternative perspectives |
| **Claude (Opus 5.6)** | Planning, architecture, adversarial reasoning, UI/UX taste | `architect`, `strategist`, `security-reviewer`, `implementer-heavy` |
| **Claude (Sonnet 5.6)** | Aggregation, final synthesis, workhorse summarization | `synthesizer`; included where the user's Claude Code subscription covers it |
| **Perplexity** | Live web search, CVE lookups, current docs | Discover phase research, dependency analysis |
| **OpenRouter** | Access to 100+ models, cost routing | Alternative perspectives, budget-conscious workflows |
| **OrcaRouter** | Policy-enforced gateway routing | Governed fallback dispatch and independent model perspectives |
| **Ollama** *(optional)* | Zero-cost, offline, privacy | Brainstorming, fallback, air-gapped environments |
| **Qwen** *(optional)* | Qwen3-Coder via API-key or Coding-Plan auth, Chinese language support | Research and code review when Qwen credentials are configured |
| **Kimi Code** *(optional)* | Independent coding-agent execution with config-scoped credentials | Write-capable implementation through the standalone Kimi Code CLI; read-only roles are rejected because print mode auto-approves tools |

---

## Execution Flow by Workflow

### V10 execution contract

All synchronous, supervised background, and Agent Teams provider seats share
one append-only state machine in `scripts/lib/run-contract.sh`. Dispatch records
requested identity before resolution, the actual provider/model/effort before
execution, process and source attribution while running, and artifacts plus an
exact terminal reason at completion. Synthesis accepts only validated eligible
records; a successful process exit is not proof of a usable result.

Each transition refreshes `runs/<run-id>/run.json`. `runs/latest` is an atomic
compatibility symlink to the latest complete run directory, so legacy status
snapshots and the v10 `status` and `explain` readers share one pointer without
overwriting each other's format.

Shared provider identity and policy come from Provider Registry 2.0. Concrete
command syntax, credentials, and environment isolation remain provider-specific
adapters selected by that registry.

### Discover Phase (probe)

**Trigger:** `octo research X` or `/octo:discover`

```
User Request
     |
     v
+--------------------+
|   Claude Octopus   |
|    Orchestrator    |
+---------+----------+
          |
    +-----+-----+
    |           |
    v           v
+-------+   +-------+
| Codex |   |Antigravity |   <- Run in PARALLEL
| CLI   |   | CLI   |
+---+---+   +---+---+
    |           |
    v           v
"Technical   "Ecosystem
 analysis"    research"
    |           |
    +-----+-----+
          |
          v
    +----------+
    |  Claude  |   <- SEQUENTIAL (after both complete)
    | Synthesis|
    +----------+
          |
          v
    Final Research
       Report
```

**Execution:**
1. Codex CLI and Antigravity CLI run **in parallel** with the research prompt
2. Both responses are collected
3. Claude synthesizes both perspectives into a unified report

**Typical duration:** 30-60 seconds  
**Typical cost:** $0.01-0.05 (depending on prompt length)

---

### Define Phase (grasp)

**Trigger:** `octo define X` or `/octo:define`

```
User Request
     |
     v
+--------------------+
|   Claude Octopus   |
+---------+----------+
          |
          v
    +-----------+
    |   Codex   |   <- Step 1: Problem statement
    +-----------+
          |
          v
    +-----------+
    |  Antigravity   |   <- Step 2: Success criteria
    +-----------+
          |
          v
    +-----------+
    |  Antigravity   |   <- Step 3: Constraints
    +-----------+
          |
          v
    +-----------+
    |  Antigravity   |   <- Step 4: Build consensus
    | Consensus |
    +-----------+
          |
          v
   Problem Definition
    + Requirements
```

**Execution:** (Sequential for coherent problem definition)
1. Codex defines the core problem statement (2-3 sentences)
2. Antigravity defines success criteria (3-5 measurable criteria)
3. Antigravity defines constraints and boundaries
4. Antigravity synthesizes all perspectives into unified requirements

---

### Develop Phase (tangle)

**Trigger:** `octo build X` or `/octo:develop`

```
User Request
     |
     v
+--------------------+
|   Claude Octopus   |
+---------+----------+
          |
    +-----+-----+
    |           |
    v           v
+-------+   +-------+
| Codex |   |Antigravity |   <- PARALLEL: Implementation proposals
+---+---+   +---+---+
    |           |
    v           v
"Approach A" "Approach B"
    |           |
    +-----+-----+
          |
          v
    +----------+
    |  Claude  |
    |  Merge   |
    +----------+
          |
          v
    +----------+
    | Quality  |   <- 75% CONSENSUS GATE
    |   Gate   |
    +----------+
       |     |
   PASS?    FAIL?
       |     |
       v     v
   Continue  Revise
```

**Execution:**
1. Available external providers such as Codex and Antigravity each propose implementation approaches
2. Claude merges the best elements from the provider responses
3. **Quality Gate** checks if merged approach meets 75% consensus threshold
4. If failed: Loop back for revision
5. If passed: Proceed to implementation

**Quality Gate:**
The quality gate is based on subtask success rate:
- Measures: percentage of subtasks that completed successfully
- Threshold: 75% (configurable via `CLAUDE_OCTOPUS_QUALITY_THRESHOLD`)
- If failed: Can retry, escalate to human review, or abort

---

### Deliver Phase (ink)

**Trigger:** `octo review X` or `/octo:deliver`

```
User Request
     |
     v
+--------------------+
|   Claude Octopus   |
+---------+----------+
          |
    +-----+-----+
    |           |
    v           v
+-------+   +-------+
| Codex |   |Antigravity |   <- PARALLEL: Different review angles
+---+---+   +---+---+
    |           |
    v           v
"Code quality""Security &
 review"       edge cases"
    |           |
    +-----+-----+
          |
          v
    +----------+
    |  Claude  |
    | Validate |
    +----------+
          |
          v
    +----------+
    | Quality  |
    |  Score   |
    +----------+
          |
          v
   Validation Report
   + Go/No-Go Decision
```

**Execution:**
1. Codex reviews code quality, patterns, maintainability
2. Antigravity reviews security, edge cases, compliance
3. Claude synthesizes into validation report
4. Quality score determines go/no-go recommendation

**Validation Thresholds:**
| Score | Status | Recommendation |
|-------|--------|----------------|
| >= 90% | PASSED | Ship it |
| 75-89% | WARNING | Ship with caution |
| < 75% | FAILED | Do not ship |

---

### Debate (grapple)

**Trigger:** `octo debate X vs Y` or `/octo:debate`

```
User Question
     |
     v
+--------------------+
|   Claude Octopus   |
+---------+----------+
          |
     Round 1
    +-----+-----+
    |     |     |
    v     v     v
+-----+ +-----+ +-----+
|Codex| |Gemin| |Claud|  <- All 3 PARALLEL
+--+--+ +--+--+ +--+--+
   |       |       |
   v       v       v
"Pro X"  "Pro Y" "Moderator
                  analysis"
   |       |       |
   +---+---+---+---+
       |       |
     Round 2 (optional)
       |
       v
   +-------+
   |Claude |
   |Synth. |
   +-------+
       |
       v
  Final Verdict
  + Recommendation
```

**Execution:**
1. **Round 1:** All three providers argue their positions in parallel
2. **Round 2+ (optional):** Rebuttals and counter-arguments
3. **Synthesis:** Claude moderates and produces final verdict

**Debate Styles:**
| Style | Rounds | Approach |
|-------|--------|----------|
| quick | 1 | Fast positions, immediate synthesis |
| thorough | 2-3 | Multiple rounds of debate |
| adversarial | 3 | Providers actively critique each other |
| collaborative | 2 | Providers build on each other's ideas |

---

### Full Workflow (embrace)

**Trigger:** `/octo:embrace`

```
User Request
     |
     v
+---------+
| DISCOVER|  <- Phase 1
+---------+
     |
     v
+---------+
|  DEFINE |  <- Phase 2
+---------+
     |
     v
+---------+
| DEVELOP |  <- Phase 3 (with quality gate)
+---------+
     |
     v
+---------+
| DELIVER |  <- Phase 4
+---------+
     |
     v
  Complete
  Feature
```

**Execution:**
All four phases run sequentially. Each phase uses the output of the previous phase as context.

**Typical duration:** 2-5 minutes  
**Typical cost:** $0.10-0.30

---

## Cost Breakdown

### Per-Query Estimates

| Workflow | Codex Cost | Antigravity Cost | Total |
|----------|------------|-------------|-------|
| discover | $0.01-0.02 | Included with access | $0.01-0.02 |
| define | $0.01-0.02 | Included with access | $0.01-0.02 |
| develop | $0.02-0.05 | Included with access | $0.02-0.05 |
| deliver | $0.01-0.03 | Included with access | $0.01-0.03 |
| debate | $0.02-0.05 | Included with access | $0.02-0.05 |
| embrace | $0.05-0.10 | Included with access | $0.05-0.10 |

**Note:** Claude costs are included in your Claude Code subscription (Pro, Max 5x, Max 20x).

### Cost Optimization

| Strategy | How |
|----------|-----|
| **Use one provider** | Only install Codex OR Antigravity (not both) |
| **Skip unnecessary phases** | Use `/octo:develop` instead of `/octo:embrace` for simple tasks |
| **Use Claude-only** | For simple tasks, don't use "octo" prefix - just ask directly |

---

## Provider Detection

Claude Octopus auto-detects which providers are available:

```bash
# Check status
/octo:setup

# Output example:
# Providers:
#   Codex CLI: ready (OPENAI_API_KEY found)
#   Antigravity CLI: ready (agy authenticated)
```

### Graceful Degradation

| Available Providers | Behavior |
|--------------------|----------|
| Three or more external providers | Full multi-AI orchestration with broad external perspective coverage |
| Any one or two external providers | Multi-AI orchestration with available perspectives |
| Codex only | Dual perspective (Codex + Claude) |
| Antigravity only | Dual perspective (Antigravity + Claude) |
| Neither | Claude-only mode (basic functionality) |

---

## Visual Indicators

When multi-AI mode is active, you'll see these indicators:

| Indicator | Meaning |
|-----------|---------|
| 🐙 | Claude Octopus orchestration active |
| 🔴 | Codex CLI executing (OpenAI) |
| 🟡 | Antigravity CLI executing (Google) |
| 🔵 | Claude subagent processing |

**Example output:**
```
🐙 CLAUDE OCTOPUS ACTIVATED - Multi-provider research mode
🔍 Discover Phase: Researching authentication patterns

🔴 Codex CLI: Analyzing implementation patterns...
🟡 Antigravity CLI: Researching ecosystem best practices...
🔵 Claude: Synthesizing perspectives...

[Final synthesis report]
```

---

## Under the Hood: orchestrate.sh

All workflows are powered by `scripts/orchestrate.sh`:

```bash
# Direct CLI usage (advanced)
./scripts/orchestrate.sh probe "research OAuth patterns"
./scripts/orchestrate.sh tangle "implement authentication"
./scripts/orchestrate.sh ink "review auth code"
./scripts/orchestrate.sh embrace "complete auth feature"
```

The plugin wraps these commands and provides:
- Natural language triggers
- Session management
- Result storage
- Quality gates

---

## See Also

- **[Command and Usage Reference](./COMMAND-REFERENCE.md)** - Commands, triggers, and provider indicators
- **[Documentation Guide](./README.md)** - Docs landing page
- **[Command Reference](./COMMAND-REFERENCE.md)** - All available commands
