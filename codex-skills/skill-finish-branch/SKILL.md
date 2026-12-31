---
name: skill-finish-branch
description: "Wrap up a branch — run tests, create PR, merge or discard — use when implementation is done"
metadata:
  short-description: "Verify a branch and choose how to submit or finish it"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-finish-branch` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


## Execution Contract (MANDATORY - CANNOT SKIP)

This generated Codex skill preserves an enforced workflow contract from the source skill.

**PROHIBITED:**
- Do not summarize, simulate, or skip the referenced workflow command when this skill requires execution.
- Do not claim provider output or validation artifacts exist without checking the actual files or command output.
- Do not continue silently when a required provider, command, or host capability is unavailable; report the unavailable dependency and use a supported fallback.


# Finishing a Development Branch

**Your first output line MUST be:** `🐙 **CLAUDE OCTOPUS ACTIVATED** - Branch Completion`

## Overview

Full ship pipeline: tests → multi-provider review → version bump → changelog → commit → push → PR.

**Core principle:** Verify tests → Review diff → Bump version → Update changelog → Present options → Execute choice → Clean up.


## The Process

### Step 1: Verify Tests Pass

**Before anything else, verify the checkout's tests pass.** Use the project's
documented test command when it differs from the standard commands below.

```bash
(
  # Keep any trailing newlines in the checkout path.
  checkout_root=$(git rev-parse --show-toplevel && printf '.') || exit 1
  cd -- "${checkout_root%$'\n.'}" || exit 1
  if [[ -f "package.json" ]]; then npm test
  elif [[ -f "pytest.ini" ]] || [[ -f "pyproject.toml" ]]; then pytest
  elif [[ -f "Cargo.toml" ]]; then cargo test
  elif [[ -f "go.mod" ]]; then go test ./...
  elif [[ -f "Makefile" ]] && grep -q '^test:' Makefile; then make test
  else
    printf '%s\n' 'Finish Branch could not detect a test suite. Run the project test command before continuing.' >&2
    exit 1
  fi
)
```

**If tests fail or no command is available:** Stop before review and report the reason.

**If tests pass:** Continue to Step 2.


### Step 2: Multi-Provider Diff Review

**Run a quick multi-provider review of the changes before shipping.** This catches issues before they reach PR reviewers.

Use origin's advertised default branch and its fetched ref for the review. If
origin cannot report its default branch, use the cached `origin/HEAD`. With no
cached branch, try local `main` and then `master`. Stop if the selected ref is
unavailable, differs from the advertised tip, or shares no history with HEAD.

**Always run a quick review — this is automatic, not optional:**

```bash
# Runs under bash even when the host shell is zsh.
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
REVIEW_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
base_ref=
advertised_branch=
advertised_tip=
if git remote get-url origin >/dev/null 2>&1; then
  advertised_refs=$(
    source "$REVIEW_ROOT/scripts/lib/heartbeat.sh" >/dev/null 2>&1 || exit 1
    # OpenSSH can read from the controlling terminal even with stdin closed.
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
      run_with_timeout --portable-supervisor 5 \
      git -c credential.interactive=never ls-remote --symref origin HEAD </dev/null 2>/dev/null
  ) || advertised_refs=
  while IFS=$'\t' read -r advertised head_label; do
    if [[ "$head_label" == HEAD && "$advertised" == 'ref: refs/heads/'?* ]]; then
      advertised_branch=${advertised#ref: refs/heads/}
    elif [[ "$head_label" == HEAD ]]; then
      advertised_tip=$advertised
    fi
  done <<< "$advertised_refs"
fi

if [[ -n "$advertised_branch" ]]; then
  BASE_BRANCH=$advertised_branch
  # Ask Git to resolve the configured fetch mapping without creating a
  # local branch or changing its configuration.
  lookup_branch=octopus-finish-review-$$
  if git config --get-all "branch.$lookup_branch.merge" >/dev/null 2>&1 ||
     ! base_ref=$(git -c "branch.$lookup_branch.remote=origin" \
       -c "branch.$lookup_branch.merge=refs/heads/$BASE_BRANCH" \
       rev-parse --verify --symbolic-full-name "$lookup_branch@{upstream}" 2>/dev/null); then
    printf 'Branch review could not compare with refs/remotes/origin/%s through the configured fetch mapping. Fetch the default branch and retry.\n' "$BASE_BRANCH" >&2
    exit 1
  fi
else
  base_ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) || base_ref=
  if [[ -z "$base_ref" ]]; then
    for candidate in refs/heads/main refs/heads/master; do
      if git show-ref --verify --quiet "$candidate"; then
        base_ref=$candidate
        break
      fi
    done
  fi
  case "$base_ref" in
    refs/remotes/origin/?*) BASE_BRANCH=${base_ref#refs/remotes/origin/} ;;
    refs/heads/?*) BASE_BRANCH=${base_ref#refs/heads/} ;;
    *) printf '%s\n' 'Branch review cannot determine the default branch.' >&2; exit 1 ;;
  esac
  printf 'Branch review could not verify the default branch on origin. Using %s, which may be stale.\n' "$base_ref" >&2
