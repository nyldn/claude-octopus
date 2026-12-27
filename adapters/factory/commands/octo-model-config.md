---
description: "Configure AI provider models for Claude Octopus workflows"
disable-model-invocation: true
---

# Model Configuration

**Your first output line MUST be:** `🐙 Octopus Model Config`

## STEP 0: Emit Banner (MANDATORY — run before AskUserQuestion or any other step)

```bash
echo "🐙 Octopus Model Config"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "provider | model | config | routing | cost"
```

**Preflight — Ensure plugin root is resolvable (run via Bash tool):**

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
if [[ ! -f "$OCTO_ROOT/scripts/orchestrate.sh" || ! -x "$OCTO_ROOT/scripts/orchestrate.sh" ]]; then
  helper="$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh"
  if [[ ! -x "$helper" ]]; then
    helper="$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/helpers/ensure-plugin-root.sh" -print -quit 2>/dev/null)"
  fi
  [[ -x "$helper" ]] && bash "$helper" >/dev/null 2>&1 || true
fi
test -f "$OCTO_ROOT/scripts/orchestrate.sh" && test -x "$OCTO_ROOT/scripts/orchestrate.sh" && echo "plugin-root:ok" || echo "plugin-root:missing"
```

If the output is `plugin-root:missing`, stop and ask the user to run `/octo-setup`.

Run this unconditionally — even when arguments are provided or when going to interactive wizard. The explicit bash block ensures the banner emits even when the command routes straight to `AskUserQuestion` (which historically skipped the inline-prose instruction and broke E2E pattern matching — see #301).

Interactive model configuration wizard. Detects installed providers, shows current settings, and guides users through configuration with AskUserQuestion.

## STEP 1: Detect & Display

Run a SINGLE comprehensive detection command:

```bash
echo "=== Provider Detection ==="
printf "codex:%s\n" "$(command -v codex >/dev/null 2>&1 && echo installed || echo missing)"
printf "agy:%s\n" "$(command -v agy >/dev/null 2>&1 && echo installed || echo missing)"
printf "perplexity:%s\n" "$([ -n "${PERPLEXITY_API_KEY:-}" ] && echo configured || echo missing)"
printf "openrouter:%s\n" "$([ -n "${OPENROUTER_API_KEY:-}" ] && echo configured || echo missing)"
printf "copilot:%s\n" "$(command -v copilot >/dev/null 2>&1 && echo installed || echo missing)"
printf "qwen:%s\n" "$(command -v qwen >/dev/null 2>&1 && echo installed || echo missing)"
printf "kimi:%s\n" "$(command -v kimi >/dev/null 2>&1 && echo installed || echo missing)"
printf "ollama:%s\n" "$(if command -v ollama >/dev/null 2>&1; then if curl -sf --connect-timeout 1 --max-time 3 http://localhost:11434/api/tags >/dev/null 2>&1; then echo running; else echo installed; fi; else echo missing; fi)"
printf "opencode:%s\n" "$(command -v opencode >/dev/null 2>&1 && echo installed || echo missing)"
echo "=== Config ==="
if [[ -f ~/.claude-octopus/config/providers.json ]]; then
  cat ~/.claude-octopus/config/providers.json
else
  echo "NO_CONFIG"
fi
echo "=== Env ==="
# Never print credential values: inspect os.environ by key and redact sensitive names.
python3 - <<'PY' || echo "env: python3 unavailable"
import os, re
secret = re.compile(r"(TOKEN|KEY|SECRET|PASS|AUTH|CREDENTIAL|WEBHOOK|COOKIE|BEARER|URL)", re.I)
found = False
for k in sorted(os.environ):
    if k == "CLAUDE_MODEL" or k.startswith("OCTOPUS_"):
        found = True
        if secret.search(k):
            print(f"{k}=<redacted>")
        else:
            val = os.environ[k].replace("\\", "\\\\").replace("\r", "\\r").replace("\n", "\\n")
            print(f"{k}={val}")
if not found:
    print("none")
PY
```

Then display a compact dashboard:

```
🐙 Octopus Model Config
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

Providers                          Status
  🔵 Claude (Sonnet/Opus)          Built-in ✓
  🔴 Codex (GPT-6.2 Sol)          [Installed ✓ / Missing ✗]  → current: <model>
  🧭 Antigravity (`agy`)           [Installed ✓ / Missing ✗]  → current: <model>
  🌙 Kimi Code                     [Installed ✓ / Missing ✗]  → current: <model alias>
  🟣 Perplexity                    [Configured ✓ / Not set]
  🟠 OpenRouter                    [Configured ✓ / Not set]
  ...other installed providers...

