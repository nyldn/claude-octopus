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

test_case "every standalone Python test suite and fixture test module is reachable from CI"
py_reach_out="$TEST_TMP_DIR/py-reachability.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" > "$py_reach_out" 2>&1 <<'PY'
import ast
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
tests_dir = root / "tests"

# Collect every CI-reachable suite from the real runner across CI categories.
reachable_suites = set()
for cat in ("smoke", "unit", "integration"):
    out = subprocess.check_output(["bash", str(runner), f"--{cat}", "--list"], text=True)
    for line in out.splitlines():
        if line.startswith("  - "):
            reachable_suites.add(tests_dir / line[4:])

# Discover every Python file under tests/ (excluding benchmark/helpers/live) that
# defines unittest test cases, test_* functions, load_tests shims, or test names.
py_modules = {}
for path in sorted(tests_dir.rglob("*.py")):
    rel = path.relative_to(tests_dir)
    if rel.parts[0] in ("benchmark", "helpers", "live"):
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
    has_test_fn = any(isinstance(n, ast.FunctionDef) and n.name.startswith("test_") for n in ast.walk(tree))
    has_load_tests = any(isinstance(n, ast.FunctionDef) and n.name == "load_tests" for n in ast.walk(tree))
    is_test_name = (
        path.name.startswith(("test-", "test_")) or
        path.name.endswith(("_test.py", "-test.py"))
    )
    if has_tc or has_test_fn or has_load_tests or is_test_name:
        py_modules[path] = {
            "rel": rel.as_posix(),
            "src": src,
            "tree": tree,
            "has_tc": has_tc,
            "has_test_fn": has_test_fn,
            "has_load_tests": has_load_tests,
        }

assert len(py_modules) >= 10, f"expected >= 10 Python/fixture test modules, found {len(py_modules)}"

def strip_shell_comments(text: str) -> list[str]:
    """Strip full-line and unquoted inline '#' comments from a shell script."""
    cleaned = []
    for line in text.splitlines():
        out = []
        in_single = False
        in_double = False
        escaped = False
        for i, ch in enumerate(line):
            if escaped:
                out.append(ch)
                escaped = False
                continue
            if ch == "\\" and not in_single:
                out.append(ch)
                escaped = True
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                out.append(ch)
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                out.append(ch)
                continue
            if ch == "#" and not in_single and not in_double:
                if i == 0 or line[i - 1].isspace():
                    break
            out.append(ch)
        stripped = "".join(out).strip()
        if stripped:
            cleaned.append(stripped)
    return cleaned

# Match a real python3 invocation in shell command position (never inside
# quotes, comments, or grep/echo strings).
PY_CMD_RE = re.compile(
    r"""(?:^|[;&|(]\s*|(?:\b(?:if|elif|exec|then|do|env)\s+)+)"""
    r"""(?:[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|'[^']*'|\S*)\s+)*"""
    r"""python3\b(?:\s+-[A-Za-z]+)*\s+(?P<arg>"[^"]+"|'[^']+'|\S+)"""
)

def sh_invokes_py(sh_path: Path, sh_lines: list[str], mod_path: Path) -> bool:
    rel_from_tests = mod_path.relative_to(tests_dir).as_posix()
    same_dir = sh_path.parent == mod_path.parent
    for line in sh_lines:
        for match in PY_CMD_RE.finditer(line):
            arg = match.group("arg").strip("\"'")
            if arg == f"tests/{rel_from_tests}" or arg.endswith(f"/tests/{rel_from_tests}"):
                return True
            if same_dir and re.fullmatch(
                rf"(?:\$\{{?(?:SCRIPT_DIR|SUITE_DIR)\}}?)/{re.escape(mod_path.name)}", arg
            ):
                return True
    return False

def py_ast_imports_or_loads(tree: ast.AST, mod_path: Path) -> bool:
    rel_from_tests = mod_path.relative_to(tests_dir).as_posix()
    dotted_candidates = {
        rel_from_tests[:-3].replace("/", "."),
        "tests." + rel_from_tests[:-3].replace("/", "."),
    }
    fixtures_root = tests_dir / "fixtures"
    if mod_path.is_relative_to(fixtures_root):
        dotted_candidates.add(mod_path.relative_to(fixtures_root).as_posix()[:-3].replace("/", "."))
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                if alias.name in dotted_candidates:
                    return True
        elif isinstance(node, ast.ImportFrom):
            base = node.module or ""
            if base in dotted_candidates:
                return True
            for alias in node.names:
                combined = f"{base}.{alias.name}" if base else alias.name
                if combined in dotted_candidates:
                    return True
        elif isinstance(node, ast.Constant) and isinstance(node.value, str):
            val = node.value
            if val == rel_from_tests or val == f"tests/{rel_from_tests}":
                return True
    return False

