---
name: skill-doc-sync
description: "Post-ship doc sync across project markdown. Use when: sync docs, update docs, document changes, release notes."
metadata:
  short-description: "Update project documentation to match completed changes"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-doc-sync` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Post-Ship Documentation Synchronization

Automated documentation synchronization for the Deliver phase. After code is committed and a PR is created, this skill reads all `.md` files in the project, cross-references the diff, auto-updates factual content, checks cross-doc consistency, and updates the PR body.


## Caps

- **Max 30 doc files scanned** — skip files beyond the cap, warn the user
- **Never clobber CHANGELOG** — append only, never delete existing entries
- **Ask user before changing narrative/philosophy sections** — risky changes require confirmation


## Step 1: Discover Docs

Find regular Markdown files in the project root and one level of subdirectories.
Skip the dependency, Git and Claude Code directories at the project root.

```bash
python3 -I - <<'PY_DISCOVER' || exit 1
from itertools import islice
import json
import os

excluded = {".git", ".claude", "node_modules", "vendor"}
limit = 30


def documents(directory, scan_children):
    with os.scandir(directory) as entries:
        ordered = sorted(entries, key=lambda entry: entry.name)
    for entry in ordered:
        if entry.name.endswith(".md") and entry.is_file(follow_symlinks=False):
            yield entry.path
        elif scan_children and entry.name not in excluded and entry.is_dir(follow_symlinks=False):
            yield from documents(entry.path, scan_children=False)


paths = list(islice(documents(".", scan_children=True), limit + 1))
print(f"Found {min(len(paths), limit)} doc files to scan (cap: {limit})")
if len(paths) > limit:
    print(f"WARNING: Doc file cap reached ({limit}). Some files were skipped.")
for path in paths[:limit]:
    print(json.dumps(path))
PY_DISCOVER
```

Read the listed paths as JSON strings so filenames containing whitespace or
newlines stay intact. If discovery fails, report the error and stop before
editing documentation.


## Step 2: Cross-Reference Diff

Compare the current commit with its parent on the default branch. With an
`origin` remote, make a bounded, noninteractive lookup of the default branch
name and use its already-fetched ref. The lookup does not fetch or change Git
refs. If the lookup is unavailable, fall back to the cached `origin/HEAD`,
or use a conventional fetched or local `main` or `master` when the cache is
missing. Report the local ref used when the lookup is unavailable. On a feature
branch, use the merge base with the selected default. If that ref shares no
history with the current commit, stop before editing documentation. Both
comparisons use committed content.

Keep the printed Bash assignments for the checkout, branch and commit. Restore
them in Step 9 if it runs in a fresh shell.

```bash
# Keep any trailing newlines in the path through command substitution.
checkout_root=$(git rev-parse --show-toplevel && printf '.') || exit 1
checkout_root=${checkout_root%$'\n.'}
branch_ref=$(git symbolic-ref --quiet HEAD 2>/dev/null) || branch_ref=
head_commit=$(git rev-parse --verify HEAD^{commit}) || exit 1
default_ref=
offline_comparison=
if git remote get-url origin >/dev/null 2>&1; then
  advertised_refs=$(
    plugin_root="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
    if ! source "$plugin_root/scripts/lib/heartbeat.sh" >/dev/null 2>&1; then
      printf '%s\n' 'Doc Sync could not load the helper for the remote lookup.' >&2
      exit 1
    fi
    # OpenSSH can read from the controlling terminal even with stdin closed.
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
      run_with_timeout --portable-supervisor 5 \
      git -c credential.interactive=never ls-remote --symref origin HEAD </dev/null 2>/dev/null
  ) || advertised_refs=
  while IFS=$'\t' read -r advertised head_label; do
    if [[ "$head_label" == HEAD && "$advertised" == 'ref: refs/heads/'?* ]]; then
      default_ref=refs/remotes/origin/${advertised#ref: refs/heads/}
      if ! git rev-parse --verify --quiet "${default_ref}^{commit}" >/dev/null; then
        printf '%s\n' 'Doc Sync could not find the advertised default branch locally. Fetch it and retry.' >&2
        exit 1
      fi
      break
    fi
  done <<< "$advertised_refs"
  [[ -n "$default_ref" ]] || offline_comparison=1
fi
if [[ -z "$default_ref" ]]; then
  default_ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) || default_ref=
