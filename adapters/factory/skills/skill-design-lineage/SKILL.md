---
name: skill-design-lineage
description: "Persist design documents with branch tracking, revision chains, and cross-session discovery"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-design-lineage`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Design Document Lineage

When a design introduces or changes domain terms, load
`../blocks/domain-modeling.md`. Record each definition in the existing design
lineage artifact with its evidence source, checked time, and scope. A changed
definition invalidates dependent decisions. Link and reopen them instead of
leaving stale implementation guidance marked current.

## Overview

Persist design documents from brainstorming and planning sessions with branch tracking, revision chains, and cross-session discoverability. Design docs are immutable after creation -- new revisions supersede prior versions rather than editing in place.


## Storage Location

Designs are stored under `~/.claude-octopus/designs/by-project/<project-key>/`.
The key comes from the physical Git checkout root, or the current directory
outside Git. Two checkouts with the same directory name have separate stores.
Run the path helper from the checkout to find its store.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1
printf '%s\n' "$DESIGNS_DIR"
```

Older designs remain in `~/.claude-octopus/designs/<checkout-basename>/`.
That directory may contain files from several projects. To bring existing
designs into a new or empty store, pause design workflows for this checkout and
have the user identify the complete revision chains that belong to it. Create a
private temporary `MIGRATION_DIR` next to `DESIGNS_DIR`, outside the live store.
Copy each selected file with `cp -p` to keep modification times and filenames.
Verify that every selected file is present before publishing. Publication checks
all predecessor links in staging, including branch agreement when both designs
name a branch. Keep the original files.

