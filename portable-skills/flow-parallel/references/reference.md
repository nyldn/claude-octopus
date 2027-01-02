# Parallel Execution Reference & Scripts

Executable WBS validation, dependency/wave topological sort, worker `instructions.md` and `launch.sh` templates, wave-based launch & monitoring script, aggregation script, directory layout, and worked examples for [`SKILL.md`](../SKILL.md).

### STEP 4: Decompose into WBS (MANDATORY)

Claude analyzes the compound task and produces a Work Breakdown Structure.

**Decomposition rules:**
- Break into 3-5 independent work packages (WP-1 through WP-N, max 10)
- Each WP gets: name, scope description, expected output files, dependencies
- Validate: non-overlapping scopes, collectively exhaustive
- Each WP must be self-contained enough for an independent claude -p process

**Create the coordination directory and WBS:**

```bash
# Create parallel coordination directory
mkdir -p .octo/parallel

# Write wbs.json
cat > .octo/parallel/wbs.json << 'WBSEOF'
{
  "task": "<compound task description>",
  "created": "<ISO timestamp>",
  "work_packages": [
    {
      "id": "WP-1",
      "name": "<work package name>",
      "scope": "<what this WP covers>",
      "expected_outputs": ["<list of files this WP should produce>"],
      "dependencies": [],
      "wave": 1,
      "branch": "<a branch name unique to this work package>",
      "status": "pending"
    }
  ]
}
WBSEOF
```

**You MUST write actual WBS content** based on your analysis of the compound task. The JSON above is a template — populate it with real decomposition. Template or placeholder WBS produces vague instructions that agents interpret differently, causing duplicate work or missed scope.

**Validation gate `wbs_generated`** checks that `.octo/parallel/wbs.json` has a nonempty list of uniquely identified work packages. When a package declares dependencies, they must be a list of `WP-N` IDs.

```bash
# Validate WBS was created
if [[ ! -f ".octo/parallel/wbs.json" ]]; then
  printf '%s\n' 'WBS validation: FAILED - file not found' >&2
  exit 1
fi
python3 -I - <<'PY_WBS' || exit 1
import json
import re
import sys


def reject_constant(value):
    raise ValueError(f"{value} is not a valid JSON value")


try:
    with open(".octo/parallel/wbs.json", encoding="utf-8") as wbs:
        document = json.load(wbs, parse_constant=reject_constant)
except (OSError, RecursionError, ValueError):
    sys.exit("WBS validation: FAILED - could not read valid JSON")

packages = document.get("work_packages") if isinstance(document, dict) else None
if not isinstance(packages, list) or not packages:
    sys.exit("WBS validation: FAILED - work_packages must be a nonempty list")

id_pattern = re.compile(r"WP-[1-9][0-9]*")
package_ids = set()
for package in packages:
    package_id = package.get("id") if isinstance(package, dict) else None
    if not isinstance(package_id, str) or not id_pattern.fullmatch(package_id):
        sys.exit("WBS validation: FAILED - each work package needs a WP-N ID")
    if package_id in package_ids:
        sys.exit(f"WBS validation: FAILED - duplicate package ID {package_id}")
    package_ids.add(package_id)
    dependencies = package.get("dependencies", [])
    if not isinstance(dependencies, list) or any(
        not isinstance(dep, str) or not id_pattern.fullmatch(dep) for dep in dependencies
    ):
        sys.exit(f"WBS validation: FAILED - {package_id} dependencies must be a list of WP-N IDs")
PY_WBS
printf '%s\n' 'WBS validation: PASSED'
```

**Stop before Step 4.5 if WBS validation fails.**

---

### STEP 4.5: Adversarial WBS Cross-Check (RECOMMENDED)

**After generating the WBS but BEFORE dependency validation, cross-check the decomposition with a second model.** Single-model decomposition often produces work packages with hidden dependencies, ambiguous interface contracts, or scope gaps that cause merge conflicts and duplicated work.

**If an external provider is available, dispatch the WBS for adversarial review through Octopus routing:**

```bash
WBS_CONTENT=$(<".octo/parallel/wbs.json")
review_provider=""
command -v codex >/dev/null 2>&1 && review_provider="codex"
[[ -z "$review_provider" ]] && command -v agy >/dev/null 2>&1 && review_provider="agy"

if [[ -n "$review_provider" ]]; then
  "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/orchestrate.sh" spawn "$review_provider" \
    "Review this Work Breakdown Structure for a parallel execution pipeline. Your job is to find problems BEFORE agents start working.

1. What DEPENDENCIES between work packages were missed? (e.g., WP-2 needs a type definition from WP-1 but doesn't declare it)
2. What INTERFACE CONTRACTS are ambiguous? (e.g., two WPs will create conflicting exports, or expect different API signatures)
3. Do any work packages OVERLAP in scope? (e.g., both WP-1 and WP-3 might modify the same file)
4. Are there GAPS — things no work package covers?

WBS:
${WBS_CONTENT}" 2>/dev/null || true
fi
```

**After receiving the challenge:**
- If overlapping scopes found: adjust WP boundaries and file paths in the WBS
- If missing dependencies found: add them to the `dependencies` array
- If interface ambiguities found: add explicit Integration Contract sections to the affected WP instructions
- If gaps found: either add a new WP or expand an existing one's scope

**Skip with `--fast` or when user explicitly requests speed over thoroughness.**

---

### STEP 4.6: Dependency Validation & Wave Assignment (MANDATORY)

If any work package has non-empty `dependencies`, validate the dependency graph and assign wave numbers.

**Skip this step** if all work packages have `"dependencies": []` — they all get wave 1 (backward compatible).

**Run dependency validation and wave assignment:**

The runner needs write access to the WBS directory and must be able to preserve the file’s owner, group, and permissions. If ownership cannot be preserved, have the plan owner run wave assignment. Use a WBS file with a single hard link, and wait for other editors to finish changing the plan or its permissions.

