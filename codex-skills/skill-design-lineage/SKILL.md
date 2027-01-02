---
name: skill-design-lineage
description: "Persist design documents with branch tracking, revision chains, and cross-session discovery"
metadata:
  short-description: "Track design revisions and the decisions behind them"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-design-lineage` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Design Document Lineage

When a design introduces or changes domain terms, load
`codex-skills/blocks/domain-modeling.md`. Record each definition in the existing design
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
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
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
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "${MIGRATION_DIR:?}" --publish-to "${DESIGNS_DIR:?}" || exit 1
```


## Filename Format

Design documents follow a strict naming convention:

```
{user}-{branch}-design-{datetime}.md
```

Where:
- `{user}` -- the current OS username (`$USER` or `whoami`)
- `{branch}` -- the current Git branch, including before the first commit,
  with slashes replaced with dashes. Detached checkouts use
  `detached-<full-commit>` in the filename and `detached:<full-commit>` in the
  metadata. Outside Git, the filename uses `workspace-non-git` and the
  metadata uses `workspace:non-git`. Use keyword search for older detached
  designs labeled `HEAD` and for legacy `no-branch` or `detached:unborn`
  designs. Confirm their origin before reusing them.
- `{datetime}` -- ISO 8601 compact timestamp (`YYYYMMDD-HHmmss`)

If that filename already exists, the new design adds a unique suffix before
`.md`. Both documents remain available in the revision history.

Example:
```
chris-feature-auth-refactor-design-20260321-143022.md
```

The save recipe limits the username to 64 bytes and the branch slug to 120
UTF-8 bytes in the filename. The frontmatter preserves the full username,
branch name, and symbolic ref.


## Design Document Template

Each design document contains YAML frontmatter followed by structured sections.

### Frontmatter Metadata

    ---
    branch: feature/auth-refactor
    branch_ref: refs/heads/feature/auth-refactor
    user: chris
    created: 2026-03-21T14:30:22Z
    supersedes: chris-feature-auth-refactor-design-20260320-091500.md
    ---

Fields:
- `branch` -- the Git branch, detached commit, or non-Git workspace at creation
- `branch_ref` -- the full symbolic Git ref, when available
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
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1