fi

# Review the complete committed range. A text diff cannot review binary content
# or nested submodule source, and a partial prompt cannot establish coverage.
REVIEW_HEAD=$(git rev-parse --verify 'HEAD^{commit}') || exit 1
if ! fetched_tip=$(git rev-parse --verify "${base_ref}^{commit}" 2>/dev/null); then
  printf 'Branch review could not compare with %s. Fetch the default branch and check its history.\n' "$base_ref" >&2
  exit 1
fi
if [[ -n "$advertised_branch" && "$fetched_tip" != "$advertised_tip" ]]; then
  printf 'Branch review found a stale %s. Fetch the default branch and retry.\n' "$base_ref" >&2
  exit 1
fi
if ! REVIEW_BASE=$(git merge-base --all "$REVIEW_HEAD" "$fetched_tip" 2>/dev/null) ||
   [[ "$REVIEW_BASE" == *$'\n'* ]]; then
  printf 'Branch review could not compare with %s. Fetch the default branch and check its history.\n' "$base_ref" >&2
  exit 1
fi
printf 'BASE_BRANCH=%q\nREVIEW_BASE=%q\nREVIEW_HEAD=%q\n' "$BASE_BRANCH" "$REVIEW_BASE" "$REVIEW_HEAD"
REVIEW_NUMSTAT=$(git diff --no-ext-diff --no-textconv --no-renames --no-relative \
  --ignore-submodules=none --no-color --numstat "$REVIEW_BASE" "$REVIEW_HEAD" --) || exit 1
if awk -F '\t' '$(1) == "-" || $(2) == "-" {found=1} END {exit !found}' <<< "$REVIEW_NUMSTAT"; then
  echo "Review incomplete: changed binary content needs a separate complete review." >&2
  exit 1
fi
REVIEW_RAW=$(git diff --no-ext-diff --no-textconv --no-renames --no-relative \
  --ignore-submodules=none --no-color --raw "$REVIEW_BASE" "$REVIEW_HEAD" --) || exit 1
if awk '$(1) == ":160000" || $(2) == "160000" {found=1} END {exit !found}' <<< "$REVIEW_RAW"; then
  echo "Review incomplete: changed submodules need a separate complete source review." >&2
  exit 1
fi
# Inspect bytes before Bash command substitution, which discards NUL bytes.
REVIEW_DIFF=$(python3 -I - "$REVIEW_BASE" "$REVIEW_HEAD" <<'PY_REVIEW_DIFF'
import subprocess
import sys
import re

diff = subprocess.check_output([
    'git', 'diff', '--no-ext-diff', '--no-textconv', '--no-renames',
    '--no-relative', '--ignore-submodules=none', '--no-color', '--binary',
    sys.argv[1], sys.argv[2], '--',
])
if re.search(rb'(?m)^GIT binary patch$', diff):
    sys.exit('Review incomplete: the final patch omits binary content and needs a separate complete review.')
if b'\0' in diff:
    sys.exit('Review incomplete: NUL-containing content needs a separate complete review.')
if re.search(rb'\[\[OCTOPUS_TRUSTED_JSON_CONTRACT_(?:BEGIN|END):[0-9a-fA-F]{32}\]\]', diff):
    sys.exit('Review incomplete: transport markers need a separate lossless review.')
if len(diff) > 60000:
    sys.exit('Review incomplete: the full diff exceeds the 60000-byte quick-review limit. Split it into fully reviewed ranges before continuing.')
sys.stdout.buffer.write(diff)
PY_REVIEW_DIFF
) || exit 1
# Collect the completed answer, rather than accepting a launch PID as a review.
source "$REVIEW_ROOT/scripts/lib/consultative-advisors.sh" || exit 1
REVIEW_OUTPUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-review-results.XXXXXX") || exit 1
printf 'REVIEW_OUTPUT_DIR=%q\n' "$REVIEW_OUTPUT_DIR"
REVIEW_EVENT_LOG="$REVIEW_OUTPUT_DIR/events"
: > "$REVIEW_EVENT_LOG" || exit 1
cat > "$REVIEW_OUTPUT_DIR/lifecycle.sh" <<'REVIEW_HOOK'
#!/usr/bin/env bash
printf '%s\t%s\t%s\t%s\n' "${1:-}" "${OCTOPUS_AGENT_PID:-}" \
  "${OCTOPUS_AGENT_STATUS:-}" "${OCTOPUS_AGENT_RESULT_FILE:-}" >> "$OCTO_BRANCH_REVIEW_EVENTS" || exit 1
