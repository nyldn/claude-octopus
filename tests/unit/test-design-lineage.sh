#!/usr/bin/env bash
# Tests for skill-design-lineage: design document persistence, revision chains, cross-session discovery
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Design Lineage"

SKILL_FILE="$(resolve_claude_skill_path "skill-design-lineage")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

assert_contains() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && pass "$label" || fail "$label" "missing: $pattern"
}

assert_not_contains() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && fail "$label" "should not contain: $pattern" || pass "$label"
}

# ── File exists ──────────────────────────────────────────────────────────────

if [[ -f "$SKILL_FILE" ]]; then
  pass "skill-design-lineage.md exists"
else
  fail "skill-design-lineage.md exists" "file not found at $SKILL_FILE"
  echo "FATAL: skill file not found, cannot continue"
  exit 1
fi

SKILL_CONTENT=$(<"$SKILL_FILE")

# ── YAML frontmatter structure ───────────────────────────────────────────────

FIRST_LINE=$(head -n 1 "$SKILL_FILE")
if [[ "$FIRST_LINE" == "---" ]]; then
  pass "frontmatter: opening delimiter present"
else
  fail "frontmatter: opening delimiter present" "first line is not ---"
fi

CLOSING_DELIM=$(tail -n +2 "$SKILL_FILE" | grep -c '^---$' || true)
if [[ "$CLOSING_DELIM" -ge 1 ]]; then
  pass "frontmatter: closing delimiter present"
else
  fail "frontmatter: closing delimiter present" "no closing --- found"
fi

# Extract frontmatter (between first and second ---)
FRONTMATTER=$(awk '/^---$/{if(++count==2) exit} count==1' "$SKILL_FILE")

# ── Required frontmatter fields ──────────────────────────────────────────────

assert_contains "$FRONTMATTER" "^name: skill-design-lineage" "frontmatter: name field is skill-design-lineage"

assert_contains "$FRONTMATTER" "design-lineage" "frontmatter: aliases include design-lineage"

assert_contains "$FRONTMATTER" "design-docs" "frontmatter: aliases include design-docs"

assert_contains "$FRONTMATTER" "design-history" "frontmatter: aliases include design-history"

assert_contains "$FRONTMATTER" "description:" "frontmatter: description field present"

assert_contains "$FRONTMATTER" "trigger:" "frontmatter: trigger field present"

# ── Trigger phrases ──────────────────────────────────────────────────────────

assert_contains "$FRONTMATTER" "save design" "frontmatter: trigger mentions save design"

assert_contains "$FRONTMATTER" "design document" "frontmatter: trigger mentions design document"

assert_contains "$FRONTMATTER" "design history" "frontmatter: trigger mentions design history"

assert_contains "$FRONTMATTER" "find prior designs" "frontmatter: trigger mentions find prior designs"

# ── Storage location documented ──────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "~/.claude-octopus/designs/" "storage: ~/.claude-octopus/designs/ location documented"

assert_contains "$SKILL_CONTENT" "physical Git checkout root" "storage: scoped to the physical checkout"

# ── Filename format documented ───────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "user.*branch.*design.*datetime" "filename: user-branch-design-datetime format documented"

assert_contains "$SKILL_CONTENT" "YYYYMMDD" "filename: datetime format includes date component"

# ── Design doc template sections ─────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "Problem Statement" "template: Problem Statement section present"

assert_contains "$SKILL_CONTENT" "Constraints" "template: Constraints section present"

assert_contains "$SKILL_CONTENT" "Approaches Considered" "template: Approaches Considered section present"

assert_contains "$SKILL_CONTENT" "Recommendation" "template: Recommendation section present"

assert_contains "$SKILL_CONTENT" "Open Questions" "template: Open Questions section present"

# ── Frontmatter metadata fields in template ──────────────────────────────────

assert_contains "$SKILL_CONTENT" "branch:" "template metadata: branch field documented"

assert_contains "$SKILL_CONTENT" "user:" "template metadata: user field documented"

assert_contains "$SKILL_CONTENT" "created:" "template metadata: created field documented"

assert_contains "$SKILL_CONTENT" "supersedes:" "template metadata: supersedes field documented"

# ── Revision chain (Supersedes) ──────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Ss]upersedes" "revision chain: supersedes concept documented"

assert_contains "$SKILL_CONTENT" "revision" "revision chain: revision concept mentioned"

assert_contains "$SKILL_CONTENT" "prior design|prior document|prior version" "revision chain: links to prior design"

# ── Cross-session discovery ──────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "grep -Fli --" "discovery: literal keyword search documented"


assert_contains "$SKILL_CONTENT" "deliver.*review.*develop" "discovery: downstream commands mentioned"

assert_contains "$SKILL_CONTENT" "flow-discover" "discovery: integration with flow-discover"

assert_contains "$SKILL_CONTENT" "flow-define" "discovery: integration with flow-define"

assert_contains "$SKILL_CONTENT" "flow-develop" "discovery: integration with flow-develop"

# ── Branch tracking ──────────────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "git symbolic-ref --quiet HEAD" "branch tracking: git branch detection documented"

assert_contains "$SKILL_CONTENT" "slashes replaced with dashes" "branch tracking: slash sanitization documented"

# ── Immutability rule ────────────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "read-only after creation" "immutability: read-only after creation documented"

# ── Caps and limits ──────────────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "50 design docs|Max 50" "caps: 50 design doc limit documented"

assert_contains "$SKILL_CONTENT" "10 results" "caps: 10 result search limit documented"

assert_contains "$SKILL_CONTENT" "500 lines" "caps: 500 line template limit documented"

# ── Description length check (must be <= 120 chars per superpowers hardening) ─

