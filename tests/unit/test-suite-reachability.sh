#!/usr/bin/env bash
# Every deterministic test file must be reachable by CI. Share category
# discovery with the public issue matrix and retain the legacy-root baseline.
# Nested category directories are not discovered by the runner.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Test suite reachability (#752)"

TESTS_DIR="$PROJECT_ROOT/tests"
RUNNER="$PROJECT_ROOT/tests/run-all-tests.sh"
MAKEFILE="$PROJECT_ROOT/Makefile"

source "$SCRIPT_DIR/../helpers/ci-coverage.sh"

# Reject workflow references to missing Make targets before category discovery.
makefile_has_target() {
    grep -qE "^${1}:" "$MAKEFILE"
}

# Ask the runner which suites are reachable through each CI category.
reachable_files() {
    local cat
    while IFS= read -r cat; do
        [[ -n "$cat" ]] || continue
        bash "$RUNNER" "--$cat" --list | sed -n "s|^  - |$TESTS_DIR/|p"
    done < <(ci_test_categories "$PROJECT_ROOT")
}

# Two directories are excluded by directory, not filename, so a genuine suite
# added to either would still be reported:
#   helpers/ — test-framework.sh matches the glob but is sourced, not run.
#   live/    — deliberately not run in CI; those suites dispatch real providers
#              and cost money. Their exclusion is a decision, not this gap.
all_files() {
    find "$TESTS_DIR" \( -name 'test-*.sh' -o -name '*.test.mjs' \) -type f 2>/dev/null \
        | grep -v "^$TESTS_DIR/helpers/" \
        | grep -v "^$TESTS_DIR/live/"
}

test_case "the Makefile names at least one runnable category"
cats="$(ci_test_categories "$PROJECT_ROOT")"
if [[ -n "$cats" ]]; then
    test_pass
else
    test_fail "could not derive any category from the Makefile — this suite cannot judge reachability"
fi

test_case "discover_tests still uses maxdepth 1 (the assumption this suite mirrors)"
if grep -q 'maxdepth 1' "$RUNNER"; then
    test_pass
else
    test_fail "run-all-tests.sh changed its discovery depth; update reachable_files() to match"
fi

# Known debt, recorded rather than ignored. #741 tracked relocating 34 legacy
# root files; the last nine were consolidated into tests/unit suites, so the
# baseline is now empty. Baselining means this suite fails on any NEW
# unreachable file, without landing red while debt is being paid down.
#
# Shrinking the baseline as #741 progresses is the intended direction. The
# no-growth assertion below is what stops the debt increasing meanwhile.
BASELINE="$SCRIPT_DIR/fixtures/unreachable-baseline.txt"

test_case "the unreachable baseline file exists"
if [[ -f "$BASELINE" ]]; then
    test_pass
else
    test_fail "missing $BASELINE — regenerate it, or this suite cannot distinguish known debt from a new gap"
fi

# The assertion that matters: no test file may become unreachable that was not
# already recorded.
test_case "no NEW test file is unreachable by a category CI runs"
unreachable="$(LC_ALL=C comm -23 <(all_files | sed "s|^$PROJECT_ROOT/||" | LC_ALL=C sort) <(reachable_files | sed "s|^$PROJECT_ROOT/||" | LC_ALL=C sort) || true)"
newly="$(LC_ALL=C comm -23 <(printf '%s\n' "$unreachable" | grep -c . >/dev/null 2>&1 && printf '%s\n' "$unreachable" | LC_ALL=C sort || true) <(LC_ALL=C sort "$BASELINE" 2>/dev/null || true) || true)"
count="$(printf '%s' "$newly" | grep -c . || true)"
if [[ "${count:-0}" -eq 0 ]]; then
    test_pass
else
    sample="$(printf '%s\n' "$newly" | head -5 | tr '\n' ' ')"
    test_fail "${count} test file(s) added that no CI gate runs: ${sample}— put them under tests/{smoke,unit,integration}/ or add a Makefile target and CI step"