if [[ -n "${OCTO_BRANCH_REVIEW_PREV_HOOK:-}" && -x "$OCTO_BRANCH_REVIEW_PREV_HOOK" ]]; then
  exec "$OCTO_BRANCH_REVIEW_PREV_HOOK" "$@"
fi
REVIEW_HOOK
chmod +x "$REVIEW_OUTPUT_DIR/lifecycle.sh" || exit 1
REVIEW_PREV_HOOK="${OCTOPUS_AGENT_LIFECYCLE_HOOK:-}"
OCTOPUS_AGENT_LIFECYCLE_HOOK="$REVIEW_OUTPUT_DIR/lifecycle.sh" \
OCTO_BRANCH_REVIEW_EVENTS="$REVIEW_EVENT_LOG" \
OCTO_BRANCH_REVIEW_PREV_HOOK="$REVIEW_PREV_HOOK" \
OCTOPUS_OVERSIZE_STRATEGY=fail \
"$REVIEW_ROOT/scripts/orchestrate.sh" spawn code-reviewer "Review this diff for bugs, security issues, and code quality problems. Be concise — only flag real issues, not style preferences.

$REVIEW_DIFF" > "$REVIEW_OUTPUT_DIR/spawn.txt" || exit 1
# Native Agent Teams emits a dispatch receipt without a collectable answer.
if grep -q '^AGENT_TEAMS_DISPATCH:' "$REVIEW_OUTPUT_DIR/spawn.txt"; then
  echo "Review incomplete: native dispatch produced no answer. Use a supervised subprocess review." >&2
  exit 1
fi
if ! _octo_advisor_collect "$REVIEW_EVENT_LOG" "$REVIEW_OUTPUT_DIR/spawn.txt" \
    "$REVIEW_OUTPUT_DIR/answer.md" "$(( $(date +%s) + 600 ))"; then
  echo "Review incomplete; inspect $REVIEW_OUTPUT_DIR before retrying." >&2
  exit 1
fi
cat "$REVIEW_OUTPUT_DIR/answer.md" || exit 1
if [[ "$(git rev-parse --verify 'HEAD^{commit}')" != "$REVIEW_HEAD" ]]; then
  echo "Review incomplete: HEAD changed during review. Review the current committed range again." >&2
  exit 1
fi
OCTO_BASH
```

The printed Bash assignments for `BASE_BRANCH`, `REVIEW_BASE`, and `REVIEW_HEAD`
identify the selected range. Binary, submodule and oversized ranges require a separate complete
review. Use the printed commits for that review and keep all three values
with its result before proceeding to Step 3.

**If critical issues found:** Present them and ask whether to fix or ship anyway.
**If clean:** Continue to Step 3. Show a brief `✓ Review clean — no issues found`.


### Step 3: Check for a Version File

```bash
# Check for VERSION file
VERSION_FILE=""
for f in VERSION version.txt package.json; do
  [[ -f "$f" ]] && VERSION_FILE="$f" && break
done
```


### Step 4: Version Bump & Changelog (Optional)

**If a VERSION file or package.json exists**, offer to bump:

```javascript
AskUserQuestion({
  questions: [{
    question: "Version bump?",
    header: "Version",
    multiSelect: false,
    options: [
      {label: "Patch (Recommended)", description: "Bug fixes, minor changes (1.2.3 → 1.2.4)"},
      {label: "Minor", description: "New features, backward compatible (1.2.3 → 1.3.0)"},
      {label: "Major", description: "Breaking changes (1.2.3 → 2.0.0)"},
      {label: "Skip", description: "Don't bump version"}
    ]
  }]
})
```

**If bumping:** Restore the reviewed commit IDs from Step 2. Use that range to
update the version file and prepend a changelog entry.

```bash
# Generate changelog entry from commits
COMMITS=$(git log --oneline "${REVIEW_BASE:?}..${REVIEW_HEAD:?}" --) || exit 1
# Prepend to CHANGELOG.md if it exists
```

Commit the version and changelog edits with the user's authorization. Repeat
the tests and the review, then keep the updated `BASE_BRANCH`, `REVIEW_BASE`,
and `REVIEW_HEAD` before proceeding.


### Step 5: Present Options

Present exactly these 4 options:

```markdown
✅ Ship ready. Tests passing. Review clean. What would you like to do?

1. **Create PR** (Recommended) - Push and create a Pull Request for review
2. **Merge locally** - Merge back to <base-branch> on this machine
3. **Keep as-is** - Leave the branch, I'll handle it later
4. **Discard** - Delete this work permanently

