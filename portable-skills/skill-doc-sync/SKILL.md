---
name: skill-doc-sync
description: "Post-ship doc sync across project markdown. Use when: sync docs, update docs, document changes, release notes."
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-doc-sync`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Post-Ship Documentation Synchronization

Automated documentation synchronization for the Deliver phase. After code is committed and a PR is created, this skill reads all `.md` files in the project, cross-references the diff, auto-updates factual content, checks cross-doc consistency, and updates the PR body.


## Caps

- **Max 30 doc files scanned** — skip files beyond the cap, warn the user
- **Never clobber CHANGELOG** — append only, never delete existing entries
- **Ask user before changing narrative/philosophy sections** — risky changes require confirmation


## Step 1: Discover Docs

Find all `.md` files in the project root (max depth 2), skipping `node_modules/` and `.git/`.

```bash
# Discover all markdown files (max depth 2, skip noise directories)
DOC_FILES=$(find . -maxdepth 2 -name '*.md' \
  -not -path './node_modules/*' \
  -not -path './.git/*' \
  -not -path './vendor/*' \
  -not -path './.claude/*' \
  2>/dev/null | head -30)

DOC_COUNT=$(echo "$DOC_FILES" | wc -l | tr -d ' ')
echo "Found $DOC_COUNT doc files to scan (cap: 30)"

if [[ "$DOC_COUNT" -ge 30 ]]; then
  echo "WARNING: Doc file cap reached (30). Some files may be skipped."
fi
```

Read each discovered doc file so you have their current content in context.


## Step 2: Cross-Reference Diff

Compare with the previous commit on `main` or `master`. On a feature
branch, use a merge base with a local or fetched default branch. If the
comparison fails, stop before editing documentation.

```bash
BRANCH=$(git rev-parse --abbrev-ref HEAD) || exit 1
if [[ "$BRANCH" == "main" || "$BRANCH" == "master" ]]; then
  comparison=HEAD~1
else
  comparison=
  for base_ref in refs/heads/main refs/heads/master refs/remotes/origin/HEAD \
                  refs/remotes/origin/main refs/remotes/origin/master; do
    if base_commit=$(git merge-base HEAD "$base_ref" 2>/dev/null); then
      comparison="$base_commit..HEAD"
      break
    fi
  done
  if [[ -z "$comparison" ]]; then
    printf '%s\n' 'Doc Sync could not find a comparison base. Fetch the default branch and retry.' >&2
    exit 1
  fi
fi
DIFF_STAT=$(git diff --stat "$comparison" --) || exit 1
DIFF_FULL=$(git diff "$comparison" --) || exit 1
printf '%s\n' "$DIFF_STAT"
```

For each doc file, check whether any paths, function names, counts, or version numbers mentioned in the doc were affected by the diff.


## Step 3: Auto-Update Factual Corrections

Fix paths, counts, table entries, and version numbers automatically. These are mechanical changes that do not alter meaning.

Before editing any doc in Steps 3–8, inspect its staged and unstaged changes.
Skip files with existing edits and tell the user which files were skipped.
Keep a list of the exact paths you change for the commit in Step 9.

**Auto-update targets:**
- File paths that were renamed or moved in the diff
- Numeric counts (e.g., "42 tests" when the number changed)
- Version strings (e.g., `v9.5.0` when `package.json` bumped)
- Table entries referencing renamed or removed items
- Import/require paths that changed

**WHY:** Stale factual references erode trust in documentation. A user who sees a wrong path or count will doubt everything else in the doc.


## Step 4: Risky Change Detection

Flag narrative, philosophy, or security-related doc sections for user confirmation. Do NOT auto-edit these.

**Risky categories (require user approval):**
- Sections with headings containing: "Philosophy", "Principles", "Vision", "Mission", "Security", "Threat Model", "Architecture Decision"
- Paragraphs that express opinion, strategy, or rationale (not just facts)
- Content under `## Why` or `## Rationale` headings
- Any changes to `SECURITY.md` or `CONTRIBUTING.md` beyond version bumps

**WHY:** Narrative and philosophy sections reflect human judgment. Silently rewriting them risks misrepresenting the project's intent.