Phase Routing
  discover → <model>    define  → <model>
  develop  → <model>    deliver → <model>
  review   → <model>    security → <model>
  debate   → <model>    research → <model>

Cost Mode: <standard/budget/premium>
```

Only show providers that are installed or configured. Don't show rows for providers the user doesn't have.

## STEP 2: Route by Arguments

**If arguments were provided** (e.g., `/octo-model-config codex gpt-6.2-sol`), skip the interactive flow and execute the CLI-style command directly per the EXECUTION CONTRACT at the bottom.

**If no arguments**, proceed to the interactive wizard:

## STEP 3: Interactive Menu

```
AskUserQuestion({
  questions: [{
    question: "What would you like to configure?",
    header: "Model Config",
    multiSelect: false,
    options: [
      {label: "Provider defaults", description: "Set default models for Codex, Antigravity, OpenRouter, etc."},
      {label: "Phase routing", description: "Choose which model handles each workflow phase (discover, develop, review, etc.)"},
      {label: "Role routing overrides", description: "Route specific roles/personas such as researcher, logic-reviewer, or qa-reviewer"},
      {label: "Debate & multi-LLM", description: "Configure which providers participate in debates, parallel execution, and reviews"},
      {label: "Session provider availability", description: "Temporarily enable or disable providers for this Claude Code session"},
      {label: "Cost mode", description: "Switch between budget, standard, and premium model tiers"},
      {label: "Reset to defaults", description: "Reset all or specific provider configuration"}
    ]
  }]
})
```

### Route: Provider Defaults

Build options dynamically from detected providers. Only show providers that are installed/configured:

For Claude, fill the resolved default from the active cost mode and installed CLI, preserving configured pins. Opus 5.6 and Sonnet 5.6 require Claude Code 2.1.354+, Sonnet 5.5 requires 2.1.284+ and Opus 5.5 requires 2.1.280+. Older clients use their supported fallback.

```
AskUserQuestion({
  questions: [{
    question: "Which provider do you want to configure?",
    header: "Provider",
    multiSelect: false,
    options: [
      // Always show:
      {label: "🔵 Claude", description: "Resolved default: <resolved_claude_default>. Built-in provider."},
      // Only if codex installed:
      {label: "🔴 Codex (OpenAI)", description: "Current: <current_model> — handles implementation, reasoning"},
      // Only if agy installed:
      {label: "🧭 Antigravity (agy)", description: "Current: <current_model> — handles research and external-model review"},
      // Only if perplexity configured:
      {label: "🟣 Perplexity", description: "Current: <current_model> — handles web search, real-time data"},
      // Only if openrouter configured:
      {label: "🟠 OpenRouter", description: "Current: <current_model> — routes to GLM, Kimi, DeepSeek"},
      // Only if opencode installed:
      {label: "🟤 OpenCode", description: "Current: <current_model> — multi-provider router"},
      // Only if kimi installed:
      {label: "🌙 Kimi Code", description: "Current: <current_model> — aliases are declared in KIMI_CODE_HOME/config.toml"}
    ]
  }]
})
```

After provider selection, show model choices appropriate for that provider:

**Codex example:**
```
AskUserQuestion({
  questions: [{
    question: "Which Codex model should be the default?",
    header: "Codex Model",
    multiSelect: false,
    options: [
      {label: "gpt-6.2-sol", description: "Default Sol for complex coding, 2/10 USD per MTok input/output; needs Codex CLI 0.171.0+ and model access in your Codex client"},
      {label: "gpt-6.1-terra", description: "Visual reasoning and writing, 1/5 USD per MTok input/output; confirm access in your Codex client"},
      {label: "gpt-6-luna", description: "Focused tasks and budget checks, 0.10/0.50 USD per MTok input/output"},
      {label: "Custom", description: "Enter a custom model name"}
    ]
  }]
})
```

These GPT-6 models have a 1,050,000-token API context limit. Codex's effective
context depends on the client and its configuration. Inputs above 272,000 tokens
cost 2x input and 1.5x output for the whole request. The catalog also includes
`claude-sonnet-5-5`, selected for unpinned standard Claude seats on Claude Code
v2.1.284 through v2.1.353. Older clients retain their supported Sonnet default. Other
saved pins remain unchanged, apart from the Codex migration described below;
catalogue presence does not confirm account access. Catalog
specifications and sources are in `docs/MODEL-ROUTING-STRATEGY.md`.
GPT-6.1 Terra tools require Responses; the Chat Completions adapter accepts it
only with `--tool-policy none`. It supports `none` reasoning, unlike GPT-6.1 Sol.

`claude-opus-5-6` and `claude-sonnet-5-6` are the defaults for unpinned Claude
CLI seats on Claude Code v2.1.354 and newer, at the same standard prices as their 5.5
versions. When Octopus detects Amazon Bedrock, it uses earlier models by default.
Opus 5.6 requires 30-day provider retention unless the organization is approved to
use Opus 5.6 with zero data retention; an existing agreement may not cover it.
Enterprise administrators must enable both models.
On Google Cloud, Microsoft Foundry, Amazon Bedrock or a gateway, first check access,
quota, deployment names, data sharing, data region and fast-mode price for both
models, using the [Claude Code 2.1.354 notes](https://code.claude.com/docs/en/changelog#2-1-354)
and, for Opus 5.6 on Google Cloud, the [data-sharing rules](https://platform.claude.com/docs/en/build-with-claude/claude-models-on-google-cloud/google-managed#data-sharing).
Both models have [wider safety screening](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6#safeguards):
depending on the platform, an earlier model answers a flagged request, or it is refused.
Effort and auto-compact settings saved in Claude Code for 5.5 do not carry over.
Sonnet 5.6 returns an error if `CLAUDE_CODE_EXTRA_BODY`
sets thinking to `disabled` or `between_tools`; remove that setting, or pin Sonnet
5.5, which accepts `between_tools`.

To stay on 5.5, first unset `OCTOPUS_OPUS_MODEL`, `OCTOPUS_CLAUDE_MODEL` and
`CLAUDE_MODEL`, which override saved models. Then run this command with
`claude.opus claude-opus-5-5`, and again with `claude claude-sonnet-5-5`. These save
`providers.claude.opus` and `providers.claude.default`. Also check other models saved
under `providers.claude` (such as `opus_model`, `sonnet` or `sonnet_model`), session
pins (`overrides.claude`), and custom tier, phase or role routes. If one selects an
Opus or Sonnet version other than 5.5, change it to 5.5 in the same family. If you set
`OCTOPUS_CLAUDE_ALLOWED_MODELS`, include both 5.5 models. If you use eval routing, set `OCTOPUS_ROUTING_POLICY=off`, because it can choose Sonnet 5.6.

Setup used to save `claude-opus-5` and `claude-sonnet-5` in those two settings.
Opus seats ignore that saved Opus 5 value; pin Opus 5 with this command's
`claude.opus claude-opus-5` arguments, which save `providers.claude.opus_model`, or
with `OCTOPUS_OPUS_MODEL=claude-opus-5`. A saved Sonnet 5 stays in use until you
remove `providers.claude.default`.

This command saves only to `~/.claude-octopus/config/providers.json`. If
`OCTOPUS_PROVIDERS_CONFIG` selects another file, copy the Claude model keys it saves
into that file. If you copy `opus_model`, also remove `opus` from that file.

`claude-fable-5-2` is available through an explicit model-qualified Claude or
Claude SDK seat, or a session environment pin. It costs USD 8 per million input
tokens and USD 40 per million output tokens, needs Claude Code v2.1.321 or newer
on the CLI path, and retains the Fable security, input-size, effort and retry
guards. It requires 30-day provider retention.
It does not replace the existing Fable 5.1 escalation target.
`gpt-6-sol`, `gpt-6.1-sol` and `gpt-5.6-luna` remain available through Custom.
The release default is GPT-6.2 Sol, with GPT-6.1 Terra as fallback. Sol needs
Codex CLI v0.171.0 or newer. On an older CLI the Codex seat fails instead of
falling back to Terra; upgrade Codex or select another model explicitly.
Codex retires GPT-5.6 Sol (and its `gpt-5.6` alias) and GPT-5.6 Terra on
December 23, 2026. Octopus moves those IDs to GPT-6.2 Sol and GPT-6.1 Terra in
these saved `providers.json` fields: `.providers.codex.default`, `fallback`,
`mini`, `spark`, `reasoning` and `large_context`, and `.overrides.codex` (where
`--session` pins live). In `default`, `fallback`, `mini` and `.overrides.codex`
it also moves older IDs such as `gpt-5.5`, `gpt-5.3-codex`, `gpt-4o`
and `o1-*` to GPT-6.2 Sol (Codex mini IDs in `mini` go to GPT-5.6 Luna); `spark`, `reasoning` and
`large_context` move only the GPT-5.6 IDs. It does not
change saved role, phase or tier routes, environment pins such as
`OCTOPUS_CODEX_MODEL`, per-seat pins, or a file selected with
`OCTOPUS_PROVIDERS_CONFIG`; update any of those that name `gpt-5.6`,
`gpt-5.6-sol` or `gpt-5.6-terra` yourself.
Codex retired `gpt-5.3-codex-spark` on September 14, 2026. Any saved Codex
setting that selects it now runs `gpt-5.6-luna` with a warning; Octopus does not
rewrite the saved setting. Explicit pins such as `OCTOPUS_CODEX_MODEL` skip this
change, so replace Spark there yourself. `OCTOPUS_CODEX_ALLOWED_MODELS` still
applies, so add `gpt-5.6-luna` to it if you set one.
OpenAI shut down `o3` and `o3-pro` on December 11, 2026, and earlier shut
down `o3-mini`, `gpt-5.2-codex` and `gpt-5.1-codex-max`. Octopus does not
migrate pins to `o3`, `o3-pro` or `o3-mini`. These IDs are no longer offered in
the picker or selected automatically; existing explicit pins keep their
historical cost estimates but will fail at the provider, so replace them with
`gpt-6.2-sol` yourself.

`gpt-6.3-astra` is an explicit-only seat, like `gpt-6.2-astra`, and needs
Codex CLI 0.177.3 or newer. Codex ships it as its bundled default, but
Octopus keeps `gpt-6.2-sol` as the default and never selects Astra
automatically.

`gpt-6-astra` is intentionally absent from persistent provider defaults. For a
bounded Premium evaluation after Sol fails a hard acceptance test, configure
`tier premium codex gpt-6-astra`; Sol remains the ordinary seat and Astra is
limited to one architecture or strategy dispatch per run. Astra requires Codex
CLI v0.153.1 or newer and an `OCTOPUS_MAX_COST_USD` ceiling that covers the
projected list-price usage for the prompt. A direct
`OCTOPUS_CODEX_MODEL=gpt-6-astra` pin or exact `codex:gpt-6-astra` seat remains
available for explicit one-off use.

**OpenRouter example:**
```
AskUserQuestion({
  questions: [{
    question: "Which OpenRouter models do you want available?",
    header: "OpenRouter Models",
    multiSelect: true,
    options: [
      {label: "z-ai/glm-5", description: "GLM-5 - 204K context, 0.60/1.92 USD per MTok input/output, code review specialist"},
      {label: "moonshotai/kimi-k2.5", description: "Kimi K2.5 - 262K context, 0.60/3.00 USD per MTok input/output, research & multimodal"},
      {label: "deepseek/deepseek-v4-pro", description: "DeepSeek V4 Pro - 1M context, 0.888188/1.5082 USD estimated per MTok input/output, reasoning"},
      {label: "Custom", description: "Enter a custom model ID"}
    ]
  }]
})
```

**Kimi Code example:** enter the exact alias already declared under
`[models.<alias>]` in `$KIMI_CODE_HOME/config.toml` (default
`~/.kimi-code/config.toml`). Run `kimi` and enter `/login` first if the selected
provider has no configured API key or OAuth credential. A legacy keyring-only
session is not usable here; run `kimi` with the same `KIMI_CODE_HOME` and enter
`/login` again to create the current file-backed session.

After selection, apply the change:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" set <provider> <model>
```