fi

# Ratchet: the recorded debt must never grow, even if every entry is baselined.
test_case "the unreachable baseline has not grown"
now="$(printf '%s' "$unreachable" | grep -c . || true)"
was="$(grep -c . "$BASELINE" 2>/dev/null || echo 0)"
if [[ "${now:-0}" -le "${was:-0}" ]]; then
    test_pass
else
    test_fail "unreachable count rose from ${was} to ${now} — see #741"
fi

# Guards the derivation itself: if someone points the Makefile at a category the
# runner does not implement, reachability would silently compute as empty.
# A category counts as implemented if the runner has either a bare `<cat>)` arm
# or a `--<cat>) CATEGORIES` flag arm; the flag form is what the real categories
# use. This previously also absorbed the compat aliases (`--e2e` resolving to
# integration, `--performance` to live), which have since been removed because
# each made a category reachable under a second name.
test_case "every category the Makefile invokes resolves to a real runner category"
bad=""
while IFS= read -r cat; do
    [[ -n "$cat" ]] || continue
    grep -qE "^[[:space:]]*${cat}\)" "$RUNNER" && continue
    grep -qE -- "^[[:space:]]*--${cat}\)" "$RUNNER" && continue
    bad="$bad $cat"
done < <(ci_test_categories "$PROJECT_ROOT")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "Makefile invokes categories the runner does not implement:$bad"
fi

test_case "every 'make test-*' the workflow invokes exists as a Makefile target"
missing_targets=""
while IFS= read -r target; do
    [[ -n "$target" ]] || continue
    makefile_has_target "$target" || missing_targets="$missing_targets $target"
done < <(ci_make_targets "$PROJECT_ROOT")
if [[ -z "$missing_targets" ]]; then
    test_pass
else
    test_fail "workflow calls make target(s) that do not exist:${missing_targets} — CI will die with 'No rule to make target'. Remove the step or restore the target."
fi

# Paired with the above: a target that exists but resolves to no runner
# category is equally broken, just later in the pipeline.
test_case "the workflow invokes at least one make target (guards a silent empty set)"
n_targets="$(ci_make_targets "$PROJECT_ROOT" | grep -c . || true)"
if [[ "${n_targets:-0}" -ge 3 ]]; then
    test_pass
else
    test_fail "found only ${n_targets} 'make test-*' invocations in the workflow — the grep or the workflow changed, so the assertion above would be vacuous"
fi

test_case "at least one test is actually discovered (guards a silent empty set)"
n="$(reachable_files | grep -c . || true)"
if [[ "${n:-0}" -gt 50 ]]; then
    test_pass
else
    test_fail "only ${n} test files discovered — discovery is probably broken, which would make the assertion above vacuous"
fi

test_case "Node .test.mjs discovery matches the standalone Node launcher"
node_runner_list="$(bash "$RUNNER" --unit --list | sed -n 's/^  - //p' | grep '\.test\.mjs$' | LC_ALL=C sort || true)"
node_direct_list="$(NODE_OPTIONS= node "$TESTS_DIR/helpers/run-node-tests.mjs" --list | LC_ALL=C sort || true)"
if [[ -n "$node_runner_list" && "$node_runner_list" == "$node_direct_list" ]]; then
    test_pass
else
    test_fail "Node .test.mjs suites differ between run-all-tests.sh and run-node-tests.mjs"
fi

test_case "every standalone Python test suite and fixture test module is registered with a CI wrapper"
py_reach_out="$TEST_TMP_DIR/py-reachability.out"
if PYTHONDONTWRITEBYTECODE=1 python3 -I -S -B - "$PROJECT_ROOT" "$RUNNER" > "$py_reach_out" 2>&1 <<'PY'
from __future__ import annotations
import ast
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
real_root = os.path.realpath(root)
tests_dir = root / "tests"
manifest = tests_dir / "python-suites.tsv"
ci_changed = root / "scripts/ci-changed.sh"