```bash
python3 -I - <<'DEPEOF' || exit 1
import errno
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

wbs_path = Path('.octo/parallel/wbs.json').resolve(strict=True)
with wbs_path.open(encoding='utf-8') as f:
    original = os.fstat(f.fileno())
    if original.st_nlink != 1:
        sys.exit("DEPENDENCY VALIDATION: FAILED - saved WBS must have a single hard link")
    wbs = json.load(f)

packages = wbs['work_packages']
ids = {wp['id'] for wp in packages}
deps = {wp['id']: wp.get('dependencies', []) for wp in packages}

# Check for missing references
errors = []
for wp_id, wp_deps in deps.items():
    for dep in wp_deps:
        if dep not in ids:
            errors.append(f"WP {wp_id} depends on unknown {dep}")

if errors:
    print("DEPENDENCY VALIDATION: FAILED")
    for e in errors:
        print(f"  ERROR: {e}")
    sys.exit(1)

# Cycle detection (DFS)
WHITE, GRAY, BLACK = 0, 1, 2
color = {wp_id: WHITE for wp_id in ids}

def has_cycle(node, path):
    color[node] = GRAY
    for dep in deps[node]:
        if color[dep] == GRAY:
            cycle = path[path.index(dep):] + [dep]
            return cycle
        if color[dep] == WHITE:
            result = has_cycle(dep, path + [dep])
            if result:
                return result
    color[node] = BLACK
    return None

for wp_id in ids:
    if color[wp_id] == WHITE:
        cycle = has_cycle(wp_id, [wp_id])
        if cycle:
            print(f"DEPENDENCY VALIDATION: FAILED - Cycle detected: {' -> '.join(cycle)}")
            sys.exit(1)

# Topological sort and wave assignment
waves = {}
assigned = set()

def get_wave(wp_id):
    if wp_id in waves:
        return waves[wp_id]
    if not deps[wp_id]:
        waves[wp_id] = 1
        return 1
    max_dep_wave = max(get_wave(d) for d in deps[wp_id])
    waves[wp_id] = max_dep_wave + 1
    return waves[wp_id]

for wp_id in ids:
    get_wave(wp_id)

# Update WBS with wave assignments
for wp in packages:
    wp['wave'] = waves[wp['id']]

def extended_attributes(path):
    try:
        return set(os.listxattr(path))
    except OSError as exc:
        if exc.errno in (errno.ENOTSUP, errno.EOPNOTSUPP):
            return set()
        raise

published = False
try:
    with tempfile.TemporaryDirectory(dir=wbs_path.parent, prefix='.wbs.') as staging:
        staged = Path(staging) / wbs_path.name
        # Preserve access ACLs with the host's cp. Keep the staged plan
        # private until the copy and the new contents have both succeeded.
        subprocess.run(['cp', '-p', wbs_path, staged], check=True)
        with staged.open('w', encoding='utf-8') as f:
            json.dump(wbs, f, indent=2)
        if hasattr(os, 'listxattr'):
            # Linux cp -p preserves ACLs but may omit other extended attributes.
            source_attrs = extended_attributes(wbs_path)
            staged_attrs = extended_attributes(staged)
            for name in staged_attrs - source_attrs:
                os.removexattr(staged, name)
            for name in source_attrs:
                value = os.getxattr(wbs_path, name)
                if name not in staged_attrs or os.getxattr(staged, name) != value:
                    os.setxattr(staged, name, value)
        copied = staged.stat()
        if (copied.st_uid, copied.st_gid, stat.S_IMODE(copied.st_mode)) != (
            original.st_uid, original.st_gid, stat.S_IMODE(original.st_mode),
        ):
            raise OSError('could not preserve ownership and mode')
        # ctime tracks ACL and other metadata changes. Ignore atime from reads.
        current = os.lstat(wbs_path)
        if not os.path.samestat(original, current) or (
            current.st_mode, current.st_uid, current.st_gid, current.st_nlink, current.st_size,
            current.st_mtime_ns, current.st_ctime_ns,
        ) != (
            original.st_mode, original.st_uid, original.st_gid, original.st_nlink, original.st_size,
            original.st_mtime_ns, original.st_ctime_ns,
        ):
            raise OSError('saved WBS changed during wave assignment; retry with the current plan')
        os.replace(staged, wbs_path)
        published = True
except (OSError, subprocess.CalledProcessError) as exc:
    if not published:
        sys.exit(f"DEPENDENCY VALIDATION: FAILED - could not save wave assignments: {exc}")
    print(f"WARNING: saved wave assignments but could not clean up staging: {exc}", file=sys.stderr)

max_wave = max(waves.values())
print(f"DEPENDENCY VALIDATION: PASSED")
print(f"Waves assigned: {max_wave}")
for w in range(1, max_wave + 1):
    wave_wps = [wp_id for wp_id, wave in waves.items() if wave == w]
    print(f"  Wave {w}: {', '.join(wave_wps)}")
DEPEOF
```

**If validation fails:** Report the error to the user and STOP. Do not proceed with invalid dependencies.

**DO NOT PROCEED TO STEP 5 until dependencies validated (or step skipped for independent WPs).**

---

### STEP 5: Generate Instruction Files (MANDATORY)

Before generating any launch scripts, select the shared base and resolve it once.
Use the printed `BASE_COMMIT` in every script, including later waves and retries.
In a fresh shell, restore that exact value rather than resolving the ref again.
New package branches start at that commit. Retries retain their later commits
and edits when the existing branch descends from the frozen base; otherwise stop
without resetting or discarding their work.

```bash
# Freeze the selected base once before rendering any worker launchers.
: "${BASE_REF:?Select the shared base ref before generating workers}"
BASE_COMMIT=$(git rev-parse --verify "$BASE_REF^{commit}") || exit 1
printf 'BASE_COMMIT=%s\n' "$BASE_COMMIT"
```

For each work package in the WBS, create an instructions file and a launch script.
Replace `<base-ref>` below with that same full `BASE_COMMIT`, never a branch name.

**For each WP-N, create:**

#### `instructions.md`

```bash
mkdir -p ".octo/parallel/WP-N"

cat > ".octo/parallel/WP-N/instructions.md" << 'INSTREOF'
# Work Package WP-N: <name>

## Task
<Clear description of what this work package must accomplish>

## Scope Boundaries
- IN SCOPE: <what this WP covers>
- OUT OF SCOPE: <what other WPs handle — explicit boundaries>

## Expected Output
- Files to create/modify: <explicit file paths — MANDATORY>
- Location: <where outputs go in the project>

## Integration Contract
- This WP produces: <what downstream consumers can expect>
- This WP consumes: <what it needs from the project, NOT from other WPs>

## Quality Requirements (MANDATORY)
- Code must compile/parse without errors
- Follow existing project conventions (naming, structure, patterns)
- Run any existing tests related to your changes — do NOT skip tests
- Run the project linter if one exists (eslint, ruff, golangci-lint, etc.)
- No `type: ignore`, `@ts-ignore`, `any` casts, or suppression comments unless the existing code already uses them
- No placeholder code — no `TODO`, `FIXME`, or stub implementations
- Verify your changes work by running or testing them before completing
- If you break existing tests, fix them — do not delete or skip them

## Committing (MANDATORY if you changed any file)
- Commit your work to this package's own branch before you finish. The worktree is removed once
  your commit exists and the tree is clean. Uncommitted work is retained for recovery.
- Stage explicit paths. Never `git add -A` or `git add .` — the coordination directory and other
  packages' stray files must not enter your commit.

## Dependency Context
- This WP depends on: <list of dependency WP IDs, or "none">
- Outputs from completed dependencies will be provided below when available
INSTREOF
```

**CRITICAL:** Every instructions.md MUST contain explicit file paths — parallel agents interpret vague scope independently, so without explicit paths two WPs may modify the same file or leave gaps between them. Vague descriptions like "create the auth module" are PROHIBITED — specify exact paths like `src/auth/oauth.ts`.

#### `launch.sh`

**v8.44.0: Each work package runs in its own git worktree** for full file isolation. This prevents write contention when multiple agents modify files simultaneously.