Which option? (1-4)
```

**Keep options concise.** Don't add explanations unless asked.


### Step 6: Execute Choice

#### Option 1: Create PR

Restore `BASE_BRANCH`, `REVIEW_BASE`, and `REVIEW_HEAD` from Step 2. Create
the pull request against that branch only if its current GitHub tip and the
reviewed head still have the same unique merge base. Fetch and review again
if that check fails. If origin is a mirror whose default does not exist in the
GitHub repository, first review against the actual GitHub target in a checkout
that tracks it.

```bash
: "${BASE_BRANCH:?Restore the default branch printed by Step 2}"
: "${REVIEW_BASE:?Restore the comparison commit printed by Step 2}"
: "${REVIEW_HEAD:?Restore the reviewed commit printed by Step 2}"

matches_reviewed_comparison() {
  local target_tip="${1}" shallow comparison
  [[ -n "$target_tip" ]] || return 1
  shallow=$(git rev-parse --is-shallow-repository) || return 1
  comparison=$(
    # Keep the full graph selected above if a fetch changes the boundary.
    if [[ "$shallow" == false ]]; then
      export GIT_SHALLOW_FILE=
    fi
    git merge-base --all "$REVIEW_HEAD" "$target_tip"
  ) || return 1
  # A shallow checkout can hide another common ancestor of diverged commits.
  [[ "$comparison" == "$REVIEW_BASE" ]] &&
    [[ "$shallow" == false || "$comparison" == "$target_tip" || "$comparison" == "$REVIEW_HEAD" ]]
}

# Get branch info
FEATURE_BRANCH=$(git branch --show-current) || {
  echo "PR creation stopped: cannot determine the current branch." >&2
  return 1 2>/dev/null || exit 1
}
if [[ -z "$FEATURE_BRANCH" ]]; then
  echo "PR creation stopped: check out the reviewed feature branch first." >&2
  return 1 2>/dev/null || exit 1
fi

# Validate repository and description before publishing the branch
REPO_SLUG=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || {
  echo "PR creation stopped: cannot determine the GitHub repository." >&2
  return 1 2>/dev/null || exit 1
}
if [[ -z "$REPO_SLUG" ]]; then
  echo "PR creation stopped: the GitHub repository is empty." >&2
  return 1 2>/dev/null || exit 1
fi
if ! PR_BASE_TIP=$(gh api graphql -f query='
  query($owner: String!, $repo: String!, $ref: String!) {
    repository(owner: $owner, name: $repo) {
      ref(qualifiedName: $ref) { target { oid } }
    }
  }' -f "owner=${REPO_SLUG%%/*}" -f "repo=${REPO_SLUG#*/}" \
  -f "ref=refs/heads/$BASE_BRANCH" --jq '.data.repository.ref.target.oid // empty') ||
   ! matches_reviewed_comparison "$PR_BASE_TIP"; then
  echo "PR creation stopped: GitHub's target could not be verified against the reviewed range. Fetch and review again." >&2
  return 1 2>/dev/null || exit 1
fi
PR_TITLE=${PR_TITLE:?Complete PR_TITLE before creating the pull request}
CHANGE_SUMMARY=${CHANGE_SUMMARY:?Complete CHANGE_SUMMARY before creating the pull request}
CHANGE_REASON=${CHANGE_REASON:?Complete CHANGE_REASON before creating the pull request}
PR_BODY=$(cat <<EOF
## Summary
- ${CHANGE_SUMMARY}
- ${CHANGE_REASON}

## Test Plan
- [x] Unit tests pass
- [x] Manual verification done
- [ ] Code review needed
EOF
)
if [[ "$(git rev-parse --verify "refs/heads/$FEATURE_BRANCH^{commit}")" != "$REVIEW_HEAD" ]]; then
  echo "PR creation stopped: the feature branch differs from the reviewed commit." >&2
  return 1 2>/dev/null || exit 1
fi
if ! git push origin "$REVIEW_HEAD:refs/heads/$FEATURE_BRANCH"; then
  echo "PR creation stopped: branch push failed. Preserve the branch and repair publication before retrying." >&2
  return 1 2>/dev/null || exit 1
fi
set_published_upstream() {
  # Use the push destination. Fetch refspecs can omit or remap local tracking refs.
  git config --local --replace-all "branch.$FEATURE_BRANCH.remote" origin &&
    git config --local --replace-all "branch.$FEATURE_BRANCH.merge" "refs/heads/$FEATURE_BRANCH" || return 1
  case "$(git config --get branch.autoSetupRebase)" in
    remote|always) git config --local "branch.$FEATURE_BRANCH.rebase" true || return 1 ;;
  esac
}
if ! set_published_upstream; then
  echo "PR creation stopped: the reviewed commit was pushed, but upstream tracking could not be set." >&2
  return 1 2>/dev/null || exit 1