# Collect every CI-reachable suite from the real runner across CI categories.
reachable_suites: set[str] = set()
for cat in ("smoke", "unit", "integration"):
    out = subprocess.check_output(["bash", str(runner), f"--{cat}", "--list"], text=False).decode("utf-8")
    for line in out.split("\n"):
        if line.startswith("  - "):
            reachable_suites.add("tests/" + line[4:])
assert reachable_suites, "runner discovered no CI suites"

def has_symlink_component(rel: str) -> bool:
    cur = real_root
    for part in rel.split("/"):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            return True
    return False

# Discover every Python file under tests/ (excluding benchmark/helpers/live) that
# defines unittest test cases, test_* functions, load_tests shims, or test names.
discovered: set[str] = set()
malformed: list[str] = []
for path in sorted(tests_dir.rglob("*.py")):
    rel_from_tests = path.relative_to(tests_dir)
    if rel_from_tests.parts[0] in ("benchmark", "helpers", "live"):
        continue
    rel = "tests/" + rel_from_tests.as_posix()
    if has_symlink_component(rel):
        malformed.append(f"symlink component in Python test module: {rel}")
        continue
    src = path.read_text(encoding="utf-8")
    tree = ast.parse(src, filename=str(path))
    has_tc = any(
        isinstance(n, ast.ClassDef) and any(
            (isinstance(b, ast.Attribute) and b.attr == "TestCase") or
            (isinstance(b, ast.Name) and b.id == "TestCase")
            for b in n.bases
        )
        for n in ast.walk(tree)
    )
    has_test_fn = any(
        isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name.startswith("test_")
        for n in ast.walk(tree)
    )
    has_load_tests = any(
        isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name == "load_tests"
        for n in ast.walk(tree)
    )
    is_test_name = (
        path.name.startswith(("test-", "test_")) or
        path.name.endswith(("_test.py", "-test.py"))
    )
    if has_tc or has_test_fn or has_load_tests or is_test_name:
        discovered.add(rel)

assert len(discovered) >= 10, f"expected >= 10 Python/fixture test modules, found {len(discovered)}"
assert manifest.is_file() and not manifest.is_symlink(), f"missing manifest: {manifest}"

seen: dict[str, str] = {}
duplicates: list[str] = []
unowned: list[str] = []
uncovered_scope: list[str] = []

raw_bytes = manifest.read_bytes()
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")

for lineno, line in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
    if "\r" in line:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if not line or line.startswith("#"):
        continue
    parts = line.split("\t")
    if len(parts) != 2 or not parts[0] or not parts[1]:
        malformed.append(f"line {lineno}: {line!r}")
        continue
    py_rel, owner_rel = parts
    if py_rel != py_rel.strip() or owner_rel != owner_rel.strip():
        malformed.append(f"line {lineno}: untrimmed whitespace {line!r}")
        continue
    for field in (py_rel, owner_rel):
        if (
            not field.startswith("tests/")
            or field.startswith("/")
            or "\x00" in field
            or os.path.normpath(field) != field
            or any(part in ("", ".", "..") for part in field.split("/"))
            or has_symlink_component(field)
        ):
            malformed.append(f"line {lineno}: invalid path {field!r}")
            break
    else:
        if py_rel in seen:
            duplicates.append(py_rel)
        seen[py_rel] = owner_rel
        if owner_rel not in reachable_suites:
            unowned.append(f"{py_rel} -> {owner_rel}")

# Verify editing any registered Python module selects either Mode: full or its owner CI suite.
for py_rel, owner_rel in sorted(seen.items()):
    if owner_rel not in reachable_suites or py_rel not in discovered:
        continue
    cmd = ["bash", str(ci_changed), "--list", "--skip-smoke", "--changed", py_rel]
    if owner_rel.startswith("tests/unit/"):
        cmd.insert(3, "--unit-only")
    proc = subprocess.run(cmd, capture_output=True, text=False, check=False)
    out_lines = proc.stdout.decode("utf-8", errors="replace").split("\n")
    if proc.returncode != 0 or ("Mode: full" not in out_lines and f"  - {owner_rel}" not in out_lines):
        uncovered_scope.append(f"{py_rel} -> {owner_rel}")

