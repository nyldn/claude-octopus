---
description: "Write an AI-optimized PRD using multi-AI orchestration and 100-point scoring framework"
disable-model-invocation: true
---

### MANDATORY COMPLIANCE — DO NOT SKIP

**When the user explicitly invokes `/octo-prd`, you MUST follow the orchestrated PRD workflow below.** You are PROHIBITED from writing the PRD directly without the required clarification, research, scoring, and `orchestrate.sh` steps.

### EXECUTION MECHANISM — NON-NEGOTIABLE

**You MUST execute this command by calling `orchestrate.sh` as documented below. You are PROHIBITED from:**
- ❌ Doing the work yourself using only Claude-native tools (Agent, Read, Grep, Write)
- ❌ Using a single Claude subagent instead of multi-provider dispatch via orchestrate.sh
- ❌ Skipping orchestrate.sh because "I can do this faster directly"

**Multi-LLM orchestration is the purpose of this command.** If you execute using only Claude, you've violated the command's contract.

## STOP - DO NOT INVOKE /skill OR Skill() AGAIN

This command is already executing. The feature to document is: **$ARGUMENTS**

---

## PHASE 0: CLARIFICATION (MANDATORY - DO THIS FIRST)

Read the supplied target users, problem, success criteria, constraints, and existing context. Reuse explicit answers. Ask only material unresolved or contradictory fields from this checklist, omitting answered fields:

```
I'll create a PRD for: **$ARGUMENTS**

To make this PRD highly targeted, please answer briefly:

1. **Target Users**: Who will use this? (developers, end-users, admins, agencies?)
2. **Core Problem**: What pain point does this solve? Any metrics on current impact?
3. **Success Criteria**: How will you measure success? (KPIs, adoption rate, time saved?)
4. **Constraints**: Any technical, budget, timeline, or platform constraints?
5. **Existing Context**: Greenfield project or integrating with existing systems?

(Type "skip" to proceed with assumptions, or answer inline)
```

Wait only for material missing or contradictory answers. When the supplied information is clear, proceed directly to research. Record minor assumptions. Clarification does not authorize implementation, publication, additional provider spending, or approval decisions; preserve the user's existing boundaries.

---

## PHASE 1: QUICK RESEARCH (60-second provider execution limit)

Check for Codex and Antigravity and dispatch each available provider for research:

🐙 **Multi-provider research mode:**
- 🔴 Codex CLI — Technical implementation patterns and architecture precedents
- 🧭 Antigravity CLI — Market landscape, competitive products, industry trends
- 🔵 Claude — Domain analysis and strategic synthesis

Set `PRD_FEATURE` to the clarified feature as a safely quoted value in the same
Bash invocation as this block.

```bash
(
  : "${PRD_FEATURE:?Set PRD_FEATURE to the clarified feature}"
  OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
  OCTO_ROOT=$(cd -- "$OCTO_ROOT" && pwd -P) || exit 1
  if ! command -v codex >/dev/null 2>&1 && ! command -v agy >/dev/null 2>&1; then
    exit 1
  fi
  if ! "${OCTO_ROOT}/scripts/orchestrate.sh" capabilities --prd-research >/dev/null 2>&1; then
    printf '%s\n' 'External PRD research requires a compatible Octopus installation.' >&2
    exit 1
  fi
  research_base=$(cd -- "${TMPDIR:-/tmp}" && pwd -P) || exit 1
  research_dir=$(mktemp -d "$research_base/octo-prd.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$research_dir"' EXIT
  providers=()
  pids=()

  start_research() {
    local provider="${1}" perspective="${2}"
    (
      workspace="$research_dir/$provider"
      response="$research_dir/$provider.md"
      mkdir -m 700 -- "$workspace" && cd -- "$workspace" || exit 1
      TMPDIR="$research_base" OCTOPUS_AGENT_TIMEOUT=60 OCTOPUS_SPAWN_ROLE=advisor OCTOPUS_CODEX_SANDBOX=read-only OCTOPUS_AGY_RESEARCH_ONLY=1 \
        "${OCTO_ROOT}/scripts/orchestrate.sh" --timeout 60 --dir "$PWD" \
        spawn --response-file "$response" "$provider" \
        "Research this proposed feature: ${PRD_FEATURE}
Focus on ${perspective}. Return concise evidence and links for a PRD. Flag assumptions." \
        >/dev/null
    ) &
    providers+=("$provider")
    pids+=("$!")
  }

  if command -v codex >/dev/null 2>&1; then
    start_research codex "implementation patterns and architecture precedents"
  fi
  if command -v agy >/dev/null 2>&1; then
    start_research agy "market context and comparable products"
  fi

  found_research=false
  for index in "${!providers[@]}"; do
    provider="${providers[$index]}"
    if wait "${pids[$index]}" && [[ -s "$research_dir/$provider.md" ]]; then
      printf '\n--- %s research ---\n' "$provider"
      cat -- "$research_dir/$provider.md" || exit 1
      found_research=true
    else
      printf 'PRD research failed or returned no evidence for %s.\n' "$provider" >&2
    fi
  done
  [[ "$found_research" == "true" ]]
)
```

