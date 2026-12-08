---
name: flow-parallel
description: "Decompose and execute large changes, migrations, or multi-issue fixes in parallel with quality gates"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$flow-parallel` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# STOP - SKILL ALREADY LOADED

**DO NOT call Skill() again. DO NOT load any more skills. Execute directly.**


## EXECUTION CONTRACT (MANDATORY - CANNOT SKIP)

This skill uses **ENFORCED execution mode**. You MUST follow this exact 7-step sequence.

**Architectural Principle:** Each work package runs in an independent Claude Code process. The launcher explicitly loads the verified Octopus plugin directory so each worker has its agents, workflow skills, and quality gates, even when the parent uses Codex.


### STEP 1: Clarifying Questions (MANDATORY)

**Ask via AskUserQuestion BEFORE any other action.**

You MUST gather these inputs from the user — without scope, count, and dependency answers, the decomposition will be generic and produce overlapping work packages that cause merge conflicts:

```
AskUserQuestion with these questions:

1. **Compound task**: What compound task should be decomposed?
   - Use inline args if provided (e.g., $flow-parallel "build auth system")
   - If no args: ask "What compound task should I decompose into parallel work packages?"

2. **Work package count**: How many work packages?
   - Options: "3 (Recommended)", "4", "5", "Custom (up to 10)"
   - Default: 3-5 is optimal

3. **Dependencies**: Are the work packages independent?
   - "Fully independent - no dependencies between packages (Recommended)"
   - "Some dependencies - packages may need to share interfaces"
   - "Sequential dependencies - packages must complete in order"
```

If user provided a description inline with the command (e.g., `$flow-parallel build a full auth system with OAuth, RBAC, and audit logging`), use that as the task description but STILL ask remaining questions (count, dependencies).

If user says "skip" for any question, use defaults: 3 work packages, fully independent.

**DO NOT PROCEED TO STEP 2 until questions answered.**


### STEP 2: Display Visual Indicators (MANDATORY - BLOCKING)

**MANDATORY: You MUST use the native shell command tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**

```bash
bash "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/check-providers.sh"
```

**Use the ACTUAL results below. PROHIBITED: Showing only "🔵 Claude: Available ✓" without listing all providers.**

**Display this banner with real provider status BEFORE any decomposition:**

```
🐙 CLAUDE OCTOPUS ACTIVATED - Team of Teams Mode
Parallel Phase: Decomposing compound task into N independent work packages

Architecture:
  Main (this session) - Orchestrator: decompose, launch, monitor, aggregate
  WP-1..WP-N (claude -p) - Independent workers with full plugin capabilities

Each worker:
  - Runs as independent claude -p process in its own git worktree
  - Loads full Octopus plugin
  - Has own context, tools, and quality gates
  - Produces output.md + exit-code
  - Tracked in agent registry (~/.claude-octopus/agents/registry.json)

Estimated Time: 5-15 minutes (depending on task complexity)
```

**DO NOT PROCEED TO STEP 3 until banner displayed.**


### STEP 3: Read Prior State (MANDATORY - State Management)

**Before decomposing, read any prior context:**

```bash
# Initialize state if needed
if [[ -d ".octo" ]]; then
  echo "Found existing .octo/ state directory"
else
  echo "No prior .octo/ state found - starting fresh"
fi

# Check for prior discover/spec context
if [[ -f ".octo/STATE.md" ]]; then
  echo "Prior state found:"
  cat .octo/STATE.md
fi

if [[ -f ".octo/PROJECT.md" ]]; then
  echo "Prior project context found:"
  cat .octo/PROJECT.md
fi
```

Use any prior context (discover findings, spec definitions, project state) to inform the WBS decomposition.

**DO NOT PROCEED TO STEP 4 until state read.**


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
mkdir -p .octo/parallel || exit 1
RUN_ID=$(python3 -I -c 'import uuid; print(uuid.uuid4().hex)') || exit 1
PARALLEL_DIR=".octo/parallel/$RUN_ID"
mkdir -m 700 "$PARALLEL_DIR" || exit 1
printf 'RUN_ID=%s\n' "$RUN_ID"

# Write wbs.json
cat > "$PARALLEL_DIR/wbs.json" << 'WBSEOF'
{
  "run_id": "<run-id>",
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
      "branch": "octo/parallel/<run-id>/WP-1",
      "status": "pending"
    }
  ]
}
WBSEOF
```

**You MUST write actual WBS content** based on your analysis of the compound task. The JSON above is a template — populate it with real decomposition. Template or placeholder WBS produces vague instructions that agents interpret differently, causing duplicate work or missed scope.

Replace `<run-id>` in the saved `run_id` and every branch with the printed
`RUN_ID`. Use each package's exact ID at the end of its branch. Generate a new
ID for a new invocation. Record the printed ID in the conversation and pass it
explicitly to every later block. For a retry, select the same saved run directory
and reuse its branch names after the earlier coordinator and workers have stopped.
Each new invocation writes its WBS, launchers and results under its own directory.
Existing results in the legacy shared directory can still be read in Step 7.