DESC_LINE=$(grep '^description:' "$SKILL_FILE" | head -1)
DESC_VALUE=${DESC_LINE#description: }
DESC_VALUE=${DESC_VALUE#\"}
DESC_VALUE=${DESC_VALUE%\"}
DESC_LEN=${#DESC_VALUE}
if [[ "$DESC_LEN" -le 120 ]]; then
  pass "description length <= 120 chars (actual: $DESC_LEN)"
else
  fail "description length <= 120 chars" "actual: $DESC_LEN"
fi

# ── No banned words in description ───────────────────────────────────────────

assert_not_contains "$DESC_VALUE" "independent|compound|team of teams|claude instances" "description: no banned words"

# ── No attribution to external sources ───────────────────────────────────────

assert_not_contains "$SKILL_CONTENT" "gstack" "no attribution: does not reference gstack"

assert_not_contains "$SKILL_CONTENT" "office-hours" "no attribution: does not reference office-hours"

assert_not_contains "$SKILL_CONTENT" "github\.com/[a-z].*source" "no attribution: no source repo references"
# Execute the actual revision-selection recipe with two distinct branches
# whose legacy filename slugs are identical.
fixture="$TEST_TMP_DIR/branch-identity"
mkdir -p "$fixture/project" "$fixture/home"
export CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
design_store() {
    (cd "$1" && env "HOME=$2" bash "$PROJECT_ROOT/scripts/helpers/design-storage-path.sh")
}
git -C "$fixture/project" init -q
git -C "$fixture/project" symbolic-ref HEAD refs/heads/feature/auth
git -C "$fixture/project" -c user.name=Test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null \
    commit -q --allow-empty -m "Initial commit"
mkdir -p "$fixture/plain" "$fixture/unborn"
git -C "$fixture/unborn" init -q
git -C "$fixture/unborn" symbolic-ref HEAD refs/heads/first-draft
designs_dir=$(design_store "$fixture/project" "$fixture/home")
mkdir -p "$designs_dir"
write_design() {
    printf '%s\n' '---' "branch: $2" '---' "$3" > "$designs_dir/$1"
}
older="reviewer-feature-auth-design-20260101-010101.md"
current="reviewer-feature-auth-design-20260102-010101.md"
other="reviewer-feature-auth-design-20260103-010101.md"
write_design "$older" 'feature/auth' 'Older design'
printf '%s\n' '---' 'branch: feature/auth' "supersedes: $older" '---' 'Latest matching design' > "$designs_dir/$current"
write_design "$other" 'feature-auth' $'Unrelated design\nbranch: feature/auth'
touch -t 202601010101 "$designs_dir/$older"
touch -t 202601020101 "$designs_dir/$current"
touch -t 202601030101 "$designs_dir/$other"

design_recipe() {
    awk -v step="$2" -v recipe="${3:-1}" '
        /^## Step / {
            if (section) exit
            section = index($0, "## Step " step ":") == 1
        }
        section && /^```bash$/ { block = ++count == recipe; next }
        block && /^```$/ { exit }
        block { print }
    ' "$1"
}

for tree in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
    test_case "$tree reports non-regular designs without blocking or showing partial matches"
    if (
        export HOME="$fixture/$tree-keyword-nonregular-home"
        search=$(design_recipe "$PROJECT_ROOT/$tree/skill-design-lineage/SKILL.md" 2) || exit 1
        cd "$fixture/project" || exit 1
        keyword_store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$keyword_store" || exit 1
        printf '%s\n' 'auth refactor' > "$keyword_store/a-match.md" || exit 1
        mkfifo "$keyword_store/z-pending.md" || exit 1
        python3 -I - "$search" "$keyword_store/z-pending.md" <<'PY_DESIGN_SEARCH'
import os
import signal
import subprocess
import sys

search, fifo = sys.argv[1:]
with subprocess.Popen(
    ['bash', '-e', '-o', 'pipefail', '-c', search],
    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
) as process:
    try:
        output, diagnostics = process.communicate(timeout=3)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        sys.exit('Design search blocked on a named pipe')
    if process.returncode != 1 or output or f'Cannot search a non-regular design file: {fifo}' not in diagnostics:
        sys.exit(f'Unexpected search result: {process.returncode}, {output!r}, {diagnostics!r}')
PY_DESIGN_SEARCH
    ); then
        test_pass
    else
        test_fail "expected the search to reject the named pipe before returning any matches"
    fi
done

test_case "Factory saves with a legacy runtime and asks for an upgrade only when a design is found"
if (
    export HOME="$fixture/factory-legacy-runtime-home"
    export OCTO_ROOT="$PROJECT_ROOT"
    skill="$PROJECT_ROOT/adapters/factory/skills/skill-design-lineage/SKILL.md"
    lookup=$(design_recipe "$skill" 3) || exit 1
    save=$(design_recipe "$skill" 1) || exit 1
    discovery=$(design_recipe "$skill" 4) || exit 1
    cd "$fixture/project" || exit 1
    store=$(design_store "$PWD" "$HOME") || exit 1
    mkdir -p "$store" || exit 1

    # The v12.2.5 runtime accepts the branch lookup and history commands.
    python3() {
        local arg
        for arg in "$@"; do
            case "$arg" in
                --help)
                    printf '%s\n' 'usage: design-revisions.py [--branch-designs BRANCH] [--history-from HISTORY_FROM] [--branch BRANCH] directory'
                    return 0
                    ;;
                --with-identity|--identity=*|--read-design=*)
                    printf 'Legacy runtime: unrecognized argument: %s\n' "$arg" >&2
                    return 2
                    ;;
            esac
        done
        command python3 "$@"
    }
    export -f python3
    bash -c "$discovery" > "$HOME/discovery.out" 2> "$HOME/discovery.err" || exit 1
    [[ ! -s "$HOME/discovery.out" && ! -s "$HOME/discovery.err" ]] || exit 1
    cp "$designs_dir/$older" "$store/" || exit 1
    output=$(bash -c "$lookup"$'\n'"$save") || exit 1
    saved=$(sed -n 's/^Design saved to //p' <<< "$output")
    [[ -f "$saved" && "$saved" != "$store/$older" ]] || exit 1
    grep -Fxq "supersedes: $older" "$saved" || exit 1
    status=0
    bash -c "$discovery" > "$HOME/discovery.out" 2> "$HOME/discovery.err" || status=$?
    [[ "$status" == 1 && ! -s "$HOME/discovery.out" &&
       $(cat "$HOME/discovery.err") == "Design discovery needs a newer Octopus runtime at $OCTO_ROOT. Update it and retry." ]]
); then
    test_pass
else
    test_fail "Factory must save the linked revision and explain how to enable discovery"
fi

for tree in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
    test_case "$tree cross-session discovery rejects an unreadable selected design before reporting it"
    if (
        export HOME="$fixture/$tree-discovery-read-home"
        skill="$PROJECT_ROOT/$tree/skill-design-lineage/SKILL.md"
        discovery=$(design_recipe "$skill" 4) || exit 1
        cd "$fixture/project" || exit 1
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$store" || exit 1
        python3 -I - "$discovery" "$store" <<'PY_DESIGN_DISCOVERY'
from pathlib import Path
import os
import signal
import subprocess
import sys

discovery, store = sys.argv[1:]
lookup, boundary, read = discovery.partition('\nif [[ -n "$BRANCH_SELECTION" ]]; then\n')
assert boundary, "Expected to find the read following revision selection"
store = Path(store)
empty = subprocess.run(
    ["bash", "-eu", "-c", discovery + """
[[ -z "$SUPERSEDES" && -z "$BRANCH_DESIGNS" && -z "$DESIGN_IDENTITY" && -z "$DESIGN_CONTEXT" ]]
"""],
    env=dict(os.environ, SUPERSEDES="old-design.md", BRANCH_DESIGNS="old-design.md",
             DESIGN_IDENTITY="old-identity", DESIGN_CONTEXT="old context"),
    capture_output=True, text=True, timeout=3,
)
assert empty.returncode == 0 and not empty.stdout and not empty.stderr, empty
design = store / "saved-feature-auth-design-20260101-000000.md"
foreign = store / "unrelated.md"
foreign.write_text("unrelated context\n", encoding="utf-8")
valid = "---\nbranch: feature/auth\n---\nsaved context\n"
failures = []
for kind in (
    "valid", "missing", "directory", "symlink", "invalid-utf8", "fifo",
    "same-branch-replacement", "same-branch-edit",
):
    if kind == "invalid-utf8":
        # Keep the selected file's identity so only decoding can reject it.
        design.write_bytes(valid.encode("utf-8") + b"\xff\n")
    else:
        design.write_text(valid, encoding="utf-8")
    swap = {
        "valid": ":",
        "missing": 'rm -- "$1"',
        "directory": 'rm -- "$1" && mkdir -- "$1"',
        "symlink": 'rm -- "$1" && ln -s unrelated.md "$1"',
        "invalid-utf8": ":",
        "fifo": 'rm -- "$1" && mkfifo "$1"',
        "same-branch-replacement": """printf '%s\\n' '---' 'branch: feature/auth' '---' 'another design' > "$1.new"
mv -- "$1.new" "$1" """,
        "same-branch-edit": """printf '%s\\n' '---' 'branch: feature/auth' '---' 'edited design context' > "$1" """,
    }[kind]
    recipe = lookup + '\n' + swap + boundary + read + '\nprintf "%s\\n" "$DESIGN_CONTEXT"\n'
    with subprocess.Popen(
        ["bash", "-c", recipe, "design-discovery", str(design)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8", errors="replace",
        start_new_session=True,
    ) as process:
        try:
            output, diagnostics = process.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            failures.append(f"Design discovery blocked on {kind}")
        else:
            if kind == "valid":
                assert process.returncode == 0 and valid in output, (output, diagnostics)
            elif process.returncode != 1 or output or "Cannot read saved design" not in diagnostics:
                failures.append(f"Unexpected discovery result for {kind}: {process.returncode}, "
                                f"{output!r}, {diagnostics!r}")
            elif kind == "invalid-utf8" and "utf-8" not in diagnostics:
                failures.append(f"Invalid UTF-8 was rejected for the wrong reason: {diagnostics!r}")
    if design.is_dir():
        design.rmdir()
    else:
        design.unlink(missing_ok=True)
if failures:
    sys.exit("\n".join(failures))
PY_DESIGN_DISCOVERY
    ); then
        test_pass
    else
        test_fail "expected an unreadable design to stop cross-session discovery"
    fi
done

test_case "The design reader checks frontmatter and branch even when the file identity matches"
if python3 -I - "$PROJECT_ROOT/scripts/helpers/design-revisions.py" "$fixture" <<'PY_DESIGN_METADATA'
from pathlib import Path
import subprocess
import sys

helper, fixture = sys.argv[1:]
design = Path(fixture, "saved-feature-auth-design-20260101-000000.md")
for content, expected in (
    ("Unrelated context\n", "missing frontmatter"),
    ("---\nbranch: feature-auth\n---\nUnrelated context\n", "does not match"),
):
    design.write_text(content, encoding="utf-8")
    info = design.stat()
    identity = f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}"
    result = subprocess.run(
        [sys.executable, "-I", helper, fixture, f"--read-design={design.name}",
         "--branch=feature/auth", f"--identity={identity}"],
        capture_output=True, text=True, timeout=3,
    )
    assert result.returncode == 1 and not result.stdout, result
    assert "Cannot read saved design" in result.stderr and expected in result.stderr, result
PY_DESIGN_METADATA
then
    test_pass
else
    test_fail "expected the reader to reject bad metadata with the file's current identity"
fi

test_case "a saved mixed-branch chain is rejected and can be separated in a copy"
if (
    linked_dir="$fixture/mixed-branch-legacy"
    corrected_dir="$fixture/mixed-branch-corrected"
    mkdir -p "$linked_dir" "$corrected_dir" || exit 1
    parent=reviewer-first-design-20261227-000000.md
    child=reviewer-next-design-20261227-000001.md
    spaced_branch=$'\302\240feature/auth\302\240'
    printf '%s\n' '---' "branch: $spaced_branch" '---' 'First design' > "$linked_dir/$parent" || exit 1
    printf '%s\n' '---' 'branch: feature/auth' "supersedes: $parent" '---' 'Next design' > "$linked_dir/$child" || exit 1
    helper="$PROJECT_ROOT/scripts/helpers/design-revisions.py"
    if python3 -I "$helper" "$linked_dir" > "$fixture/mixed-branch-out" 2> "$fixture/mixed-branch-error"; then
        exit 1
    fi
    [[ ! -s "$fixture/mixed-branch-out" ]] || exit 1
    grep -Fq 'name different branches' "$fixture/mixed-branch-error" || exit 1
    cp "$linked_dir/$parent" "$corrected_dir/$parent" || exit 1
    sed '/^supersedes: /d' "$linked_dir/$child" > "$corrected_dir/$child" || exit 1
    python3 -I "$helper" "$corrected_dir" >/dev/null || exit 1
    native=$(python3 -I "$helper" "$corrected_dir" --branch-designs="$spaced_branch") || exit 1
    plain=$(python3 -I "$helper" "$corrected_dir" --branch-designs=feature/auth) || exit 1
    [[ "$native" == "$parent" && "$plain" == "$child" ]] || exit 1
    grep -Fxq "supersedes: $parent" "$linked_dir/$child"
); then
    test_pass
else
    test_fail "the incompatible link must be reported and the independent copies discoverable"
fi

for tree in skills .claude/skills codex-skills; do
    skill="$PROJECT_ROOT/$tree/skill-design-lineage/SKILL.md"
    save=$(design_recipe "$skill" 1)
    lookup=$(design_recipe "$skill" 3)
    walk=$(design_recipe "$skill" 3 2)
    discovery=$(design_recipe "$skill" 4)
    drift=$(design_recipe "$skill" 5)
    search=$(design_recipe "$skill" 2)
    ui_skill="$PROJECT_ROOT/$tree/octopus-ui-ux-design/SKILL.md"
    if [[ "$tree" == .claude/skills ]]; then
        ui_skill="$PROJECT_ROOT/$tree/skill-ui-ux-design/SKILL.md"
    fi
    ui_save=$(awk '
        /^### STEP 8: Present Results and Persist$/ { section = 1 }
        section && /^```bash$/ { block = 1; next }
        block && /^```$/ { exit }
        block { print }
    ' "$ui_skill")

    test_case "$tree preserves revision order when importing a legacy chain newest first"
    if (
        export HOME="$fixture/$tree-migration-home"
        legacy_dir="$HOME/.claude-octopus/designs/project"
        scoped_dir=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$legacy_dir" "$scoped_dir" || exit 1
        cp -p "$designs_dir/$older" "$designs_dir/$current" "$legacy_dir/" || exit 1
        migration_copy=$(sed -n 's/.*`\(cp -p\)`.*modification times.*/\1/p' "$skill")
        # Plain copies make the predecessor look newer when it is copied last.
        if [[ "$migration_copy" == 'cp -p' ]]; then
            cp -p "$legacy_dir/$current" "$scoped_dir/" || exit 1
            cp -p "$legacy_dir/$older" "$scoped_dir/" || exit 1
        else
            cp "$legacy_dir/$current" "$scoped_dir/" || exit 1
            touch -t 202602010101 "$scoped_dir/$current" || exit 1
            cp "$legacy_dir/$older" "$scoped_dir/" || exit 1
            touch -t 202602020101 "$scoped_dir/$older" || exit 1
        fi
        chosen=$(cd "$fixture/project" && bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "$current" ]]
    ); then
        test_pass
    else
        test_fail "revision lookup selected the older legacy design"
    fi

    test_case "$tree publishes a staged legacy chain into an empty store and preserves occupied stores"
    if (
        export HOME="$fixture/$tree-migration-publication-home"
        DESIGNS_DIR=$(design_store "$fixture/project" "$HOME") || exit 1
        store_parent=${DESIGNS_DIR%/*}
        mkdir -p "$store_parent" || exit 1
        publish=$(awk '
            /^## Storage Location$/ { section = 1 }
            section && /^## Filename Format$/ { exit }
            section && /^```bash$/ { block = ++count == 2; next }
            block && /^```$/ { exit }
            block { print }
        ' "$skill")
        [[ -n "$publish" ]] || exit 1
        for destination in absent empty populated cross-branch; do
            export MIGRATION_DIR="$store_parent/staging-$destination"
            scoped_dir="$store_parent/scope-$destination"
            mkdir "$MIGRATION_DIR" || exit 1
            cp -p "$designs_dir/$current" "$designs_dir/$older" "$MIGRATION_DIR/" || exit 1
            if [[ "$destination" == empty || "$destination" == populated ]]; then
                mkdir "$scoped_dir" || exit 1
            fi
            if [[ "$destination" == cross-branch ]]; then
                printf '%s\n' '---' 'branch: feature-auth' '---' > "$MIGRATION_DIR/$older"
                if DESIGNS_DIR="$scoped_dir" bash -c "$publish" > "$HOME/migration.out" 2>&1; then exit 1; fi
                grep -Fq 'different branches' "$HOME/migration.out" || exit 1
                [[ ! -e "$scoped_dir" && -f "$MIGRATION_DIR/$current" && -f "$MIGRATION_DIR/$older" ]] || exit 1
            elif [[ "$destination" == populated ]]; then
                printf 'existing\n' > "$scoped_dir/.pending" || exit 1
                if DESIGNS_DIR="$scoped_dir" bash -c "$publish" > "$HOME/migration.out" 2>&1; then exit 1; fi
                [[ -f "$MIGRATION_DIR/$current" && -f "$MIGRATION_DIR/$older" ]] || exit 1
                grep -Fxq 'existing' "$scoped_dir/.pending" || exit 1
                [[ ! -e "$scoped_dir/$current" && ! -e "$scoped_dir/$older" ]] || exit 1
            else
                DESIGNS_DIR="$scoped_dir" bash -c "$publish" || exit 1
                [[ ! -e "$MIGRATION_DIR" ]] || exit 1
                cmp -s "$scoped_dir/$current" "$designs_dir/$current" || exit 1
                cmp -s "$scoped_dir/$older" "$designs_dir/$older" || exit 1
            fi
        done
    ); then
        test_pass
    else
        test_fail "staged migration could not use an empty store or replaced an occupied one"
    fi

    test_case "$tree isolates design storage for same-named checkouts"
    if (
        export HOME="$fixture/$tree-isolation-home" USER=reviewer
        other_checkout="$fixture/$tree-other/project"
        git clone --quiet "$fixture/project" "$other_checkout" || exit 1
        legacy_dir="$HOME/.claude-octopus/designs/project"
        mkdir -p "$legacy_dir" || exit 1
        printf '%s\n' '---' 'branch: feature/auth' '---' 'Legacy auth refactor design' > "$legacy_dir/legacy-design-1.md"
        first_output=$(cd "$fixture/project" && bash -c "$save") || exit 1
        first_path=${first_output#Design saved to }
        printf '%s\n' 'First checkout auth refactor design' >> "$first_path" || exit 1
        second_before=$(cd "$other_checkout" && bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ -z "$second_before" ]] || exit 1
        first_search=$(cd "$fixture/project" && bash -c "$search") || exit 1
        [[ "$first_search" == "$first_path" ]] || exit 1
        second_search=$(cd "$other_checkout" && bash -c "$search") || exit 1
        [[ -z "$second_search" ]] || exit 1
        second_drift=$(cd "$other_checkout" && bash -c "$drift") || exit 1
        [[ -z "$second_drift" ]] || exit 1
        second_output=$(cd "$other_checkout" && bash -c "$save") || exit 1
        second_path=${second_output#Design saved to }
        [[ "${first_path%/*}" != "${second_path%/*}" && -f "$first_path" && -f "$second_path" ]] || exit 1
        [[ -f "$legacy_dir/legacy-design-1.md" ]] || exit 1
        grep -Fxq 'Legacy auth refactor design' "$legacy_dir/legacy-design-1.md" || exit 1
        # An explicitly selected and copied legacy design is visible in its chosen store.
        cp "$legacy_dir/legacy-design-1.md" "${second_path%/*}/" || exit 1
        [[ $(cd "$other_checkout" && bash -c "$search") == "${second_path%/*}/legacy-design-1.md" ]]
    ); then
        test_pass
    else
        test_fail "a same-named checkout selected an unrelated design or shared its storage"
    fi

    test_case "$tree searches literally for punctuation and leading dashes in design keywords"
    if (
        export HOME="$fixture/$tree-keyword-home" USER=reviewer
        keyword_store=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$keyword_store" || exit 1
        printf '%s\n' 'Use --API [v2] here.' > "$keyword_store/match.md"
        printf '%s\n' 'Use --API v here.' > "$keyword_store/other.md"
        for keyword in '--api [v2]' '[v2]'; do
            recipe=${search/'KEYWORDS="auth refactor"'/"KEYWORDS=$(printf '%q' "$keyword")"}
            hit=$(cd "$fixture/project" && bash -c "$recipe") || exit 1
            [[ "$hit" == "$keyword_store/match.md" ]] || exit 1
        done
        for keyword in '' $'Use\nabsent'; do
            recipe=${search/'KEYWORDS="auth refactor"'/"KEYWORDS=$(printf '%q' "$keyword")"}
            rc=0
            hit=$(cd "$fixture/project" && bash -c "$recipe" 2>"$keyword_store/errors") || rc=$?
            [[ "$rc" == 1 && -z "$hit" ]] || exit 1
            grep -Fq 'Enter one non-empty line of search text.' "$keyword_store/errors" || exit 1
        done
    ); then
        test_pass
    else
        test_fail "literal keyword search missed its design or returned a different one"
    fi

    test_case "$tree returns at most ten matches under pipefail"
    if (
        export HOME="$fixture/$tree-keyword-cap-home" USER=reviewer LC_ALL=C
        keyword_store=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$keyword_store" || exit 1
        for ((i=0; i<512; i++)); do
            printf -v name 'design-%04d-saved-design-lineage-record.md' "$i"
            printf '%s\n' 'auth refactor' > "$keyword_store/$name" || exit 1
        done
        hits=$(cd "$fixture/project" && bash -e -o pipefail -c "$search") || exit 1
        expected=$(printf '%s\n' "$keyword_store"/*.md | sed -n '1,10p')
        [[ "$hits" == "$expected" ]]
    ); then
        test_pass
    else
        test_fail "the search must exit successfully after listing the first ten matching paths"
    fi

    test_case "$tree returns an empty result under pipefail when no designs match"
    if (
        export HOME="$fixture/$tree-keyword-empty-home" USER=reviewer
        keyword_store=$(design_store "$fixture/project" "$HOME") || exit 1
        hits=$(cd "$fixture/project" && bash -e -o pipefail -c "$search") || exit 1
        [[ -z "$hits" ]] || exit 1
        mkdir -p "$keyword_store" || exit 1
        hits=$(cd "$fixture/project" && bash -e -o pipefail -c "$search") || exit 1
        [[ -z "$hits" ]] || exit 1
        printf '%s\n' 'unrelated design' > "$keyword_store/unrelated.md" || exit 1
        hits=$(cd "$fixture/project" && bash -e -o pipefail -c "$search") || exit 1
        [[ -z "$hits" ]]
    ); then
        test_pass
    else
        test_fail "a missing store or no match must produce an empty successful result"
    fi

    test_case "$tree reports an inaccessible store instead of an empty result"
    if (( EUID == 0 )); then
        test_skip "directory mode limits require an unprivileged user"
    elif (
        export HOME="$fixture/$tree-keyword-inaccessible-home" USER=reviewer
        keyword_store=$(design_store "$fixture/project" "$HOME") || exit 1
        store_parent=${keyword_store%/*}
        mkdir -p "$keyword_store" || exit 1
        trap 'chmod u+rwx "$store_parent" "$keyword_store"' EXIT
        printf '%s\n' 'auth refactor' > "$keyword_store/design.md" || exit 1
        for denied_dir in "$keyword_store" "$store_parent"; do
            chmod 000 "$denied_dir" || exit 1
            rc=0
            hits=$(cd "$fixture/project" && bash -e -o pipefail -c "$search" 2>"$HOME/search.err") || rc=$?
            chmod 700 "$denied_dir" || exit 1
            [[ "$rc" -ne 0 && -z "$hits" ]] || exit 1
            grep -Fq 'Cannot read the design store:' "$HOME/search.err" || exit 1
        done
    ); then
        test_pass
    else
        test_fail "a permission failure must be reported for the store and its ancestors"
    fi

    test_case "$tree finds a UI design from the enclosing checkout"
    if (
        export HOME="$fixture/$tree-ui-home" USER=reviewer DESIGN_BODY='UI design fixture'
        mkdir -p "$fixture/project/nested" || exit 1
        [[ -n "$ui_save" ]] || exit 1
        ui_output=$(cd "$fixture/project/nested" && bash -c "$ui_save") || exit 1
        ui_path=${ui_output#Persisted design: }
        [[ -f "$ui_path" ]] || exit 1
        grep -Fq "$DESIGN_BODY" "$ui_path" || exit 1
        chosen=$(cd "$fixture/project" && bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${ui_path##*/}" ]]
    ); then
        test_pass
    else
        test_fail "the UI recipe wrote outside the checkout's Design Lineage store"
    fi

    for project in plain unborn project; do
        expected_branch=workspace:non-git
        if [[ "$project" == project ]]; then
            expected_branch=feature/auth
        elif [[ "$project" == unborn ]]; then
            expected_branch=first-draft
        fi
        expected_slug=${expected_branch//\//-}
        expected_slug=${expected_slug//:/-}
        test_case "$tree saves and finds a design on $expected_branch ($project fixture)"
        if (
            cd "$fixture/$project" || exit 1
            export HOME="$fixture/$tree-$project-home" USER=reviewer
            export GIT_CEILING_DIRECTORIES="$fixture"
            output=$(bash -c "$save") || exit 1
            saved_path=${output#Design saved to }
            expected_store=$(design_store "$fixture/$project" "$HOME") || exit 1
            expected_prefix="$expected_store/reviewer-$expected_slug-design-"
            [[ "$saved_path" == "$expected_prefix"*.md ]] || exit 1
            grep -Fxq "branch: $expected_branch" "$saved_path" || exit 1
            chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
            [[ "$chosen" == "${saved_path##*/}" ]]
        ); then
            test_pass
        else
            test_fail "expected a filename for $expected_branch and matching revision lookup"
        fi
    done

    test_case "$tree separates unborn branches and keeps the branch name after a same-named tag"
    if (
        project_dir="$fixture/$tree-symbolic-branch-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        export HOME="$fixture/$tree-symbolic-branch-home" USER=reviewer
        git symbolic-ref HEAD refs/heads/draft/one || exit 1
        first=$(bash -c "$save") || exit 1
        grep -Fxq 'branch: draft/one' "${first#Design saved to }" || exit 1

        git symbolic-ref HEAD refs/heads/draft/two || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ -z "$chosen" && -z "$context" ]] || exit 1

        second=$(bash -c "$save") || exit 1
        second_path=${second#Design saved to }
        grep -Fxq 'branch: draft/two' "$second_path" || exit 1
        git -c user.name=Test -c user.email=test@example.invalid \
            -c commit.gpgsign=false -c core.hooksPath=/dev/null \
            commit -q --allow-empty -m 'Initial commit' || exit 1
        git -c tag.gpgSign=false tag draft/two || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${second_path##*/}" ]] || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ "$context" == *'for branch draft/two:'* && "$context" == *'# Design: [Title]'* ]]
    ); then
        test_pass
    else
        test_fail "save, revision linking, and discovery must use the exact symbolic branch name"
    fi

    test_case "$tree keeps legacy ambiguous labels separate from literal Git branches"
    if (
        project_dir="$fixture/$tree-branch-alias-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        export HOME="$fixture/$tree-branch-alias-home" USER=reviewer DESIGN_BODY='Verified UI design'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$store" || exit 1
        for branch in heads/topic refs/heads/topic no-branch; do
            git symbolic-ref HEAD "refs/heads/$branch" || exit 1
            legacy="legacy-${branch//\//-}-design-1.md"
            printf '%s\n' '---' "branch: $branch" '---' 'Legacy design' > "$store/$legacy"
            chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
            context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
            [[ -z "$chosen" && -z "$context" ]] || exit 1
            if SUPERSEDES="$legacy" bash -c "$save" > "$HOME/wrong-link.out" 2> "$HOME/wrong-link.err"; then
                exit 1
            fi
            grep -Fq 'name different branches' "$HOME/wrong-link.err" || exit 1
            output=$(bash -c "$ui_save") || exit 1
            saved_path=${output#Persisted design: }
            grep -Fxq "branch_ref: refs/heads/$branch" "$saved_path" || exit 1
            ! grep -q '^supersedes:' "$saved_path" || exit 1
            chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
            [[ "$chosen" == "${saved_path##*/}" ]] || exit 1
            context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
            [[ "$context" == *'Verified UI design'* && "$context" != *'Legacy design'* ]] || exit 1
        done
    ); then
        test_pass
    else
        test_fail "an ambiguous legacy label must never be selected as the exact symbolic branch"
    fi

    test_case "$tree asks for a runtime update before using an ambiguous ref"
    if (
        project_dir="$fixture/$tree-legacy-symbolic-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        git symbolic-ref HEAD refs/heads/heads/topic || exit 1
        export HOME="$fixture/$tree-legacy-symbolic-home" USER=reviewer DESIGN_BODY='UI design fixture'
        mkdir -p "$HOME" || exit 1
        python3() {
            case "$*" in
                *design-revisions.py*" --help")
                    printf '%s\n' 'usage: design-revisions.py [--branch-designs BRANCH] directory'
                    return 0 ;;
                *--symbolic-ref=*) return 2 ;;
            esac
            command python3 "$@"
        }
        export -f python3
        for recipe in "$save" "$lookup" "$discovery" "$ui_save"; do
            if bash -c "$recipe" > "$HOME/legacy.out" 2> "$HOME/legacy.err"; then
                exit 1
            fi
            [[ ! -s "$HOME/legacy.out" ]] || exit 1
            grep -Fq 'needs a newer Octopus runtime' "$HOME/legacy.err" || exit 1
        done
    ); then
        test_pass
    else
        test_fail "require a capable runtime before selecting or writing an ambiguous ref"
    fi

    test_case "$tree separates non-Git saves from legacy and literal no-branch designs"
    if (
        project_dir="$fixture/$tree-plain-legacy-runtime-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        git symbolic-ref HEAD refs/heads/no-branch || exit 1
        export HOME="$fixture/$tree-plain-legacy-runtime-home" USER=reviewer
        export GIT_CEILING_DIRECTORIES="$fixture" DESIGN_BODY='Plain-directory UI fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        output=$(bash -c "$ui_save") || exit 1
        literal=${output#Persisted design: }
        grep -Fxq 'branch_ref: refs/heads/no-branch' "$literal" || exit 1
        printf '%s\n' '---' 'branch: no-branch' '---' 'Legacy unborn branch design' \
            > "$store/reviewer-no-branch-design-legacy.md"
        mv .git "$HOME/original-git" || exit 1
        [[ "$(design_store "$PWD" "$HOME")" == "$store" ]] || exit 1

        # An older helper matches the branch label alone.
        export literal
        python3() {
            case "$*" in
                *design-revisions.py*--branch-designs=no-branch)
                    printf '%s\n' "${literal##*/}"
                    return 0 ;;
                *design-revisions.py*--symbolic-ref=*) return 2 ;;
            esac
            command python3 "$@"
        }
        export -f python3
        output=$(bash -c "$ui_save") || exit 1
        unset -f python3
        saved_path=${output#Persisted design: }
        grep -Fxq 'branch: workspace:non-git' "$saved_path" || exit 1
        if grep -Eq '^(branch_ref|supersedes):' "$saved_path"; then
            exit 1
        fi
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${saved_path##*/}" ]] || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ "$context" == *'Plain-directory UI fixture'* && "$context" != *'Legacy unborn branch design'* ]]
    ); then
        test_pass
    else
        test_fail "non-Git design history must use its own workspace identity"
    fi

    test_case "$tree rejects a symbolic HEAD outside local branches before publishing or selecting a design"
    if (
        project_dir="$fixture/$tree-non-branch-head-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        printf '%s\n' 'ref: refs/tags/unusual' > .git/HEAD
        [[ "$(git symbolic-ref --quiet HEAD)" == refs/tags/unusual ]] || exit 1
        export HOME="$fixture/$tree-non-branch-head-home" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$store" || exit 1
        for recipe in "$save" "$ui_save" "$lookup" "$discovery"; do
            if bash -c "$recipe" > "$HOME/symbolic.out" 2> "$HOME/symbolic.err"; then
                exit 1
            fi
            grep -Fq 'symbolic HEAD does not name a local Git branch' "$HOME/symbolic.err" || exit 1
            [[ ! -s "$HOME/symbolic.out" ]] || exit 1
        done
        [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]]
    ); then
        test_pass
    else
        test_fail "invalid symbolic HEAD must leave the design store unchanged"
    fi

    test_case "$tree rejects usernames that cannot be written as one UTF-8 metadata line"
    if (
        cd "$fixture/plain" || exit 1
        export HOME="$fixture/$tree-invalid-user-home" GIT_CEILING_DIRECTORIES="$fixture"
        export DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$store" || exit 1
        for USER in $'reviewer\377' $'reviewer\nname' $'reviewer\rname'; do
            export USER
            for recipe in "$save" "$ui_save"; do
                if bash -c "$recipe" > "$HOME/username.out" 2> "$HOME/username.err"; then
                    exit 1
                fi
                grep -Fq 'user name' "$HOME/username.err" || exit 1
                [[ ! -s "$HOME/username.out" ]] || exit 1
            done
        done
        [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]] || exit 1
        export USER='reviewer name'
        output=$(bash -c "$ui_save") || exit 1
        grep -Fxq 'user: reviewer name' "${output#Persisted design: }"
    ); then
        test_pass
    else
        test_fail "only a valid, complete username may appear in a new design"
    fi

    test_case "$tree saves consecutive UI revisions with noclobber enabled"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-ui-noclobber-home" USER=reviewer DESIGN_BODY='First design'
        first=$(bash -C -c "$ui_save") || exit 1
        first_path=${first#Persisted design: }
        grep -Fxq 'First design' "$first_path" || exit 1
        export DESIGN_BODY='Second design'
        second=$(bash -C -c "$ui_save") || exit 1
        second_path=${second#Persisted design: }
        grep -Fxq 'Second design' "$second_path" || exit 1
        grep -Fxq "supersedes: ${first_path##*/}" "$second_path" || exit 1
        grep -Fxq 'First design' "$first_path"
    ); then
        test_pass
    else
        test_fail 'noclobber must allow private staging and reopening the branch lock'
    fi

    test_case "$tree keeps unreadable UI designs out of revision history"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-ui-invalid-body-home" USER=reviewer
        mkdir -p "$HOME" || exit 1
        export DESIGN_BODY='Initial readable design'
        first=$(bash -c "$ui_save") || exit 1
        first_path=${first#Persisted design: }
        store=${first_path%/*}

        export DESIGN_BODY=$'Unreadable design \377'
        if bash -c "$ui_save" > "$HOME/save.out" 2> "$HOME/save.err"; then
            exit 1
        fi
        [[ ! -s "$HOME/save.out" ]] || exit 1
        grep -Fq 'design body is not valid UTF-8' "$HOME/save.err" || exit 1
        set -- "$store/"*.md
        [[ "$#" == 1 && "$1" == "$first_path" ]] || exit 1
        grep -Fxq 'Initial readable design' "$first_path" || exit 1

        export DESIGN_BODY='Updated readable design — café'
        second=$(bash -c "$ui_save") || exit 1
        second_path=${second#Persisted design: }
        grep -Fxq "supersedes: ${first_path##*/}" "$second_path" || exit 1
        grep -Fxq "$DESIGN_BODY" "$second_path" || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${second_path##*/}" ]]
    ); then
        test_pass
    else
        test_fail 'invalid UTF-8 must leave the previous readable revision available for retry'
    fi

    test_case "$tree keeps unreadable Design Lineage saves out of revision history"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-lineage-invalid-body-home" USER=reviewer
        mkdir -p "$HOME" || exit 1
        first=$(bash -c "$save") || exit 1
        first_path=${first#Design saved to }
        store=${first_path%/*}

        save_with_body=${save/\[Content from brainstorm\/planning session\]/\$DESIGN_BODY}
        export SUPERSEDES=${first_path##*/} DESIGN_BODY=$'Unreadable design \377'
        if bash -c "$save_with_body" > "$HOME/save.out" 2> "$HOME/save.err"; then
            exit 1
        fi
        [[ ! -s "$HOME/save.out" ]] || exit 1
        grep -Fq 'design document is not valid UTF-8' "$HOME/save.err" || exit 1
        set -- "$store/"*.md "$store/".design-*
        [[ "$1" == "$first_path" && ! -e "$2" && "$#" == 2 ]] || exit 1

        export DESIGN_BODY='Updated readable design — café'
        second=$(bash -c "$save_with_body") || exit 1
        second_path=${second#Design saved to }
        grep -Fxq "supersedes: ${first_path##*/}" "$second_path" || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ "$context" == *"$DESIGN_BODY"* ]]
    ); then
        test_pass
    else
        test_fail 'invalid UTF-8 must leave the previous readable revision available for retry'
    fi

    test_case "$tree UI save leaves no visible reservation when interrupted before staging"
    if (
        project_dir="$fixture/$tree-interrupted-ui-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        git symbolic-ref HEAD refs/heads/interrupted || exit 1
        export HOME="$fixture/$tree-interrupted-ui-home" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        mktemp() {
            printf '%s\n' reached > "$HOME/staging-started"
            kill -KILL "$$"
        }
        export -f mktemp
        status=0
        bash -c "$ui_save" > "$HOME/interrupted.out" 2> "$HOME/interrupted.err" || status=$?
        unset -f mktemp
        [[ "$status" -eq 137 && -f "$HOME/staging-started" ]] || exit 1
        [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]] || exit 1
        git symbolic-ref HEAD refs/heads/retry || exit 1
        output=$(bash -c "$ui_save") || exit 1
        grep -Fxq 'branch: retry' "${output#Persisted design: }"
    ); then
        test_pass
    else
        test_fail "an interrupted UI save must not expose an empty revision or block a retry"
    fi

    test_case "$tree links a UI revision to a lineage design outside Git"
    if (
        cd "$fixture/plain" || exit 1
        export HOME="$fixture/$tree-plain-ui-home" USER=reviewer DESIGN_BODY='Plain-directory UI fixture'
        export GIT_CEILING_DIRECTORIES="$fixture"
        first=$(bash -c "$save") || exit 1
        saved_path=${first#Design saved to }
        output=$(bash -c "$ui_save") || exit 1
        ui_path=${output#Persisted design: }
        grep -Fxq 'branch: workspace:non-git' "$ui_path" || exit 1
        grep -Fxq 'git_revision: unborn' "$ui_path" || exit 1
        grep -Fxq "supersedes: ${saved_path##*/}" "$ui_path" || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${ui_path##*/}" ]]
    ); then
        test_pass
    else
        test_fail "both recipes must use the same history outside a Git checkout"
    fi

    test_case "$tree shares detached design history only at the same commit"
    if (
        project_dir="$fixture/$tree-detached-ui-project"
        git clone -q "$fixture/project" "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        export HOME="$fixture/$tree-detached-ui-home" USER=reviewer DESIGN_BODY='Detached UI fixture'
        git checkout -q --detach HEAD || exit 1
        revision=$(git rev-parse HEAD) || exit 1
        first=$(bash -c "$save") || exit 1
        saved_path=${first#Design saved to }
        grep -Fxq "branch: detached:$revision" "$saved_path" || exit 1
        [[ "${saved_path##*/}" == "reviewer-detached-$revision-design-"* ]] || exit 1
        output=$(bash -c "$ui_save") || exit 1
        ui_path=${output#Persisted design: }
        grep -Fxq "supersedes: ${saved_path##*/}" "$ui_path" || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${ui_path##*/}" ]] || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ "$context" == *"$DESIGN_BODY"* ]] || exit 1

        git -c user.name=Test -c user.email=test@example.invalid \
            -c commit.gpgsign=false -c core.hooksPath=/dev/null \
            commit -q --allow-empty -m 'Second commit' || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ -z "$chosen" && -z "$context" ]]
    ); then
        test_pass
    else
        test_fail "the two recipes must link detached designs by exact commit"
    fi

    test_case "$tree recovers after quarantining a confirmed old UI save reservation"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-legacy-reservation-home" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$store" || exit 1
        reservation=reviewer-other-branch-design-20261227-150000-123-456.md
        : > "$store/$reservation" || exit 1
        if bash -c "$ui_save" > "$HOME/upgrade.out" 2> "$HOME/upgrade.err"; then
            exit 1
        fi
        [[ -f "$store/$reservation" && ! -s "$store/$reservation" && ! -s "$HOME/upgrade.out" ]] || exit 1
        grep -Fq "$reservation" "$HOME/upgrade.err" || exit 1
        grep -Fq 'possible interrupted UI design save' "$HOME/upgrade.err" || exit 1
        grep -Fq 'move this file out of the design store' "$HOME/upgrade.err" || exit 1
        mv -- "$store/$reservation" "$HOME/" || exit 1
        output=$(bash -c "$ui_save") || exit 1
        grep -Fxq 'branch: feature/auth' "${output#Persisted design: }" || exit 1
        [[ -f "$HOME/$reservation" && ! -s "$HOME/$reservation" ]]
    ); then
        test_pass
    else
        test_fail "identify and preserve the empty reservation, then allow retry after recovery"
    fi

    test_case "$tree leaves no UI revision when a staged metadata write fails"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-ui-write-failure-home" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        printf() {
            if [[ "$1" == 'git_revision: %s\n' ]]; then
                return 1
            fi
            builtin printf "$@"
        }
        export -f printf
        if bash -e -c "$ui_save" > "$HOME/write.out" 2> "$HOME/write.err"; then
            exit 1
        fi
        unset -f printf
        [[ ! -s "$HOME/write.out" && -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]] || exit 1
        output=$(bash -c "$ui_save") || exit 1
        grep -Fq 'git_revision: ' "${output#Persisted design: }"
    ); then
        test_pass
    else
        test_fail "a transient field write error must prevent publication and allow a clean retry"
    fi

    test_case "$tree keeps a complete UI draft when publication fails"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-ui-link-failure-home" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        python3() {
            if [[ "${3:-}" == *'os.link(sys.argv[1], sys.argv[2])'* ]]; then
                return 1
            fi
            command python3 "$@"
        }
        export -f python3
        if bash -c "$ui_save" > "$HOME/link.out" 2> "$HOME/link.err"; then
            exit 1
        fi
        unset -f python3
        drafts=("$store"/.design-*)
        [[ ${#drafts[@]} -eq 1 && -f "${drafts[0]}" && ! -s "$HOME/link.out" ]] || exit 1
        grep -Fq "${drafts[0]}" "$HOME/link.err" || exit 1
        grep -Fxq 'branch: feature/auth' "${drafts[0]}" || exit 1
        grep -Fxq "$DESIGN_BODY" "${drafts[0]}" || exit 1
        [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]] || exit 1
        output=$(bash -c "$ui_save") || exit 1
        grep -Fxq "$DESIGN_BODY" "${output#Persisted design: }" &&
            grep -Fxq "$DESIGN_BODY" "${drafts[0]}"
    ); then
        test_pass
    else
        test_fail "publication failure must preserve the complete draft and allow retry"
    fi

    test_case "$tree keeps a complete UI draft or reports the published revision when interrupted"
    if (
        cd "$fixture/project" || exit 1
        export USER=reviewer DESIGN_BODY='UI design fixture'
        python3() {
            if [[ "${3:-}" == *'os.link(sys.argv[1], sys.argv[2])'* ]]; then
                if [[ "$INTERRUPT" == after ]]; then
                    command python3 "$@" || return
                fi
                if [[ "$INTERRUPT" != cleanup ]]; then
                    kill -TERM "$$"
                    return 1
                fi
            fi
            command python3 "$@"
        }
        rm() {
            command rm "$@" || return
            if [[ "$INTERRUPT" == cleanup && "${2:-}" == */.design-* ]]; then
                kill -TERM "$$"
            fi
        }
        printf() {
            builtin printf "$@" || return
            if [[ "$INTERRUPT" == staged && "${2:-}" == "$DESIGN_BODY" ]]; then
                kill -TERM "$$"
            fi
        }
        export -f python3 rm printf
        for stage in before after cleanup staged; do
            export HOME="$fixture/$tree-ui-interrupt-$stage" INTERRUPT="$stage"
            store=$(design_store "$PWD" "$HOME") || exit 1
            mkdir -p "$HOME" || exit 1
            status=0
            bash -c "$ui_save" > "$HOME/signal.out" 2> "$HOME/signal.err" || status=$?
            drafts=("$store"/.design-*)
            if [[ "$stage" == before || "$stage" == staged ]]; then
                [[ "$status" -eq 1 && -f "${drafts[0]}" ]] || exit 1
                grep -Fq "${drafts[0]}" "$HOME/signal.err" || exit 1
                grep -Fxq "$DESIGN_BODY" "${drafts[0]}" || exit 1
                [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]] || exit 1
            else
                [[ "$status" -eq 0 && ! -e "${drafts[0]}" ]] || exit 1
                output=$(cat "$HOME/signal.out")
                grep -Fxq "$DESIGN_BODY" "${output#Persisted design: }" || exit 1
            fi
        done
    ); then
        test_pass
    else
        test_fail "interruption must retain a complete draft or acknowledge the published revision"
    fi

    test_case "$tree reports successful UI publication when draft cleanup is refused"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-ui-cleanup-refused" USER=reviewer DESIGN_BODY='UI design fixture'
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        rm() {
            if [[ "${2:-}" == */.design-* ]]; then
                return 1
            fi
            command rm "$@"
        }
        export -f rm
        bash -ec "$ui_save" > "$HOME/cleanup.out" 2> "$HOME/cleanup.err" || exit 1
        output=$(cat "$HOME/cleanup.out")
        published=${output#Persisted design: }
        drafts=("$store"/.design-*)
        [[ "$output" == 'Persisted design: '* && ${#drafts[@]} -eq 1 && "$published" -ef "${drafts[0]}" ]] || exit 1
        grep -Fxq "Could not remove design draft at ${drafts[0]}." "$HOME/cleanup.err" || exit 1
        grep -Fxq "$DESIGN_BODY" "$published" || exit 1
        unset -f rm
        output=$(bash -ec "$ui_save") || exit 1
        grep -Fxq "supersedes: ${published##*/}" "${output#Persisted design: }"
    ); then
        test_pass
    else
        test_fail "post-publication cleanup must preserve success, report the retained draft, and release the lock"
    fi

    test_case "$tree preserves a complete lineage draft when linking fails"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-lineage-link-failure-home" USER=reviewer
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        python3() {
            if [[ "${3:-}" == *'os.link(draft.name, destination)'* ]]; then
                program=$3
                shift 3
                command python3 -I -c '
import errno
import os
import sys

def unavailable_link(*args):
    raise OSError(errno.EOPNOTSUPP, "hard links disabled by fixture")

os.link = unavailable_link
exec(sys.argv.pop(1))
' "$program" "$@"
            else
                command python3 "$@"
            fi
        }
        export -f python3
        if bash -c "$save" > "$HOME/link.out" 2> "$HOME/link.err"; then
            exit 1
        fi
        drafts=("$store"/.design-*)
        [[ ${#drafts[@]} -eq 1 && -f "${drafts[0]}" && ! -s "$HOME/link.out" ]] || exit 1
        grep -Fq "${drafts[0]}" "$HOME/link.err" || exit 1
        grep -Fxq '# Design: [Title]' "${drafts[0]}" || exit 1
        [[ -z "$(find "$store" -maxdepth 1 -name '*.md' -print)" ]]
    ); then
        test_pass
    else
        test_fail "lineage publication must retain the completed unpublished draft"
    fi

    test_case "$tree reports successful lineage publication when draft cleanup is refused"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-lineage-cleanup-refused" USER=reviewer
        store=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$HOME" || exit 1
        python3() {
            if [[ "${3:-}" == *'os.link(draft.name, destination)'* ]]; then
                program=$3
                shift 3
                command python3 -I -c '
import errno
import os
import sys

unlink = os.unlink

def refuse_draft_removal(path, *args, **kwargs):
    if os.path.basename(path).startswith(".design-"):
        raise PermissionError(errno.EACCES, "draft cleanup refused by fixture")
    return unlink(path, *args, **kwargs)

os.unlink = refuse_draft_removal
exec(sys.argv.pop(1))
' "$program" "$@"
            else
                command python3 "$@"
            fi
        }
        export -f python3
        bash -ec "$save" > "$HOME/cleanup.out" 2> "$HOME/cleanup.err" || exit 1
        output=$(cat "$HOME/cleanup.out")
        published=${output#Design saved to }
        drafts=("$store"/.design-*)
        [[ "$output" == 'Design saved to '* && ${#drafts[@]} -eq 1 && "$published" -ef "${drafts[0]}" ]] || exit 1
        grep -Fq "Could not remove design draft at ${drafts[0]}:" "$HOME/cleanup.err" || exit 1
        grep -Fxq '# Design: [Title]' "$published" || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${published##*/}" ]]
    ); then
        test_pass
    else
        test_fail "published lineage revision must remain discoverable and count as saved"
    fi

    test_case "$tree preserves full metadata when saving long Git branch and user names"
    if (
        project_dir="$fixture/$tree-long-branch-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        export HOME="$fixture/$tree-long-branch-home" DESIGN_BODY='UI design fixture'
        USER=$(printf 'reviewer-%0140d' 0)
        export USER
        ascii_branch=$(printf '%0230d' 0)
        unicode_branch=$(python3 -I -c 'print("café" * 45)') || exit 1
        for branch in "$ascii_branch" "$unicode_branch"; do
            git symbolic-ref HEAD "refs/heads/$branch" || exit 1
            output=$(bash -c "$save") || exit 1
            path=${output#Design saved to }
            grep -Fxq "branch_ref: refs/heads/$branch" "$path" || exit 1
            grep -Fxq "user: $USER" "$path" || exit 1
            output=$(bash -c "$ui_save") || exit 1
            grep -Fxq "branch_ref: refs/heads/$branch" "${output#Persisted design: }" || exit 1
            grep -Fxq "user: $USER" "${output#Persisted design: }" || exit 1
            grep -Fxq "supersedes: ${path##*/}" "${output#Persisted design: }" || exit 1
        done
    ); then
        test_pass
    else
        test_fail "the filename must fit without shortening saved metadata or breaking revision links"
    fi

    for writer in ui lineage; do
        test_case "$tree $writer preserves a legacy predecessor with leading whitespace"
        if (
            cd "$fixture/project" || exit 1
            export HOME="$fixture/$tree-whitespace-$writer-home" USER=reviewer DESIGN_BODY='UI design fixture'
            store=$(design_store "$PWD" "$HOME") || exit 1
            mkdir -p "$store" || exit 1
            predecessor=$' \treviewer-feature-auth-design-legacy.md'
            printf '%s\n' '---' 'branch: feature/auth' '---' 'Legacy design' > "$store/$predecessor" || exit 1
            if [[ "$writer" == ui ]]; then
                output=$(bash -c "$ui_save") || exit 1
                saved=${output#Persisted design: }
            else
                output=$(SUPERSEDES="$predecessor" bash -c "$save"$'\nprintf "%s\\n" "$SUPERSEDES"') || exit 1
                [[ "${output##*$'\n'}" == "$predecessor" ]] || exit 1
                saved=${output%%$'\n'*}
                saved=${saved#Design saved to }
            fi
            history=$(python3 -I "$PROJECT_ROOT/scripts/helpers/design-revisions.py" "$store" \
                --history-from="${saved##*/}" --branch=feature/auth) || exit 1
            [[ "$history" == "${saved##*/}"$'\n'"$predecessor" ]] || exit 1
            output=$(bash -c "$ui_save") || exit 1
            next=${output#Persisted design: }
            history=$(python3 -I "$PROJECT_ROOT/scripts/helpers/design-revisions.py" "$store" \
                --history-from="${next##*/}" --branch=feature/auth) || exit 1
            [[ "$history" == "${next##*/}"$'\n'"${saved##*/}"$'\n'"$predecessor" ]]
        ); then
            test_pass
        else
            test_fail 'both reads must resolve the exact legacy filename across consecutive saves'
        fi
    done

    if [[ "$(uname -s)" == Linux ]]; then
        for writer in ui lineage; do
            test_case "$tree $writer preserves a legacy predecessor with a non-UTF-8 basename"
            if (
                cd "$fixture/project" || exit 1
                export HOME="$fixture/$tree-legacy-bytes-$writer-home" USER=reviewer DESIGN_BODY='UI design fixture'
                # Python rejects such names on output here but not in the C locales.
                export LC_ALL=en_US.UTF-8
                store=$(design_store "$PWD" "$HOME") || exit 1
                mkdir -p "$store" || exit 1
                predecessor=$'legacy-\377-design-1.md'
                printf '%s\n' '---' 'branch: feature/auth' '---' 'Legacy design' > "$store/$predecessor" || exit 1
                if [[ "$writer" == ui ]]; then
                    output=$(bash -c "$ui_save") || exit 1
                    saved=${output#Persisted design: }
                else
                    output=$(SUPERSEDES="$predecessor" bash -c "$save") || exit 1
                    saved=${output#Design saved to }
                fi
                history=$(python3 -I "$PROJECT_ROOT/scripts/helpers/design-revisions.py" "$store" \
                    --history-from="${saved##*/}" --branch=feature/auth) || exit 1
                [[ "$history" == "${saved##*/}"$'\n'"$predecessor" ]] || exit 1
                chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
                [[ "$chosen" == "${saved##*/}" ]]
            ); then
                test_pass
            else
                test_fail 'lookup must read the successor and resolve the original filename byte for byte'
            fi
        done
    fi

    test_case "$tree refuses to publish an invalid UTF-8 branch name"
    if (
        project_dir="$fixture/$tree-invalid-branch-project"
        mkdir -p "$project_dir" || exit 1
        cd "$project_dir" || exit 1
        git init -q || exit 1
        export HOME="$fixture/$tree-invalid-branch-home" USER=reviewer DESIGN_BODY='UI design fixture'
        git symbolic-ref HEAD $'refs/heads/draft-\377' || exit 1
        mkdir -p "$HOME" || exit 1
        for recipe in "$save" "$ui_save"; do
            if bash -c "$recipe" > "$HOME/invalid.out" 2> "$HOME/invalid.err"; then
                exit 1
            fi
            [[ ! -s "$HOME/invalid.out" ]] || exit 1
            grep -Fq 'branch name is not valid UTF-8' "$HOME/invalid.err" || exit 1
        done
        python3() {
            case "$*" in
                *design-revisions.py*--branch-designs=*) return 0 ;;
            esac
            command python3 "$@"
        }
        export -f python3
        if bash -c "$ui_save" > "$HOME/legacy-invalid.out" 2> "$HOME/legacy-invalid.err"; then
            exit 1
        fi
        grep -Fq 'branch name is not valid UTF-8' "$HOME/legacy-invalid.err" || exit 1
        unset -f python3
        git symbolic-ref HEAD refs/heads/normal || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ -z "$chosen" ]] || exit 1
        store=$(design_store "$PWD" "$HOME") || exit 1
        set -- "$store/"*.md
        [[ ! -e "$1" ]]
    ); then
        test_pass
    else
        test_fail "reject the invalid branch and keep later revision lookup usable"
    fi

    test_case "$tree keeps non-ASCII whitespace in the exact Git branch name"
    if (
        unicode_project="$fixture/$tree-unicode-branch-project"
        mkdir -p "$unicode_project" || exit 1
        cd "$unicode_project" || exit 1
        git init -q || exit 1
        branch=$'\302\240feature/auth\302\240'
        git symbolic-ref HEAD "refs/heads/$branch" || exit 1
        git -c user.name=Test -c user.email=test@example.invalid \
            -c commit.gpgsign=false -c core.hooksPath=/dev/null \
            commit -q --allow-empty -m 'Initial commit' || exit 1
        export HOME="$fixture/$tree-unicode-branch-home" USER=reviewer
        output=$(bash -c "$save") || exit 1
        saved_path=${output#Design saved to }
        grep -Fxq "branch: $branch" "$saved_path" || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ "$chosen" == "${saved_path##*/}" ]] || exit 1
        context=$(bash -c "$discovery"$'\nprintf "%s" "$DESIGN_CONTEXT"') || exit 1
        [[ "$context" == *'# Design: [Title]'* ]] || exit 1
        git -c core.hooksPath=/dev/null checkout -qb feature/auth || exit 1
        chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"') || exit 1
        [[ -z "$chosen" ]]
    ); then
        test_pass
    else
        test_fail "a saved design must belong to the exact branch used at save time"
    fi

    test_case "$tree stops before publishing when the design clock fails"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-clock-failure-home" USER=reviewer
        mkdir -p "$HOME" || exit 1
        date() {
            printf '%s\n' 'fixture clock unavailable' >&2
            return 23
        }
        export -f date
        if bash -c "$save" > "$HOME/clock-out" 2> "$HOME/clock-error"; then
            exit 1
        fi
        grep -Fxq 'fixture clock unavailable' "$HOME/clock-error" || exit 1
        [[ ! -s "$HOME/clock-out" ]] || exit 1
        failed_store=$(design_store "$fixture/project" "$HOME") || exit 1
        set -- "$failed_store/"*.md
        [[ ! -e "$1" ]]
    ); then
        test_pass
    else
        test_fail "a failed date command allowed the design save to report success or publish"
    fi

    test_case "$tree preserves all designs when saves share a timestamp"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-save-home" USER=reviewer
        DESIGNS_DIR=$(design_store "$fixture/project" "$HOME") || exit 1
        export DESIGNS_DIR
        first="$DESIGNS_DIR/reviewer-feature-auth-design-20260401-010101.md"
        date() {
            case "$2" in
                '+%Y%m%d-%H%M%S %Y-%m-%dT%H:%M:%SZ')
                    printf '%s\n' '20260401-010101 2026-04-01T01:01:01Z' ;;
                *) return 23 ;;
            esac
        }
        export -f date
        output=$(bash -c "$save") || exit 1
        [[ "$output" == "Design saved to $first" ]] || exit 1
        grep -Fxq 'created: 2026-04-01T01:01:01Z' "$first" || exit 1
        original=$(cat "$first") || exit 1
        save_and_walk="$save"$'\n'"$walk"
        SUPERSEDES="${first##*/}" bash -c "$save_and_walk" > "$HOME/first-history" &
        save_pid=$!
        SUPERSEDES="${first##*/}" bash -c "$save_and_walk" > "$HOME/second-history"
        second_status=$?
        wait "$save_pid" && [[ "$second_status" -eq 0 ]] || exit 1
        [[ $(cat "$first") == "$original" ]] || exit 1
        set -- "$DESIGNS_DIR"/*.md
        [[ $# -eq 3 ]] || exit 1
        for design in "$@"; do
            [[ "$design" == "$first" ]] && continue
            grep -Fxq "supersedes: ${first##*/}" "$design" || exit 1
            grep -Fxq '## Open Questions' "$design" || exit 1
        done
        for history in "$HOME/first-history" "$HOME/second-history"; do
            saved_path=$(sed -n '1s/^Design saved to //p' "$history")
            [[ -f "$saved_path" && "$saved_path" != "$first" ]] || exit 1
            expected_history="${saved_path##*/}"$'\n'"${first##*/}"
            [[ $(tail -n +2 "$history") == "$expected_history" ]] || exit 1
        done
        set -- "$DESIGNS_DIR"/.design-*
        [[ ! -e "$1" ]]
    ); then
        test_pass
    else
        test_fail "same-timestamp saves lost a revision or walked the wrong history"
    fi

    test_case "$tree links the newest design on the exact branch"
    if chosen=$(cd "$fixture/project" &&
        HOME="$fixture/home" DESIGNS_DIR="$designs_dir" bash -c "$lookup"$'\nprintf "%s" "${SUPERSEDES:-}"') &&
        [[ "$chosen" == "$current" ]]; then
        test_pass
    else
        test_fail "expected $current, got ${chosen:-<none>}"
    fi

    test_case "$tree keeps the current branch revision when its predecessor is touched later"
    if (
        export HOME="$fixture/$tree-touched-revision-home"
        scoped_dir=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$scoped_dir" || exit 1
        cp -p "$designs_dir/$older" "$designs_dir/$current" "$designs_dir/$other" "$scoped_dir/" || exit 1
        touch -t 202605020101 "$scoped_dir/$older" || exit 1
        cd "$fixture/project" || exit 1
        discovered=$(bash -c "$discovery"$'\nprintf "Chosen: %s\\n%s" "$SUPERSEDES" "$DESIGN_CONTEXT"') || exit 1
        [[ "$discovered" == *"$current"*"$older"*"Chosen: $current"*'Latest matching design'* &&
           "$discovered" != *"$other"* ]]
    ); then
        test_pass
    else
        test_fail "the touched historical design replaced its current revision"
    fi

    test_case "$tree stops branch lookup when the newest revision has unreadable metadata"
    if (
        export HOME="$fixture/$tree-unreadable-revision-home"
        scoped_dir=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$scoped_dir" || exit 1
        cp -p "$designs_dir/$older" "$designs_dir/$current" "$scoped_dir/" || exit 1
        printf '%s\n' '---' 'branch: feature/auth' 'branch: feature/auth' '---' > "$scoped_dir/$current" || exit 1
        cd "$fixture/project" || exit 1
        if chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"' 2>"$HOME/lookup-error"); then
            exit 1
        fi
        [[ -z "$chosen" ]] &&
            grep -Fq "cannot read design metadata for '$current'" "$HOME/lookup-error" &&
            grep -Fq 'Revision chain selection incomplete' "$HOME/lookup-error"
    ); then
        test_pass
    else
        test_fail "incomplete metadata must prevent selecting an older design"
    fi

    test_case "$tree rejects a cyclic branch head before selecting an older design"
    if (
        export HOME="$fixture/$tree-cyclic-revision-home"
        scoped_dir=$(design_store "$fixture/project" "$HOME") || exit 1
        mkdir -p "$scoped_dir" || exit 1
        cp -p "$designs_dir/$older" "$scoped_dir/" || exit 1
        legacy=reviewer-legacy-design-20260104-010101.md
        printf '%s\n' '---' "supersedes: $current" '---' > "$scoped_dir/$legacy" || exit 1
        printf '%s\n' '---' 'branch: feature/auth' "supersedes: $legacy" '---' > "$scoped_dir/$current" || exit 1
        cd "$fixture/project" || exit 1
        if chosen=$(bash -c "$lookup"$'\nprintf "%s" "$SUPERSEDES"' 2>"$HOME/lookup-error"); then
            exit 1
        fi
        [[ -z "$chosen" ]] &&
            grep -Fq 'Revision chain selection incomplete: cycle' "$HOME/lookup-error"
    ); then
        test_pass
    else
        test_fail "a cycle must prevent selecting an older design"
    fi

    history_dir="$fixture/$tree-history"
    mkdir -p "$history_dir"
    history_head=reviewer-feature-auth-design-20260103-010101.md
    history_parent=reviewer-feature-auth-design-20260102-010101.md
    history_other=reviewer-feature-auth-design-20260101-010101.md
    printf '%s\n' '---' 'branch: feature/auth' '---' > "$history_dir/$history_other"
    printf '%s\n' '---' 'branch: feature/auth' '---' \
        "supersedes: $history_other" > "$history_dir/$history_parent"
    printf '%s\n' '---' "supersedes: $history_parent" '---' \
        "supersedes: $history_other" > "$history_dir/$history_head"

    test_case "$tree history follows frontmatter links and ignores body text"
    if history=$(DESIGNS_DIR="$history_dir" FILENAME="$history_head" bash -c "$walk") &&
        [[ "$history" == "$history_head"$'\n'"$history_parent" ]]; then
        test_pass
    else
        test_fail "expected the head and its metadata predecessor, got ${history:-<none>}"
    fi

    test_case "$tree history reports a revision cycle and stops"
    printf '%s\n' '---' "supersedes: $history_head" '---' > "$history_dir/$history_parent"
    printf '%s\n' '---' "supersedes: $history_parent" '---' > "$history_dir/$history_head"
    if DESIGNS_DIR="$history_dir" FILENAME="$history_head" python3 -I -c '
import subprocess
import sys

try:
    result = subprocess.run(["bash", "-c", sys.argv[1]], stdout=subprocess.DEVNULL, timeout=2)
except subprocess.TimeoutExpired:
    sys.exit("Revision history timed out")
sys.exit(result.returncode)
' "$walk" 2> "$fixture/history-error"; then
        test_fail "expected a failed history lookup for a cycle"
    elif grep -Fq 'Revision history incomplete: cycle' "$fixture/history-error"; then
        test_pass
    else
        test_fail "expected a cycle diagnostic before the timeout"
    fi

    test_case "$tree history reports a missing predecessor"
    rm "$history_dir/$history_parent"
    if DESIGNS_DIR="$history_dir" FILENAME="$history_head" bash -c "$walk" \
        > "$fixture/history-out" 2> "$fixture/history-error"; then
        test_fail "expected an incomplete history when a predecessor is missing"
    elif [[ ! -s "$fixture/history-out" ]] &&
        grep -Fq "Revision history incomplete: '$history_parent':" "$fixture/history-error"; then
        test_pass
    else
        test_fail "expected a diagnostic naming the missing predecessor and no complete history"
    fi

    test_case "$tree history stops when a predecessor belongs to a different branch"
    printf '%s\n' '---' 'branch: feature-auth' '---' > "$history_dir/$history_parent"
    printf '%s\n' '---' 'branch: feature/auth' "supersedes: $history_parent" '---' > "$history_dir/$history_head"
    if DESIGNS_DIR="$history_dir" FILENAME="$history_head" bash -c "$walk" \
        > "$fixture/history-out" 2> "$fixture/history-error"; then
        test_fail "expected an incomplete history for a cross-branch predecessor"
    elif [[ ! -s "$fixture/history-out" ]] &&
        grep -Fq 'different branches' "$fixture/history-error" &&
        grep -Fq "$history_head" "$fixture/history-error" &&
        grep -Fq "$history_parent" "$fixture/history-error"; then
        test_pass
    else
        test_fail "expected a diagnostic naming both revisions and no complete history"
    fi

    test_case "$tree refuses to save a revision onto an invalid chain"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-save-lineage-home" USER=reviewer
        save_dir=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$save_dir" || exit 1
        cp "$history_dir/$history_head" "$history_dir/$history_parent" "$save_dir/" || exit 1
        if SUPERSEDES="$history_head" bash -c "$save" > "$fixture/save-lineage.log" 2>&1; then
            exit 1
        fi
        grep -Fq 'different branches' "$fixture/save-lineage.log" &&
            [[ $(find "$save_dir" -type f | wc -l) -eq 2 ]]
    ); then
        test_pass
    else
        test_fail "save accepted an invalid lineage or changed the design directory"
    fi

    test_case "$tree rejects a branch change through legacy revisions without branch metadata"
    if (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/$tree-legacy-bridge-home" USER=reviewer
        bridge_dir=$(design_store "$PWD" "$HOME") || exit 1
        mkdir -p "$bridge_dir" || exit 1
        newest=r-feature-auth-design-4.md
        bridge=r-legacy-design-3.md
        older_bridge=r-legacy-design-2.md
        oldest=r-feature-auth-design-1.md
        printf '%s\n' '---' 'branch: feature/auth' "supersedes: $bridge" '---' > "$bridge_dir/$newest"
        printf '%s\n' '---' "supersedes: $older_bridge" '---' > "$bridge_dir/$bridge"
        printf '%s\n' '---' "supersedes: $oldest" '---' > "$bridge_dir/$older_bridge"
        printf '%s\n' '---' 'branch: feature-auth' '---' > "$bridge_dir/$oldest"
        if DESIGNS_DIR="$bridge_dir" FILENAME="$newest" bash -c "$walk" \
            > "$HOME/history.out" 2> "$HOME/history.err"; then exit 1; fi
        if bash -c "$drift" > "$HOME/drift.out" 2> "$HOME/drift.err"; then exit 1; fi
        if SUPERSEDES="$bridge" bash -c "$save" > "$HOME/save.out" 2> "$HOME/save.err"; then exit 1; fi
        for operation in history drift save; do
            [[ ! -s "$HOME/$operation.out" ]] || exit 1
            grep -Fq 'different branches' "$HOME/$operation.err" || exit 1
            grep -Fq "$oldest" "$HOME/$operation.err" || exit 1
        done
        [[ $(find "$bridge_dir" -type f | wc -l) -eq 4 ]] || exit 1
        printf '%s\n' '---' 'branch: feature/auth' '---' > "$bridge_dir/$oldest"
        history=$(DESIGNS_DIR="$bridge_dir" FILENAME="$newest" bash -c "$walk") || exit 1
        [[ "$history" == "$newest"$'\n'"$bridge"$'\n'"$older_bridge"$'\n'"$oldest" ]] || exit 1
        [[ $(bash -c "$drift") == "$newest" ]]
    ); then
        test_pass
    else
        test_fail "legacy metadata hid a branch change or blocked valid same-branch history"
    fi

    test_case "$tree reads only same-branch design context in newest-first order"
    if discovered=$(cd "$fixture/project" &&
        HOME="$fixture/home" bash -c "$lookup"$'\n'"$discovery"$'\nprintf "%s" "${DESIGN_CONTEXT:-}"') &&
        [[ "$discovered" == *"$current"*"$older"*'Latest matching design'* && "$discovered" != *"$other"* ]]; then
        test_pass
    else
        test_fail "workflow context included the wrong designs"
    fi

    test_case "$tree drift check lists only the newest design of each chain"
    drift_dir=$(design_store "$fixture/project" "$fixture/$tree-drift-home")
    mkdir -p "$drift_dir"
    printf '%s\n' '---' 'branch: a' '---' > "$drift_dir/r-a-design-1.md"
    printf '%s\n' '---' 'branch: a' 'supersedes: r-a-design-1.md' '---' > "$drift_dir/r-a-design-2.md"
    printf '%s\n' '---' 'branch: b' '---' 'supersedes: r-a-design-2.md' > "$drift_dir/r-b-design-1.md"
    touch -t 202601010101 "$drift_dir/r-a-design-1.md"
    touch -t 202601020101 "$drift_dir/r-b-design-1.md"
    touch -t 202601030101 "$drift_dir/r-a-design-2.md"
    if listed=$(cd "$fixture/project" && HOME="$fixture/$tree-drift-home" bash -c "$drift") &&
        [[ "$listed" == $'r-a-design-2.md\nr-b-design-1.md' ]]; then
        test_pass
    else
        test_fail "expected the two chain heads newest first, got: ${listed:-<none>}"
    fi

    test_case "$tree drift check preserves a revision link when only the body is unreadable"
    printf '\377\n' >> "$drift_dir/r-a-design-2.md"
    touch -t 202601030101 "$drift_dir/r-a-design-2.md"
    if listed=$(cd "$fixture/project" && HOME="$fixture/$tree-drift-home" bash -c "$drift") &&
        [[ "$listed" == $'r-a-design-2.md\nr-b-design-1.md' ]]; then
        test_pass
    else
        test_fail "unreadable body hid a revision link: ${listed:-<none>}"
    fi

    test_case "$tree drift check stops when an unreadable revision could hide a chain link"
    printf '%s\n\377\n' '---' 'supersedes: r-a-design-1.md' > "$drift_dir/r-a-design-2.md"
    if (cd "$fixture/project" && HOME="$fixture/$tree-drift-home" bash -c "$drift") \
        > "$fixture/drift-out" 2> "$fixture/drift-error"; then
        test_fail "expected discovery to stop at unreadable frontmatter"
    elif [[ ! -s "$fixture/drift-out" ]] &&
        grep -Fq "Incomplete: cannot read design metadata for 'r-a-design-2.md'" "$fixture/drift-error" &&
        grep -Fq 'Revision chain selection incomplete' "$fixture/drift-error"; then
        test_pass
    else
        test_fail "expected an incomplete revision diagnostic and no candidates"
    fi

    for case_name in missing-predecessor cycle duplicate-link cross-branch; do
        test_case "$tree drift check stops for a $case_name"
        chain_home="$fixture/$tree-drift-$case_name"
        chain_dir=$(design_store "$fixture/project" "$chain_home")
        mkdir -p "$chain_dir"
        printf '%s\n' '---' 'branch: independent' '---' > "$chain_dir/r-independent-design-1.md"
        case "$case_name" in
            missing-predecessor)
                printf '%s\n' '---' 'supersedes: r-missing-design-1.md' '---' > "$chain_dir/r-a-design-1.md"
                expected='missing predecessor'
                ;;
            cycle)
                printf '%s\n' '---' 'supersedes: r-b-design-1.md' '---' > "$chain_dir/r-a-design-1.md"
                printf '%s\n' '---' 'supersedes: r-a-design-1.md' '---' > "$chain_dir/r-b-design-1.md"
                expected='cycle'
                ;;
            duplicate-link)
                printf '%s\n' '---' 'supersedes:' 'supersedes:' '---' > "$chain_dir/r-a-design-1.md"
                expected='multiple supersedes fields'
                ;;
            cross-branch)
                printf '%s\n' '---' 'branch: feature/auth' 'supersedes: r-feature-auth-design-1.md' '---' > "$chain_dir/r-a-design-1.md"
                printf '%s\n' '---' 'branch: feature-auth' '---' > "$chain_dir/r-feature-auth-design-1.md"
                expected='different branches'
                ;;
        esac
        if (cd "$fixture/project" && HOME="$chain_home" bash -c "$drift") \
            > "$fixture/drift-out" 2> "$fixture/drift-error"; then
            test_fail "expected invalid revision links to stop drift selection"
        elif [[ ! -s "$fixture/drift-out" ]] &&
            grep -Fq 'Revision chain selection incomplete' "$fixture/drift-error" &&
            grep -Fq "$expected" "$fixture/drift-error" &&
            grep -Fq 'r-a-design-1.md' "$fixture/drift-error"; then
            test_pass
        else
            test_fail "expected a diagnostic naming the affected design and no candidates"
        fi
    done

    test_case "$tree drift report creates its directory and reserves unique paths"
    report_recipe=$(design_recipe "$skill" 5 2)
    if first_report=$(DESIGNS_DIR="$drift_dir" bash -c "$report_recipe") &&
        second_report=$(DESIGNS_DIR="$drift_dir" bash -c "$report_recipe") &&
        [[ "$first_report" == "$drift_dir/drift/"* && -f "$first_report" &&
           "$second_report" == "$drift_dir/drift/"* && -f "$second_report" &&
           "$first_report" != "$second_report" ]]; then
        test_pass
    else
        test_fail "drift reports did not reserve separate files under the design directory"
    fi

    test_case "$tree drift report stops before creating a file when the clock fails"
    if (
        export DESIGNS_DIR="$fixture/$tree-drift-clock-failure"
        date() {
            printf '%s\n' 'fixture clock unavailable' >&2
            return 23
        }
        export -f date
        if bash -c "$report_recipe" > "$fixture/drift-clock-out" 2> "$fixture/drift-clock-error"; then
            exit 1
        fi
        grep -Fxq 'fixture clock unavailable' "$fixture/drift-clock-error" &&
            [[ ! -s "$fixture/drift-clock-out" && ! -e "$DESIGNS_DIR/drift" ]]
    ); then
        test_pass
    else
        test_fail "a failed date command allowed the drift report to report success or create a file"
    fi
done

test_summary