Then confirm: `✓ Set <provider> default → <model>`

Offer to configure another provider or return to main menu.

### Route: Phase Routing

Show current routing as a visual table, then ask which phase to change:

```
AskUserQuestion({
  questions: [{
    question: "Which phase do you want to re-route?",
    header: "Phase Routing",
    multiSelect: false,
    options: [
      {label: "🔍 Discover", description: "Current: <model> — research & exploration"},
      {label: "🎯 Define", description: "Current: <model> — requirements & scope"},
      {label: "🛠️ Develop", description: "Current: <model> — implementation & building"},
      {label: "✅ Deliver", description: "Current: <model> — review & validation"},
      {label: "🔒 Security", description: "Current: <model> — security audits (default: GPT-6.2 Sol)"},
      {label: "💬 Debate", description: "Current: <model> — multi-AI deliberation"},
      {label: "📖 Review", description: "Current: <model> — code review"},
      {label: "🔬 Research", description: "Current: <model> — deep research (default: agy)"},
      {label: "⚡ Quick", description: "Current: <model> — fast ad-hoc tasks"}
    ]
  }]
})
```

After phase selection, show model options from ALL available providers (not just one):

```
AskUserQuestion({
  questions: [{
    question: "Which model should handle the <phase> phase?",
    header: "<Phase> Model",
    multiSelect: false,
    options: [
      // Show cross-provider options
      {label: "codex:default (gpt-6.2-sol)", description: "Frontier implementation and independent review"},
      {label: "codex:spark (gpt-5.6-luna)", description: "Budget-friendly quick checks and iteration"},
      {label: "agy:default", description: "Broad research, creative approaches"},
      {label: "agy:flash", description: "Fast Antigravity model tier"},
      // Only if openrouter configured:
      {label: "openrouter:glm5 (z-ai/glm-5)", description: "Code review specialist"},
      {label: "openrouter:kimi (kimi-k2.5)", description: "Research & multimodal"},
      {label: "Custom", description: "Enter a custom model or cross-provider reference"}
    ]
  }]
})
```