**Validation gate `wbs_generated`** checks that the selected run's `wbs.json` has a nonempty list of uniquely identified work packages. When a package declares dependencies, they must be a list of `WP-N` IDs.

```bash
# Validate WBS was created
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
if [[ ! -f "$PARALLEL_DIR/wbs.json" ]]; then
  printf '%s\n' 'WBS validation: FAILED - file not found' >&2
  exit 1
fi
python3 -I - "$PARALLEL_DIR/wbs.json" <<'PY_WBS' || exit 1
import json
import re
import sys


def reject_constant(value):
    raise ValueError(f"{value} is not a valid JSON value")


try:
    with open(sys.argv[1], encoding="utf-8") as wbs:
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


### STEP 4.5: Adversarial WBS Cross-Check (RECOMMENDED)

**After generating the WBS but BEFORE dependency validation, cross-check the decomposition with a second model.** Single-model decomposition often produces work packages with hidden dependencies, ambiguous interface contracts, or scope gaps that cause merge conflicts and duplicated work.

**If an external provider is available, dispatch the WBS for adversarial review through Octopus routing:**

```bash
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
WBS_CONTENT=$(<"$PARALLEL_DIR/wbs.json")
review_provider=""
command -v codex >/dev/null 2>&1 && review_provider="codex"
[[ -z "$review_provider" ]] && command -v agy >/dev/null 2>&1 && review_provider="agy"

if [[ -n "$review_provider" ]]; then
  "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" spawn "$review_provider" \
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


### STEP 4.6: Dependency Validation & Wave Assignment (MANDATORY)

If any work package has non-empty `dependencies`, validate the dependency graph and assign wave numbers.

**Skip this step** if all work packages have `"dependencies": []` — they all get wave 1 (backward compatible).

**Run dependency validation and wave assignment:**

```bash
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
python3 - "$PARALLEL_DIR/wbs.json" << 'DEPEOF'
import json, sys

with open(sys.argv[1], encoding="utf-8") as f:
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

with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(wbs, f, indent=2)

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
Use `run_id` and the package's branch from the saved WBS when rendering each
launcher, including when picking up a retry in a fresh shell.

**For each WP-N, create:**

#### `instructions.md`

```bash
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
mkdir -p "$PARALLEL_DIR/WP-N" || exit 1

cat > "$PARALLEL_DIR/WP-N/instructions.md" << 'INSTREOF'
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
- Commit your work to this package's own branch before you finish. The launcher retains
  the worktree for review and recovery.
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
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
cat > "$PARALLEL_DIR/WP-N/launch.sh" << 'LAUNCHEOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${0}")" && pwd)"
PROJECT_ROOT="<absolute-project-root-path>"
WP_ID="WP-N"
WP_BRANCH="<wp-branch-name>"
RUN_ID="<run-id>"
REGISTRY_ID="parallel-$RUN_ID-$WP_ID"
# The coordinator passes a fresh ID for its launch. A direct retry gets its own.
ATTEMPT_ID="${1:-}"
if [[ -z "$ATTEMPT_ID" ]]; then
    ATTEMPT_ID="$(python3 -I -c 'import uuid; print(uuid.uuid4().hex)')" || exit 1
fi
[[ "$ATTEMPT_ID" =~ ^[0-9a-f]{32}$ ]] || { echo "ERROR: invalid Parallel attempt ID" >&2; exit 1; }
BASE_REF="<base-ref>"
PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
REGISTRY=""
WORKER_LOG=""
LOG_FINALIZED=false

write_evidence() {
    python3 -I - "$SCRIPT_DIR/${1}" "${2:-}" <<'PYTHON'
import os
from pathlib import Path
import stat
import sys
from tempfile import TemporaryDirectory

path = Path(sys.argv[1])
try:
    if path.name != ".done":
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            pass
        else:
            if not stat.S_ISREG(mode):
                raise OSError("expected a regular evidence file")
    with TemporaryDirectory(prefix=".evidence-", dir=path.parent) as directory:
        staged = Path(directory) / path.name
        value = sys.argv[2]
        staged.write_text(value + "\n" if value else "", encoding="ascii")
        if path.name == ".done":
            # Link the complete marker into place without replacing an existing path.
            os.link(staged, path)
        else:
            staged.replace(path)
except OSError as error:
    sys.exit(f"{path}: {error}")
PYTHON
}

publish_log() {
    if [[ "$LOG_FINALIZED" == false ]]; then
        LOG_FINALIZED=true
        if python3 -I -c '
import os
from pathlib import Path
import sys

source = Path(sys.argv[1])
os.replace(source, sys.argv[2])
source.unlink(missing_ok=True)  # rename can be a no-op for two links to the same file
' \
            "$WORKER_LOG" "$SCRIPT_DIR/agent.log"; then
            rmdir "${WORKER_LOG%/*}" 2>/dev/null || true
        else
            printf 'WARNING: cannot publish agent.log; see %s\n' "$WORKER_LOG" >&2
        fi
    fi
}