fi
default_branch_ref=
if [[ "$default_ref" == refs/remotes/origin/?* ]] &&
   git rev-parse --verify --quiet "${default_ref}^{commit}" >/dev/null; then
  default_branch_ref=refs/heads/${default_ref#refs/remotes/origin/}
else
  default_ref=
fi
if [[ -n "$default_branch_ref" && "$branch_ref" == "$default_branch_ref" ]] ||
   [[ -z "$default_branch_ref" && ( "$branch_ref" == refs/heads/main || "$branch_ref" == refs/heads/master ) ]]; then
  base_commit=$(git rev-parse --verify "${head_commit}^") || exit 1
  base_ref=$branch_ref
elif [[ -n "$default_ref" ]]; then
  base_ref=$default_ref
  if ! base_commit=$(git merge-base "$head_commit" "$base_ref" 2>/dev/null); then
    printf 'Doc Sync could not find a comparison base with %s. Fetch the default branch and retry.\n' "$base_ref" >&2
    exit 1
  fi
else
  base_commit=
  for base_ref in refs/remotes/origin/main refs/remotes/origin/master refs/heads/main refs/heads/master; do
    if base_commit=$(git merge-base "$head_commit" "$base_ref" 2>/dev/null); then
      break
    fi
  done
  if [[ -z "$base_commit" ]]; then
    printf '%s\n' 'Doc Sync could not find a comparison base. Fetch the default branch and retry.' >&2
    exit 1
  fi
fi
if [[ -n "$offline_comparison" ]]; then
  printf "Doc Sync could not verify origin's default branch. Using %s, which may be stale.\n" "$base_ref" >&2
fi
DIFF_STAT=$(git diff --stat "$base_commit" "$head_commit" --) || exit 1
DIFF_FULL=$(git diff "$base_commit" "$head_commit" --) || exit 1
printf 'DOC_SYNC_ROOT=%q\nDOC_SYNC_REF=%q\nDOC_SYNC_HEAD=%q\n' "$checkout_root" "$branch_ref" "$head_commit"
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
path as a separate single-quoted argument after `set --`, and write a single
quote inside a path as `'\''`. Leave the list empty if this run made no edits.
Restore the three `DOC_SYNC_*` assignments printed by Step 2 before committing.
If the checkout, branch or commit changed, preserve the edits and rerun the
comparison before committing them.

```bash
set --
if [ "$#" -eq 0 ]; then
  printf '%s\n' 'No documentation changes needed.'
else
  doc_sync_check_checkout() {
    local current_root current_ref current_head
    current_root=$(git rev-parse --show-toplevel && printf '.') || return 1
    current_root=${current_root%$'\n.'}
    current_ref=$(git symbolic-ref --quiet HEAD 2>/dev/null) || current_ref=
    current_head=$(git rev-parse --verify 'HEAD^{commit}') || return 1
    if [[ -z "${DOC_SYNC_ROOT:-}" || -z "${DOC_SYNC_HEAD:-}" ||
          "${DOC_SYNC_REF+x}" != x || "$current_root" != "$DOC_SYNC_ROOT" ||
          "$current_ref" != "$DOC_SYNC_REF" || "$current_head" != "$DOC_SYNC_HEAD" ]]; then
      printf '%s\n' 'Doc Sync needs a comparison for this checkout, branch and commit. Rerun Step 2.' >&2
      return 1
    fi
  }
  doc_sync_check_checkout || exit 1
  doc_stage_paths=()
  for doc_path in "$@"; do
    if [[ ! -e "$doc_path" && ! -L "$doc_path" ]]; then
      deletion_status=0
      git --literal-pathspecs diff --cached --no-renames --diff-filter=D --quiet -- "$doc_path" ||
        deletion_status=$?
      case "$deletion_status" in
        0) ;;
        1) continue ;; # Git already recorded the deletion, including the old side of a rename.
        *) exit "$deletion_status" ;;
      esac
    fi
    doc_stage_paths+=("$doc_path")
  done
  if [[ -n "${doc_stage_paths[0]+set}" ]]; then
    git --literal-pathspecs add -- "${doc_stage_paths[@]}" || exit 1
  fi
  doc_sync_check_checkout || exit 1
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