```bash
cat > ".octo/parallel/WP-N/launch.sh" << 'LAUNCHEOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${0}")" && pwd)"
PROJECT_ROOT="<absolute-project-root-path>"
WP_ID="WP-N"
WP_BRANCH="<wp-branch-name>"
BASE_REF="<base-ref>"
MODE="${1:-}"
PLUGIN_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
REGISTRY=""
failure_status=1

case "$MODE" in
    ''|--defer-cleanup) ;;
    *) echo 'Invalid Parallel launcher mode.' >&2; exit 1 ;;
esac
if [[ "$MODE" == --defer-cleanup && "$BASE_REF" != "${3:-}" ]]; then
    echo "ERROR: launcher base does not match the wave base for $WP_ID" >&2
    exit 1
fi

# Leave exit-code and .done behind when handling a worker failure so it can be
# diagnosed from the retained evidence.
fail() {
    echo "${1}" >&2
    if [[ -x "$REGISTRY" ]]; then
        "$REGISTRY" update "$WP_ID" --status failed --error "${1}" 2>/dev/null || true
    fi
    if printf '%s\n' "$failure_status" > "$SCRIPT_DIR/exit-code"; then
        python3 -c 'import sys; open(sys.argv[1], "x").close()' \
            "$SCRIPT_DIR/.done" 2>/dev/null || true
    fi
    exit "$failure_status"
}

# Keep cleanup and launcher admission on the same lock. The descriptor stays
# open through worker execution so cleanup cannot remove an active checkout.
if ! { exec 9>>"$SCRIPT_DIR/.launch.lock"; } ||
   ! python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null; then
    echo "ERROR: cannot lock $WP_ID for launch or cleanup; retained its worktree" >&2
    exit 1
fi

# Bash saves the locked descriptor privately while this group runs in the
# launcher shell. Git, the worker, and the registry cannot inherit the lock.
{
# A retry must not inherit the previous run's completion status.
rm -f "$SCRIPT_DIR/.done" "$SCRIPT_DIR/exit-code" || fail "ERROR: cannot clear completion markers"
# Resolve plugin inputs before creating the package worktree.
RESOLVED_PLUGIN_ROOT="$(cd -- "$PLUGIN_ROOT" 2>/dev/null && pwd -P)" ||
    fail "ERROR: cannot resolve the Octopus plugin directory"
jq -e '.name == "octo"' "$RESOLVED_PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1 ||
    fail "ERROR: cannot verify the Octopus plugin manifest at $RESOLVED_PLUGIN_ROOT"
REGISTRY="$RESOLVED_PLUGIN_ROOT/scripts/agent-registry.sh"
# Hook environments can otherwise redirect Git away from PROJECT_ROOT.
while IFS= read -r git_var; do unset "$git_var"; done < <(git rev-parse --local-env-vars)

# v8.44.0: Create isolated worktree for this work package.
# Each package checks out its OWN branch. git refuses to check one branch out
# in two worktrees, so reusing the session branch fails every package after the
# first, and a shared branch would also pile unrelated packages onto one ref.
cd "$PROJECT_ROOT" || fail "ERROR: cannot enter $PROJECT_ROOT"
PROJECT_ROOT="$(pwd -P)"
RESOLVED_BASE=$(git rev-parse --verify "$BASE_REF^{commit}") || fail "ERROR: shared base commit is unavailable"
[[ "$BASE_REF" == "$RESOLVED_BASE" ]] || fail "ERROR: shared base must be the frozen full commit ID"
WORKTREE_DIR="${PROJECT_ROOT}/../.octo-worktree-${PROJECT_ROOT##*/}-${WP_ID}"
COMMON_DIR="$(git rev-parse --git-common-dir)" || fail "ERROR: not a Git repository"
COMMON_DIR="$(cd "$COMMON_DIR" && pwd -P)" || fail "ERROR: cannot resolve repository identity"
git worktree prune 2>/dev/null || true
if [[ -d "$WORKTREE_DIR" ]]; then
    # Retry: reuse the existing worktree instead of discarding the work in it.
    cd "$WORKTREE_DIR" || fail "ERROR: cannot enter $WORKTREE_DIR"
else
    git worktree add -b "$WP_BRANCH" "$WORKTREE_DIR" "$BASE_REF" \
        > "$SCRIPT_DIR/worktree.log" 2>&1 ||
        git worktree add "$WORKTREE_DIR" "$WP_BRANCH" \
            >> "$SCRIPT_DIR/worktree.log" 2>&1 ||
        fail "ERROR: failed to create worktree at $WORKTREE_DIR (see worktree.log)"
fi

# Reject stale directories from another project, branch, or non-worktree path.
cd "$WORKTREE_DIR" || fail "ERROR: cannot enter $WORKTREE_DIR"
WORKTREE_DIR="$(pwd -P)"
validate_worktree() {
    local worktree_top worktree_common_dir worktree_branch
    worktree_top="$(git -C "$WORKTREE_DIR" rev-parse --show-toplevel)" || fail "ERROR: not a Git worktree; retained $WORKTREE_DIR"
    worktree_top="$(cd "$worktree_top" && pwd -P)" || fail "ERROR: cannot resolve worktree root; retained $WORKTREE_DIR"
    worktree_common_dir="$(git -C "$WORKTREE_DIR" rev-parse --git-common-dir)" || fail "ERROR: cannot identify worktree repository; retained $WORKTREE_DIR"
    worktree_common_dir="$(cd "$WORKTREE_DIR" && cd "$worktree_common_dir" && pwd -P)" || fail "ERROR: cannot resolve worktree repository; retained $WORKTREE_DIR"
    worktree_branch="$(git -C "$WORKTREE_DIR" symbolic-ref --quiet --short HEAD)" || fail "ERROR: worktree has detached HEAD; retained $WORKTREE_DIR"
    [[ "$worktree_top" == "$WORKTREE_DIR" && "$worktree_common_dir" == "$COMMON_DIR" && \
       "$worktree_branch" == "$WP_BRANCH" ]] || fail "ERROR: worktree repository or branch does not match this package; retained $WORKTREE_DIR"
    git -C "$WORKTREE_DIR" merge-base --is-ancestor "$BASE_REF" HEAD || fail "ERROR: worktree does not include the frozen base commit; retained $WORKTREE_DIR"
}
validate_worktree

EVIDENCE_DIR="$SCRIPT_DIR"
if [[ "$MODE" == --defer-cleanup ]]; then
    EVIDENCE_DIR="$PROJECT_ROOT/.octo/parallel/${2:?missing Parallel invocation}/.pending-$WP_ID"
    [[ -d "$EVIDENCE_DIR" ]] || fail "ERROR: cannot access invocation evidence for $WP_ID"
fi

if [[ -x "$REGISTRY" ]]; then
    "$REGISTRY" register "$WP_ID" "$WP_BRANCH" "$WORKTREE_DIR" 2>/dev/null || true
fi

cd "$WORKTREE_DIR" || fail "ERROR: cannot enter $WORKTREE_DIR"
unset CLAUDECODE
# v8.32.0: Credential isolation — work packages don't need provider keys
unset OPENAI_API_KEY AGY_AUTH_TOKEN ANTIGRAVITY_API_KEY OPENROUTER_API_KEY PERPLEXITY_API_KEY
# Record a nonzero provider exit before reporting completion.
claude -p --plugin-dir "$RESOLVED_PLUGIN_ROOT" < "$SCRIPT_DIR/instructions.md" > "$EVIDENCE_DIR/output.md" 2>"$EVIDENCE_DIR/agent.log"
EXIT_CODE=$?
# Preserve a worker failure even if inspection or evidence writing also fails.
# An incomplete handoff after a successful worker still returns failure.
if [[ "$EXIT_CODE" != 0 ]]; then
    failure_status="$EXIT_CODE"
fi
# Revalidate after the worker can change the repository or branch.
validate_worktree

# Remove only clean worktrees with commits on the package branch. Git can
# remove a worktree containing ignored files even without a force flag.
LOCAL_FILES="$(git -C "$WORKTREE_DIR" status --porcelain --untracked-files=normal --ignored 2>/dev/null)" ||
    fail "ERROR: cannot inspect worktree status; retained $WORKTREE_DIR"
# Status and worktree removal both honor index flags that can hide local work.
# Read NUL-delimited entries so unusual filenames cannot hide a flagged entry.
HIDDEN_INDEX="$(python3 - "$WORKTREE_DIR" <<'PY'
import subprocess
import sys

entries = subprocess.check_output([
    'git', '-C', sys.argv[1], 'ls-files', '-v', '-z',
]).split(b'\0')
print(int(any(entry[:1].upper() == b'S' or entry[:1].islower() for entry in entries)))
PY
)" || fail "ERROR: cannot inspect worktree index flags; retained $WORKTREE_DIR"
COMMITS="$(git -C "$WORKTREE_DIR" rev-list --count "$BASE_REF..HEAD" 2>/dev/null)" ||
    fail "ERROR: cannot inspect worktree commits; retained $WORKTREE_DIR"
WORKTREE_HEAD="$(git -C "$WORKTREE_DIR" rev-parse --verify HEAD)" ||
    fail "ERROR: cannot resolve the worktree commit; retained $WORKTREE_DIR"
cd "$PROJECT_ROOT" || fail "ERROR: cannot return to the project; retained $WORKTREE_DIR"

# Stage completion evidence before cleanup. For a monitored launch, the
# monitor must also publish its observed result before removing the worktree.
[[ ! -e "$SCRIPT_DIR/.done" && ! -L "$SCRIPT_DIR/.done" ]] ||
    fail "ERROR: cannot write .done; retained $WORKTREE_DIR"
printf '%s\n' "$COMMITS" > "$SCRIPT_DIR/commit-count" ||
    fail "ERROR: cannot write commit-count; retained $WORKTREE_DIR"
printf '%s\n' "$EXIT_CODE" > "$SCRIPT_DIR/exit-code" ||
    fail "ERROR: cannot write exit-code; retained $WORKTREE_DIR"
PENDING_DONE="$(mktemp "$SCRIPT_DIR/.done.XXXXXX")" ||
    fail "ERROR: cannot stage .done; retained $WORKTREE_DIR"
trap 'rm -f -- "$PENDING_DONE" 9>&-' EXIT

WORKTREE_REMOVED=0
if [[ "$EXIT_CODE" != 0 ]]; then
    echo "KEPT $WORKTREE_DIR: worker exited with status $EXIT_CODE" >&2
elif [[ "$HIDDEN_INDEX" == 1 ]]; then
    echo "KEPT $WORKTREE_DIR: index flags may hide uncommitted work on $WP_BRANCH" \
        >> "$EVIDENCE_DIR/agent.log"
elif [[ -z "$LOCAL_FILES" && "$COMMITS" -gt 0 ]]; then
    if [[ "$MODE" == --defer-cleanup ]]; then
        printf 'cleanup %s %s\n' "$WORKTREE_HEAD" "${2:?missing Parallel invocation}" > "$PENDING_DONE" ||
            fail "ERROR: cannot write cleanup request; retained $WORKTREE_DIR"
        # Capture the request under the launch lock. A later launcher
        # may clear the shared .done marker before this monitor reads it.
        printf '%s %s\n' "$WORKTREE_HEAD" "$2" > "$EVIDENCE_DIR/cleanup-request" ||
            fail "ERROR: cannot record invocation cleanup; retained $WORKTREE_DIR"
    else
        git worktree remove "$WORKTREE_DIR" 2>/dev/null ||
            fail "ERROR: cannot remove worktree; retained $WORKTREE_DIR"
        WORKTREE_REMOVED=1
    fi
elif [[ -n "$LOCAL_FILES" ]]; then
    echo "KEPT $WORKTREE_DIR: uncommitted changes or ignored files present on $WP_BRANCH" \
        >> "$EVIDENCE_DIR/agent.log"
else
    echo "KEPT $WORKTREE_DIR: no commits beyond $BASE_REF on $WP_BRANCH" \
        >> "$EVIDENCE_DIR/agent.log"
fi

# Publish the shared marker only after the invocation's worker status is saved.
if [[ "$MODE" == --defer-cleanup ]]; then
    printf '%s\n' "$EXIT_CODE" > "$EVIDENCE_DIR/worker-exit-code" ||
        fail "ERROR: cannot record the invocation exit code; retained $WORKTREE_DIR"
fi

if ! python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' \
    "$PENDING_DONE" "$SCRIPT_DIR/.done"; then
    if [[ "$WORKTREE_REMOVED" == 1 ]]; then
        git worktree add "$WORKTREE_DIR" "$WP_BRANCH" >&2 ||
            fail "ERROR: cannot publish .done or recreate the worktree; recover commits from $WP_BRANCH"
    fi
    fail "ERROR: cannot publish .done; retained $WORKTREE_DIR"
fi

if [[ -x "$REGISTRY" ]]; then
    if [[ "$EXIT_CODE" -eq 0 ]]; then
        "$REGISTRY" update "$WP_ID" --status done 2>/dev/null || true
    else
        "$REGISTRY" update "$WP_ID" --status failed --error "Exit code $EXIT_CODE" 2>/dev/null || true
    fi
fi
# The wave monitor reads the saved worker status after a successful handoff.
if [[ "$MODE" != --defer-cleanup ]]; then
    exit "$EXIT_CODE"
fi
} 9>&-
LAUNCHEOF

chmod +x ".octo/parallel/WP-N/launch.sh"
```