fail() {
    local failure_code="${2:-1}"
    printf '%s\n' "${1}" >&2
    if [[ -n "$WORKER_LOG" ]]; then
        printf '%s\n' "${1}" >&3
        publish_log
    fi
    if [[ -x "$REGISTRY" ]]; then
        "$REGISTRY" update "$REGISTRY_ID" --status failed --error "${1}" --if-attempt "$ATTEMPT_ID" 2>/dev/null || true
    fi
    if ! write_evidence exit-code "$failure_code" || ! write_evidence .done "$ATTEMPT_ID"; then
        printf 'ERROR: cannot record failure evidence for %s\n' "$WP_ID" >&2
    fi
    exit "$failure_code"
}

# Refuse a simultaneous retry before clearing or publishing any evidence.
[[ "$RUN_ID" =~ ^[0-9a-f]{32}$ ]] || { echo "ERROR: expected the saved Parallel run ID" >&2; exit 1; }
exec 9< "$SCRIPT_DIR" || exit 1
python3 -I - <<'WORKERLOCK' || exit 1
import fcntl
import sys

try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("ERROR: this Parallel work package already has an active launcher")
WORKERLOCK
# Record the admitted attempt outside the work package so a retry still
# supersedes the old result if its package directory has become read-only.
write_evidence "../.$WP_ID.attempt" "$ATTEMPT_ID" || {
    # Keep an earlier result from counting as this retry when the run record is unwritable.
    rm -f -- "$SCRIPT_DIR/.done" "$SCRIPT_DIR/exit-code" ||
        printf 'ERROR: cannot clear completion markers for %s\n' "$WP_ID" >&2
    printf 'ERROR: cannot record the attempt for %s; retry stopped\n' "$WP_ID" >&2
    exit 1
}
rm -f "$SCRIPT_DIR/.done" "$SCRIPT_DIR/exit-code" || fail "ERROR: cannot clear completion markers"
# Keep the previous log before the retry can replace its public path.
if [[ -f "$SCRIPT_DIR/agent.log" && ! -L "$SCRIPT_DIR/agent.log" ]]; then
    PREVIOUS_LOG_DIR="$(mktemp -d "$SCRIPT_DIR/.previous-worker-log.XXXXXXXXXX")" || exit 1
    if ! ln "$SCRIPT_DIR/agent.log" "$PREVIOUS_LOG_DIR/agent.log"; then
        rmdir "$PREVIOUS_LOG_DIR" 2>/dev/null || true
        printf 'ERROR: cannot preserve the previous worker log; retry stopped\n' >&2
        exit 1
    fi
fi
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
WORKTREE_DIR="${PROJECT_ROOT}/../.octo-worktree-${PROJECT_ROOT##*/}-${RUN_ID}-${WP_ID}"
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

# Reactions looks up the originating checkout. Keep the isolated worktree
# as a separate field and run the worker from that worktree.
if [[ -x "$REGISTRY" ]]; then
    (
        cd "$PROJECT_ROOT" &&
        OCTOPUS_REGISTRY_ATTEMPT_ID="$ATTEMPT_ID" \
            "$REGISTRY" register "$REGISTRY_ID" "$WP_BRANCH" "$WORKTREE_DIR"
    ) 2>/dev/null || true
fi

unset CLAUDECODE
# v8.32.0: Credential isolation — work packages don't need provider keys
unset OPENAI_API_KEY AGY_AUTH_TOKEN ANTIGRAVITY_API_KEY OPENROUTER_API_KEY PERPLEXITY_API_KEY
# No `set -e` around this call: a non-zero claude -p must still record its exit
# code and .done rather than abort the script before either is written.
# Publish from a separate path so replacement of agent.log during a worker
# call cannot detach stderr and retention diagnostics from the saved log.
LOG_DIR="$(mktemp -d "$SCRIPT_DIR/.worker-log.XXXXXXXXXX")" ||
    fail "ERROR: cannot prepare the worker log; retained $WORKTREE_DIR"
(umask 077; : > "$LOG_DIR/agent.log") &&
    exec 3>>"$LOG_DIR/agent.log" || fail "ERROR: cannot open the worker log; retained $WORKTREE_DIR"