missing = sorted(discovered - set(seen))
stale = sorted(set(seen) - discovered)
errors = []
if malformed:
    errors.append(f"malformed={malformed[:5]}")
if duplicates:
    errors.append(f"duplicates={sorted(set(duplicates))[:5]}")
if missing:
    errors.append(f"missing({len(missing)})={missing[:5]}")
if stale:
    errors.append(f"stale({len(stale)})={stale[:5]}")
if unowned:
    errors.append(f"unreachable_owner={unowned[:5]}")
if uncovered_scope:
    errors.append(f"uncovered_by_ci_changed={uncovered_scope[:5]}")
assert not errors, "python-suites.tsv: " + "; ".join(errors)
PY
then
    test_pass
else
    test_fail "$(cat "$py_reach_out")"
fi

test_case "tests/shard-weights.tsv has no missing, duplicate, malformed, or stale unit suites"
weights_out="$TEST_TMP_DIR/shard-weights.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" > "$weights_out" 2>&1 <<'PY'
from __future__ import annotations
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
weights_path = root / "tests/shard-weights.tsv"

out = subprocess.check_output(["bash", str(runner), "--unit", "--list"], text=False).decode("utf-8")
discovered = {line[4:] for line in out.split("\n") if line.startswith("  - ")}
assert discovered, "runner discovered no unit suites"

seen = set()
duplicates = []
malformed = []
# Match tests/run-all-tests.sh's awk parser: skip ASCII-whitespace-only or indented '#'
# comment lines and accept an unterminated final line, while rejecting CRLF and bad rows.
for lineno, line in enumerate(weights_path.read_bytes().decode("utf-8").split("\n"), 1):
    if "\r" in line:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if re.fullmatch(r"[ \t]*", line) or re.match(r"[ \t]*#", line):
        continue
    parts = line.split("\t")
    if len(parts) != 2 or not parts[0] or not re.fullmatch(r"[0-9]+", parts[1]) or int(parts[1]) <= 0:
        malformed.append(f"line {lineno}: {line!r}")
        continue
    suite = parts[0]
    if suite in seen:
        duplicates.append(suite)
    seen.add(suite)

missing = sorted(discovered - seen)
stale = sorted(seen - discovered)
errors = []
if malformed:
    errors.append(f"malformed={malformed[:5]}")
if duplicates:
    errors.append(f"duplicates={sorted(set(duplicates))[:5]}")
if missing:
    errors.append(f"missing({len(missing)})={missing[:5]}")
if stale:
    errors.append(f"stale({len(stale)})={stale[:5]}")
assert not errors, "shard-weights.tsv: " + "; ".join(errors)
PY
then
    test_pass
else
    test_fail "$(cat "$weights_out")"
fi

test_case "tests/changed-scope.tsv has no duplicate patterns, malformed rows, or stale suite globs"
scope_out="$TEST_TMP_DIR/changed-scope.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" > "$scope_out" 2>&1 <<'PY'
from __future__ import annotations
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
real_root = os.path.realpath(root)
manifest = root / "tests/changed-scope.tsv"
seen_patterns = set()
duplicates = []
malformed = []
row_duplicates = []
stale = []
pending_globs: list[tuple[int, str, str, bool]] = []
all_matched_suites = set()

def split_suite_policy(spec: str) -> list[str]:
    """Split a changed-scope suite policy on ASCII spaces only (matching Bash default IFS)."""
    return [tok for tok in spec.split(" ") if tok]