**You MUST replace all three placeholders:** `<absolute-project-root-path>` with the actual project
root (use `pwd`), `<wp-branch-name>` with this package's own branch from the WBS, and `<base-ref>`
with the full `BASE_COMMIT` printed above. Embed that same commit ID in every
package and wave, never a moving ref such as `origin/<trunk>`.

**Worktree fallback:** if git worktree is unavailable (shallow clone, detached HEAD), the launch
script fails closed and records a non-zero exit code plus `.done`, so the wave reports the failure
instead of hanging. A worktree that still holds uncommitted changes or ignored files is kept, and the
reason is appended to `agent.log`.
Worktrees with skip-worktree or assume-unchanged index flags are also retained,
because Git status can hide local edits or deletions under those flags.
A failed worker keeps its worktree for inspection. A direct launch returns
the worker's failure status after saving its completion evidence.
If a completion write fails before removal, the wave stops with the worktree
still available for inspection. After collecting the wave results, the monitor
rechecks each successful package's commit and worktree before deferred removal.
Cleanup is limited to ten seconds per worktree. If it fails, the saved result
retains the cleanup request for retry. When
running a launcher directly, if the final marker fails after removal, the
launcher attempts to reattach the checkout. If Git cannot reattach it, recover
the committed work from the package branch named in the error.