When risky changes are detected, present them to the user:
```
The following doc sections may need updating but contain narrative/philosophy content.
I will NOT auto-edit these. Please review and confirm each change:

1. README.md ## Philosophy — mentions "single-binary deployment" but diff adds Docker support
2. SECURITY.md ## Threat Model — new auth endpoint not documented

Approve changes? (list numbers to approve, or "skip all")
```


## Step 5: CHANGELOG Voice Polish

Apply the "sell test" to every CHANGELOG entry: **"Would a user reading this bullet think 'oh nice, I want to try that'?"**

**Rules:**
- Lead with the user benefit, not the implementation detail
- Use active voice ("Add X" not "X was added")
- Keep bullets under 120 characters
- Never delete existing CHANGELOG entries (append only)
- Group by: Added, Changed, Fixed, Removed (Keep a Changelog format)

**Example transformations:**
```
BAD:  "Refactored spawn_agent to use parameter expansion instead of basename"
GOOD: "Speed up agent spawning by eliminating 750 subshell forks (92% reduction)"

BAD:  "Added SUPPORTS_MCP_ELICITATION flag"
GOOD: "Support MCP elicitation for richer interactive prompts (CC v2.1.76+)"
```

**WHY:** The CHANGELOG is marketing copy for developers. Every bullet should make someone want to upgrade.


## Step 6: Cross-Doc Consistency

Check that key values are aligned across all documentation files.

**Consistency checks:**
- Version numbers match across `README.md`, `CLAUDE.md`, `package.json`, `CHANGELOG.md`, and any other files referencing the current version
- Feature lists in README match what is actually implemented (cross-reference with command/skill directories)
- Badge URLs and shield.io references are up to date
- Links between docs are not broken (relative path references)
- Command counts and skill counts match actual directory listings

```bash
# Example: check version consistency
PKG_VERSION=$(grep '"version"' package.json | head -1 | sed 's/.*"version": *"//' | sed 's/".*//')
echo "package.json version: $PKG_VERSION"

# Check README mentions this version
if ! grep -q "$PKG_VERSION" README.md 2>/dev/null; then
  echo "WARNING: README.md does not mention version $PKG_VERSION"
fi

# Check CHANGELOG has an entry for this version
if ! grep -q "$PKG_VERSION" CHANGELOG.md 2>/dev/null; then
  echo "WARNING: CHANGELOG.md has no entry for version $PKG_VERSION"
fi
```


## Step 7: Discoverability Check

Ensure every documentation file is reachable from `README.md` or `CLAUDE.md`. Orphaned docs are invisible docs.

**Check:**
- Every `.md` file in the project should be linked from either `README.md` or `CLAUDE.md` (directly or transitively through another linked doc)
- Flag orphaned docs that have no inbound links
- Suggest where to add links for orphaned docs

**WHY:** Documentation that cannot be found does not exist from the user's perspective. Every doc must be one or two clicks from the entry points.


## Step 8: TODOS.md Update

Update the project's task tracking based on the diff.

**Actions:**
- Mark completed items: scan TODO/FIXME/HACK comments that were removed in the diff and mark corresponding items as done
- Flag new deferred work: scan TODO/FIXME/HACK comments that were added in the diff and create new tracking entries
- Update completion percentages if the project uses progress tracking

```bash
# Find new TODOs added in the diff
NEW_TODOS=$(echo "$DIFF_FULL" | grep '^+' | grep -iE 'TODO|FIXME|HACK' | grep -v '^+++' || true)
if [[ -n "$NEW_TODOS" ]]; then
  echo "New TODOs found in diff:"
  echo "$NEW_TODOS"
fi

# Find TODOs removed in the diff
REMOVED_TODOS=$(echo "$DIFF_FULL" | grep '^-' | grep -iE 'TODO|FIXME|HACK' | grep -v '^---' || true)
if [[ -n "$REMOVED_TODOS" ]]; then
  echo "Resolved TODOs (removed in diff):"
  echo "$REMOVED_TODOS"
fi
```


## Step 9: Commit Doc Changes

Commit the files recorded during this run. Add each repository-relative file
path as a separately quoted argument after `set --`. Leave the list empty if
this run made no edits.

```bash
set --
if [ "$#" -eq 0 ]; then
  printf '%s\n' 'No documentation changes needed.'
else
  git --literal-pathspecs add -- "$@" || exit 1
  git --literal-pathspecs commit --only -m "docs: post-ship documentation sync" -- "$@" || exit 1
  printf '%s\n' 'Documentation sync committed.'
fi
```