reachable_py = set()
sh_sources = [
    (p, strip_shell_comments(p.read_text(encoding="utf-8", errors="replace")))
    for p in sorted(reachable_suites)
    if p.suffix == ".sh"
]
for mod_path in py_modules:
    if any(sh_invokes_py(sh_path, sh_lines, mod_path) for sh_path, sh_lines in sh_sources):
        reachable_py.add(mod_path)

changed = True
while changed:
    changed = False
    for mod_path in py_modules:
        if mod_path in reachable_py:
            continue
        if any(py_ast_imports_or_loads(py_modules[src]["tree"], mod_path) for src in reachable_py):
            reachable_py.add(mod_path)
            changed = True

# A pure load_tests discovery shim (no TestCase or test_* of its own) is valid
# only when its AST delegates to an already-reachable Python test module.
unreachable = []
for mod_path, info in sorted(py_modules.items()):
    if mod_path in reachable_py:
        continue
    if info["has_load_tests"] and not info["has_tc"] and not info["has_test_fn"]:
        if any(py_ast_imports_or_loads(info["tree"], target) for target in reachable_py):
            continue
    unreachable.append("tests/" + info["rel"])

assert not unreachable, f"unreachable Python/fixture test module(s): {', '.join(unreachable)}"

# Negative self-checks: ensure basename substrings and commented-out commands do not pass.
unwired_fixture = tests_dir / "fixtures/unwired/fixture.py"
assert not any(sh_invokes_py(p, lines, unwired_fixture) for p, lines in sh_sources), (
    "basename substring falsely marked tests/fixtures/unwired/fixture.py reachable"
)
dead_unit = tests_dir / "unit/dead_test.py"
comment_only = strip_shell_comments('# python3 "$SCRIPT_DIR/dead_test.py"\n')
assert not sh_invokes_py(tests_dir / "unit/wrapper.sh", comment_only, dead_unit), (
    "commented-out python3 invocation falsely marked dead_test.py reachable"
)
PY
then
    test_pass
else
    test_fail "$(cat "$py_reach_out")"
fi

test_case "tests/shard-weights.tsv has no missing, duplicate, malformed, or stale unit suites"
weights_out="$TEST_TMP_DIR/shard-weights.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" > "$weights_out" 2>&1 <<'PY'
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
weights_path = root / "tests/shard-weights.tsv"

out = subprocess.check_output(["bash", str(runner), "--unit", "--list"], text=True)
discovered = {line[4:] for line in out.splitlines() if line.startswith("  - ")}
assert discovered, "runner discovered no unit suites"

seen = set()
duplicates = []
malformed = []
for lineno, raw in enumerate(weights_path.read_text(encoding="utf-8").splitlines(), 1):
    line = raw.rstrip("\r")
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    parts = line.split("\t")
    if len(parts) != 2 or not parts[0] or not parts[1].isdigit() or int(parts[1]) <= 0:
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
if python3 -I -S - "$PROJECT_ROOT" > "$scope_out" 2>&1 <<'PY'
import glob
from pathlib import Path
import sys

root = Path(sys.argv[1])
manifest = root / "tests/changed-scope.tsv"
seen_patterns = set()
duplicates = []
malformed = []
row_duplicates = []
stale = []

for lineno, raw in enumerate(manifest.read_text(encoding="utf-8").splitlines(), 1):
    line = raw.rstrip("\r")
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    parts = line.split("\t")
    if len(parts) != 2 or not parts[0].strip() or not parts[1].strip():
        malformed.append(f"line {lineno}: {line!r}")
        continue
    pattern, spec = parts
    if pattern in seen_patterns:
        duplicates.append(pattern)
    seen_patterns.add(pattern)
    if spec in ("@full", "@ignore", "@self"):
        continue
    tokens = spec.split()
    if not tokens:
        malformed.append(f"line {lineno}: empty suite policy for {pattern!r}")
        continue
    if len(tokens) != len(set(tokens)):
        row_duplicates.append(pattern)
    for token in tokens:
        if not token.startswith("tests/"):
            malformed.append(f"line {lineno}: non-test suite spec {token!r}")
            continue
        matches = [p for p in glob.glob(str(root / token)) if Path(p).is_file()]
        if not matches:
            stale.append(f"{pattern} -> {token}")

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
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
manifest = root / "tests/symlink-sensitive.txt"

out = subprocess.check_output(["bash", str(runner), "--unit", "--list"], text=True)
discovered = {line[4:] for line in out.splitlines() if line.startswith("  - ")}

seen = set()
duplicates = []
for raw in manifest.read_text(encoding="utf-8").splitlines():
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    if line in seen:
        duplicates.append(line)
    seen.add(line)

stale = sorted(seen - discovered)
errors = []
if not seen:
    errors.append("manifest is empty")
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