WORKER_LOG="$LOG_DIR/agent.log"
# Keep the normal path readable while the worker runs. The private name
# retains the underlying file if the worker replaces the public path.
if ! { ln "$WORKER_LOG" "$LOG_DIR/live" &&
       python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' \
           "$LOG_DIR/live" "$SCRIPT_DIR/agent.log"; }; then
    rm -f "$LOG_DIR/live"
    printf 'WARNING: cannot publish live agent.log; see %s\n' "$WORKER_LOG" >&2
fi
claude -p --plugin-dir "$RESOLVED_PLUGIN_ROOT" < "$SCRIPT_DIR/instructions.md" > "$SCRIPT_DIR/output.md" 2>&3 3>&- 9<&-
EXIT_CODE=$?
# The worker can change branches, detach HEAD or replace the repository. Admit
# the resulting worktree again before reporting completion.
validate_worktree
# Describe the retained checkout for the operator. Git status is a snapshot,
# so it cannot establish that a background writer has stopped using the checkout.
LOCAL_FILES="$(git -C "$WORKTREE_DIR" status --porcelain --untracked-files=normal --ignored 2>/dev/null)" ||
    fail "ERROR: cannot inspect worktree status; retained $WORKTREE_DIR"
# Status honors index flags that can hide local work.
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
write_evidence commit-count "$COMMITS" ||
    fail "ERROR: cannot write commit-count; retained $WORKTREE_DIR"
cd "$PROJECT_ROOT" || fail "ERROR: cannot enter $PROJECT_ROOT; retained $WORKTREE_DIR"
if [[ -e "$SCRIPT_DIR/.done" || -L "$SCRIPT_DIR/.done" ]]; then
    fail "ERROR: completion marker path is occupied; retained $WORKTREE_DIR"
fi
write_evidence exit-code "$EXIT_CODE" ||
    fail "ERROR: cannot write exit-code; retained $WORKTREE_DIR"
if [[ "$EXIT_CODE" -ne 0 ]]; then
    printf 'KEPT %s: worker exited with status %s\n' "$WORKTREE_DIR" "$EXIT_CODE" >&3
elif [[ "$HIDDEN_INDEX" == 1 ]]; then
    echo "KEPT $WORKTREE_DIR: index flags may hide uncommitted work on $WP_BRANCH" >&3
elif [[ -n "$LOCAL_FILES" ]]; then
    echo "KEPT $WORKTREE_DIR: uncommitted changes or ignored files present on $WP_BRANCH" >&3
elif [[ "$COMMITS" -eq 0 ]]; then
    echo "KEPT $WORKTREE_DIR: no commits beyond $BASE_REF on $WP_BRANCH" >&3
else
    echo "KEPT $WORKTREE_DIR: review the checkout before removing it" >&3
fi
# Finalize the worktree diagnostics and completion evidence before recording
# the advisory registry status. The wave separately collects the launcher exit.
publish_log
write_evidence .done "$ATTEMPT_ID" ||
    fail "ERROR: cannot write the completion marker; retained $WORKTREE_DIR"
if [[ -x "$REGISTRY" ]]; then
    if [[ "$EXIT_CODE" -eq 0 ]]; then
        "$REGISTRY" update "$REGISTRY_ID" --status done --if-attempt "$ATTEMPT_ID" 2>/dev/null ||
            printf 'WARNING: could not record registry completion for %s\n' "$WP_ID" >&2
    else
        "$REGISTRY" update "$REGISTRY_ID" --status failed --error "Exit code $EXIT_CODE" --if-attempt "$ATTEMPT_ID" 2>/dev/null ||
            printf 'WARNING: could not record registry failure for %s\n' "$WP_ID" >&2
    fi
fi
exit "$EXIT_CODE"
LAUNCHEOF

chmod +x "$PARALLEL_DIR/WP-N/launch.sh"
```

Replace `<absolute-project-root-path>` with the actual project root, `<wp-branch-name>`
and `<run-id>` with their saved WBS values, and `<base-ref>` with the full
`BASE_COMMIT` printed above. Embed the same commit ID in every package and wave.

**Worktree fallback:** if Git cannot create the worktree, the launcher exits with a nonzero
status and records failure evidence when it can. The launcher retains every worker worktree
and logs its path in `agent.log`. If that path cannot be published, read the
retained log path printed to launcher stderr. Background processes may still be writing when the provider
exits, and Git can delete ignored files when removing a worktree. After workers have stopped,
inspect the checkout for local changes, ignored files, and skip-worktree or assume-unchanged
index flags before removing it explicitly.

**Validation gate: `instructions_written`** — Verify all instruction files exist:

```bash
# Read the declared IDs so gaps in numbering do not change which workers are checked.
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
if ! package_ids=$(jq -ers '
  if length == 1 then .[0].work_packages else error("expected one WBS document") end
  | if type == "array" and length > 0 then map(.id) else error("expected work packages") end
  | if all(.[]; type == "string" and test("\\AWP-[1-9][0-9]*\\z"))
       and length == (unique | length)
    then .[] else error("expected unique WP-N IDs") end
' "$PARALLEL_DIR/wbs.json"); then
  printf '%s\n' 'Instruction files validation: FAILED - could not read valid work package IDs' >&2
  exit 1
fi

missing=0
wp_count=0
while IFS= read -r package_id; do
  wp_count=$((wp_count + 1))
  for file in instructions.md launch.sh; do
    path="$PARALLEL_DIR/$package_id/$file"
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


### STEP 6: Launch & Monitor — Wave-Based Execution (MANDATORY)

Launch work packages in dependency waves. Wave 1 runs first; Wave 2 starts only after Wave 1 completes (with outputs injected); and so on. Each worker launcher must exit successfully and leave successful completion evidence before the next wave starts.

**If all WPs are in Wave 1** (no dependencies), this behaves identically to the original launch — backward compatible.

Before starting any worker, check the declared output files in the saved
work breakdown. Two packages can share a file only when one depends on the
other, directly or through another package. The same rule applies when one
output file would occupy a directory needed by another output. A later wave
alone does not declare a dependency.

**Wave-based launch sequence:**

```bash
PROJECT_ROOT="$(pwd)"
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
PARALLEL_DIR=".octo/parallel/$RUN_ID"
# Hold the run directory lock until the coordinator exits.
exec 8< "$PARALLEL_DIR" || exit 1
python3 -I - <<'WAVELOCK' || exit 1
import fcntl
import sys

try:
    fcntl.flock(8, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("ERROR: this Parallel run already has an active coordinator")
WAVELOCK
WBS_FILE="$PARALLEL_DIR/wbs.json"
# Capture the plan once. Step 5 may have run in a different shell.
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
    outputs = {}
    for package in packages:
        package_id = package["id"]
        wave = package.get("wave", 1)
        dependencies = package.get("dependencies", [])
        if not isinstance(package_id, str) or not re.fullmatch(r"WP-[1-9][0-9]*", package_id):
            raise ValueError("each work package needs a WP-N ID")
        if package_id in plan:
            raise ValueError(f"duplicate package ID {package_id}")
        if type(wave) is not int or not 1 <= wave <= len(packages):
            raise ValueError(f"{package_id} has an invalid wave")
        if not isinstance(dependencies, list) or any(not isinstance(dep, str) for dep in dependencies):
            raise ValueError(f"{package_id} has an invalid dependency list")
        paths = package.get("expected_outputs", [])
        if not isinstance(paths, list) or any(not isinstance(path, str) or not path.strip() for path in paths):
            raise ValueError(f"{package_id} needs a list of output file paths")
        plan[package_id] = (wave, dependencies)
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
    print(wave, package_id, *dependencies)
WAVEPLAN
) || exit 1
read -r MAX_WAVE <<< "$WAVE_PLAN"
TIMEOUT=600  # 10 minutes per wave

read_successful_attempt() (
  local package_dir="${1}" expected_attempt="${2}"
  exec 7< "$package_dir" || return 1
  python3 -I - <<'EVIDENCELOCK' || return 1
import fcntl
import sys

try:
    fcntl.flock(7, fcntl.LOCK_SH | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(1)
EVIDENCELOCK
  [[ -n "$expected_attempt" && -f "$package_dir/.done" && -f "$package_dir/exit-code" &&
     "$(cat "$package_dir/.done")" == "$expected_attempt" &&
     "$(cat "$package_dir/exit-code")" == 0 ]] || return 1
  if [[ $# -eq 3 && -f "$package_dir/output.md" ]]; then
    head -c 4000 "$package_dir/output.md" || return 1
    printf '\n'
  fi
)

invalidate_failed_completion() {
  python3 -I - "${1}" "$WAVE_ATTEMPT_ID" <<'CANCELLED'
import fcntl
import os
from pathlib import Path
import stat
import sys

package = Path(sys.argv[1])
marker = package / ".done"
exit_code = package / "exit-code"
try:
    lock = os.open(package, os.O_RDONLY | os.O_DIRECTORY)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if (stat.S_ISREG(marker.lstat().st_mode)
            and marker.read_bytes().strip() == sys.argv[2].encode("ascii")
            and stat.S_ISREG(exit_code.lstat().st_mode)
            and exit_code.read_bytes().strip() == b"0"):
        marker.unlink()
        print("invalidated")
except (FileNotFoundError, BlockingIOError):
    # A newer attempt may already own the package and clear its old markers.
    pass
CANCELLED
}

stop_failed_wave() {
  local index pid package_dir launcher_status invalidated
  local -a stopping=()
  for index in "${!WAVE_PIDS[@]}"; do
    pid="${WAVE_PIDS[index]}"
    if kill -TERM -- "-$pid" 2>/dev/null; then
      stopping+=("$index")
    fi
  done
  if [[ "${#stopping[@]}" -gt 0 ]]; then
    sleep 1
    for index in "${stopping[@]}"; do
      kill -KILL -- "-${WAVE_PIDS[index]}" 2>/dev/null || true
    done
  fi
  local registry="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/agent-registry.sh"
  # A zero worker exit-code can appear before the launcher itself exits.
  # Reconcile both records for this attempt, including for an exited group.
  for index in "${!WAVE_PIDS[@]}"; do
    launcher_status=0
    wait "${WAVE_PIDS[index]}" 2>/dev/null || launcher_status=$?
    package_dir="$PARALLEL_DIR/${WAVE_IDS[index]}"
    if [[ "$launcher_status" == 0 && -f "$package_dir/.done" && -f "$package_dir/exit-code" &&
          "$(cat "$package_dir/.done")" == "$WAVE_ATTEMPT_ID" &&
          "$(cat "$package_dir/exit-code")" == 0 ]]; then
      if [[ -x "$registry" ]]; then
        "$registry" update "parallel-$RUN_ID-${WAVE_IDS[index]}" --if-attempt "$WAVE_ATTEMPT_ID" \
          --if-active --status done >/dev/null ||
          printf 'Could not record completion for %s in the agent registry.\n' "${WAVE_IDS[index]}" >&2
      fi
    else
      invalidated=""
      if [[ "$launcher_status" != 0 ]]; then
        invalidated=$(invalidate_failed_completion "$package_dir") ||
          printf 'Could not invalidate the completion marker for %s.\n' "${WAVE_IDS[index]}" >&2
      fi
      if [[ -x "$registry" ]]; then
        # A cancelled launcher may have recorded done before exiting. Its
        # invalidated marker identifies the completion that must be reversed.
        if [[ "$invalidated" == invalidated ]]; then
          "$registry" update "parallel-$RUN_ID-${WAVE_IDS[index]}" --if-attempt "$WAVE_ATTEMPT_ID" \
            --if-status done --status failed --error "Cancelled after a failure in Parallel wave $WAVE" >/dev/null ||
            printf 'Could not reverse completion for %s in the agent registry.\n' "${WAVE_IDS[index]}" >&2
        fi
        "$registry" update "parallel-$RUN_ID-${WAVE_IDS[index]}" --if-attempt "$WAVE_ATTEMPT_ID" --if-active --status failed \
          --error "Cancelled after a failure in Parallel wave $WAVE" >/dev/null ||
          printf 'Could not record cancellation for %s in the agent registry.\n' "${WAVE_IDS[index]}" >&2
      fi
    fi
  done
}

echo "Executing $MAX_WAVE wave(s)..."
WAVE_ATTEMPTS=()

for ((WAVE=1; WAVE<=MAX_WAVE; WAVE++)); do
  echo ""
  echo "=== WAVE $WAVE ==="
  echo ""

  WAVE_WPS=$(awk -v wave="$WAVE" 'NR > 1 && $(1) == wave { print $(2) }' <<< "$WAVE_PLAN") || exit 1

  # Validate every dependency before modifying instructions or launching this wave.
  for WP_ID in $WAVE_WPS; do
    DEPS=$(awk -v id="$WP_ID" '$(2) == id { for (i = 3; i <= NF; i++) print $i }' <<< "$WAVE_PLAN") || exit 1
    for DEP in $DEPS; do
      DEP_DIR="$PARALLEL_DIR/$DEP"
      DEP_WAVE=$(awk -v id="$DEP" '$(2) == id { print $(1) }' <<< "$WAVE_PLAN") || exit 1
      if ! read_successful_attempt "$DEP_DIR" "${WAVE_ATTEMPTS[DEP_WAVE]}"; then
        echo "Wave $WAVE blocked: dependency $DEP of $WP_ID has not completed successfully. Inspect its retained evidence before retrying." >&2
        exit 1
      fi
    done
  done

  # Inject outputs from successful dependency WPs into instructions
  for WP_ID in $WAVE_WPS; do
    WP_NUM="${WP_ID#WP-}"
    WP_DIR="$PARALLEL_DIR/$WP_ID"

    DEPS=$(awk -v id="$WP_ID" '$(2) == id { for (i = 3; i <= NF; i++) print $i }' <<< "$WAVE_PLAN") || exit 1

    if [[ -n "$DEPS" ]]; then
      echo "Injecting dependency outputs into $WP_ID..."
      echo "" >> "$WP_DIR/instructions.md"
      echo "## Outputs from Dependencies" >> "$WP_DIR/instructions.md"
      for DEP in $DEPS; do
        DEP_DIR="$PARALLEL_DIR/$DEP"
        DEP_WAVE=$(awk -v id="$DEP" '$(2) == id { print $(1) }' <<< "$WAVE_PLAN") || exit 1
        if ! DEP_OUTPUT=$(read_successful_attempt "$DEP_DIR" "${WAVE_ATTEMPTS[DEP_WAVE]}" output); then
          echo "Wave $WAVE blocked: dependency $DEP of $WP_ID changed before its output was read." >&2
          exit 1
        fi
        if [[ -n "$DEP_OUTPUT" ]]; then
          echo "" >> "$WP_DIR/instructions.md"
          echo "### From $DEP:" >> "$WP_DIR/instructions.md"
          printf '%s\n' "$DEP_OUTPUT" >> "$WP_DIR/instructions.md"
        fi
      done
    fi
  done

  # Launch WPs in this wave with 12s stagger
  WAVE_COUNT=0
  WAVE_IDS=()
  WAVE_PIDS=()
  WAVE_ATTEMPT_ID="$(python3 -I -c 'import uuid; print(uuid.uuid4().hex)')" || exit 1
  WAVE_ATTEMPTS[WAVE]="$WAVE_ATTEMPT_ID"
  # Job control gives each background launcher its own process group, so a
  # failed wave can stop the launcher and its provider together.
  set -m || exit 1
  for WP_ID in $WAVE_WPS; do
    WP_NUM="${WP_ID#WP-}"
    echo "Launching $WP_ID at $(date '+%H:%M:%S')..."
    bash "$PARALLEL_DIR/$WP_ID/launch.sh" "$WAVE_ATTEMPT_ID" 8<&- &
    WP_PID=$!
    WAVE_IDS+=("$WP_ID")
    WAVE_PIDS+=("$WP_PID")
    echo "$WP_PID" > "$PARALLEL_DIR/$WP_ID/pid"
    echo "  $WP_ID launched (PID: $WP_PID)"
    WAVE_COUNT=$((WAVE_COUNT + 1))

    # 12-second stagger within wave (skip after last)
    REMAINING=$(echo "$WAVE_WPS" | wc -w | tr -d ' ')
    if [[ "$WAVE_COUNT" -lt "$REMAINING" ]]; then
      echo "  Waiting 12 seconds before next launch..."
      sleep 12
    fi
  done
  set +m

  # Monitor this wave
  START_TIME=$(date +%s)
  COMPLETED=0
  WAVE_TOTAL=$(echo "$WAVE_WPS" | wc -w | tr -d ' ')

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
      if [[ "$launcher_status" -ne 0 || ! -f "$PARALLEL_DIR/$WP_ID/.done" ]]; then
        printf 'Wave %s failed: %s launcher exited with status %s without a successful completion. Inspect its retained evidence before retrying.\n' \
          "$WAVE" "$WP_ID" "$launcher_status" >&2
        stop_failed_wave
        exit 1
      fi
      # Match the evidence to the launcher that just exited.
      if ! read_successful_attempt "$PARALLEL_DIR/$WP_ID" "$WAVE_ATTEMPT_ID"; then
        echo "Wave $WAVE failed: $WP_ID has no successful exit status for the current attempt. Inspect its retained evidence before retrying." >&2
        stop_failed_wave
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
      REACTIONS="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/reactions.sh"
      if [[ -x "$REACTIONS" ]]; then
        "$REACTIONS" check-all 2>/dev/null || true
      fi
      sleep 15
    fi
  done

  echo "Wave $WAVE complete: $COMPLETED/$WAVE_TOTAL succeeded."
done

echo ""
echo "All waves executed."
```

**Validation gate: `processes_launched`** — Verify PID files exist for all WPs.

**IMPORTANT:** Run the complete wave sequence in one Bash invocation. The shell that starts the workers must monitor them and collect their exit statuses. The monitor loop will block until each wave completes or times out.

**DO NOT PROCEED TO STEP 7 until all waves complete.**


### STEP 7: Aggregate & Present (MANDATORY)

After all work packages complete (or timeout), aggregate results.

**Read all outputs and exit codes:**

Use the saved run ID. A failed retry can leave earlier evidence on disk.
When an attempt record exists, only report completion for that attempt. For
a completed run created with the former shared layout, enter `legacy` as
the run ID to inspect its existing results.

```bash
# Read the declared IDs in this shell before reading any worker results.
RUN_ID="<run-id>"
PARALLEL_DIR=".octo/parallel"
if [[ "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  PARALLEL_DIR="$PARALLEL_DIR/$RUN_ID"
elif [[ "$RUN_ID" != legacy ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
package_ids=$(jq -ers '
  if length == 1 then .[0].work_packages else error("expected one WBS document") end
  | if type == "array" and length > 0 then map(.id) else error("expected work packages") end
  | if all(.[]; type == "string" and test("\\AWP-[1-9][0-9]*\\z"))
       and length == (unique | length)
    then .[] else error("expected unique WP-N IDs") end
' "$PARALLEL_DIR/wbs.json") || exit 1
echo "=== WORK PACKAGE RESULTS ==="
echo ""

FAILED=0
SUCCEEDED=0

read_package_exit() (
  local package_dir="${1}" attempt_file="${2}" latest_attempt
  # Use the launcher's package lock while reading its separate evidence files.
  exec 7< "$package_dir" || return 1
  python3 -I - <<'EVIDENCELOCK' || return 1
import fcntl
import sys

try:
    fcntl.flock(7, fcntl.LOCK_SH | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(1)
EVIDENCELOCK
  [[ -f "$package_dir/.done" && -f "$package_dir/exit-code" ]] || return 1
  if [[ "$RUN_ID" != legacy && ( -e "$attempt_file" || -L "$attempt_file" ) ]]; then
    [[ -f "$attempt_file" && ! -L "$attempt_file" ]] || return 1
    latest_attempt=$(cat "$attempt_file") || return 1
    [[ "$latest_attempt" =~ ^[0-9a-f]{32}$ &&
       "$(cat "$package_dir/.done")" == "$latest_attempt" ]] || return 1
  fi
  cat "$package_dir/exit-code"
)

while IFS= read -r package_id; do
  WP_DIR="$PARALLEL_DIR/$package_id"

  if ! EXIT_CODE=$(read_package_exit "$WP_DIR" "$PARALLEL_DIR/.$package_id.attempt"); then
    EXIT_CODE="N/A (not completed)"
  fi

  if [[ "$EXIT_CODE" == "0" ]]; then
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
echo "Total: $((SUCCEEDED + FAILED)) | Succeeded: $SUCCEEDED | Failed: $FAILED"
```

**Then read each output.md** using the Read tool and **review quality before declaring success:**

1. Read all `output.md` files from completed WPs
2. Flag any failed WPs (non-zero exit code) with their `agent.log` content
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
Work Packages: N total | N succeeded | N failed

WP-1: <name> - [SUCCESS/FAILED]
  <summary of what was accomplished>

WP-2: <name> - [SUCCESS/FAILED]
  <summary of what was accomplished>

...

Integration Notes:
- <any cross-WP concerns>
- <files that may need reconciliation>

Failed Work Packages (if any):
- WP-X: <error summary from agent.log>

Coordination Files: .octo/parallel/<run-id>/
```

**Validation gate: `all_work_packages_complete`** — All WPs have `.done` files and exit codes checked.

**Agent registry summary** (v8.44.0):

```bash
# Show agent registry status for this parallel run
RUN_ID="<run-id>"
if [[ ! "$RUN_ID" =~ ^[0-9a-f]{32}$ ]]; then
  printf 'ERROR: select the saved Parallel run ID\n' >&2
  exit 1
fi
REGISTRY="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/agent-registry.sh"
if [[ -x "$REGISTRY" ]]; then
  echo ""
  echo "=== AGENT REGISTRY ==="
  "$REGISTRY" list --json | jq --arg prefix "parallel-$RUN_ID-" \
    '.[] | select(.id | startswith($prefix)) | {id, branch, status}'
fi
```


## Coordination Protocol Directory Structure

Created and managed by this skill:

```
.octo/parallel/<run-id>/
  wbs.json              # Work Breakdown Structure
  WP-1/
    instructions.md     # Task instructions for this WP
    launch.sh           # Launch script (runs claude -p)
    output.md           # Agent output (created by claude -p)
    agent.log           # Agent stderr log (created by launch.sh)
    exit-code           # Process exit code (created by launch.sh)
    pid                 # Process ID (created by orchestrator)
    .done               # Completion marker (created by launch.sh)
  WP-2/
    ...
  WP-N/
    ...
```


## Prohibitions (MANDATORY - CANNOT VIOLATE)

- CANNOT use host subagents as substitute — Task subagents run in isolated sandboxes without plugin access, so they get no Octopus quality gates, personas, or provider orchestration
- CANNOT skip WBS decomposition (Step 4) — without decomposition, agents receive the full compound task and produce overlapping, uncoordinated output
- CANNOT launch without instruction files (Step 5 must precede Step 6)
- CANNOT skip 12-second stagger between launches — simultaneous process spawning causes CPU/memory contention that degrades all agents' performance
- CANNOT declare success without checking exit codes
- CANNOT proceed to next step without completing current step
- CANNOT write vague instructions — explicit file paths are MANDATORY
- CANNOT launch more than 10 work packages — beyond 10, resource contention and merge complexity outweigh parallelism gains
- CANNOT skip the monitoring loop — without monitoring, failed or hung agents go undetected and the orchestrator reports false success
- CANNOT launch a wave before its dependency wave completes — later waves consume outputs from earlier waves, so premature launch produces agents working with missing context
- CANNOT skip dependency validation when dependencies exist


## Error Handling

**If a work package fails (non-zero exit code):**
1. Read its `agent.log` for error details. Earlier attempts are kept in
   `.previous-worker-log.*/agent.log` within the same package directory.
2. Present the error to the user
3. Offer to retry the failed WP individually
4. Do NOT re-run succeeded WPs

**If monitoring times out:**
1. Report which WPs completed and which did not
2. Check if timed-out WPs are still running (check PID)
3. Offer to wait longer or kill remaining processes

**If `claude` command is not available:**
1. Check with `command -v claude`
2. Report to user and STOP — cannot proceed without claude CLI


## Example Usage

### Example: Authentication System

```
User: $flow-parallel build a full authentication system with OAuth, RBAC, and audit logging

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
User: $flow-parallel migrate all components in src/components/ from class components to functional React with hooks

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
User: $flow-parallel fix issue #12, issue #15, and issue #22

Decomposition (after reading each issue):
  WP-1: Fix #12 — login redirect loop (src/auth/login.ts)
  WP-2: Fix #15 — pagination off-by-one (src/api/pagination.ts)
  WP-3: Fix #22 — dark mode toggle not persisting (src/hooks/useTheme.ts)

No file overlaps detected — all three run in Wave 1.
Each WP runs related tests before marking complete.
```

### Example: Build independent tools in parallel

```
User: $flow-parallel build a confluence scraper in go, a markdown-to-obsidian converter, a qdrant vectorizer, and a CLI search tool

Decomposition:
  WP-1: Confluence scraper (cmd/scraper/) — Wave 1
  WP-2: Markdown-to-Obsidian converter (cmd/converter/) — Wave 2 (depends on WP-1 output format)
  WP-3: Qdrant vectorizer (cmd/vectorizer/) — Wave 2 (depends on WP-2 output format)
  WP-4: CLI search tool (cmd/search/) — Wave 2 (depends on WP-3 schema)

Wave 1 completes first, output format injected into Wave 2 instructions.
Each WP builds, runs go test, and verifies the binary works.
```