**Validation gate: `instructions_written`** — Verify all instruction files exist:

```bash
# Read the declared IDs so gaps in numbering do not change which workers are checked.
if ! package_ids=$(jq -ers '
  if length == 1 then .[0].work_packages else error("expected one WBS document") end
  | if type == "array" and length > 0 then map(.id) else error("expected work packages") end
  | if all(.[]; type == "string" and test("\\AWP-[1-9][0-9]*\\z"))
       and length == (unique | length)
    then .[] else error("expected unique WP-N IDs") end
' .octo/parallel/wbs.json); then
  printf '%s\n' 'Instruction files validation: FAILED - could not read valid work package IDs' >&2
  exit 1
fi

missing=0
wp_count=0
while IFS= read -r package_id; do
  wp_count=$((wp_count + 1))
  for file in instructions.md launch.sh; do
    path=".octo/parallel/$package_id/$file"
    if [[ ! -f "$path" ]]; then
      printf 'MISSING: %s\n' "$path"
      missing=$((missing + 1))
    fi
  done
done <<< "$package_ids"

if [[ "$missing" -eq 0 ]]; then
  echo "Instruction files validation: PASSED ($wp_count work packages)"
else
  echo "Instruction files validation: FAILED ($missing files missing)" >&2
  exit 1
fi
```

**DO NOT PROCEED TO STEP 6 until all instruction files validated.**

---

### STEP 6: Launch & Monitor — Wave-Based Execution (MANDATORY)

Launch work packages in dependency waves. A worker can start after its
prerequisites have successful results in this run’s results directory. Use
those same results when adding prerequisite output to its instructions. A
selective retry can carry forward successful results from its original run.

**If all WPs are in Wave 1** (no dependencies), this behaves identically to the original launch — backward compatible.

Before starting any worker, check the declared output files in the saved
work breakdown. Two packages can share a file only when one depends on the
other, directly or through another package. The same rule applies when one
output file would occupy a directory needed by another output. A later wave
alone does not declare a dependency.

**Wave-based launch sequence:**

Restore the full `BASE_COMMIT` from Step 5 before running this block.
Deferred cleanup uses the installed Octopus helper. If the helper is missing
or an older plan does not name the package branch, the monitor keeps the
checkout and its cleanup request for inspection.

