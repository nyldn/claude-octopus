---
description: "Deep research with multi-source synthesis and comprehensive analysis"
disable-model-invocation: true
---

# Research - Deep Multi-AI Research

**Your first output line MUST be:** `🐙 Octopus Research`

## 🤖 INSTRUCTIONS FOR CLAUDE

### MANDATORY COMPLIANCE — DO NOT SKIP

**When the user explicitly invokes `/octo-research`, you MUST execute the structured research workflow below.** You are PROHIBITED from answering directly, skipping the multi-provider research, or deciding the topic is "too simple" for deep research. The user chose this command deliberately — respect that choice.

### EXECUTION MECHANISM — NON-NEGOTIABLE

**You MUST execute this command by reading and following the dedicated research source. You are PROHIBITED from:**
- ❌ Using the Agent tool to research/implement yourself instead of invoking the skill
- ❌ Using WebFetch/Read/Grep as a substitute for multi-provider dispatch
- ❌ Skipping `orchestrate.sh` calls because "I can do this faster directly"
- ❌ Implementing the task using only Claude-native tools (Agent, Write, Edit)

**Multi-LLM orchestration is the purpose of this command.** If you execute using only Claude, you've violated the command's contract.

---

When the user invokes this command (e.g., `/octo-research <arguments>`):

### Step 1: Resolve Research Breadth/Intensity

First parse explicit flags from the user's arguments:
- `--breadth=light|standard|exhaustive`
- `--intensity=quick|standard|deep`

Map breadth to intensity when intensity is absent:
- `light` -> `quick`
- `standard` -> `standard`
- `exhaustive` -> `deep`

If neither flag is present, use the AskUserQuestion tool to select intensity:

```javascript
AskUserQuestion({
  questions: [
    {
      question: "How thorough should the research be?",
      header: "Research Intensity",
      multiSelect: false,
      options: [
        {label: "Quick (1-2 min)", description: "2 agents — fast problem space scan"},
        {label: "Standard (2-4 min)", description: "4-5 agents — balanced multi-perspective coverage (recommended)"},
        {label: "Deep (3-6 min)", description: "6-7 agents — exhaustive analysis with web search"}
      ]
    }
  ]
})
```

Map the answer to an intensity value:
- "Quick" → `quick`
- "Standard" → `standard`
- "Deep" → `deep`

### Step 2: Load Research Workflow with Intensity

