---
name: octopus-ui-ux-design
description: "Design UI/UX systems with style guides, palettes, typography, and component specs for new interfaces"
metadata:
  short-description: "Create a UI design direction, tokens, and component guidance"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$octopus-ui-ux-design` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


## EXECUTION CONTRACT (MANDATORY - CANNOT SKIP)

<HARD-GATE>
**CRITICAL: You MUST call the BM25 search engine (search.py) via native shell command tool before producing
any design recommendations. Do NOT rely solely on your own design knowledge. The search engine
provides curated, data-driven design intelligence. If you produce a design system without
at least 3 search.py calls, you have violated this contract.**
</HARD-GATE>

This skill uses **ENFORCED execution mode**. You MUST follow this exact sequence.

### STEP 1: Interactive Questions (BLOCKING)

**You MUST call AskUserQuestion before any other action.**

```javascript
AskUserQuestion({
  questions: [
    {
      question: "What type of product are you designing for?",
      header: "Product Type",
      multiSelect: false,
      options: [
        {label: "SaaS/Dashboard", description: "Analytics, admin panels, B2B tools"},
        {label: "E-commerce", description: "Shopping, marketplace, product pages"},
        {label: "Landing page", description: "Marketing, conversion, product launch"},
        {label: "Mobile app", description: "iOS/Android native or responsive"}
      ]
    },
    {
      question: "What tech stack are you using?",
      header: "Stack",
      multiSelect: false,
      options: [
        {label: "React + Tailwind (Recommended)", description: "React/Next.js with Tailwind CSS"},
        {label: "React + shadcn/ui", description: "React with shadcn component library"},
        {label: "HTML + Tailwind", description: "Static or server-rendered HTML"},
        {label: "Vue/Nuxt", description: "Vue.js or Nuxt framework"}
      ]
    },
    {
      question: "What design deliverables do you need?",
      header: "Deliverables",
      multiSelect: true,
      options: [
        {label: "Design tokens", description: "Colors, spacing, typography as CSS/Tailwind config"},
        {label: "Component specs", description: "Component anatomy, states, props"},
        {label: "Page layouts", description: "Wireframe-level layout specifications"},
        {label: "Style guide", description: "Visual style direction with rationale"}
      ]
    },
    {
      question: "How adventurous should the design be?",
      header: "Dials",
      multiSelect: false,
      options: [
        {label: "Conservative (v3 m2 d4)", description: "Familiar patterns, minimal motion — enterprise, gov, finance"},
        {label: "Balanced (v5 m4 d5)", description: "Contemporary but safe — most SaaS and product work"},
        {label: "Expressive (v7 m6 d5)", description: "Distinctive direction, noticeable motion — marketing, launch pages"},
        {label: "Maximal (v9 m8 d6)", description: "Take real aesthetic risks — portfolios, creative brands"}
      ]
    }
  ]
})
```

The dial answer maps to `--variance/--motion/--density` values (v/m/d above) passed to
every `search.py` call and stated in the design direction. When the user's brief already
names a visual style (for example, "brutalist", "playful", or "corporate"), skip the
Dials question and infer all three values from that style. Record the inferred values.
If an explicit user answer is also available, the explicit user answer takes precedence
over the inferred values. Otherwise, ask the Dials question normally.

All three dial values MUST be integers from 1 through 10. Use these presets when
inferring from named styles; choose the closest row for synonyms and record the
selected row with the values:

| Style cues | Variance | Motion | Density |
|---|---:|---:|---:|
| Corporate / enterprise / conservative | 3 | 2 | 4 |
| Clean / modern / balanced | 5 | 4 | 5 |
| Playful / expressive / retro | 7 | 6 | 5 |
| Brutalist / maximal / experimental | 9 | 8 | 6 |

Validate the range before every `search.py` call. If an explicit or inferred value is
missing, non-numeric, or outside 1-10, stop and obtain a valid value rather than clamp it.

### STEP 2: Display Banner

**MANDATORY: You MUST use the native shell command tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**

```bash
bash "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/check-providers.sh"
```

**Use the ACTUAL results below. PROHIBITED: Showing only "🔵 Claude: Available ✓" without listing all providers.**

```
🐙 **CLAUDE OCTOPUS ACTIVATED** - UI/UX Design Mode
🎨 Design: [Brief description from user prompt]