BRANCH_REF=$(git symbolic-ref --quiet HEAD 2>/dev/null) || BRANCH_REF=
if [[ "$BRANCH_REF" == refs/heads/?* ]]; then
    BRANCH=${BRANCH_REF#refs/heads/}
elif [[ -n "$BRANCH_REF" ]]; then
    printf '%s\n' 'Cannot identify the design branch: symbolic HEAD does not name a local Git branch.' >&2
    exit 1
elif REVISION=$(git rev-parse --verify HEAD 2>/dev/null); then
    BRANCH="detached:$REVISION"
else
    BRANCH=workspace:non-git
fi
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
SUPERSEDES_FIELD=${SUPERSEDES:-}
if [[ -n "$SUPERSEDES_FIELD" ]]; then
    python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
        --history-from="$SUPERSEDES" --branch="$BRANCH" ${BRANCH_ARG:+"$BRANCH_ARG"} >/dev/null || exit 1
    # Keep legacy filename bytes representable in UTF-8 frontmatter.
    if [[ "$SUPERSEDES" == ' '* || "$SUPERSEDES" == $'\t'* ]] ||
       ! python3 -I -c 'import sys; sys.argv[1].encode("utf-8")' "$SUPERSEDES" 2>/dev/null; then
        SUPERSEDES_FIELD=$(python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
            --quote-predecessor="$SUPERSEDES") || {
                printf '%s\n' 'Cannot record this legacy filename. Update the Octopus runtime and retry.' >&2
                exit 1
            }
    fi
fi
timestamps=$(date -u "+%Y%m%d-%H%M%S %Y-%m-%dT%H:%M:%SZ") || exit 1
IFS=' ' read -r DATETIME CREATED <<< "$timestamps"
mkdir -p "$DESIGNS_DIR" || exit 1
FRONTMATTER_DELIMITER=---
USER_NAME="${USER:-$(whoami)}" || exit 1

FILEPATH=$(python3 -I -c '
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

directory, user, branch, timestamp = sys.argv[1:]
if "\n" in user or "\r" in user:
    sys.exit("Design save failed: user name contains a line break.")
try:
    user.encode("utf-8")
except UnicodeEncodeError:
    sys.exit("Design save failed: user name is not valid UTF-8.")
user_slug = re.sub(r"[^A-Za-z0-9_.-]", "-", user)[:64]
try:
    slug = branch.replace("/", "-").replace(":", "-").encode("utf-8")
except UnicodeEncodeError:
    sys.exit("Design save failed: Git branch name is not valid UTF-8.")
slug = slug[:120].decode("utf-8", errors="ignore")
destination = Path(directory) / f"{user_slug}-{slug}-design-{timestamp}.md"
# Validate UTF-8 while staging, preserving the submitted line endings.
sys.stdin.reconfigure(encoding="utf-8", errors="strict", newline="")
draft = tempfile.NamedTemporaryFile(
    mode="w", encoding="utf-8", newline="",
    dir=destination.parent, prefix=".design-", delete=False,
)
try:
    with draft:
        shutil.copyfileobj(sys.stdin, draft)
except (OSError, KeyboardInterrupt, UnicodeDecodeError) as error:
    os.unlink(draft.name)
    if isinstance(error, UnicodeDecodeError):
        sys.exit("Design save failed: design document is not valid UTF-8.")
    raise

# Publish the complete document without replacing an existing revision.
try:
    try:
        os.link(draft.name, destination)
    except FileExistsError:
        suffix = Path(draft.name).name[len(".design-"):]
        destination = destination.with_name(f"{destination.stem}-{suffix}.md")
        os.link(draft.name, destination)
except (OSError, KeyboardInterrupt) as error:
    sys.exit(f"Design save failed: {error}\nComplete draft kept at {draft.name}.")
try:
    os.unlink(draft.name)
except FileNotFoundError:
    pass
except OSError as error:
    print(f"Could not remove design draft at {draft.name}: {error}", file=sys.stderr)
print(destination)
' "$DESIGNS_DIR" "$USER_NAME" "$BRANCH" "$DATETIME" <<EOF
${FRONTMATTER_DELIMITER}
branch: ${BRANCH}
${BRANCH_REF:+branch_ref: ${BRANCH_REF}}
user: ${USER_NAME}
created: ${CREATED}
${SUPERSEDES_FIELD:+supersedes: ${SUPERSEDES_FIELD}}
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
If publication fails, use the reported draft path to recover the complete document.


## Step 2: Discover Prior Designs

Before writing a new design, search for related prior designs using keyword matching.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1

# Search for designs matching keywords (case-insensitive)
KEYWORDS="auth refactor"
if [[ -z "$KEYWORDS" || "$KEYWORDS" == *$'\n'* ]]; then
    printf '%s\n' 'Enter one non-empty line of search text.' >&2
    exit 1
fi
(
    set -o pipefail
    shopt -s nullglob
    # A missing path can be hidden behind an inaccessible parent directory.
    existing="$DESIGNS_DIR"
    while [[ "$existing" == */* && "$existing" != / && ! -e "$existing" && ! -L "$existing" ]]; do
        existing=${existing%/*}
        existing=${existing:-/}
    done
    if [[ ! -d "$existing" || ! -x "$existing" ||
          ( "$existing" == "$DESIGNS_DIR" && ! -r "$existing" ) ]]; then
        printf 'Cannot read the design store: %s\n' "$DESIGNS_DIR" >&2
        exit 1
    fi
    [[ "$existing" == "$DESIGNS_DIR" ]] || exit 0
    designs=("$DESIGNS_DIR"/*.md)
    (("${#designs[@]}" > 0)) || exit 0
    for design in "${designs[@]}"; do
        if [[ ! -f "$design" ]]; then
            printf 'Cannot search a non-regular design file: %s\n' "$design" >&2
            exit 1
        fi
    done
    # Read every result so grep can finish, even when only ten paths are displayed.
    { grep -Fli -- "$KEYWORDS" "${designs[@]}" || [[ $? -eq 1 ]]; } | sed -n '1,10p'
)
```

Constraints:
- Keyword search is limited to **10 results** to avoid overwhelming context
- Enter one non-empty line of literal text. Search ignores case.
- Only searches within the current checkout's design store
- An empty store or a search with no matches returns no paths. If reading a design fails, report the error.

When prior designs are found, present them to the user:

```
Found 2 prior designs related to "auth refactor":
  1. chris-feature-auth-refactor-design-20260320-091500.md (2026-03-20)
  2. chris-main-design-20260315-140000.md (2026-03-15)

Would you like to review any of these before creating a new design?
```


## Step 3: Link Revision Chain

If a prior design exists for the same branch, use its current revision as
`SUPERSEDES` before saving the next revision. Concurrent saves can create
separate revisions from the same predecessor. When the branch has multiple
chain heads, use the most recently updated one. Compare the
original branch in the frontmatter because different branch names can share a
filename slug. Existing designs keep their original filenames.
If a design file's metadata cannot be read, fix it before choosing a
predecessor. That file could be the current revision.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1
BRANCH_REF=$(git symbolic-ref --quiet HEAD 2>/dev/null) || BRANCH_REF=
if [[ "$BRANCH_REF" == refs/heads/?* ]]; then
    BRANCH=${BRANCH_REF#refs/heads/}
elif [[ -n "$BRANCH_REF" ]]; then
    printf '%s\n' 'Cannot identify the design branch: symbolic HEAD does not name a local Git branch.' >&2
    exit 1
elif REVISION=$(git rev-parse --verify HEAD 2>/dev/null); then
    BRANCH="detached:$REVISION"
else
    BRANCH=workspace:non-git
fi
BRANCH_ARG=
case "$BRANCH_REF" in
    refs/heads/heads/*|refs/heads/refs/heads/*|refs/heads/no-branch|refs/heads/HEAD)
        BRANCH_ARG="--symbolic-ref=$BRANCH_REF" ;;
esac
if [[ -n "$BRANCH_ARG" ]]; then
    DESIGN_REVISIONS_HELP=$(python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" --help) || exit 1
    if [[ "$DESIGN_REVISIONS_HELP" != *--symbolic-ref* ]]; then
        printf 'This branch needs a newer Octopus runtime at %s. Update it and retry.\n' "$OCTO_ROOT" >&2
        exit 1
    fi
fi
BRANCH_DESIGNS=$(python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "$DESIGNS_DIR" \
    --branch-designs="$BRANCH" ${BRANCH_ARG:+"$BRANCH_ARG"}) || exit 1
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
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "${DESIGNS_DIR:?}" --history-from="${FILENAME:?}"
```


### Recover a cross-branch link from an older Octopus version

Older versions could save a link between branch names that differed only by
leading or trailing non-ASCII whitespace. They could also record `no-branch`
before a branch's first commit or a `heads/` or `refs/heads/` prefix when ref
names were ambiguous. A legacy value with one of those prefixes can also name
a different literal branch. Octopus keeps it separate from an exact symbolic
branch. Keyword search still finds these designs. Pause design writes and back
up the complete store outside the live location. Confirm the branch of each
affected record in the revision
chain. In a separate copy, set `branch` and `branch_ref` for all confirmed
records before validating the chain. For a record confirmed to belong to
`topic`, use `branch: topic` and `branch_ref: refs/heads/topic`. Preserve
`supersedes` links between records confirmed to be on the same branch. Keep
the original backup and validate the corrected chain before replacing the
affected records. Resume writes with the updated recipes.

If validation reports that two revisions name different branches, pause design
writes and keep a complete backup outside the live design store. In a separate copy, check the stored
branch names and ask the user which history the affected design belongs to.
Update its `supersedes` entry to a verified same-branch predecessor, or remove
that entry if it begins a separate chain. Keep both designs and their branch
names. Set `CORRECTED_STORE` to the path of the corrected copy. Validate every
chain before replacing the affected record with the corrected copy. Keep the
backup and get the user's approval before replacing the live record.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
python3 -I "$OCTO_ROOT/scripts/helpers/design-revisions.py" "${CORRECTED_STORE:?}"
```


## Step 4: Cross-Session Discovery

Downstream commands (deliver, review, develop) can auto-discover design context.
Run this block to select and read the current revision. The lookup provides up
to three filenames for the current branch and captures the selected revision's
file identity before reading its context. Update the Octopus runtime if it
does not support identity-checked discovery.

Older versions can look up `no-branch` both before the first commit and
outside Git. After a rollback, use keyword search to find newer revisions and
pass the saved file directly as context. Leave that store read-only until you
restore the matching runtime so later saves keep the same branch identity.
Quoted `supersedes` fields also require the updated design reader. A rollback
to an older reader can interrupt history lookup and store-wide drift checks
when a revision links to a legacy filename with leading whitespace. Read
the document directly for context and restore the updated reader before
running those checks or saving more revisions in that store.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DESIGNS_DIR=$(bash "$OCTO_ROOT/scripts/helpers/design-storage-path.sh") || exit 1
BRANCH_REF=$(git symbolic-ref --quiet HEAD 2>/dev/null) || BRANCH_REF=
if [[ "$BRANCH_REF" == refs/heads/?* ]]; then
    BRANCH=${BRANCH_REF#refs/heads/}
elif [[ -n "$BRANCH_REF" ]]; then
    printf '%s\n' 'Cannot identify the design branch: symbolic HEAD does not name a local Git branch.' >&2
    exit 1
elif REVISION=$(git rev-parse --verify HEAD 2>/dev/null); then
    BRANCH="detached:$REVISION"
else
    BRANCH=workspace:non-git
fi
BRANCH_ARG=
case "$BRANCH_REF" in
    refs/heads/heads/*|refs/heads/refs/heads/*|refs/heads/no-branch|refs/heads/HEAD)
        BRANCH_ARG="--symbolic-ref=$BRANCH_REF" ;;
esac

BRANCH_DESIGNS=
SUPERSEDES=
DESIGN_IDENTITY=
DESIGN_CONTEXT=
DESIGN_REVISIONS="$OCTO_ROOT/scripts/helpers/design-revisions.py"
DESIGN_REVISIONS_HELP=$(python3 -I "$DESIGN_REVISIONS" --help) || exit 1
if [[ -n "$BRANCH_ARG" && "$DESIGN_REVISIONS_HELP" != *--symbolic-ref* ]]; then
    printf 'This branch needs a newer Octopus runtime at %s. Update it and retry.\n' "$OCTO_ROOT" >&2
    exit 1
fi
if [[ "$DESIGN_REVISIONS_HELP" != *--with-identity* ||
      "$DESIGN_REVISIONS_HELP" != *--read-design* ||
      "$DESIGN_REVISIONS_HELP" != *--identity* ]]; then
  # The legacy lookup can tell us whether there is any context to load.
  BRANCH_SELECTION=$(python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
    --branch-designs="$BRANCH" ${BRANCH_ARG:+"$BRANCH_ARG"}) || exit 1
  if [[ -n "$BRANCH_SELECTION" ]]; then
    printf 'Design discovery needs a newer Octopus runtime at %s. Update it and retry.\n' "$OCTO_ROOT" >&2
    exit 1
  fi
else
  BRANCH_SELECTION=$(python3 -I "$DESIGN_REVISIONS" "$DESIGNS_DIR" \
    --branch-designs="$BRANCH" ${BRANCH_ARG:+"$BRANCH_ARG"} --with-identity) || exit 1
fi

if [[ -n "$BRANCH_SELECTION" ]]; then
  DESIGN_IDENTITY=${BRANCH_SELECTION%%$'\n'*}
  BRANCH_DESIGNS=${BRANCH_SELECTION#*$'\n'}
  SUPERSEDES=${BRANCH_DESIGNS%%$'\n'*}
  DESIGN_CONTEXT=$(python3 -I "$DESIGN_REVISIONS" "${DESIGNS_DIR:?}" \
    --read-design="${SUPERSEDES:?}" --branch="${BRANCH:?}" ${BRANCH_ARG:+"$BRANCH_ARG"} --identity="${DESIGN_IDENTITY:?}") || exit 1
  echo "Design context found for branch ${BRANCH}:"
  while IFS= read -r design; do
    printf '  - %s\n' "$design"
  done <<< "$BRANCH_DESIGNS"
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
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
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