fi
# Create PR with a validated description file
if ! PR_URL=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/safe-gh-comment.sh" \
    --repo "$REPO_SLUG" pr-create "$PR_TITLE" "$FEATURE_BRANCH" - --base "$BASE_BRANCH" <<< "$PR_BODY"); then
  echo "GitHub write state is unknown; check for an existing pull request before retrying:" >&2
  gh pr list --repo "$REPO_SLUG" --head "$FEATURE_BRANCH" --state all --json number,state,url || true
  return 1 2>/dev/null || exit 1
fi
# GitHub resolves the base branch at creation. Read the published refs through
# the pull request endpoint, which also works with GitHub CLI 2.0.
PR_NUMBER=${PR_URL##*/}
if [[ ! "$PR_NUMBER" =~ ^[1-9][0-9]*$ ]] ||
   ! published_refs=$(gh api --method GET "repos/$REPO_SLUG/pulls/$PR_NUMBER" \
     --jq '[.base.ref,.base.sha,.head.sha] | @tsv') ||
   ! IFS=$'\t' read -r published_base published_tip published_head <<< "$published_refs" ||
   [[ "$published_base" != "$BASE_BRANCH" || "$published_head" != "$REVIEW_HEAD" ]] ||
   ! matches_reviewed_comparison "$published_tip"; then
  printf 'PR was opened at %s. Review its current diff before proceeding because its comparison could not be verified.\n' "$PR_URL" >&2
  return 1 2>/dev/null || exit 1
fi
printf '%s\n' "$PR_URL"
```

Stop after any failed admission or push. Keep the feature branch and report the
failure. A failed PR write requires checking its recorded recovery state before
retrying. If the opened PR's comparison cannot be verified, leave it open and
review the current diff before proceeding. GitHub's base can change after a
successful check.

**Report only after both the branch push and PR creation succeed:**
```
✅ Branch pushed to origin/$FEATURE_BRANCH
✅ PR created: https://github.com/owner/repo/pull/123

Branch preserved for review process.
```


#### Option 2: Merge Locally

Use the base branch from Step 2 and the project test command from Step 1.
In a fresh shell, restore `BASE_BRANCH`, `REVIEW_BASE`, and `REVIEW_HEAD` from
Step 2. Verify that origin still advertises the selected default before merging
and before removing the feature ref. Review again if the feature branch has
moved, the destination contains local-only commits outside the reviewed head,
or the destination has a different or ambiguous comparison base.

```bash
: "${BASE_BRANCH:?Restore the default branch printed by Step 2}"
: "${REVIEW_BASE:?Restore the comparison commit printed by Step 2}"
FEATURE_BRANCH=$(git branch --show-current) || {
  echo "Local merge stopped: cannot determine the current branch." >&2
  return 1 2>/dev/null || exit 1
}
if [[ -z "$FEATURE_BRANCH" || "$FEATURE_BRANCH" == "$BASE_BRANCH" ]]; then
  echo "Local merge stopped: check out the reviewed feature branch first." >&2
  return 1 2>/dev/null || exit 1
fi
FEATURE_REF="refs/heads/$FEATURE_BRANCH"
: "${REVIEW_HEAD:?Restore the reviewed commit printed by Step 2}"
if [[ "$(git rev-parse --verify "$FEATURE_REF^{commit}")" != "$REVIEW_HEAD" ]]; then
  echo "Local merge stopped: the feature branch differs from the reviewed commit." >&2
  return 1 2>/dev/null || exit 1
fi

verify_origin_default() (
  set -o pipefail
  local plugin_root="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
  local origin_default
  source "$plugin_root/scripts/lib/heartbeat.sh" >/dev/null 2>&1 || exit 1
  origin_default=$(
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
      run_with_timeout --portable-supervisor 5 \
      git -c credential.interactive=never ls-remote --symref origin HEAD </dev/null |
      awk -F '\t' '$(2) == "HEAD" && sub(/^ref: refs\/heads\//, "", $(1)) { print $(1) }'
  ) || exit 1
  [[ "$origin_default" == "$BASE_BRANCH" ]]
)

if ! verify_origin_default 2>/dev/null; then
  echo 'Local merge stopped: could not verify the selected default branch on origin.' >&2
  return 1 2>/dev/null || exit 1
fi
BASE_REF="refs/heads/$BASE_BRANCH"
local_destination=$(git rev-parse --verify "$BASE_REF^{commit}" 2>/dev/null) || local_destination=
remote_destination=$(
  # Keep this fetch independent of other Git commands and tracking refs.
  fetch_dir=$(mktemp -d "${TMPDIR:-/tmp}/octopus-finish-branch.XXXXXX") || exit 1
  private_ref="refs/octopus/finish-branch/${fetch_dir##*/}"
  if git show-ref --verify --quiet "$private_ref"; then
    rmdir -- "$fetch_dir"
    exit 1
  fi
  trap 'git update-ref --no-deref -d "$private_ref" || exit 1; rmdir -- "$fetch_dir" || exit 1' EXIT
  git fetch --no-tags --no-prune --no-write-fetch-head --refmap= --recurse-submodules=no \
    origin "$BASE_REF:$private_ref" || exit 1
  git rev-parse --verify "$private_ref^{commit}"
) || { return 1 2>/dev/null || exit 1; }
if [[ -z "$local_destination" ]] || git merge-base --is-ancestor "$local_destination" "$remote_destination"; then
  destination=$remote_destination
elif ! git merge-base --is-ancestor "$local_destination" "$REVIEW_HEAD"; then
  echo "Local merge stopped: the destination contains local-only commits outside the reviewed head." >&2
  return 1 2>/dev/null || exit 1
elif git merge-base --is-ancestor "$remote_destination" "$local_destination"; then
  destination=$local_destination
else
  echo "Local merge stopped: the destination and origin have diverged. Review again." >&2
  return 1 2>/dev/null || exit 1
fi
shallow=$(git rev-parse --is-shallow-repository) || { return 1 2>/dev/null || exit 1; }
if ! comparison=$(
     if [[ "$shallow" == false ]]; then export GIT_SHALLOW_FILE=; fi
     git merge-base --all "$destination" "$REVIEW_HEAD"
   ) ||
   [[ "$comparison" != "$REVIEW_BASE" ]] ||
   [[ "$shallow" == true && "$comparison" != "$destination" && "$comparison" != "$REVIEW_HEAD" ]]; then
  echo "Local merge stopped: the destination is outside the reviewed range. Review again." >&2
  return 1 2>/dev/null || exit 1
fi
if [[ "$(git rev-parse --verify "$FEATURE_REF^{commit}")" != "$REVIEW_HEAD" ||
      "$(git rev-parse --verify "$BASE_REF^{commit}" 2>/dev/null)" != "$local_destination" ]]; then
  echo "Local merge stopped: a branch changed while checking the destination." >&2
  return 1 2>/dev/null || exit 1
fi
if [[ -z "$local_destination" ]]; then
  git switch --no-track --create "$BASE_BRANCH" "$destination" || { return 1 2>/dev/null || exit 1; }
  # The merge ref is on origin, even when its local tracking ref is remapped.
  git config --local --replace-all "branch.$BASE_BRANCH.remote" origin &&
    git config --local --replace-all "branch.$BASE_BRANCH.merge" "$BASE_REF" ||
    { return 1 2>/dev/null || exit 1; }
  case "$(git config --get branch.autoSetupRebase)" in
    remote|always) git config --local "branch.$BASE_BRANCH.rebase" true || { return 1 2>/dev/null || exit 1; } ;;
  esac
  local_destination=$destination