Use the successful provider results and disclose any failed seats. **If no external
provider is available or the research block exits unsuccessfully**, do MAX 2 web searches:
- One for domain/market context
- One for technical patterns (only if needed)

Do NOT over-research. Move to writing quickly.

---

## PHASE 2: WRITE PRD

Include these sections:
1. Executive Summary (vision + key value)
2. Problem Statement (quantified, by user segment)
3. Goals & Metrics (SMART, P0/P1/P2, success metrics table)
4. Non-Goals (explicit boundaries)
5. User Personas (2-3 specific personas)
6. Functional Requirements (FR-001 format)
7. Implementation Phases (dependency-ordered)
8. Risks & Mitigations

---

## PHASE 2.5: ADVERSARIAL PRD REVIEW (RECOMMENDED)

**After drafting the PRD but BEFORE self-scoring, dispatch the draft to a second provider for adversarial review.** A single-model PRD has blind spots — cross-provider challenge surfaces wrong assumptions, uncovered scenarios, and contradictory requirements.

**If an external provider is available, dispatch through Octopus routing:**

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
review_provider=""
command -v codex >/dev/null 2>&1 && review_provider="codex"
[[ -z "$review_provider" ]] && command -v agy >/dev/null 2>&1 && review_provider="agy"

if [[ -n "$review_provider" ]]; then
  "${OCTO_ROOT}/scripts/orchestrate.sh" spawn "$review_provider" \
    "You are a skeptical product reviewer. Challenge this PRD:

1. What ASSUMPTIONS are wrong or untested? (e.g., assumed user behavior, market conditions, technical feasibility)
2. What USER SCENARIOS are missing? (edge cases, error states, migration paths, day-2 operations)
3. What REQUIREMENTS CONTRADICT each other? (e.g., 'real-time' + 'offline-first', 'simple' + 'enterprise-grade')
4. What will the FIRST user complaint be?
5. What is the biggest RISK this PRD ignores?

PRD DRAFT:
<paste PRD content>"
fi
```

**If no external provider is available**, launch Sonnet:
```
Agent(
  model: "sonnet",
  description: "Adversarial PRD review",
  prompt: "Challenge this PRD. What assumptions are wrong? What scenarios are missing? What requirements contradict? What will the first user complaint be?

PRD DRAFT:
<PRD content>"
)
```

**After receiving the challenge:**
- Revise the PRD to address valid challenges (add missing scenarios, resolve contradictions, note assumptions)
- Dismiss irrelevant challenges but note them in the Risks section if they have partial merit
- Add to the PRD footer: `Adversarial review: applied (provider: <provider>)`

**Skip with `--fast` or when user explicitly requests speed over thoroughness.**

---

## PHASE 3: SELF-SCORE (100-point framework)

- AI-Specific Optimization: 25 pts
- Traditional PRD Core: 25 pts
- Implementation Clarity: 30 pts
- Completeness: 20 pts

---

## PHASE 4: SAVE

Write to user-specified filename or generate one.

---

**BEGIN PHASE 0 FOR: $ARGUMENTS. Reuse supplied information and ask only about material gaps or contradictions.**
