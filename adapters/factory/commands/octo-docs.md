---
description: "Document delivery with export to PPTX, DOCX, PDF formats"
disable-model-invocation: true
---

# Docs - Document Delivery Skill

**Your first output line MUST be:** `🐙 Octopus Document Delivery`

## Instructions

Read and follow the full skill instructions from:
`${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-doc-delivery/SKILL.md`

## Quick Usage

Just use natural language:
```
"Create a technical document for the API architecture"
"Generate presentation slides for the project review"
"Export the research findings to PDF"
```

## Supported Formats

- **PPTX**: PowerPoint presentations
- **DOCX**: Word documents
- **PDF**: Portable documents
- **Markdown**: Documentation files

## Document Types

- Technical specifications
- Architecture diagrams
- Project presentations
- Research reports
- Design proposals
- User guides

## Natural Language Examples

```
"Create a presentation about our microservices architecture"
"Generate a technical specification document for the API"
"Export the debate results to a PDF report"
```