Apply:
```bash
jq --arg phase "<phase>" --arg model "<model>" \
  '.routing.phases[$phase] = $model' "$CONFIG_FILE" > "${CONFIG_FILE}.tmp.$$" && mv "${CONFIG_FILE}.tmp.$$" "$CONFIG_FILE"
```

Confirm and offer to route another phase.

### Route: Debate & Multi-LLM

This configures which providers participate in multi-LLM features:

```
AskUserQuestion({
  questions: [{
    question: "Which multi-LLM feature do you want to configure?",
    header: "Multi-LLM Config",
    multiSelect: false,
    options: [
      {label: "Debate participants", description: "Choose which 3-4 providers argue in /octo-debate"},
      {label: "Parallel execution providers", description: "Choose which providers run in /octo-parallel and /octo-multi"},
      {label: "Review providers", description: "Choose which providers contribute to /octo-review and /octo-staged-review"},
      {label: "Consensus threshold", description: "Set agreement % needed to ship (default: 75%)"}
    ]
  }]
})
```

**Debate participants:**
```
AskUserQuestion({
  questions: [{
    question: "Which providers should participate in debates? (Select 2-4)",
    header: "Debate Participants",
    multiSelect: true,
    options: [
      // Only show installed/configured providers
      {label: "🔵 Claude (Sonnet / Opus)", description: "Moderator. Resolved default: <resolved_claude_default>."},
      {label: "🔴 Codex (GPT-6.2 Sol)", description: "Independent implementation and edge-case review"},
      {label: "🧭 Antigravity (agy)", description: "Alternate model perspective via Antigravity CLI"},
      {label: "🟠 OpenRouter: GLM-5", description: "Code review specialist — quality focus"},
      {label: "🟠 OpenRouter: Kimi K2.5", description: "Research perspective — broad knowledge"},
      {label: "🟤 OpenCode", description: "Multi-model router — varied perspectives"}
    ]
  }]
})
```

