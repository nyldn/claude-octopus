---
description: "Design System & Product Reverse-Engineering - Extract tokens, components, architecture, and PRDs from codebases or live products"
disable-model-invocation: true
---

# /octo-extract - Design System & Product Reverse-Engineering

**Your first output line MUST be:** `🐙 Octopus Extract`

For full extraction schemas, detection heuristics, z-index analysis templates, pipeline pseudocode, feature-scoping JSON examples, and error code tables, read [`docs/references/extract-reference.md`](../docs/references/extract-reference.md) on demand.

## 🤖 INSTRUCTIONS FOR CLAUDE

When the user invokes `/octo-extract <target> [options]`, execute the steps below in order.

### Step 0: PDF Page Selection (if target is PDF)

If `<target>` is a local `.pdf` file with more than 10 pages, estimate page count and ask the user via `AskUserQuestion` whether to extract **First 10 pages** (`1-10`), **Specific pages** (custom range), or **All pages** before reading the PDF.

### Step 1: Validate Input & Check Dependencies

Parse `<target>` (URL or local directory/file path) and optional flags (`--mode`, `--depth`, `--storybook`, `--output`, `--ignore`, `--multi-ai`, `--with-debate`, `--debate-rounds`, `--feature`, `--detect-features`, `--feature-scope`).

**Check Claude Octopus availability with the Bash tool.** Run the shared live readiness
check because extraction may use an external provider:

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
provider_helper="$OCTO_ROOT/scripts/helpers/check-providers.sh"
if [[ ! -x "$provider_helper" ]]; then
  echo "ERROR: Claude Octopus provider readiness helper is unavailable. Run /octo-setup." >&2
  exit 1
fi

PROVIDER_STATUS="$(OCTOPUS_PREFLIGHT_PROBE=1 "$provider_helper" 2>/dev/null || true)"
printf '%s\n' "$PROVIDER_STATUS"

READY_EXTERNAL="$(printf '%s\n' "$PROVIDER_STATUS" |
  awk -F: '$(1) !~ /^claude($|-)/ && $(2) == "available" { print $(1) }')"
if [[ -z "$READY_EXTERNAL" ]]; then
  echo "No external provider is ready. Continuing extraction with Claude only."
  echo "Run /octo-setup to configure an external provider."