def is_plan_safe_suite_path(rel: str) -> bool:
    """Mirror scripts/ci-changed.sh --execute-plan suite path character and canonicality rules."""
    if not rel.startswith("tests/") or rel.startswith("/") or "\n" in rel or "\t" in rel or "\x00" in rel:
        return False
    if os.path.normpath(rel) != rel or any(part in ("", ".", "..") for part in rel.split("/")):
        return False
    return True

def is_valid_self_pattern(pattern: str) -> bool:
    """Match tests/run-all-tests.sh --suite filename rules for @self patterns."""
    if not is_plan_safe_suite_path(pattern):
        return False
    base = pattern.rsplit("/", 1)[-1]
    if base.startswith(("test-", "validate-")) and base.endswith(".sh"):
        return True
    if pattern.startswith("tests/unit/") and pattern.count("/") == 2 and base.endswith(".test.mjs"):
        return True
    return False

assert split_suite_policy("tests/unit/a.sh tests/unit/b.sh") == ["tests/unit/a.sh", "tests/unit/b.sh"]
assert split_suite_policy("tests/unit/a.sh\u00a0tests/unit/b.sh") == ["tests/unit/a.sh\u00a0tests/unit/b.sh"]
assert is_plan_safe_suite_path("tests/unit/fixtures/validate-ok.sh")
assert not is_plan_safe_suite_path("tests/unit/fixtures/validate-\tbad.sh")
assert is_valid_self_pattern("tests/unit/test-*.sh")
assert is_valid_self_pattern("tests/unit/*.test.mjs")
assert not is_valid_self_pattern("tests/unit/*.py")

raw_bytes = manifest.read_bytes()
# scripts/ci-changed.sh reads changed-scope.tsv with `while IFS=$'\t' read -r`,
# which skips an unterminated final row at EOF.
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")

for lineno, raw in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
    if "\r" in raw:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if not raw or raw.startswith("#"):
        continue
    parts = raw.split("\t")
    if len(parts) != 2 or not parts[0].strip() or not parts[1].strip():
        malformed.append(f"line {lineno}: {raw!r}")
        continue
    pattern, spec = parts
    if pattern in seen_patterns:
        duplicates.append(pattern)
    seen_patterns.add(pattern)
    if spec in ("@full", "@ignore"):
        continue
    if spec == "@self":
        if not is_valid_self_pattern(pattern):
            malformed.append(f"line {lineno}: @self pattern cannot select runnable suites: {pattern!r}")
            continue
        pending_globs.append((lineno, pattern, pattern, True))
        continue
    tokens = split_suite_policy(spec)
    if not tokens:
        malformed.append(f"line {lineno}: empty suite policy for {pattern!r}")
        continue
    if len(tokens) != len(set(tokens)):
        row_duplicates.append(pattern)
    for token in tokens:
        if not token.startswith("tests/") or any(part in ("", ".", "..") for part in token.split("/")):
            malformed.append(f"line {lineno}: non-canonical or non-test suite spec {token!r}")
            continue
        pending_globs.append((lineno, pattern, token, False))

# Expand globs with Bash `compgen -G` using NUL-delimited bytes so filenames with
# Unicode line separators (e.g. U+2028) are never split across records.
if pending_globs:
    token_input = ("\n".join(tok for _, _, tok, _ in pending_globs) + "\n").encode("utf-8")
    expanded_raw = subprocess.check_output(
        [
            "bash", "-c",
            'cd "$1" && idx=0; while IFS= read -r tok; do '
            'while IFS= read -r m; do [[ -n "$m" ]] && printf "%d\\t%s\\0" "$idx" "$m"; done < <(compgen -G "$tok" | LC_ALL=C sort || true); '
            'idx=$((idx + 1)); done',
            "_", str(root),
        ],
        input=token_input, text=False,
    )
    matches_by_idx: dict[int, list[str]] = {}
    for rec in expanded_raw.split(b"\0"):
        if not rec:
            continue
        idx_b, match_b = rec.split(b"\t", 1)
        matches_by_idx.setdefault(int(idx_b), []).append(match_b.decode("utf-8"))
    for idx, (lineno, pattern, token, allow_empty) in enumerate(pending_globs):
        matches = matches_by_idx.get(idx, [])
        if not matches:
            if not allow_empty:
                stale.append(f"{pattern} -> {token}")
            continue
        for rel in matches:
            if not is_plan_safe_suite_path(rel):
                malformed.append(f"line {lineno}: unsafe or non-canonical match {rel!r}")
                continue
            cur = real_root
            is_symlink = False
            for part in rel.split("/"):
                cur = os.path.join(cur, part)
                if os.path.islink(cur):
                    malformed.append(f"line {lineno}: symlink component in match {rel!r}")
                    is_symlink = True
                    break
            if is_symlink:
                continue
            if not os.path.isfile(os.path.join(real_root, rel)):
                malformed.append(f"line {lineno}: glob {token!r} matched non-file {rel!r}")
                continue
            all_matched_suites.add(rel)