If staging or committing fails, report the failure and preserve the edits for
recovery. Continue to the PR summary only after a successful commit.

If the current branch has an open PR, write a concise Markdown summary of this
run to a private scratch file and set `DOC_SYNC_SUMMARY_FILE` to its path.
Include the documentation changed and the checks run. Run this block from the
same branch, with the installed Octopus root available in `OCTO_ROOT` or the
host's plugin root variable. Skip this step for branches without an open PR.
The recipe detects changes between its two PR reads. A concurrent edit after
the final read can still be overwritten by GitHub's full-body update.

```bash
(
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/octopus-doc-sync.XXXXXX") || exit 1
  trap 'rm -rf -- "$scratch"' EXIT
  gh pr view --json url,state,body > "$scratch/pr.json" || exit 1
  state=$(jq -er '.state' "$scratch/pr.json") || exit 1
  [[ "$state" == OPEN ]] || exit 0
  pr_url=$(jq -er '.url | strings | select(length > 0)' "$scratch/pr.json") || exit 1

  python3 -I - "$scratch/pr.json" "${DOC_SYNC_SUMMARY_FILE:?}" > "$scratch/body.md" <<'PY_DOC_SYNC' || exit 1
import json
from pathlib import Path
import re
import sys

start = "<!-- octopus-doc-sync:start -->"
end = "<!-- octopus-doc-sync:end -->"
body = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["body"] or ""
summary = Path(sys.argv[2]).read_text(encoding="utf-8").strip()
if not summary or start in summary or end in summary:
    sys.exit("Doc Sync needs a nonempty summary without section markers.")

section = f"{start}\n## Documentation sync\n\n{summary}\n{end}"
markers = list(re.finditer(r"(?m)^<!-- octopus-doc-sync:(start|end) -->\r?$", body))
if not markers:
    separator = "\n" if body.endswith("\n") else "\n\n" if body else ""
    updated = f"{body}{separator}{section}\n"
elif [marker.group(1) for marker in markers] == ["start", "end"]:
    begin, finish = markers
    updated = body[:begin.start()] + section + body[finish.end():]
else:
    sys.exit("Doc Sync section markers in the PR body are incomplete or duplicated.")

if updated != body:
    sys.stdout.buffer.write(updated.encode("utf-8"))
PY_DOC_SYNC
  gh pr view "$pr_url" --json url,state,body > "$scratch/current.json" || exit 1
  if ! cmp -s "$scratch/pr.json" "$scratch/current.json"; then
    printf '%s\n' 'The PR changed after Doc Sync read its description. Rerun this step.' >&2
    exit 1
  fi
  [[ -s "$scratch/body.md" ]] || exit 0
  pr_path='^https://([A-Za-z0-9.-]+)/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([1-9][0-9]*)$'
  if ! [[ "$pr_url" =~ $pr_path ]]; then
    printf '%s\n' 'Could not identify the GitHub host, repository, and PR number.' >&2
    exit 1
  fi
  pr_host=${BASH_REMATCH[1]}
  pr_repo=${BASH_REMATCH[2]}
  pr_number=${BASH_REMATCH[3]}
  plugin_root="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}}"
  if [[ "$plugin_root" != /* || ! -x "$plugin_root/scripts/safe-gh-comment.sh" ]]; then
    printf '%s\n' 'Could not find the installed Octopus GitHub safety helper.' >&2
    exit 1
  fi
  GH_HOST="$pr_host" "$plugin_root/scripts/safe-gh-comment.sh" --repo "$pr_repo" \
    pr-edit "$pr_number" "$scratch/body.md" >/dev/null || exit 1
  printf 'Updated PR documentation summary.\n'
)
```


## Integration

This skill is designed to work as a sub-step of `flow-deliver`. After validation and review are complete, invoke doc-sync to ensure documentation stays current with the shipped code.

**Invocation from flow-deliver:**
```
After PR creation and CI passes:
1. Run doc-sync to update documentation
2. Push doc changes to the PR branch
3. Re-run CI if doc changes affect tests
```

**Standalone invocation:**
```
User: "sync docs"
User: "update documentation after merge"
User: "document changes from last release"
```