Save debate config to providers.json under `.routing.features.debate`:
```bash
jq --argjson providers '["claude","codex","agy"]' \
  '.routing.features.debate = $providers' "$CONFIG_FILE" > "${CONFIG_FILE}.tmp.$$" && mv "${CONFIG_FILE}.tmp.$$" "$CONFIG_FILE"
```

**Parallel execution:** Same pattern — select which providers to include in `/octo-parallel` and `/octo-multi` dispatches.

**Review providers:** Select which providers contribute analysis to `/octo-review`.

**Consensus threshold:**
```
AskUserQuestion({
  questions: [{
    question: "What agreement threshold should be required before shipping?",
    header: "Consensus Threshold",
    multiSelect: false,
    options: [
      {label: "50% — Majority", description: "At least half of providers must agree"},
      {label: "75% — Strong consensus (default)", description: "Three-quarters agreement required"},
      {label: "100% — Unanimous", description: "All providers must agree (strict)"},
      {label: "Custom", description: "Enter a custom percentage"}
    ]
  }]
})
```

### Route: Cost Mode

```
AskUserQuestion({
  questions: [{
    question: "Which cost mode do you want?",
    header: "Cost Mode",
    multiSelect: false,
    options: [
      {label: "💰 Budget", description: "Use cheapest configured models, including gpt-5.6-luna — best for prototyping"},
      {label: "⚖️ Standard (current default)", description: "Balanced: use your configured defaults"},
      {label: "🚀 Premium", description: "Use best available models for every task — higher cost, best quality"}
    ]
  }]
})
```