```bash
PROJECT_ROOT="$(pwd -P)" || exit 1
: "${BASE_COMMIT:?Restore the frozen BASE_COMMIT from Step 5}"
PLUGIN_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
CLEANUP_HELPER=""
if resolved_plugin=$(cd -- "$PLUGIN_ROOT" 2>/dev/null && pwd -P); then
  CLEANUP_HELPER="$resolved_plugin/scripts/helpers/parallel-worktree-cleanup.py"
fi
GIT_PATH=$(type -P git) || exit 1
# Resolve the base in this project even when launched from a Git hook.
git_local_env=$(git rev-parse --local-env-vars) || exit 1
while IFS= read -r git_var; do
  unset "$git_var" || exit 1
done <<< "$git_local_env"
if ! resolved_base=$(git rev-parse --verify --end-of-options "$BASE_COMMIT^{commit}") ||
   [[ "$BASE_COMMIT" != "$resolved_base" ]]; then
  echo 'Restore the full frozen base commit from Step 5 before launching workers.' >&2
  exit 1
fi
# Capture the plan once. Step 5 may have run in a different shell.
PARALLEL_RESULTS_DIR=$(mktemp -d "$PROJECT_ROOT/.octo/parallel/run-results.XXXXXX") || exit 1
printf '%s\n' "$BASE_COMMIT" > "$PARALLEL_RESULTS_DIR/base-commit" || exit 1
WBS_FILE="$PARALLEL_RESULTS_DIR/wbs.json"
cp -- .octo/parallel/wbs.json "$WBS_FILE" || exit 1
WAVE_PLAN=$(python3 - "$WBS_FILE" <<'WAVEPLAN'
import json
import os
from pathlib import Path
import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as source:
        packages = json.load(source)["work_packages"]
    if not isinstance(packages, list) or not packages:
        raise ValueError("work_packages must be a nonempty list")

    plan = {}
    branches = {}
    outputs = {}
    for package in packages:
        package_id = package["id"]
        wave = package.get("wave", 1)
        dependencies = package.get("dependencies", [])
        branch = package.get("branch", "-")
        if not isinstance(package_id, str) or not re.fullmatch(r"WP-[1-9][0-9]*", package_id):
            raise ValueError("each work package needs a WP-N ID")
        if package_id in plan:
            raise ValueError(f"duplicate package ID {package_id}")
        if type(wave) is not int or not 1 <= wave <= len(packages):
            raise ValueError(f"{package_id} has an invalid wave")
        if not isinstance(dependencies, list) or any(not isinstance(dep, str) for dep in dependencies):
            raise ValueError(f"{package_id} has an invalid dependency list")
        paths = package.get("expected_outputs", [])
        if not isinstance(branch, str) or not branch or re.search(r"[\x00-\x20\x7f]", branch):
            raise ValueError(f"{package_id} has an invalid branch name")
        if not isinstance(paths, list) or any(not isinstance(path, str) or not path.strip() for path in paths):
            raise ValueError(f"{package_id} needs a list of output file paths")
        plan[package_id] = (wave, dependencies)
        branches[package_id] = branch
        outputs[package_id] = {os.path.realpath(path) for path in paths}

    for package_id, (wave, dependencies) in plan.items():
        if any(dep not in plan or plan[dep][0] >= wave for dep in dependencies):
            raise ValueError(f"{package_id} needs all dependencies in earlier waves")

    prerequisites = {}
    owners_by_output = {}
    for package_id in sorted(plan, key=lambda item: plan[item][0]):
        dependencies = plan[package_id][1]
        required = set(dependencies)
        for dependency in dependencies:
            required.update(prerequisites[dependency])
        prerequisites[package_id] = required
        for path in sorted(outputs[package_id]):
            owners_by_output.setdefault(path, []).append(package_id)

    for path, owners in owners_by_output.items():
        # Check path components so adjacent names such as lib and lib-old stay independent.
        for output in (Path(path), *Path(path).parents):
            for owner in owners_by_output.get(str(output), ()):
                for package_id in owners:
                    if (owner == package_id or owner in prerequisites[package_id]
                            or package_id in prerequisites[owner]):
                        continue
                    raise ValueError(
                        f"{owner} declares {os.path.relpath(output)!r} and {package_id} "
                        f"declares {os.path.relpath(path)!r} without a dependency between them"
                    )
except (OSError, KeyError, TypeError, ValueError) as error:
    sys.exit(f"Cannot launch Parallel workers: invalid work breakdown: {error}")

print(max(wave for wave, _ in plan.values()))
for package_id, (wave, dependencies) in plan.items():
    print(wave, package_id, branches[package_id], *dependencies)
WAVEPLAN
) || exit 1
read -r MAX_WAVE <<< "$WAVE_PLAN"
TIMEOUT=600  # 10 minutes per wave
CLEANUP_TIMEOUT=10
reconcile_cleanup() {
  local package_id="$1" branch="$2" request="$PARALLEL_RESULTS_DIR/$1/cleanup-request"
  if [[ -e "$request" || -L "$request" ]]; then
    if [[ -f "$CLEANUP_HELPER" ]] &&
       python3 -I - "$CLEANUP_TIMEOUT" "$CLEANUP_HELPER" "$GIT_PATH" "$PROJECT_ROOT" \
        "$package_id" "$branch" "$BASE_COMMIT" "$request" <<'CLEANUP'
import os
import signal
import subprocess
import sys

timeout, helper, *arguments = sys.argv[1:]
cleanup = subprocess.Popen(
    [sys.executable, "-I", helper, *arguments], start_new_session=True,
    env={"PATH": os.defpath, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"},
)
try:
    sys.exit(cleanup.wait(timeout=float(timeout)))
except (subprocess.TimeoutExpired, KeyboardInterrupt):
    # Stop the cleanup helper and its Git subprocesses together.
    try:
        os.killpg(cleanup.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    cleanup.wait()
    sys.exit(1)
CLEANUP
    then
      rm -f -- "$request"
    else
      printf 'Deferred cleanup for %s did not finish. Its checkout is available for inspection or cleanup on retry.\n' "$package_id" >&2
    fi
  fi
}
if [[ -n "${PARALLEL_RETRY_FROM:-}" ]]; then
  if [[ "$PARALLEL_RETRY_FROM" != "$PROJECT_ROOT/.octo/parallel/"run-results.* ]] ||
     ! cmp -s "$PARALLEL_RETRY_FROM/wbs.json" "$WBS_FILE"; then
    echo 'Restore the previous results directory and its unchanged work breakdown before retrying.' >&2
    exit 1
  fi
  if ! cmp -s "$PARALLEL_RETRY_FROM/base-commit" "$PARALLEL_RESULTS_DIR/base-commit"; then
    echo 'Selective retry requires the same saved base commit. Start a fresh run if the base changed or was not recorded.' >&2
    exit 1
  fi
  while read -r _ previous_id _; do
    [[ -n "$previous_id" ]] || continue
    previous_result="$PARALLEL_RETRY_FROM/$previous_id"
    if IFS= read -r code 2>/dev/null < "$previous_result/exit-code" && [[ "$code" == 0 ]]; then
      reused_stage="$PARALLEL_RESULTS_DIR/.pending-$previous_id"
      if ! cp -R -- "$previous_result" "$reused_stage" ||
         ! touch "$reused_stage/.reused" ||
         ! python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' \
           "$reused_stage" "$PARALLEL_RESULTS_DIR/$previous_id"; then
        printf 'Could not carry forward %s. Retry from the original results directory %s.\n' \
          "$previous_id" "$PARALLEL_RETRY_FROM" >&2
        exit 1
      fi
    fi
  done <<< "$WAVE_PLAN"
fi
printf 'PARALLEL_RESULTS_DIR=%q\n' "$PARALLEL_RESULTS_DIR" || exit 1

publish_observed_result() {
  local package_id="$1" status="$2"
  local staging="$PARALLEL_RESULTS_DIR/.pending-$package_id"
  printf '%s\n' "$status" > "$staging/exit-code" || return 1
  rm -f -- "$staging/worker-exit-code" || return 1
  if [[ "$status" != 0 ]]; then
    rm -f -- "$staging/cleanup-request" || return 1
  fi
  python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' \
    "$staging" "$PARALLEL_RESULTS_DIR/$package_id"
}

stop_failed_wave() {
  local pid
  local -a stopping=()
  for pid in "$@"; do
    if kill -TERM -- "-$pid" 2>/dev/null; then
      stopping+=("$pid")
    fi
  done
  if [[ "${#stopping[@]}" -gt 0 ]]; then
    sleep 1
    for pid in "${stopping[@]}"; do
      kill -KILL -- "-$pid" 2>/dev/null || true
    done
  fi
  for pid in "$@"; do
    wait "$pid" 2>/dev/null || true
  done
}

echo "Executing $MAX_WAVE wave(s)..."

for ((WAVE=1; WAVE<=MAX_WAVE; WAVE++)); do
  echo ""
  echo "=== WAVE $WAVE ==="
  echo ""

  WAVE_WPS=()
  while read -r planned_wave planned_id _; do
    if [[ "$planned_wave" == "$WAVE" && -n "$planned_id" && ! -d "$PARALLEL_RESULTS_DIR/$planned_id" ]]; then
      WAVE_WPS+=("$planned_id")
    fi
  done <<< "$WAVE_PLAN"
  WAVE_TOTAL=${#WAVE_WPS[@]}
  [[ "$WAVE_TOTAL" -gt 0 ]] || continue

  # Validate every dependency before modifying instructions or launching this wave.
  for WP_ID in "${WAVE_WPS[@]}"; do
    DEPS=$(awk -v id="$WP_ID" '$(2) == id { for (i = 4; i <= NF; i++) print $i }' <<< "$WAVE_PLAN") || exit 1
    for DEP in $DEPS; do
      DEP_RESULT="$PARALLEL_RESULTS_DIR/$DEP/exit-code"
      if ! IFS= read -r DEP_STATUS 2>/dev/null < "$DEP_RESULT" || [[ "$DEP_STATUS" != 0 ]]; then
        echo "Wave $WAVE blocked: dependency $DEP of $WP_ID has not completed successfully. Inspect its retained evidence before retrying." >&2
        exit 1
      fi
    done
  done

  # Inject outputs from successful dependency WPs into instructions
  for WP_ID in "${WAVE_WPS[@]}"; do
    WP_NUM="${WP_ID#WP-}"
    WP_DIR=".octo/parallel/$WP_ID"

    DEPS=$(awk -v id="$WP_ID" '$(2) == id { for (i = 4; i <= NF; i++) print $i }' <<< "$WAVE_PLAN") || exit 1

    if [[ -n "$DEPS" ]]; then
      echo "Injecting dependency outputs into $WP_ID..."
      if [[ ! -f "$WP_DIR/instructions.md" ]] || ! (
        printf '\n## Outputs from Dependencies\n' || exit 1
        for DEP in $DEPS; do
          DEP_DIR="$PARALLEL_RESULTS_DIR/$DEP"
          if [[ -f "$DEP_DIR/output.md" ]]; then
            printf '\n### From %s:\n' "$DEP" || exit 1
            head -c 4000 "$DEP_DIR/output.md" || exit 1
          fi
        done
      ) >> "$WP_DIR/instructions.md"; then
        printf 'Wave %s blocked: could not prepare dependency instructions for %s. Regenerate the instructions for this wave before retrying.\n' \
          "$WAVE" "$WP_ID" >&2
        exit 1
      fi
    fi
  done

  # Launch WPs in this wave with 12s stagger
  WAVE_COUNT=0
  WAVE_IDS=()
  WAVE_PIDS=()
  # Job control gives each background launcher its own process group, so a
  # failed wave can stop the launcher and its provider together.
  set -m || exit 1
  for WP_ID in "${WAVE_WPS[@]}"; do
    WP_NUM="${WP_ID#WP-}"
    echo "Launching $WP_ID at $(date '+%H:%M:%S')..."
    # The launcher clears shared markers under its lock and records this
    # invocation's evidence in its own staging directory.
    if ! mkdir -- "$PARALLEL_RESULTS_DIR/.pending-$WP_ID"; then
      stop_failed_wave "${WAVE_PIDS[@]}"
      exit 1
    fi
    bash ".octo/parallel/$WP_ID/launch.sh" --defer-cleanup "${PARALLEL_RESULTS_DIR##*/}" "$BASE_COMMIT" &
    WP_PID=$!
    WAVE_IDS+=("$WP_ID")
    WAVE_PIDS+=("$WP_PID")
    echo "$WP_PID" > ".octo/parallel/$WP_ID/pid"
    echo "  $WP_ID launched (PID: $WP_PID)"
    WAVE_COUNT=$((WAVE_COUNT + 1))

    # 12-second stagger within wave (skip after last)
    if [[ "$WAVE_COUNT" -lt "$WAVE_TOTAL" ]]; then
      echo "  Waiting 12 seconds before next launch..."
      sleep 12
    fi
  done
  set +m

  # Monitor this wave
  START_TIME=$(date +%s)
  COMPLETED=0

  echo "Monitoring Wave $WAVE ($WAVE_TOTAL WPs, timeout: ${TIMEOUT}s)..."

  while [[ "$COMPLETED" -lt "$WAVE_TOTAL" ]]; do
    # Keep the owned child identities in this shell. The PID files are for diagnostics.
    for WP_INDEX in "${!WAVE_PIDS[@]}"; do
      WP_ID="${WAVE_IDS[WP_INDEX]}"
      WP_PID="${WAVE_PIDS[WP_INDEX]}"
      if kill -0 "$WP_PID" 2>/dev/null; then
        continue
      fi
      launcher_status=0
      wait "$WP_PID" || launcher_status=$?
      result_status=$launcher_status
      marker_observed=false
      if [[ "$launcher_status" == 0 ]]; then
        # Keep the final newline through command substitution. A partial
        # write or a record with extra lines cannot confirm completion.
        result_status=''
        if worker_status=$(cat "$PARALLEL_RESULTS_DIR/.pending-$WP_ID/worker-exit-code" 2>/dev/null && printf '.'); then
          observed_status=${worker_status%$'\n.'}
          if [[ "$worker_status" == "$observed_status"$'\n.' &&
                "$observed_status" =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( observed_status <= 255 )); then
            result_status=$observed_status
            marker_observed=true
          fi
        fi
      fi
      # Keep pending cleanup with the observed evidence so retries can finish it.
      if ! publish_observed_result "$WP_ID" "$result_status"; then
        echo "Wave $WAVE failed: cannot record the observed result for $WP_ID. Unconfirmed evidence remains at $PARALLEL_RESULTS_DIR/.pending-$WP_ID." >&2
        stop_failed_wave "${WAVE_PIDS[@]}"
        exit 1
      fi
      if [[ "$marker_observed" == false ]]; then
        printf 'Wave %s failed: %s launcher exited with status %s without a successful completion. Inspect its retained evidence before retrying.\n' \
          "$WAVE" "$WP_ID" "$launcher_status" >&2
        stop_failed_wave "${WAVE_PIDS[@]}"
        exit 1
      fi
      # A completion marker proves termination. Check the reported result
      # before waiting for other workers in the same wave.
      if [[ "$result_status" != 0 ]]; then
        echo "Wave $WAVE failed: $WP_ID has no successful exit status. Inspect its retained evidence before retrying." >&2
        stop_failed_wave "${WAVE_PIDS[@]}"
        exit 1
      fi
      unset 'WAVE_PIDS[WP_INDEX]'
      COMPLETED=$((COMPLETED + 1))
    done

    ELAPSED=$(( $(date +%s) - START_TIME ))
    echo "Wave $WAVE progress: $COMPLETED/$WAVE_TOTAL complete (${ELAPSED}s elapsed)"

    if [[ "$COMPLETED" -lt "$WAVE_TOTAL" && "$ELAPSED" -gt "$TIMEOUT" ]]; then
      echo "TIMEOUT: Wave $WAVE did not complete within ${TIMEOUT}s. Dependent launches stopped; workers and evidence are retained. Wait for completion or cancel the owned workers before retrying." >&2
      exit 1
    fi

    if [[ "$COMPLETED" -lt "$WAVE_TOTAL" ]]; then
      # v8.45.0: Fire reaction engine between poll cycles
      REACTIONS="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/reactions.sh"
      if [[ -x "$REACTIONS" ]]; then
        "$REACTIONS" check-all 2>/dev/null || true
      fi
      sleep 15
    fi
  done

  echo "Wave $WAVE complete: $COMPLETED/$WAVE_TOTAL succeeded."
done

# Keep checkout cleanup outside the monitor loop so a slow Git operation
# cannot delay result collection or prevent a wave's timeout from firing.
while read -r _ package_id branch _; do
  [[ -n "$package_id" ]] || continue
  reconcile_cleanup "$package_id" "$branch"
done <<< "$WAVE_PLAN"

echo ""
echo "All waves executed."
```