fi
```

Treat the emitted `provider:status` lines and `READY_EXTERNAL` as authoritative.
Do not re-detect binaries or credentials inside this command.

### Step 2: Intent Capture (Interactive Questions)

Unless already specified via CLI flags, use `AskUserQuestion` to collect:
1. **Extract Mode**: `design` (tokens, components, Storybook), `product` (architecture, features, PRDs), `both` (recommended), or `auto`.
2. **Audience** (multi-select): Designers, Frontend Engineers, Product/Leadership, AI Agents.
3. **Source Priority**: `code` (recommended), `ui` (live UI computed styles), or `both`.
4. **Depth**: `quick` (<2 min), `standard` (2-5 min), or `deep` (5-15 min, multi-AI consensus).

Wait for user answers before proceeding and record them in `00_intent/answers.json`.

### Step 2.5: Feature Selection (For Large Codebases)

If `<target>` contains 500+ source files or `--detect-features` was passed:
- Detect features by directory structure (`features/`, `modules/`, `services/`) and domain keywords (see [`docs/references/extract-reference.md`](../docs/references/extract-reference.md)).
- Ask the user via `AskUserQuestion` whether to extract **Specific feature**, **All features (separate outputs)**, or **Full codebase**, and whether to exclude tests/docs/stories.
- If `--feature <name>` or `--feature-scope <json>` was passed, scope extraction directly to matching files.

### Step 3: Auto-Detection Phase

Inspect `<target>` to detect framework/stack, styling system (`tailwind.config.*`, CSS variables, theme files, tokens JSON), component patterns, services/routes/data stores, and existing Storybook setup. Write a concise summary to `00_intent/detection-report.md`.

### Step 4: Execution Strategy Selection

Select the pipeline based on mode, depth, and `READY_EXTERNAL`:
- **Design pipelines**: Token extraction (W3C JSON, CSS variables, TypeScript/Tailwind exports), component inventory (`components.csv`, `components.json`, `patterns.md`), optional Storybook scaffold (`--storybook true`).
- **Product pipelines**: Service boundaries, API endpoints, data models, C4/Mermaid architecture diagrams, feature inventory, PRD, user stories, implementation plan.
- **Multi-AI consensus / `--with-debate`**: Only dispatch to ready external providers from `READY_EXTERNAL` unless `--multi-ai off` was requested. Log disagreements in `90_evidence/disagreements.md` (and `10_design/debate-audit-trail.md` when `--with-debate` is active).

### Step 4.5: Z-index and Stacking Context Analysis (Optional)

When extracting design systems from UI-heavy codebases (or when requested), scan CSS/Tailwind/styled declarations for `z-index` values and stacking-context triggers (`transform`, `opacity < 1`, `filter`, `isolation: isolate`, fixed/sticky headers/modals), flag conflicts, and write `10_design/z-index-analysis.md`. See [`docs/references/extract-reference.md`](../docs/references/extract-reference.md) for the report template.

### Step 5: Execute Extraction Pipelines

Run enabled phases in order and write outputs under `${outputDir}/${projectName}/${timestamp}/`:
- **Phase 5.1 — Design Tokens**: Extract code-defined tokens first (`theme.*`, `tailwind.config.*`, `:root` CSS vars, `tokens.json`), assign provenance & confidence (`code-defined`, `css-variable`, `inferred`), and write `10_design/tokens.{json,css,md}` plus `90_evidence/token-sources.json`.
- **Phase 5.2 — Component Analysis**: Discover components, extract props/variants/usage counts, and write `10_design/components.{csv,json}` and `10_design/patterns.md`.
- **Phase 5.3 — Storybook Scaffold** (when `--storybook true`): Create `10_design/storybook/` config and starter stories for top components.
- **Phase 5.4 — Architecture Extraction**: Map service boundaries, API endpoints, data models, and dependency graphs into `20_product/architecture.md` and `20_product/architecture.mmd`.
- **Phase 5.5 — Feature Inventory & PRD**: Generate `20_product/feature-inventory.md`, `20_product/PRD.md`, `20_product/user-stories.md`, `20_product/api-contracts.md`, and `20_product/implementation-plan.md`.

### Step 6: Quality Gates & Validation

Verify before finalizing and write `90_evidence/quality-report.md`:
- **Gate 1 (Tokens)**: Fail if design mode extracted 0 tokens; warn if `<10` code-defined tokens.
- **Gate 2 (Components)**: Report extracted vs estimated component count; warn if coverage `<50%`.
- **Gate 3 (Consensus)**: When multi-AI consensus ran, check agreement rate against threshold (default `67%`) and surface disagreements.
- **Gate 4 (Architecture)**: Flag missing service or data-store coverage in product mode.

### Step 7: Generate Final Outputs & Summary

Write `${outputDir}/README.md` with navigation links to `00_intent/`, `10_design/`, `20_product/`, and `90_evidence/`, plus `metadata.json`, then report a concise summary of extracted counts, quality gate status, and next steps.

---

## Options Reference

| Option | Values | Default | Description |
|--------|--------|---------|-------------|
| `--mode` | `design`, `product`, `both`, `auto` | `auto` | What to extract |
| `--depth` | `quick`, `standard`, `deep` | `standard` | Analysis thoroughness |
| `--storybook` | `true`, `false` | `true` | Generate Storybook scaffold |
| `--output` | path | `./octopus-extract` | Output directory |
| `--ignore` | glob patterns | Common build dirs | Files to exclude |
| `--multi-ai` | `true`, `false` (`off`), `force` | `auto` | Multi-provider mode (`off` skips external provider dispatch) |
| `--with-debate` | flag | `false` | Enable multi-AI debate for token validation |
| `--debate-rounds` | number | `2` | Debate rounds (requires `--with-debate`) |
| `--feature` | string | - | Extract a specific feature only |
| `--detect-features` | flag | `false` | Auto-detect features and generate index |
| `--feature-scope` | JSON string | - | Custom feature scope definition |

## Output Structure

```text
octopus-extract/<project-name>/<timestamp>/
├── README.md, metadata.json
├── 00_intent/   (answers.json, intent-contract.md, detection-report.md)
├── 10_design/   (tokens.*, components.*, patterns.md, storybook/, debate-audit-trail.md)
├── 20_product/  (architecture.md, architecture.mmd, feature-inventory.md, PRD.md, user-stories.md)
└── 90_evidence/ (quality-report.md, disagreements.md, extraction-log.md, token-sources.json)
```

## Safety & Privacy

- **Exclude secrets before sending context**: Never pass `.env` files, private keys, or credentials to external providers.
- **External dispatch control**: `--multi-ai off` skips additional external provider dispatch (the active host model still runs).
- **URL extraction**: Fetch only public content unless explicitly configured.

## Related Commands & Reference

- Full schemas, templates, feature keywords, and error codes: [`docs/references/extract-reference.md`](../docs/references/extract-reference.md)
- `/octo-setup` — Configure multi-AI providers
- `/octo-review` — Review extracted outputs for quality
- `/octo-deliver` — Validate extraction results