Pipeline:
🔍 Phase 1: Design Research (BM25 search + context detection)
🎯 Phase 2: Design Direction (synthesis + style selection)
🐙 Phase 2b: Design Critique (adversarial review before committing)
🛠️ Phase 3: Design System (tokens, components, layouts)
✅ Phase 4: Validation (accessibility, handoff specs)

Providers:
🔴 Codex CLI: [Available ✓ / Not installed ✗] — Implementation critique
🟡 Antigravity CLI: [Available ✓ / Not installed ✗] — Ecosystem critique
🧭 Antigravity CLI: [Available ✓ / Not installed ✗] — Additional external-model challenge
🔵 current host model: Available ✓ — Design + independent critique

Tools:
🔍 BM25 Design Intelligence: [checking...]
🎨 Figma MCP: [Available / Not configured]
🧩 shadcn MCP: [Available / Not configured]
```

### STEP 3: Check Design Intelligence

```bash
SEARCH_PY="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py"
if [ -f "$SEARCH_PY" ]; then
    python3 -c "import csv, re, math" 2>/dev/null && echo "READY" || echo "MISSING_PYTHON"
else
    echo "MISSING_SEARCH_PY"
fi
```

**If MISSING_SEARCH_PY**: The vendored design intelligence files are missing — tell the user to reinstall or update the plugin (the `vendors/ui-ux-pro-max-skill/` directory ships with it as plain files).
**If MISSING_PYTHON**: Tell user python3 is required for design intelligence.

Both missing states terminate this workflow after reporting the remediation. Only
continue to Step 4 when preflight returns `READY`.

### STEP 4: Phase 1 — Discover (Design Research)

**You MUST execute at least 3 of these searches. This is NOT optional.**

```bash
SEARCH_PY="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py"

# 1. Product type search — what design patterns fit this product?
python3 "$SEARCH_PY" "<user's product description>" --domain product

# 2. Style search — what visual styles match?
python3 "$SEARCH_PY" "<user's aesthetic or product type>" --domain style

# 3. Color palette search — data-driven palette selection
python3 "$SEARCH_PY" "<user's product type or mood>" --domain color

# 4. Typography search — font pairings
python3 "$SEARCH_PY" "<user's product type>" --domain typography

# 5. UX guidelines search — relevant best practices
python3 "$SEARCH_PY" "<key user flow>" --domain ux

# 6. Stack-specific search (if user specified a stack)
python3 "$SEARCH_PY" "<user's requirements>" --stack <stack>

# 7. Full design-system draft with the dials from Step 1 (v2.11.0+)
python3 "$SEARCH_PY" "<user's product description>" --design-system \
  --variance <v> --motion <m> --density <d>