# Verify every matched path is accepted by the real runner's --suite rules (rejects .py, non-unit .test.mjs, etc.).
if all_matched_suites:
    suite_args = [f"--suite={s}" for s in sorted(all_matched_suites)]
    check_run = subprocess.run(["bash", str(runner), "--list", *suite_args], capture_output=True, text=True, check=False)
    if check_run.returncode != 0:
        found_bad = False
        for s in sorted(all_matched_suites):
            one = subprocess.run(["bash", str(runner), "--list", f"--suite={s}"], capture_output=True, text=True, check=False)
            if one.returncode != 0:
                malformed.append(f"unrunnable --suite match {s!r}: {one.stderr.strip()}")
                found_bad = True
        if not found_bad:
            malformed.append(f"combined --list check failed (exit {check_run.returncode}): {check_run.stderr.strip()}")

errors = []
if malformed:
    errors.append(f"malformed={malformed[:5]}")
if duplicates:
    errors.append(f"duplicate_patterns={sorted(set(duplicates))[:5]}")
if row_duplicates:
    errors.append(f"duplicate_suites_in_row={sorted(set(row_duplicates))[:5]}")
if stale:
    errors.append(f"stale({len(stale)})={stale[:5]}")
assert not errors, "changed-scope.tsv: " + "; ".join(errors)
PY
then
    test_pass
else
    test_fail "$(cat "$scope_out")"
fi

test_case "tests/symlink-sensitive.txt has no duplicate or stale unit suites"
symlink_out="$TEST_TMP_DIR/symlink-sensitive.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" > "$symlink_out" 2>&1 <<'PY'
from __future__ import annotations
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
manifest = root / "tests/symlink-sensitive.txt"

out = subprocess.check_output(["bash", str(runner), "--unit", "--list"], text=False).decode("utf-8")
# The symlink-sensitive runner only accepts unit/test-*.sh suites and allows an
# unterminated final line at EOF (`while IFS= read -r ... || [[ -n ... ]]`).
discovered = {
    line[4:] for line in out.split("\n")
    if line.startswith("  - unit/test-") and line.endswith(".sh")
}

seen = set()
duplicates = []
malformed = []
for lineno, raw in enumerate(manifest.read_bytes().decode("utf-8").split("\n"), 1):
    if "\r" in raw:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if not raw or raw.startswith("#"):
        continue
    if raw != raw.strip():
        malformed.append(f"line {lineno}: untrimmed whitespace {raw!r}")
        continue
    if raw in seen:
        duplicates.append(raw)
    seen.add(raw)

stale = sorted(seen - discovered)
errors = []
if not seen:
    errors.append("manifest is empty")
if malformed:
    errors.append(f"malformed={malformed[:5]}")
if duplicates:
    errors.append(f"duplicates={sorted(set(duplicates))[:5]}")
if stale:
    errors.append(f"stale={stale[:5]}")
assert not errors, "symlink-sensitive.txt: " + "; ".join(errors)
PY
then
    test_pass
else
    test_fail "$(cat "$symlink_out")"
fi

test_summary