**✓ CORRECT - Read the explicit workflow source:**
```
Read `${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/octopus-research/SKILL.md`, then execute it with `[breadth=light|standard|exhaustive] [intensity=quick|standard|deep] <user's arguments without routing flags>`.
```

Examples:
- Read the source above and execute with `[breadth=standard] [intensity=standard] OAuth 2.0 authentication patterns`.
- `/octo-research --breadth=exhaustive current agent orchestration patterns` -> execute the source with `[breadth=exhaustive] [intensity=deep] current agent orchestration patterns`.

**✗ INCORRECT - Do NOT use these:**
```
Using the octo:discover skill       ❌ Wrong here! Research has a dedicated skill contract
Skill(skill: "flow-discover", ...)   ❌ Wrong! Internal skill name, not resolvable by Skill tool
Skill(skill: "discover", ...)        ❌ Wrong! Must use full namespaced name
Task(subagent_type: "octo:discover", ...)  ❌ Wrong! This is a skill, not an agent type
```

---

**Loads the dedicated research workflow only after this explicit command.**

## Quick Usage

Just use natural language:
```
"Research OAuth 2.0 authentication patterns"
"Deep research on microservices architecture best practices"
"Research the trade-offs between Redis and Memcached"
```

## What Is Research?

A dedicated research workflow aligned with the **Discover** phase of the Double Diamond methodology:
- Multi-AI research (Claude + Antigravity + Codex)
- Comprehensive analysis of options
- Trade-off evaluation
- Best practice identification

## Research Report Template & Report Format (MANDATORY)

All `/octo-research` output MUST follow this canonical 5-section structure in exact order:

```markdown
## Executive Summary
<Concise 2-4 sentence synthesis of headline findings, direct answer to the research prompt, and overall confidence level (High / Medium / Low) with rationale.>

## Themes
### Theme 1: <Theme Title>
<Summary of grouped findings across Key Themes, noting cross-provider agreement and explicit dissent markers where providers disagree (any claim of independent corroboration requires at least two independent sources). Cite every factual claim with [Source N] (or [S001] / [source:S001]), a verifiable workspace path:line reference (e.g., `scripts/lib/review.sh:42`) for claims supported solely by local repository files, or [Inference].>

### Theme 2: <Theme Title>
<Additional themed findings with supporting evidence, [Consensus] / [Dissent: <provider>] markers, and numbered or workspace path:line citations.>

## Key Takeaways
1. **<Prioritized actionable conclusion>** — tied directly to Theme 1 ([Source 1]).
2. **<Prioritized actionable conclusion>** — tied directly to Theme 2 ([Source 2], `scripts/lib/review.sh:42`, or [Inference]).

## Sources
1. [S001] `<canonical source URL>` — <Publication/access context, title or section, and provider attribution (e.g., Codex, Antigravity, Claude, Perplexity)>
2. `<workspace path:line, e.g., scripts/lib/review.sh:42>` — <Local repository file context and provider attribution>

## Methodology
- **Providers queried:** <Exact providers and roles used, plus breadth/intensity tier>
- **Search & synthesis approach:** <Queries, exploration paths, and cross-verification steps>
- **Scope bounds:** <What was in-scope vs explicitly out-of-scope>
- **Known blind spots & limitations:** <Gaps, failed/unavailable provider seats, or areas needing deeper investigation>
```

### Section Requirements

1. **`## Executive Summary`** — Concise synthesis of headline findings directly answering the research prompt, paired with an explicit confidence level (`High`, `Medium`, or `Low`) grounded in evidence quality.
2. **`## Themes`** — Group **Key Themes** (typically 3-5 themed clusters) with supporting evidence, cross-provider agreement, and preserved dissent markers when providers disagree (any claim of independent corroboration requires at least two independent sources). Render alternate views (such as comparison matrices, priority tables, or deep-dive tables) as `###` subsections inside `## Themes` rather than replacing the canonical 5 top-level sections.
3. **`## Key Takeaways`** — Actionable, prioritized conclusions tied directly to the themes above so readers can act without re-deriving decisions.
4. **`## Sources`** — Numbered **Sources & Attribution** list (`[Source 1]`, `[Source 2]`, ...) recording each external source's ledger ID (`[S001]` / `[source:S001]`) and/or canonical source URL so `[Source N]` resolves unambiguously against `sources.jsonl`, or a verifiable workspace `path:line` citation (e.g., `scripts/lib/review.sh:42`) for local repository files, along with publication/access context and provider attribution.
5. **`## Methodology`** — Providers queried, search and synthesis approach, explicit scope bounds, and known blind spots, gaps, or limitations.

### Citation & Attribution Quality Rule (MANDATORY)

- **Source-or-Inference Gate:** Every factual claim MUST use one of three attribution forms:
  1. A numbered source from `## Sources` (`[Source N]`, e.g., `[Source 1]`, resolved through `## Sources` via its ledger ID `[S00N]` or canonical source URL) or a direct ledger citation (`[S001]` / `[source:S001]`).
  2. A verifiable workspace `path:line` citation (e.g., `scripts/lib/review.sh:42` or `scripts/lib/review.sh:40-48`) for claims supported solely by local repository files (either inline or referenced via `## Sources`).
  3. An explicit `[Inference]` (case-insensitive `[inference]`) tag when reasoned rather than directly observed.
- **Verification Scope & Quality Gate:** `research-verify` mechanically audits body-line claims containing numbers, straight double-quoted quotations of at least 4 characters, workspace `path:line` citations, or ledger citations (`[Source N]` / `[S001]` / `[source:S001]`) while treating `## Sources` as bibliographic metadata (skipping `## Sources` body lines) and skipping column-zero Markdown headings (`#...`) and column-zero triple-backtick (` ``` `) fenced code blocks (indented headings, indented fences, and tilde fences are audited as body lines). Uncited qualitative/non-numeric claims, curly or shorter (<4-character) quotations, and any factual/numeric claims or citations in `## Sources`, column-zero headings, or triple-backtick fenced code blocks are not automatically audited by `research-verify` and require explicit manual/reviewer attribution review before final delivery. Unsupported or unsourced claims without a valid source citation (`[Source N]`, `[S001]`, or workspace `path:line`) or an explicit `[Inference]` / `[inference]` tag fail the research quality gate and MUST be verified or re-tagged before delivery.
- **Cross-Provider Dissent:** When providers disagree, surface both positions explicitly, mark the dissent, and state which evidence is stronger rather than smoothing over the conflict.
- **Honest Scope & Gaps:** Explicitly report known blind spots, limitations, and unverified areas in `## Methodology`.

## Natural Language Examples

```
"Research GraphQL vs REST API design patterns"
"I need deep research on Kubernetes security best practices"
"Research authentication strategies for microservices"
```

For a bounded run, add --intensity=quick, --intensity=standard, or --intensity=deep (or the equivalent --breadth=light|standard|exhaustive). Research records a local run manifest, source ledger, and verification report so an interrupted run can be resumed rather than repeated. See docs/RESEARCH-EVIDENCE.md for the run files, network boundaries, and research-verify recovery command.