else
  git switch -- "$BASE_BRANCH" || { return 1 2>/dev/null || exit 1; }
fi
if [[ "$(git rev-parse --verify 'HEAD^{commit}')" != "$local_destination" ]]; then
  echo "Local merge stopped: the base changed during checkout." >&2
  return 1 2>/dev/null || exit 1
fi
git merge --ff-only "$destination" || { return 1 2>/dev/null || exit 1; }
if [[ "$(git rev-parse --verify 'HEAD^{commit}')" != "$destination" ]]; then
  echo "Local merge stopped: the base changed before the reviewed merge." >&2
  return 1 2>/dev/null || exit 1
fi
git merge "$REVIEW_HEAD" || { return 1 2>/dev/null || exit 1; }
merged_tip=$(git rev-parse --verify 'HEAD^{commit}') || { return 1 2>/dev/null || exit 1; }
if ! git merge-base --is-ancestor "$REVIEW_HEAD" "$merged_tip"; then
  echo "Kept the feature branch because the base does not contain the reviewed commit." >&2
  return 1 2>/dev/null || exit 1
fi

npm test || { return 1 2>/dev/null || exit 1; }  # Or the test command from Step 1.
worktrees=$(git worktree list --porcelain) || { return 1 2>/dev/null || exit 1; }
if grep -Fqx -- "branch $FEATURE_REF" <<< "$worktrees"; then
  echo "Kept the feature branch because it is checked out in a worktree." >&2
  return 1 2>/dev/null || exit 1