Publish the validated directory in one rename. If either staging or publication
fails, keep staging outside the live store. A store with existing files,
including hidden lock or draft files, requires manual reconciliation. Report
the existing store and staging paths so the user can inspect them.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "${MIGRATION_DIR:?}" --publish-to "${DESIGNS_DIR:?}" || exit 1
```


## Filename Format

Design documents follow a strict naming convention:

```
{user}-{branch}-design-{datetime}.md
```

Where:
- `{user}` -- the current OS username (`$USER` or `whoami`)
- `{branch}` -- the current git branch with slashes replaced with dashes,
  or `no-branch` if Git cannot resolve `HEAD`
- `{datetime}` -- ISO 8601 compact timestamp (`YYYYMMDD-HHmmss`)

If that filename already exists, the new design adds a unique suffix before
`.md`. Both documents remain available in the revision history.

Example:
```
chris-feature-auth-refactor-design-20260321-143022.md
```

Resolution:
```bash
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || BRANCH=no-branch
BRANCH_SLUG=${BRANCH//\//-}
DATETIME=$(date -u +"%Y%m%d-%H%M%S") || exit 1
FILENAME="${USER}-${BRANCH_SLUG}-design-${DATETIME}.md"
```


## Design Document Template

Each design document contains YAML frontmatter followed by structured sections.

### Frontmatter Metadata

    ---
    branch: feature/auth-refactor
    user: chris
    created: 2026-03-21T14:30:22Z
    supersedes: chris-feature-auth-refactor-design-20260320-091500.md
    ---

Fields:
- `branch` -- the git branch at time of creation
- `user` -- the OS username who created the document
- `created` -- ISO 8601 timestamp of creation
- `supersedes` -- filename of the prior design document this revision replaces (omitted if this is the first design for the branch)

### Document Sections

```markdown
# Design: [Title]

## Problem Statement
[What problem does this design solve? Why does it matter?]

## Constraints
[Technical, timeline, resource, or organizational constraints that bound the solution space.]

## Approaches Considered
[List each approach evaluated, with brief pros/cons for each.]

### Approach A: [Name]
- **Pros:** ...
- **Cons:** ...

### Approach B: [Name]
- **Pros:** ...
- **Cons:** ...

## Recommendation
[Which approach is recommended and why. Include the key trade-off that drove the decision.]

## Open Questions
[Unresolved questions that may affect implementation or require follow-up.]
```


## Step 1: Save Design

After a brainstorm, planning, or define workflow produces design output, save it to the standard location with metadata. If the selected predecessor has an invalid history, report the problem and keep existing revisions intact.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1

BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || BRANCH=no-branch
if [[ -n "${SUPERSEDES:-}" ]]; then
    python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "$DESIGNS_DIR" \
        --history-from="$SUPERSEDES" --branch="$BRANCH" >/dev/null || exit 1
fi
BRANCH_SLUG=${BRANCH//\//-}
timestamps=$(date -u "+%Y%m%d-%H%M%S %Y-%m-%dT%H:%M:%SZ") || exit 1
IFS=' ' read -r DATETIME CREATED <<< "$timestamps"
mkdir -p "$DESIGNS_DIR" || exit 1
FILENAME="${USER}-${BRANCH_SLUG}-design-${DATETIME}.md"
FRONTMATTER_DELIMITER=---

FILEPATH=$(python3 -I -c '
import os
from pathlib import Path
import shutil
import sys
import tempfile

destination = Path(sys.argv[1])
with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".design-") as draft:
    shutil.copyfileobj(sys.stdin.buffer, draft)
    draft.flush()
    # Publish the complete document without replacing an existing revision.
    try:
        os.link(draft.name, destination)
    except FileExistsError:
        suffix = Path(draft.name).name[len(".design-"):]
        destination = destination.with_name(f"{destination.stem}-{suffix}.md")
        os.link(draft.name, destination)
print(destination)
' "$DESIGNS_DIR/$FILENAME" <<EOF
${FRONTMATTER_DELIMITER}
branch: ${BRANCH}
user: ${USER}
created: ${CREATED}
${SUPERSEDES:+supersedes: ${SUPERSEDES}}
${FRONTMATTER_DELIMITER}

# Design: [Title]

## Problem Statement
[Content from brainstorm/planning session]

## Constraints
[Identified constraints]

## Approaches Considered
[Evaluated approaches]

## Recommendation
[Selected approach and rationale]

## Open Questions
[Unresolved items]
EOF
) || exit 1
FILENAME="${FILEPATH##*/}"
printf 'Design saved to %s\n' "$FILEPATH"
```

Design docs are **read-only after creation**. To revise a design, create a new document with a `supersedes` reference to the prior version.


## Step 2: Discover Prior Designs

Before writing a new design, search for related prior designs using keyword matching.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1

# Search for designs matching keywords (case-insensitive)
KEYWORDS="auth refactor"
if [[ -z "$KEYWORDS" || "$KEYWORDS" == *$'\n'* ]]; then
    printf '%s\n' 'Enter one non-empty line of search text.' >&2
    exit 1
fi
grep -Fli -- "$KEYWORDS" "${DESIGNS_DIR}"/*.md 2>/dev/null | head -10
```

Constraints:
- Keyword search is limited to **10 results** to avoid overwhelming context
- Enter one non-empty line of literal text. Search ignores case.
- Only searches within the current checkout's design store

When prior designs are found, present them to the user:

```
Found 2 prior designs related to "auth refactor":
  1. chris-feature-auth-refactor-design-20260320-091500.md (2026-03-20)
  2. chris-main-design-20260315-140000.md (2026-03-15)

Would you like to review any of these before creating a new design?
```


## Step 3: Link Revision Chain

If a prior design exists for the same branch, use the newest matching document
as `SUPERSEDES` before saving the next revision. Compare the original branch in
the frontmatter because different branch names can share a filename slug.
Existing designs keep their original filenames.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || BRANCH=no-branch

BRANCH_DESIGNS=$(python3 -I - "$DESIGNS_DIR" "$BRANCH" <<'PY_DESIGNS'
from pathlib import Path
import sys

root = Path(sys.argv[1])
branch_field = f"branch: {sys.argv[2]}"
matches = []
for design in root.glob("*-design-*.md"):
    try:
        if not design.is_file() or "\n" in design.name:
            continue
        with design.open(encoding="utf-8") as document:
            if document.readline().rstrip("\n") != "---":
                continue
            branches = []
            for line in document:
                line = line.rstrip("\n")
                if line == "---":
                    if branches == [branch_field]:
                        matches.append((design.stat().st_mtime_ns, design.name))
                    break
                if line.startswith("branch:"):
                    branches.append(line)
    except (OSError, UnicodeError):
        continue

for _, name in sorted(matches, reverse=True)[:3]:
    print(name)
PY_DESIGNS
) || exit 1
SUPERSEDES=${BRANCH_DESIGNS%%$'\n'*}
```

This creates a linked chain of revisions:
```
v3 (supersedes: v2) -> v2 (supersedes: v1) -> v1 (no supersedes)
```

To walk the full revision history, start with the design just saved. In a fresh
shell, set `FILENAME` to the basename of the printed path and `DESIGNS_DIR` to
the design directory from Step 1. Follow `supersedes` only in the frontmatter.
If a revision is missing, unreadable, or part of a cycle, report the history as
incomplete. Also stop if a chain names different branches, even if the
revisions between them have no branch metadata. Older designs without branch
metadata can still be read.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "${DESIGNS_DIR:?}" --history-from="${FILENAME:?}"
```


## Step 4: Cross-Session Discovery

Downstream commands (deliver, review, develop) can auto-discover design context.
Run the lookup block from Step 3 in the same shell before running this block.
It returns up to three filenames for the current branch, newest first.

```bash
if [[ -n "$BRANCH_DESIGNS" ]]; then
  echo "Design context found for branch ${BRANCH}:"
  while IFS= read -r design; do
    printf '  - %s\n' "$design"
  done <<< "$BRANCH_DESIGNS"
  DESIGN_CONTEXT=$(<"${DESIGNS_DIR}/${SUPERSEDES}")
fi
```

Downstream skills should check for designs before starting work:
- **flow-discover**: Check for existing designs to avoid duplicate research
- **flow-define**: Incorporate prior design constraints into requirements
- **flow-develop**: Read the recommended approach from the latest design
- **skill-brainstorm**: Surface prior designs as starting context


## Step 5: Drift Check

Use when the user asks whether the code still matches the saved designs. The
check is read-only: never edit code or designs while running it.

List the current design of each revision chain, newest first. A design named
in another design's `supersedes` field is history and is skipped. At most ten
designs are checked per run. A chain that is incomplete or names different
branches stops selection before any designs are compared.

If the requested designs are still in the legacy store, report the comparison
as incomplete. Use the Storage Location migration procedure as a separate step
before rerunning the read-only comparison.

```bash
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1

DRIFT_DESIGNS=$(python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "$DESIGNS_DIR") || exit 1
printf '%s\n' "$DRIFT_DESIGNS"
```

If selection fails, include its diagnostics in the report once checkout ownership
is confirmed. Stop the check without comparing designs, since an unreadable
revision could supersede a readable one. Otherwise, proceed one design at a time:

1. List the files, symbols, fields, commands and settings the design names. Use
   search for any without a path, and note them so the next revision can add the
   paths.
2. Read the current code. Do not rely on memory or earlier summaries.
3. Report only differences:
   - behavior the design describes that the code lacks
   - data shapes missing fields the design specifies
   - fixed values where the design asks for computed or configurable ones
   - a different pattern, library or boundary from the one the design recommends
   - code inside the design's scope that the design does not cover
4. If the design or a source file cannot be read, mark the design `Incomplete`,
   never `No drift found`.

After confirming checkout ownership, create a unique report file:

```bash
DRIFT_TIMESTAMP=$(date -u +%Y%m%dT%H%M%SZ) || exit 1
mkdir -p -- "${DESIGNS_DIR}/drift" || exit 1
DRIFT_REPORT=$(mktemp "${DESIGNS_DIR}/drift/drift-${DRIFT_TIMESTAMP}-XXXXXX") || exit 1
printf '%s\n' "$DRIFT_REPORT"
```

Include one section per design with its filename, then each difference with
`file:line` evidence, `No drift found` or `Incomplete`. Give the user the path.
The user decides whether the code or the design should change. Save design
changes as new revisions.


## Caps and Limits

- **Max 50 design docs per checkout** -- when the limit is reached, warn the user and suggest archiving old designs
- **Keyword search limited to 10 results** -- prevents context overload
- **Drift check limited to 10 designs per run** -- the newest of each revision chain
- **Design doc template max 500 lines** -- encourages concise, actionable designs

Cap enforcement:
```bash
DOC_COUNT=$(ls "${DESIGNS_DIR}"/*.md 2>/dev/null | wc -l | tr -d ' ')
if [[ "$DOC_COUNT" -ge 50 ]]; then
  echo "Warning: ${DOC_COUNT} design docs in ${DESIGNS_DIR}. Consider archiving old designs."
fi
```


## Integration Notes

### Works With
- **flow-discover** -- Design docs capture research findings for persistence
- **flow-define** -- Design constraints feed into requirement definitions
- **skill-brainstorm** -- Brainstorm output can be saved as a design document
- **skill-thought-partner** -- Exploration sessions can produce design artifacts

### Downstream Discovery
- **flow-develop** -- Reads latest design before implementation
- **flow-deliver** -- References design decisions during review
- **skill-code-review** -- Checks implementation against design recommendations

### Immutability Rule
Design docs are **read-only after creation**. To update a design:
1. Create a new design document
2. Set `supersedes` to the prior document's filename
3. The prior document remains unchanged for audit trail

This ensures a complete history of design evolution is always available.