Apply the selection with the shared helper:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" cost-mode <mode>
```

The helper persists the selection in `providers.json`. Do not edit the user's
shell profile. Use `/octo-model-config cost-mode budget|standard|premium` to
switch cost modes directly.

To configure which model or capability a provider uses in a tier:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" tier <budget|standard|premium> <provider> <model-or-capability>
```

When Premium is selected, offer these optional bounded judgment escalations
only when the matching provider tool is available:

- Claude: `tier premium claude claude-fable-5-1`
- Codex: `tier premium codex gpt-6-astra` (also explain the CLI and cost-ceiling requirements)

These choices add at most one architecture or strategy dispatch per run. They
do not replace the normal Premium models or add frontier models to review,
security, implementation, council, fleet, or fallback routes.


### Route: Role Routing Overrides

Use role routing when a specific persona or workflow role should use a different provider/model than the phase or provider default. Examples: route `researcher` to `agy:default`, route `logic-reviewer` to `codex:logic_review`, or route QA roles to a review model while implementation remains on the provider default.

Show current role overrides:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" show roles
```

Set or remove an override:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" route-role <role> <provider:capability-or-model>
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" unroute-role <role>
```

Role overrides are intentionally sparse. Do not restate defaults; add a role only when it needs deterministic routing different from the provider/persona default.

### Route: Session Provider Availability

Use this when the user wants to turn a provider off for the current session, for example when Codex quota is exhausted and they want Claude + Antigravity only.

First show the current allowlist:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" providers
```

Then ask which providers should be available:

```
AskUserQuestion({
  questions: [{
    question: "Which providers should Octopus use for this session?",
    header: "Providers",
    multiSelect: true,
    options: [
      {label: "Claude", description: "Built-in Claude providers"},
      {label: "Codex", description: "OpenAI Codex CLI"},
      {label: "Antigravity", description: "Google Antigravity CLI"},
      {label: "Copilot", description: "GitHub Copilot CLI"},
      {label: "Qwen", description: "Qwen Code CLI"},
      {label: "OpenCode", description: "OpenCode multi-provider router"},
      {label: "Perplexity", description: "Live web research via API key"},
      {label: "OpenRouter", description: "OpenRouter API models"}
    ]
  }]
})
```

Apply the selection as a session allowlist:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" allow <providers...> --session
```

