---
description: "Generate slide deck presentations from briefs or research"
disable-model-invocation: true
---

# Deck - Slide Deck Generator

**Your first output line MUST be:** `🐙 Octopus Deck Generator`

## Instructions

Read and follow the full skill instructions from:
`${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-deck/SKILL.md`

## Quick Usage

Just describe what you need:
```
"Create a pitch deck for our Series A"
"Build a 10-slide project update for leadership"
"Make a technical presentation about our API architecture"
```

## Pipeline

1. **Brief** — Clarify audience, slide count, and tone
2. **Research** — Optional context gathering (or bring your own content)
3. **Outline** — Slide-by-slide structure for your approval
4. **Render** — Use the selected presentation skill and optional house template
5. **Verify** — Inspect rendered slides, re-read titles, check data claims and report each slide's result

## Tips

- Provide as much context upfront to skip clarification questions
- Run `/octo-discover [topic]` first for research-heavy presentations
- The outline step lets you reshape the deck before rendering
- Add `--red-team` for a stakeholder objection pass before outline approval.
  It makes additional provider calls and produces draft answers plus a backup-slide checklist.
- Uses any suitable advertised renderer, including a standalone `pptx` skill
- Name a renderer and template in the request, or save them in
  `~/.claude-octopus/document-renderers.json`. See `docs/DOCUMENT-RENDERERS.md`
  in the installed Octopus root.

## Examples

```
/octo-deck investor pitch for AI-powered logistics startup
/octo-deck quarterly business review for engineering leadership
/octo-deck technical deep-dive on our microservices migration
/octo-deck --red-team board decision on next year's expansion
```