**Validation gate: `processes_launched`** — Verify PID files exist for all WPs.

**IMPORTANT:** Run the complete wave sequence in one Bash invocation. The shell that starts the workers must monitor them and collect their exit statuses. The monitor loop will block until each wave completes or times out.

Proceed to Step 7 when the wave command returns. Restore the exact
`PARALLEL_RESULTS_DIR` assignment printed by that invocation in the next shell.
To retry failed or incomplete packages, first stop or wait for any remaining
workers. With the same saved work breakdown and frozen base commit, set
`PARALLEL_RETRY_FROM` to the previous invocation's results directory and rerun
Step 6. The new results include the prior successful packages and the outcomes
of the packages retried. Start a fresh run if the base changed or the earlier
results do not record a base.

---

### STEP 7: Aggregate & Present (MANDATORY)

Aggregate the results observed by this invocation. After a failed or timed-out
wave, report packages whose launchers were never confirmed as incomplete. Their
worktrees and diagnostic files can still be inspected.

**Read the captured outputs and exit codes:**

```bash
# Read the declared IDs in this shell before reading any worker results.
if [[ "${PARALLEL_RESULTS_DIR:-}" != "$(pwd -P)/.octo/parallel/"run-results.* || ! -d "$PARALLEL_RESULTS_DIR" ]]; then
  echo 'Restore the results directory printed by the current wave invocation.' >&2
  exit 1
fi
package_ids=$(jq -ers '
  if length == 1 then .[0].work_packages else error("expected one WBS document") end
  | if type == "array" and length > 0 then map(.id) else error("expected work packages") end
  | if all(.[]; type == "string" and test("\\AWP-[1-9][0-9]*\\z"))
       and length == (unique | length)
    then .[] else error("expected unique WP-N IDs") end
' "$PARALLEL_RESULTS_DIR/wbs.json") || exit 1
echo "=== WORK PACKAGE RESULTS ==="
echo ""

FAILED=0
SUCCEEDED=0
INCOMPLETE=0

while IFS= read -r package_id; do
  WP_DIR="$PARALLEL_RESULTS_DIR/$package_id"
  if ! IFS= read -r EXIT_CODE 2>/dev/null < "$WP_DIR/exit-code" || [[ ! "$EXIT_CODE" =~ ^[0-9]+$ ]]; then
    STATUS="INCOMPLETE"
    INCOMPLETE=$((INCOMPLETE + 1))
  elif [[ "$EXIT_CODE" == "0" ]]; then
    STATUS="SUCCESS"
    SUCCEEDED=$((SUCCEEDED + 1))
  else
    STATUS="FAILED (exit code: $EXIT_CODE)"
    FAILED=$((FAILED + 1))
  fi

  printf '%s: %s\n' "$package_id" "$STATUS"

  if [[ -f "$WP_DIR/output.md" ]]; then
    OUTPUT_SIZE=$(wc -c < "$WP_DIR/output.md" | tr -d ' ')
    echo "  Output: $OUTPUT_SIZE bytes"
  else
    echo "  Output: MISSING"
  fi

  echo ""
done <<< "$package_ids"

echo "=== SUMMARY ==="
echo "Total: $((SUCCEEDED + FAILED + INCOMPLETE)) | Succeeded: $SUCCEEDED | Failed: $FAILED | Incomplete: $INCOMPLETE"
```