Useful direct commands:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" disable codex --session
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" allow claude agy --session
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" clear-allowlist --session
```

Explain that `OCTO_ALLOWED_PROVIDERS` still wins when it is set in the shell environment.

### Route: Reset

```
AskUserQuestion({
  questions: [{
    question: "What do you want to reset?",
    header: "Reset",
    multiSelect: false,
    options: [
      {label: "Reset all", description: "Restore all providers and routing to defaults"},
      {label: "Reset Codex only", description: "Reset Codex to gpt-6.2-sol default"},
      {label: "Reset Antigravity only", description: "Reset Antigravity to its service-selected default"},
      {label: "Reset phase routing only", description: "Restore default phase-to-model mapping"},
      {label: "Cancel", description: "Go back without changing anything"}
    ]
  }]
})
```

## STEP 4: Loop or Exit

After each configuration change, offer:

```
AskUserQuestion({
  questions: [{
    question: "Configuration saved. What next?",
    header: "Next",
    multiSelect: false,
    options: [
      {label: "Configure something else", description: "Return to the main menu"},
      {label: "Show final config", description: "Display the complete updated configuration"},
      {label: "Done", description: "Exit model configuration"}
    ]
  }]
})
```

---

## CLI-STYLE EXECUTION CONTRACT (for direct arguments)

When invoked WITH arguments (e.g., `/octo-model-config codex gpt-6.2-sol`), skip the interactive flow and execute directly:

1. **Parse arguments** to determine action:
   - `show phases` → Display formatted phase routing table
   - `show roles` → Display explicit role routing overrides
   - `<provider> <model>` → Set model (persistent)
   - `<provider>.<capability> <model>` → Set capability-specific model
   - `<provider> <model> --session` → Save a model override
   - `phase <phase> <model>` → Set phase-specific model routing
   - `cost-mode <budget|standard|premium|status>` → Persist or inspect the active cost mode
   - `tier <budget|standard|premium> <provider> <model-or-capability>` → Configure a tier mapping
   - `route-role <role> <target>` → Set role/persona routing override
   - `unroute-role <role>` → Remove role/persona routing override
   - `providers` → Show current provider allowlist source and value
   - `allow <providers...> --session` → Use only these providers for the current session
   - `disable <providers...> --session` → Remove providers from the current session
   - `enable <providers...> --session` → Add providers to the current session allowlist
   - `clear-allowlist --session` → Restore default provider availability for the current session
   - `reset <provider|all>` → Reset to defaults

2. **Set Model** (`<provider> <model>` or with `--session`):
   ```bash
   "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" set "<provider>" "<model>" [--session]
   ```

   For TrustedRouter, `--session` writes `overrides.trustedrouter` to the home
   provider configuration. Sessions using that file read the saved override until
   it is changed or removed. See TrustedRouter setup in the provider guide for alternate config files.

   **Dot syntax** (`<provider>.<capability> <model>`):
   ```bash
   "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" set "<provider>.<capability>" "<model>"
   ```

3. **Set Phase Routing** (`phase <phase> <model>`):
   Validate phase name against: `discover`, `define`, `develop`, `deliver`, `quick`, `debate`, `review`, `security`, `research`.
   ```bash
   "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" route "<phase>" "<model>"
   ```

4. **Reset**: Use default values from the ensure_config block in `"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh"`.

5. **Provider Availability**: Use `"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" providers|allow|enable|disable|clear-allowlist`. These commands write to `~/.claude-octopus/config/provider-allowlist.<session>` by default. Global files are supported with `--global`, but prefer session scope unless the user explicitly asks for a persistent change.

6. **Cost Mode**: Use `"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" cost-mode <mode>`
   for the active selection and `"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/helpers/octo-model-config.sh" tier
   <mode> <provider> <target>` for per-provider tier mappings. The
   `OCTOPUS_COST_MODE` environment variable remains the highest-priority
   override. Explicit-only frontier targets are accepted only for their
   matching provider's Premium tier, where they configure bounded judgment
   escalation instead of replacing the literal tier model.

7. Always show confirmation and the updated value after any change.

### Validation Gates

- Provider names are validated against the canonical registry: `codex commandcode claude claude-sdk anthropic-api agy perplexity opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible openai-tools openai-compatible-agent cursor-agent grok qwen ollama copilot vibe kimi`. Aliases are canonicalized first; for example, `antigravity` becomes `agy`.
- Phase names validated against known list
- Model values reject empty strings, whitespace, shell metacharacters, and leading slashes. Provider-qualified targets such as `codex:default` are allowed.
- In dot syntax, the suffix is stored as a capability key without separate capability-name validation.
- Route and model writes use `jq --arg`, a temporary file, and `mv` for atomic replacement.

### Prohibited Actions

- Assuming configuration without reading the file
- Skipping validation of provider/phase names
- Using string interpolation in jq expressions
- Showing providers that aren't installed (in interactive mode)

The `anthropic-api` provider answers from text supplied in the prompt. It has
no file, browser, command, or coding tools. Use it for planning, research
synthesis, or review of supplied evidence. It requires an explicit
`ANTHROPIC_API_KEY` and Python 3. Its default is Sonnet 5.5 at high effort,
with `between_tools` thinking. At `xhigh` or `max`, automatic thinking uses
`adaptive`. Set `OCTOPUS_ANTHROPIC_API_THINKING=adaptive` to keep up-front
thinking at lower effort, or `between_tools` to require the API mode. An
incompatible explicit setting fails before a request. Claude Code and the
Agent SDK seat currently keep adaptive thinking on Sonnet 5.5. The seat also
accepts `claude-opus-5-5`, `claude-opus-5-6` and `claude-sonnet-5-6`, which
support adaptive thinking only.