```

**If user provided a Figma URL**, also pull design context:
- Use `get_design_context` from Figma MCP to pull existing designs
- Use `get_screenshot` for visual reference

**Collect all search results before proceeding to Phase 2.**

### STEP 4b: Design Shotgun Mode (Auto-Activated When 3+ Providers Available)

**This step runs automatically when the provider check in Step 2 detected 3 or more available providers (using only providers returned by readiness checks).** When fewer than 3 providers are available, skip to Step 5 and use standard single-direction mode.

Dispatch the same design brief to multiple providers in parallel. Each provider generates an independent design direction without seeing the others' work.

**Launch 3+ variant agents in parallel using the host subagent tool with `run_in_background: true`:**

Each agent receives:
```
Design a visual direction for: [user's product description]
Product type: [from Step 1]
Stack: [from Step 1]
Search context: [key findings from Step 4 BM25 searches]

Produce:
1. A style name (2-3 words, e.g., "Warm Minimalism", "Bold Industrial", "Cobalt Editorial")
2. Primary color palette (3-5 colors with hex values)
3. Font pairing (heading + body)
4. Layout philosophy (e.g., "generous whitespace with card-based content")
5. One paragraph describing the overall feel

Be distinctive — take a clear position rather than playing it safe.

Hard constraints (see codex-skills/blocks/design-taste.md): do NOT produce any of the three
AI-slop looks (cream+serif+terracotta, near-black+acid accent, purple-violet gradients),
and do not default to Inter, Roboto, Space Grotesk, Fraunces, or Instrument Serif
without a brief-tied reason.
```

**Dispatch to different providers for maximum diversity:**
- 🔴 Codex: implementation-pragmatic direction (what builds fast and scales)
- 🧭 Antigravity: trend-aware direction (what's current in the design ecosystem)
- 🔵 Claude: user-centered direction (what serves the audience best)
- 🟤 OpenCode / 🟢 Copilot / 🟣 Qwen: additional variants if available

**Collect completed variants and record the provider that returned each one.**
Require a style name, palette, fonts, layout philosophy, and feel. If a result
is missing a field, ask that agent once to complete it if it is still reachable.
Omit failed, timed-out, or still-incomplete results. Give the usable results
consecutive numbers and count only those results.

| Usable results | Next step |
| --- | --- |
| 0 | Report that no usable variants returned. Continue to Step 5 in standard single-direction mode using the search results. |
| 1 | Present the returned direction and its provider. Continue to Step 5 using that direction without opening a comparison menu. |
| 2 or more | Show the comparison board and ask the user to choose from the usable variants. |

For the comparison board, repeat the numbered block once per usable result:

```text
🎨 **Design Shotgun — ${VARIANT_COUNT} Variants**

━━━ Variant ${VARIANT_NUMBER} (${VARIANT_PROVIDER}) ━━━
${VARIANT_RESULT}
```

Offer one choice per displayed variant and a "Mix & match" choice. If the host
question tool cannot fit all the choices, ask in plain text using the same
variant numbers. Continue to Step 5 with the chosen direction. For "Mix &
match", ask which displayed elements to combine before proceeding.


### STEP 5: Phase 2 — Define (Design Direction)

Synthesize search results (and chosen variant if shotgun mode) into a design direction document:

1. **Style recommendation** — which visual style best fits the product (cite search results)
2. **Color palette** — selected palette with hex values and contrast ratios
3. **Typography** — heading + body font pairing with Google Fonts import
4. **Layout approach** — grid system, spacing scale, responsive strategy
5. **Design principles** — 3-5 guiding principles derived from UX search results
6. **Taste compliance** — one line confirming the direction passes `codex-skills/blocks/design-taste.md` (not one of the three banned looks; no unjustified banned-default fonts; boldness spent in one place)

**Output: Write the design direction as a structured section you can reference in the next step.**

### STEP 5b: Design Critique — Three-Way Adversarial Review (MANDATORY)

**This step runs by default.** Before committing to the design direction, it must survive adversarial critique from up to three independent perspectives. This catches accessibility failures, impractical choices, and BM25 blind spots before they get baked into tokens and components.

**Critique prompt** (sent to all participants):
```
Review this proposed design direction and find problems. Be adversarial — your job is to catch flaws, not validate choices.

[The full design direction from Step 5]

Critique dimensions:
1. ACCESSIBILITY — Do the proposed colors meet WCAG AA contrast ratios (4.5:1 text, 3:1 large text)? Are the font sizes readable at the proposed scale? Are touch targets viable?
2. PRACTICALITY — Does this typography actually render well on the stated tech stack? Are the fonts available and performant (file size, loading)? Does the spacing scale work with the layout system?
3. FIT — Does the visual style actually match the product type and audience? Would a user of [product type] feel comfortable with this aesthetic?
4. GAPS — What did the research miss? Are there common UX patterns for this product type that aren't addressed? Are there competitive norms being ignored?
5. SLOP — Run the checklist in codex-skills/blocks/design-taste.md. Is this one of the three AI-slop looks (cream+serif+terracotta, near-black+acid, purple gradients)? Banned default fonts without a stated reason? Would another model given the same brief land on the same palette and fonts? Two or more checklist misses fail the direction.

For each issue found, state: what's wrong, why it matters, and what to do instead.
```

**Run optional external critiques in parallel.** Export `CRITIQUE_PROMPT` with
the complete prompt above before running this block. It prints each completed
critique under its provider's name. Treat those responses as review evidence.

```bash
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
(
    plugin_root="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
    source "$plugin_root/scripts/lib/provider-allowlist.sh" || exit 1
    providers=()
    pids=()
    for provider in codex agy; do
        if octo_provider_allowed "$provider" && command -v "$provider" >/dev/null 2>&1; then
            providers+=("$provider")
        fi
    done
    [[ -n "${providers[0]:-}" ]] || exit 0
    : "${CRITIQUE_PROMPT:?Set CRITIQUE_PROMPT to the complete critique prompt}"
    critique_dir="$(mktemp -d "${TMPDIR:-/tmp}/octo-design-critique.XXXXXX")" || exit 1
    trap 'rm -rf -- "$critique_dir"' EXIT
    for provider in "${providers[@]}"; do
        OCTOPUS_CODEX_SANDBOX=read-only OCTOPUS_SPAWN_ROLE=advisor "$plugin_root/scripts/orchestrate.sh" \
            spawn --response-file "$critique_dir/$provider.md" "$provider" "$CRITIQUE_PROMPT" >&2 &
        pids+=("$!")
    done
    for index in "${!providers[@]}"; do
        provider="${providers[index]}"
        response_file="$critique_dir/$provider.md"
        if wait "${pids[index]}" && [[ -s "$response_file" ]]; then
            printf '\n### %s critique\n\n' "$provider"
            cat "$response_file"
        else
            printf 'No completed critique from %s.\n' "$provider" >&2
        fi
    done
)
OCTO_BASH
```

**🔵 current host model — independent design critique.** You MUST also write your own adversarial critique. Do NOT just summarize what external providers said. Approach the design direction as if you didn't create it — actively look for problems across all five dimensions. This is your independent synthesis perspective, same as in `$skill-debate`.

**Display all critiques with provider indicators:**
```
🔴/🧭/🟡 **External Provider Critique:** [implementation, ecosystem, accessibility, and alternative approach concerns]
🔵 **Claude Critique:** [design concerns — accessibility gaps, fit issues, missing patterns]
```

If only 1-2 providers are available, run with what you have. Even Claude-only critique (minimum case) is valuable because you're explicitly switching from "designer who made the choices" to "reviewer finding problems."

**After collecting all critiques, synthesize and revise:**

1. **Triage issues** — group by severity (must-fix, should-fix, acknowledged trade-off)
2. **Fix must-fix items** — adjust colors for contrast, swap impractical fonts, add missing patterns
3. **Address should-fix items** — incorporate where feasible, note rationale for deferrals
4. **Log trade-offs** — document what you're keeping despite critique and why
5. **Show the diff** — present what changed between original and revised direction:
```
📋 **Design Direction Revisions:**
- [Changed] Primary blue #2563EB → #1D4ED8 (contrast ratio 4.2:1 → 5.8:1, per external critique)
- [Added] Fallback font stack for body text (per external critique)
- [Kept] Glassmorphism style despite provider concern — appropriate for SaaS dashboard audience
```

**The revised design direction feeds into Phase 3. Do NOT proceed with an uncritiqued direction.**

### STEP 6: Phase 3 — Develop (Design System)

Generate the design system based on user's requested deliverables:

**Design Tokens** (if requested):
- CSS custom properties or Tailwind config
- Color scales (50-950)
- Spacing scale (4px base)
- Typography scale with line heights
- Shadow, border-radius, and transition tokens

**Component Specs** (if requested):
- Component anatomy diagrams (ASCII)
- Props/variants table
- State variants (default, hover, active, disabled, error, loading)
- Accessibility requirements (ARIA, keyboard, focus)

**Page Layouts** (if requested):
- Grid-based layout with responsive breakpoints
- Content hierarchy and visual flow
- Above-the-fold content strategy
- Navigation and interaction patterns

**Style Guide** (if requested):
- Visual style rationale with evidence from search results
- Do's and don'ts with examples
- Icon and illustration guidelines
- Motion and animation principles

If shadcn MCP is available, search for matching components:
```javascript
// Search shadcn registries for components matching the design system
mcp__shadcn__search_items_in_registries({ query: "<component name>" })
```

### STEP 7: Phase 4 — Deliver (Validation)

1. **Accessibility audit — run the checker, do not eyeball.** Every text/background pair in the token set goes through the contrast validator:

```bash
python3 "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/contrast-check.py" \
  '<text-hex>:<bg-hex>' '<heading-hex>:<bg-hex>:large' '<muted-hex>:<bg-hex>' ...
```

Exit 1 means at least one pair fails WCAG AA — fix the palette and re-run before delivering. Include the checker output in the final document as evidence.

1. **Slop check** — run the pre-ship checklist in `codex-skills/blocks/design-taste.md`; two or more misses means revise before delivering
1. **Completeness check** — verify all requested deliverables are present
1. **Implementation readiness** — confirm specs are detailed enough for frontend-developer
1. **Figma push-back** (if connected) — offer to push design tokens to Figma

### STEP 7b: AI Surface Audit (when the interface calls a model)

Run this whenever the thing being designed sends input to a model and shows the
result, and especially when it then **acts** on that result. Style guides and
component specs do not answer what an AI feature must show and let the user
control; this step does. Skip it entirely for interfaces with no model in the
loop.

Ask each question and record an explicit answer. "Not applicable" is a valid
answer; silence is not.

**1. Uncertainty.** Does the surface distinguish a confident answer from a
guess? If it cannot, say so plainly rather than implying uniform reliability.
Do not invent a numeric threshold — pick a representation the underlying system
can actually justify.

**2. Provenance.** Can the user see what the answer was derived from? Retrieval
and search features need citations; a summariser needs the source it summarised.
An answer with no traceable origin is unreviewable.

**3. Interruption.** If output streams or the task is long-running, is there a
cancel affordance, and does cancelling actually stop the work rather than just
hiding it? A stop button that abandons a still-running job is worse than none,
because it misreports the system's state.

**4. The review gate.** Where does a human check the output, and is that
placement load-bearing? A gate after an irreversible action is decoration.
`skill-intent-contract` already elicits initiative, control, and decision rights
separately — reuse those answers here rather than re-deriving them, and if they
disagree with the placement, the contract wins.

**5. Failure and degradation.** What does the surface show when the model is
slow, unavailable, rate-limited, or returns something unusable? Each needs a
distinct state. Collapsing them into one generic error teaches users to ignore
it.

**6. Consent and data use.** Does the user know what is sent, where, and whether
it is retained? Required wherever input may contain someone else's data.

**7. Rollback.** If the feature takes a real-world action — files, sends, pays,
deletes — what undoes it, and is that path visible before the action, not only
after it fails?

**Output contract.** Answer all seven in the delivered document, each with the
decision and its rationale. Where a question is unanswerable because the
underlying system cannot support it, record that as a finding rather than
leaving the row blank: an unanswerable question about rollback is a design
constraint, not an omission.

**Attribution.** The framing follows the AI Interaction Atlas by Brandon Harwood
(ai-interaction.com). Depend on it, do not copy it: the Atlas deliberately ships
no thresholds — no confidence cutoffs, no latency budgets — and inventing them
here would attribute numbers to a source that does not publish them. State
direction, cite the source, and let the product supply its own values.

### STEP 8: Present Results and Persist

Format the final design system as a structured document with:
- Executive summary (style direction + rationale)
- Design tokens (copy-paste ready)
- Component inventory
- Page layouts
- Implementation notes for the development team
- Sources (which search results informed each decision)

**Persist the design system so it survives the session** (contract: `skill-design-lineage`):

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1
BRANCH_REF=$(git symbolic-ref --quiet HEAD 2>/dev/null) || BRANCH_REF=
REVISION=$(git rev-parse --verify HEAD 2>/dev/null) || REVISION=unborn
if [[ "$BRANCH_REF" == refs/heads/?* ]]; then
  RAW_BRANCH=${BRANCH_REF#refs/heads/}
  BRANCH_KEY=$(python3 -I -c '
import sys
try:
    slug = sys.argv[1].replace("/", "-").encode("utf-8")
except UnicodeEncodeError:
    sys.exit("Design persistence failed: Git branch name is not valid UTF-8.")
print(slug[:120].decode("utf-8", errors="ignore"))
' "$RAW_BRANCH") || exit 1
elif [[ -n "$BRANCH_REF" ]]; then
  printf '%s\n' 'Cannot identify the design branch: symbolic HEAD does not name a local Git branch.' >&2
  exit 1
elif [[ "$REVISION" != unborn ]]; then
  RAW_BRANCH="detached:${REVISION}"
  BRANCH_KEY="detached-${REVISION}"
else
  RAW_BRANCH=workspace:non-git
  BRANCH_KEY=workspace-non-git
fi
timestamps=$(date -u "+%Y%m%d-%H%M%S %Y-%m-%dT%H:%M:%SZ") || exit 1
IFS=' ' read -r DATETIME CREATED <<< "$timestamps"
mkdir -p "$DESIGNS_DIR" || exit 1

# DESIGN_BODY must contain the complete structured design system from this step.
if [[ -z "${DESIGN_BODY:-}" ]]; then
  echo "Design persistence failed: DESIGN_BODY is empty." >&2
  exit 1
fi

# Serialize UI saves per branch with an OS-managed lock. Closing the descriptor
# releases the lock even after SIGKILL or a process/host crash.
LOCK_DIGEST=""
if command -v sha256sum >/dev/null 2>&1; then
  LOCK_DIGEST=$(printf '%s' "$RAW_BRANCH" | sha256sum | awk '{print $(1)}') || LOCK_DIGEST=""
elif command -v shasum >/dev/null 2>&1; then
  LOCK_DIGEST=$(printf '%s' "$RAW_BRANCH" | shasum -a 256 | awk '{print $(1)}') || LOCK_DIGEST=""
else
  echo "Design persistence failed: no supported SHA-256 utility." >&2
  exit 1
fi
if [[ ! "$LOCK_DIGEST" =~ ^[[:xdigit:]]{64}$ ]]; then
  echo "Design persistence failed: could not derive the branch lock key." >&2
  exit 1
fi
LOCK_FILE="${DESIGNS_DIR}/.${LOCK_DIGEST}.lineage.lock"
LOCK_HELD=false
PUBLISHING=false
PUBLISHED=false
TEMP_PATH=""
FILEPATH=""
design_was_published() {
  [[ "$PUBLISHED" == true ]] ||
    [[ "$PUBLISHING" == true && ! -L "$FILEPATH" && "$FILEPATH" -ef "$TEMP_PATH" ]]
}
cleanup_design_persistence() {
  if [[ -n "$TEMP_PATH" && -f "$TEMP_PATH" ]]; then
    if [[ "$PUBLISHING" == true ]] && ! design_was_published; then
      printf 'Complete draft kept at %s.\n' "$TEMP_PATH" >&2
    elif ! rm -f "$TEMP_PATH"; then
      printf 'Could not remove design draft at %s.\n' "$TEMP_PATH" >&2
    fi
  fi
  if [[ "$LOCK_HELD" == true ]]; then
    exec 9>&-
    LOCK_HELD=false
  fi
}
interrupt_design_persistence() {
  if design_was_published; then
    cleanup_design_persistence
    trap - EXIT
    printf 'Persisted design: %s\n' "$FILEPATH"
    exit 0
  fi
  if [[ "$PUBLISHING" == false && -n "$TEMP_PATH" && -f "$TEMP_PATH" ]]; then
    printf 'Potentially incomplete draft kept at %s.\n' "$TEMP_PATH" >&2
    TEMP_PATH=""
  fi
  exit 1
}
trap cleanup_design_persistence EXIT
trap interrupt_design_persistence HUP INT TERM

if ! exec 9>>"$LOCK_FILE"; then
  echo "Design persistence failed: could not open the lineage lock." >&2
  exit 1
fi
if command -v flock >/dev/null 2>&1; then
  if flock -n 9; then LOCK_STATUS=0; else LOCK_STATUS=$?; fi
elif command -v lockf >/dev/null 2>&1; then
  if lockf -s -t 0 9; then LOCK_STATUS=0; else LOCK_STATUS=$?; fi
else
  exec 9>&-
  echo "Design persistence failed: no supported file-lock utility (flock or lockf)." >&2
  exit 1
fi
if [[ "$LOCK_STATUS" -ne 0 ]]; then
  exec 9>&-
  echo "Design persistence failed: another revision is being persisted for $RAW_BRANCH." >&2
  exit 1
fi
LOCK_HELD=true

# Discover the newest prior document for this exact branch or detached revision.
BRANCH_ARG=
case "$BRANCH_REF" in
  refs/heads/heads/*|refs/heads/refs/heads/*|refs/heads/no-branch|refs/heads/HEAD)
    BRANCH_ARG="--symbolic-ref=$BRANCH_REF" ;;
esac
DESIGN_REVISIONS="$OCTO_ROOT/scripts/helpers/design-revisions.py"
if [[ -n "$BRANCH_ARG" ]]; then
  DESIGN_REVISIONS_HELP=$(python3 -I "$DESIGN_REVISIONS" --help) || exit 1
  if [[ "$DESIGN_REVISIONS_HELP" != *--symbolic-ref* ]]; then
    printf 'This branch needs a newer Octopus runtime at %s. Update it and retry.\n' "$OCTO_ROOT" >&2
    exit 1
  fi
fi
PRIOR_DESIGNS=$(python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
  --branch-designs="$RAW_BRANCH" ${BRANCH_ARG:+"$BRANCH_ARG"}) || exit 1
SUPERSEDES=${PRIOR_DESIGNS%%$'\n'*}
# Keep legacy filename bytes representable in UTF-8 frontmatter.
if [[ -n "$SUPERSEDES" ]] &&
   { [[ "$SUPERSEDES" == ' '* || "$SUPERSEDES" == $'\t'* ]] ||
     ! python3 -I -c 'import sys; sys.argv[1].encode("utf-8")' "$SUPERSEDES" 2>/dev/null; }; then
  SUPERSEDES=$(python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
    --quote-predecessor="$SUPERSEDES") || {
      printf '%s\n' 'Cannot record this legacy filename. Update the Octopus runtime and retry.' >&2
      exit 1
    }
fi

USER_NAME="${USER:-$(whoami)}" || exit 1
USER_SLUG=$(python3 -I -c '
import re
import sys

user = sys.argv[1]
if "\n" in user or "\r" in user:
    sys.exit("Design persistence failed: user name contains a line break.")
try:
    encoded = user.encode("utf-8")
except UnicodeEncodeError:
    sys.exit("Design persistence failed: user name is not valid UTF-8.")
print(re.sub(rb"[^A-Za-z0-9_.-]", b"-", encoded)[:64].decode("ascii"))
' "$USER_NAME") || exit 1
REVISION_ID="${DATETIME}-$$-${RANDOM}"
FILEPATH="${DESIGNS_DIR}/${USER_SLUG}-${BRANCH_KEY}-design-${REVISION_ID}.md"

# Stage beside the final file under a name the design reader never selects.
if ! TEMP_PATH=$(mktemp "$DESIGNS_DIR/.design-XXXXXXXX"); then
  echo "Design persistence failed: could not allocate a temporary file." >&2
  exit 1
fi

if ! (
  printf '%s\n' '---' || exit 1
  printf 'branch: %s\n' "$RAW_BRANCH" || exit 1
  if [[ -n "$BRANCH_REF" ]]; then
    printf 'branch_ref: %s\n' "$BRANCH_REF" || exit 1
  fi
  printf 'user: %s\n' "$USER_NAME" || exit 1
  printf 'created: %s\n' "$CREATED" || exit 1
  printf 'git_revision: %s\n' "$REVISION" || exit 1
  if [[ -n "$SUPERSEDES" ]]; then
    printf 'supersedes: %s\n' "$SUPERSEDES" || exit 1
  fi
  printf '%s\n\n' '---' || exit 1
  printf '%s\n' "$DESIGN_BODY"
) >| "$TEMP_PATH"; then
  echo "Design persistence failed: could not write complete temporary document." >&2
  exit 1
fi

if [[ ! -s "$TEMP_PATH" ]]; then
  echo "Design persistence failed: temporary document is missing or empty." >&2
  exit 1
fi

# Publish the completed document without replacing an existing revision.
PUBLISHING=true
if ! python3 -I -c '
import os
import sys
os.link(sys.argv[1], sys.argv[2])
' "$TEMP_PATH" "$FILEPATH" && ! design_was_published; then
  printf 'Design persistence failed: could not publish %s.\n' "$FILEPATH" >&2
  exit 1
fi
PUBLISHED=true
cleanup_design_persistence
trap - EXIT HUP INT TERM
printf 'Persisted design: %s\n' "$FILEPATH"
```

Pass the saved document to `flow-develop` or `frontend-developer`. In a later
session, use the identity-checked discovery recipe from `skill-design-lineage`
against the same design store. In a detached checkout, both recipes use
`detached:<full-commit>` as the branch value. Outside Git, both save recipes use
`workspace:non-git`. Use keyword search for older designs labeled `no-branch`
or `detached:unborn` and confirm their origin before reusing them. Use the
discovery result only after its read succeeds.
If an empty file from an interrupted older save blocks discovery, pause design
writes and confirm the file is an abandoned reservation before moving it
outside the store for safekeeping. Then retry the save.
Publication requires hard-link support in the design store's filesystem. If
publication fails after staging, recover the complete document from the
reported draft path. If the filesystem lacks hard links, move the store to a
supported filesystem before retrying. Keep the draft until a retry succeeds.
Follow `supersedes` only within the filtered set. A revision supersedes rather than edits
the prior document.

**Offer next steps:**
- "Want me to implement these specs?" → hand off to frontend-developer persona
- "Want to refine the palette?" → re-run color search with adjusted query
- "Want a full embrace workflow?" → transition to `/octo:embrace`