**Then read the captured `output.md` and `agent.log` files** in the package's
subdirectory of `PARALLEL_RESULTS_DIR`. An early launcher failure may have
no provider output or log. **Review quality before declaring success:**

1. Read all `output.md` files from completed WPs
2. Flag failed WPs with their exit code and any captured `agent.log` content
3. **Quality spot-check each succeeded WP** — scan output for:
   - Suppression markers (`@ts-ignore`, `type: ignore`, `noqa`, `eslint-disable`)
   - Placeholder code (`TODO`, `FIXME`, `not implemented`, stub functions)
   - Test skip markers (`skip`, `xit`, `xdescribe`, `pytest.mark.skip`)
   - If any found: flag as **QUALITY WARNING** (do not auto-fail, but surface to user)
4. List any files created or modified across all WPs
5. Note any integration points that need manual attention (shared interfaces, overlapping files)

**Present results in this format:**

```
=== TEAM OF TEAMS - RESULTS ===

Compound Task: <original task>
Work Packages: N total | N succeeded | N failed | N incomplete

WP-1: <name> - [SUCCESS/FAILED/INCOMPLETE]
  <summary of what was accomplished>

WP-2: <name> - [SUCCESS/FAILED/INCOMPLETE]
  <summary of what was accomplished>

...

Integration Notes:
- <any cross-WP concerns>
- <files that may need reconciliation>

Failed Work Packages (if any):
- WP-X: <error summary from agent.log>

Coordination Files: .octo/parallel/
```

**Validation gate: `all_work_packages_complete`** — All declared WPs have a successful result recorded by this wave invocation.

**Agent registry summary** (v8.44.0):

```bash
# Show agent registry status for this parallel run
REGISTRY="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/agent-registry.sh"
if [[ -x "$REGISTRY" ]]; then
  echo ""
  echo "=== AGENT REGISTRY ==="
  "$REGISTRY" list
fi
```

---

## Coordination Protocol Directory Structure

Created and managed by this skill:

```
.octo/parallel/
  wbs.json              # Work Breakdown Structure
  WP-1/
    instructions.md     # Task instructions for this WP
    launch.sh           # Launch script (runs claude -p)
    output.md           # Agent output for a direct (unmonitored) launch
    agent.log           # Agent stderr for a direct (unmonitored) launch
    exit-code           # Process exit code (created by launch.sh)
    pid                 # Process ID (created by orchestrator)
    .done               # Completion marker (created by launch.sh)
    .launch.lock        # Serializes launcher admission and deferred cleanup
  run-results.XXXXXX/   # Plan, observed statuses, and captured evidence for one wave invocation
  WP-2/
    ...
  WP-N/
    ...
```

---


---

## Example Usage

### Example: Authentication System

```
User: flow-parallel build a full authentication system with OAuth, RBAC, and audit logging

Decomposition:
  WP-1: OAuth Integration
    - OAuth provider setup (Google, GitHub)
    - Token management and refresh
    - Callback handlers
    Files: src/auth/oauth.ts, src/auth/providers/

  WP-2: RBAC Implementation
    - Role and permission models
    - Authorization middleware
    - Role assignment API
    Files: src/auth/rbac.ts, src/middleware/authorize.ts

  WP-3: Audit Logging
    - Audit event model
    - Logging middleware
    - Audit query API
    Files: src/audit/logger.ts, src/audit/events.ts

Each WP runs as independent claude -p with full Octopus plugin.
Results aggregated after all complete.
```

### Example: Migration (batch-style)

```
User: flow-parallel migrate all components in src/components/ from class components to functional React with hooks

Decomposition:
  WP-1: Form components (src/components/forms/)
  WP-2: Layout components (src/components/layout/)
  WP-3: Data display components (src/components/tables/, src/components/charts/)
  WP-4: Navigation components (src/components/nav/)

Each WP migrates its directory, runs existing tests, fixes any failures.
No overlapping files — safe to merge all results.
```

### Example: Fix multiple issues in parallel

```
User: flow-parallel fix issue #12, issue #15, and issue #22

Decomposition (after reading each issue):
  WP-1: Fix #12 — login redirect loop (src/auth/login.ts)
  WP-2: Fix #15 — pagination off-by-one (src/api/pagination.ts)
  WP-3: Fix #22 — dark mode toggle not persisting (src/hooks/useTheme.ts)

No file overlaps detected — all three run in Wave 1.
Each WP runs related tests before marking complete.
```

### Example: Build independent tools in parallel

```
User: flow-parallel build a confluence scraper in go, a markdown-to-obsidian converter, a qdrant vectorizer, and a CLI search tool

Decomposition:
  WP-1: Confluence scraper (cmd/scraper/) — Wave 1
  WP-2: Markdown-to-Obsidian converter (cmd/converter/) — Wave 2 (depends on WP-1 output format)
  WP-3: Qdrant vectorizer (cmd/vectorizer/) — Wave 2 (depends on WP-2 output format)
  WP-4: CLI search tool (cmd/search/) — Wave 2 (depends on WP-3 schema)

Wave 1 completes first, output format injected into Wave 2 instructions.
Each WP builds, runs go test, and verifies the binary works.
```