fi
# Git lists rebasing and bisecting worktrees as detached. Check the operation's
# branch records in the primary and linked worktree administration directories.
common_git_dir=$(git rev-parse --git-common-dir) || { return 1 2>/dev/null || exit 1; }
for worktree_git_dir in "$common_git_dir" "$common_git_dir"/worktrees/*; do
  for operation in rebase-apply/head-name rebase-merge/head-name rebase-merge/update-refs BISECT_START; do
    operation_file="$worktree_git_dir/$operation"
    [[ -e "$operation_file" || -L "$operation_file" ]] || continue
    operation_branch="$FEATURE_REF"
    if [[ "$operation" == BISECT_START ]]; then
      operation_branch="$FEATURE_BRANCH"
    fi
    if grep -Fqx -- "$operation_branch" "$operation_file"; then
      echo "Kept the feature branch because an active rebase or bisect uses it." >&2
      return 1 2>/dev/null || exit 1
    elif [[ $? != 1 ]]; then
      echo "Kept the feature branch because its worktree operation state could not be read." >&2
      return 1 2>/dev/null || exit 1
    fi
  done
done
if ! verify_origin_default 2>/dev/null; then
  echo 'Kept the feature branch because the selected default could not be verified on origin.' >&2
  return 1 2>/dev/null || exit 1
fi
# Keep the feature ref if either branch moved after the reviewed merge.
if ! git update-ref --stdin <<EOF
option no-deref
verify $BASE_REF $merged_tip
option no-deref
delete $FEATURE_REF $REVIEW_HEAD
EOF
then
  echo "Merged and tested the reviewed commit. Could not delete the reviewed feature ref." >&2
  return 1 2>/dev/null || exit 1
fi

# Ref deletion leaves the branch's tracking configuration in the repository.
branch_config="branch.$FEATURE_BRANCH"
config_keys=$(git config --local --name-only --list) || { return 1 2>/dev/null || exit 1; }
if sed 's/\.[^.]*$//' <<< "$config_keys" | grep -Fqx -- "$branch_config"; then
  if git show-ref --verify --quiet "$FEATURE_REF"; then
    echo "Kept the configuration because the feature branch was recreated." >&2
    return 1 2>/dev/null || exit 1
  fi
  git config --local --remove-section "$branch_config" || { return 1 2>/dev/null || exit 1; }
fi
```

If a command fails, report the current branch and Git status. Keep the feature
branch and leave any in-progress merge or local merge commit available for recovery.
If only deletion failed, report the completed merge and the retained branch.
If configuration cleanup failed after deletion, report the deleted ref and the
remaining configuration.

**Report after merge, tests, and branch deletion succeed:**
```
✅ Merged $FEATURE_BRANCH into $BASE_BRANCH
✅ Tests pass on merged result
✅ Feature branch deleted

Ready to push when you want: git push origin $BASE_BRANCH
```


#### Option 3: Keep As-Is

```
✅ Keeping branch $FEATURE_BRANCH as-is.

Current state:
- Branch: $FEATURE_BRANCH
- Commits ahead of $BASE_BRANCH: N
- Tests: Passing

When ready, you can:
- Merge: git switch -- "$BASE_BRANCH" && git merge "$FEATURE_BRANCH"
- PR: git push -u origin $FEATURE_BRANCH && gh pr create
- Discard: git branch -D $FEATURE_BRANCH
```

**Do NOT clean up anything.**


#### Option 4: Discard

Show the exact feature branch and its commits before requesting confirmation.
Wait for the exact response `discard`. Save the confirmed branch name in
`FEATURE_BRANCH` and restore the selected `BASE_BRANCH` from Step 2.
If `origin` is configured, confirm its default branch again before deleting a
local ref. A cached review fallback is insufficient for this action.

Preserve the remote branch by default. Set `DISCARD_REMOTE=true` only if the
user separately confirms deleting this branch from `origin` too.

```bash
: "${BASE_BRANCH:?Restore the selected base branch}"
: "${FEATURE_BRANCH:?Restore the confirmed feature branch}"
current_branch=$(git branch --show-current) || { return 1 2>/dev/null || exit 1; }
if [[ "$current_branch" != "$FEATURE_BRANCH" || "$FEATURE_BRANCH" == "$BASE_BRANCH" ]]; then
  printf '%s\n' 'Discard stopped: check out the confirmed feature branch first.' >&2
  return 1 2>/dev/null || exit 1
fi
if git remote get-url origin >/dev/null 2>&1; then
  DISCARD_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
  origin_default=$(
    set -o pipefail
    source "$DISCARD_ROOT/scripts/lib/heartbeat.sh" >/dev/null 2>&1 || exit 1
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
      run_with_timeout --portable-supervisor 5 \
      git -c credential.interactive=never ls-remote --symref origin HEAD </dev/null 2>/dev/null |
      awk -F '\t' '$(2) == "HEAD" && sub(/^ref: refs\/heads\//, "", $(1)) { print $(1) }'
  ) || origin_default=
  if [[ "$origin_default" != "$BASE_BRANCH" ]]; then
    echo 'Discard stopped: could not verify the selected default branch on origin.' >&2
    return 1 2>/dev/null || exit 1
  fi
fi

git switch -- "$BASE_BRANCH" || { return 1 2>/dev/null || exit 1; }
git branch -D -- "$FEATURE_BRANCH" || { return 1 2>/dev/null || exit 1; }
printf 'Branch %s deleted locally.\n' "$FEATURE_BRANCH"

if [[ "${DISCARD_REMOTE:-false}" == true ]]; then
  if ! git push origin --delete "$FEATURE_BRANCH"; then
    printf 'Branch %s was deleted locally, but remote deletion failed.\n' "$FEATURE_BRANCH" >&2
    return 1 2>/dev/null || exit 1
  fi
  printf 'Branch %s deleted from origin.\n' "$FEATURE_BRANCH"
fi
```

Report the operations that succeeded. If a step fails, show the Git error and
report which branch refs were preserved.


### Step 7: Cleanup (If Using Worktrees)

**For Options 1, 2, 4:** After the selected operation succeeds, identify
the current linked worktree and move to the primary checkout before removing
it. Keep worktrees with uncommitted or ignored files, index flags that may
hide local changes, or a Git lock. Report why cleanup stopped.

```bash
WORKTREE_PATH=$(git rev-parse --show-toplevel) || { return 1 2>/dev/null || exit 1; }
WORKTREE_GIT_DIR=$(git rev-parse --absolute-git-dir) || { return 1 2>/dev/null || exit 1; }
COMMON_GIT_DIR=$(git rev-parse --path-format=absolute --git-common-dir) || { return 1 2>/dev/null || exit 1; }
if [[ "$WORKTREE_GIT_DIR" != "$COMMON_GIT_DIR" ]]; then
  # Git can remove a worktree with ignored files or index-hidden edits.
  WORKTREE_STATUS=$(git -C "$WORKTREE_PATH" status --porcelain --untracked-files=normal --ignored) ||
    { return 1 2>/dev/null || exit 1; }
  if [[ -n "$WORKTREE_STATUS" ]]; then
    printf 'Cleanup stopped: uncommitted changes or ignored files in %s\n' "$WORKTREE_PATH" >&2
    return 1 2>/dev/null || exit 1
  fi
  HIDDEN_INDEX=$(
    set -o pipefail
    git -C "$WORKTREE_PATH" ls-files -v | LC_ALL=C awk '/^[Sa-z] / { hidden = 1 } END { print hidden + 0 }'
  ) || { return 1 2>/dev/null || exit 1; }
  if [[ "$HIDDEN_INDEX" == 1 ]]; then
    printf 'Cleanup stopped: index flags may hide local changes in %s\n' "$WORKTREE_PATH" >&2
    return 1 2>/dev/null || exit 1
  fi
  if ! IFS= read -r -d '' PRIMARY_WORKTREE < <(git worktree list --porcelain -z) ||
     [[ "$PRIMARY_WORKTREE" != 'worktree '* ]]; then
    printf '%s\n' 'Cleanup stopped: Git did not identify the primary checkout.' >&2
    return 1 2>/dev/null || exit 1
  fi
  cd -- "${PRIMARY_WORKTREE#worktree }" || { return 1 2>/dev/null || exit 1; }
  git --git-dir="$COMMON_GIT_DIR" worktree remove -- "$WORKTREE_PATH" ||
    { return 1 2>/dev/null || exit 1; }
  printf 'Worktree cleaned up: %s\n' "$WORKTREE_PATH"
fi
```

**For Option 3:** Keep worktree intact.


## Quick Reference

| Option | Merge | Push | Keep Branch | Cleanup |
|--------|-------|------|-------------|---------|
| 1. Create PR | - | ✓ | Keep | - |
| 2. Merge locally | ✓ | - | Delete | ✓ |
| 3. Keep as-is | - | - | Keep | - |
| 4. Discard | - | - | Delete | ✓ |


## Integration with Claude Octopus

After completing octopus workflows, use this skill:

```bash
# After tangle (develop) phase completes successfully
# After ink (deliver) phase validates the work

# User says: "I'm done, create a PR"
# → Invoke finishing-branch skill
# → Verify tests
# → Present options
# → Execute Option 1 (Create PR)
```

### With Octopus Validation

```bash
# Run octopus validation before finishing
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" ink "Validate before merge"

# If validation passes, proceed with finishing-branch
```


## Red Flags - Never Do

| Action | Why It's Dangerous |
|--------|-------------------|
| Merge without testing | Ships broken code |
| Skip confirmation for discard | Loses work permanently |
| Force-push without asking | Destroys history |
| Delete remote branch silently | Affects collaborators |
| Proceed when tests fail | Corrupts main branch |


## Common Mistakes

| Mistake | Fix |
|---------|-----|
| Offering options before testing | Always verify tests FIRST |
| Auto-merging without asking | Present 4 options, let user choose |
| Deleting without confirmation | Require typed "discard" |
| Cleaning up worktree on "keep" | Only cleanup for options 1, 2, 4 |


## The Bottom Line

```
Finishing branch → Tests verified AND user chose option
Otherwise → Not complete
```

**Verify tests. Present options. Execute safely. Clean up appropriately.**
