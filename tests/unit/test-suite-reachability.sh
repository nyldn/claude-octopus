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
        "${BASH:-bash}" "$RUNNER" "--$cat" --list | sed -n "s|^  - |$TESTS_DIR/|p"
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
node_runner_list="$("${BASH:-bash}" "$RUNNER" --unit --list | sed -n 's/^  - //p' | grep '\.test\.mjs$' | LC_ALL=C sort || true)"
node_direct_list="$(NODE_OPTIONS= node "$TESTS_DIR/helpers/run-node-tests.mjs" --list | LC_ALL=C sort || true)"
if [[ -n "$node_runner_list" && "$node_runner_list" == "$node_direct_list" ]]; then
    test_pass
else
    test_fail "Node .test.mjs suites differ between run-all-tests.sh and run-node-tests.mjs"
fi

test_case "every standalone Python test suite and fixture test module is executed by a CI wrapper"
py_reach_out="$TEST_TMP_DIR/py-reachability.out"
if PYTHONDONTWRITEBYTECODE=1 python3 -I -S -B - "$PROJECT_ROOT" "$RUNNER" "$TEST_TMP_DIR" "${BASH:-bash}" > "$py_reach_out" 2>&1 <<'PY'
from __future__ import annotations
import ast
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
test_tmp_dir = Path(sys.argv[3])
bash_bin = sys.argv[4]
real_root = os.path.realpath(root)
tests_dir = root / "tests"
manifest = tests_dir / "python-suites.tsv"
ci_changed = root / "scripts/ci-changed.sh"

# Collect every CI-reachable suite from the real runner across CI categories.
reachable_suites: set[str] = set()
for cat in ("smoke", "unit", "integration"):
    out = subprocess.check_output([bash_bin, str(runner), f"--{cat}", "--list"], text=False).decode("utf-8")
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

ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=.*")
SHELL_PREFIX_KEYWORDS = {"if", "elif", "then", "do", "else", "exec", "!", "time"}

def _unquote_declare_delim(line: str, pos: int) -> tuple[str, int] | None:
    """Parse a heredoc delimiter already canonicalized by Bash `declare -f` (bare/single-quoted)."""
    n = len(line)
    i = pos + 2
    if i < n and line[i] == "-":
        i += 1
    while i < n and line[i] in (" ", "\t"):
        i += 1
    if i >= n:
        return None
    start = i
    out = []
    in_s = False
    esc = False
    while i < n:
        ch = line[i]
        if esc:
            out.append(ch)
            esc = False
            i += 1
            continue
        if ch == "\\" and not in_s:
            esc = True
            i += 1
            continue
        if ch == "'":
            in_s = not in_s
            i += 1
            continue
        if not in_s and ch in " \t;|&()<>":
            break
        out.append(ch)
        i += 1
    if i == start or in_s or esc:
        return None
    return ("".join(out), i)

def _split_canonical_commands(line: str) -> list[list[str]]:
    """Split a `declare -f` command line into simple command word lists, dropping redirections."""
    commands: list[list[str]] = []
    cmd: list[str] = []
    word: list[str] = []
    have_word = False
    word_was_quoted = False
    skip_redir_target = False
    in_s = False
    in_d = False
    esc = False
    i = 0
    n = len(line)

    def flush(for_redir: bool = False) -> None:
        nonlocal word, have_word, word_was_quoted, skip_redir_target
        if not have_word:
            return
        tok = "".join(word)
        word = []
        have_word = False
        was_q = word_was_quoted
        word_was_quoted = False
        if skip_redir_target:
            skip_redir_target = False
            return
        if for_redir and not was_q and tok.isascii() and tok.isdigit():
            return
        cmd.append(tok)

    while i < n:
        ch = line[i]
        if esc:
            word.append(ch)
            have_word = True
            word_was_quoted = True
            esc = False
            i += 1
            continue
        if ch == "\\" and not in_s:
            esc = True
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if ch == "'" and not in_d:
            in_s = not in_s
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if ch == '"' and not in_s:
            in_d = not in_d
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if not in_s and not in_d:
            if ch in (" ", "\t"):
                flush()
                i += 1
                continue
            if ch == "&" and i + 1 < n and line[i + 1] == ">":
                flush()
                i += 3 if line[i:i + 3] == "&>>" else 2
                skip_redir_target = True
                continue
            if ch in ("<", ">"):
                flush(for_redir=True)
                if line[i:i + 3] in ("<<<", "<<-"):
                    i += 3
                elif line[i:i + 2] in ("<<", ">>", "<&", ">&", "<>", ">|"):
                    i += 2
                else:
                    i += 1
                skip_redir_target = True
                continue
            if ch in (";", "|", "&", "(", ")"):
                flush()
                skip_redir_target = False
                if cmd:
                    commands.append(cmd)
                    cmd = []
                i += 1
                continue
        word.append(ch)
        have_word = True
        i += 1
    flush()
    if cmd:
        commands.append(cmd)
    return commands

def extract_python_script_args(sh_path: Path) -> list[str]:
    """Use real Bash (`-n` + `declare -f`) to normalize a wrapper without executing it, then extract python3 script args."""
    syntax = subprocess.run([bash_bin, "--norc", "--noprofile", "-n", str(sh_path)], capture_output=True, text=True, check=False)
    if syntax.returncode != 0:
        raise RuntimeError(f"bash -n failed on {sh_path}: {syntax.stderr.strip()}")
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=str(test_tmp_dir), prefix="octo-decl.", suffix=".sh", delete=True) as tf:
        tf.write("_octo_reach_wrap_fn() {\n")
        tf.write(sh_path.read_text(encoding="utf-8", errors="replace"))
        tf.write("\n}\n")
        tf.flush()
        decl = subprocess.run(
            [bash_bin, "--norc", "--noprofile", "-c", 'source "$1" && declare -f _octo_reach_wrap_fn', "_", tf.name],
            capture_output=True, text=False, check=False,
        )
    if decl.returncode != 0:
        raise RuntimeError(f"declare -f failed on {sh_path}: {decl.stderr.decode('utf-8', errors='replace').strip()}")
    lines = decl.stdout.decode("utf-8", errors="replace").split("\n")
    # Strip the `_octo_reach_wrap_fn ()`, `{`, and closing `}` wrapper lines.
    if len(lines) >= 3 and lines[0].startswith("_octo_reach_wrap_fn") and lines[1].strip() == "{":
        lines = lines[2:]
        while lines and not lines[-1].strip():
            lines.pop()
        if lines and lines[-1].strip() == "}":
            lines.pop()

    pending_delims: list[str] = []
    in_s = False
    in_d = False
    cur_parts: list[str] = []
    script_args: list[str] = []
    for raw_line in lines:
        if pending_delims and not in_s and not in_d:
            if raw_line == pending_delims[0]:
                pending_delims.pop(0)
            continue
        # Scan canonicalized line for quotes, arithmetic depth, and << heredoc openers.
        esc = False
        arith_depth = 0
        i = 0
        n = len(raw_line)
        while i < n:
            ch = raw_line[i]
            if esc:
                esc = False
                i += 1
                continue
            if ch == "\\" and not in_s:
                esc = True
                i += 1
                continue
            if ch == "'" and not in_d:
                in_s = not in_s
                i += 1
                continue
            if ch == '"' and not in_s:
                in_d = not in_d
                i += 1
                continue
            if not in_s and not in_d:
                if raw_line[i:i + 2] == "((":
                    arith_depth += 1
                    i += 2
                    continue
                if raw_line[i:i + 2] == "))" and arith_depth > 0:
                    arith_depth -= 1
                    i += 2
                    continue
                if arith_depth == 0 and ch == "<":
                    if raw_line[i:i + 3] == "<<<":
                        i += 3
                        continue
                    if raw_line[i:i + 2] == "<<":
                        parsed = _unquote_declare_delim(raw_line, i)
                        if parsed is not None:
                            delim, end_pos = parsed
                            pending_delims.append(delim)
                            i = end_pos
                            continue
            i += 1
        if in_s or in_d:
            cur_parts.append(raw_line + "\n")
            continue
        if cur_parts:
            cur_parts.append(raw_line)
            logical_line = "".join(cur_parts)
            cur_parts = []
        else:
            logical_line = raw_line
        if "python" not in logical_line:
            continue
        for cmd in _split_canonical_commands(logical_line):
            idx = 0
            while idx < len(cmd):
                tok = cmd[idx]
                if tok in SHELL_PREFIX_KEYWORDS or ENV_ASSIGN_RE.match(tok):
                    idx += 1
                    continue
                if tok == "command":
                    idx += 1
                    query_only = False
                    while idx < len(cmd) and cmd[idx].startswith("-") and cmd[idx] != "-":
                        opt = cmd[idx]
                        idx += 1
                        if opt == "--":
                            break
                        if "v" in opt[1:] or "V" in opt[1:]:
                            query_only = True
                    if query_only:
                        idx = len(cmd)
                        break
                    continue
                if tok == "env":
                    idx += 1
                    while idx < len(cmd) and (cmd[idx].startswith("-") or ENV_ASSIGN_RE.match(cmd[idx])):
                        idx += 2 if cmd[idx] in ("-u", "-C") else 1
                    continue
                break
            if idx >= len(cmd):
                continue
            if Path(cmd[idx]).name not in ("python3", "python"):
                continue
            idx += 1
            while idx < len(cmd) and cmd[idx].startswith("-") and cmd[idx] != "-":
                flag = cmd[idx]
                if flag == "--":
                    idx += 1
                    break
                if flag in ("--help", "--help-env", "--help-xoptions", "--help-all", "--version"):
                    idx = len(cmd)
                    break
                if flag == "--check-hash-based-pycs":
                    idx += 2
                    continue
                if flag.startswith("--check-hash-based-pycs="):
                    idx += 1
                    continue
                if flag.startswith("--"):
                    idx = len(cmd)
                    break
                # Walk short flags sequentially (matching CPython getopt):
                #   h/?/V/c/m -> non-executing or non-script launch
                #   W/X       -> consumes remainder of token as value, or next arg if last char
                non_script = False
                consumed_next = False
                short = flag[1:]
                for pos, ch in enumerate(short):
                    if ch in ("h", "?", "V", "c", "m"):
                        non_script = True
                        break
                    if ch in ("W", "X"):
                        if pos == len(short) - 1:
                            consumed_next = True
                        break
                if non_script:
                    idx = len(cmd)
                    break
                idx += 2 if consumed_next else 1
            if idx < len(cmd) and cmd[idx] != "-":
                script_args.append(cmd[idx])
    return script_args

def wrapper_launches_py(sh_path: Path, script_args: list[str], py_rel: str) -> bool:
    mod_path = root / py_rel
    same_dir = sh_path.parent == mod_path.parent
    for arg in script_args:
        if arg == py_rel or arg.endswith("/" + py_rel):
            return True
        if same_dir and re.fullmatch(
            rf"(?:\$\{{?(?:SCRIPT_DIR|SUITE_DIR)\}}?)/{re.escape(mod_path.name)}", arg
        ):
            return True
    return False

ENROLL_PROBE_SCRIPT = r"""
import importlib.util, inspect, json, sys, unittest
from pathlib import Path

mod_path = Path(sys.argv[1]).resolve()
script_dir = str(mod_path.parent)
if script_dir not in sys.path:
    sys.path.insert(0, script_dir)
spec = importlib.util.spec_from_file_location("_octo_reach_probe", mod_path)
if spec is None or spec.loader is None:
    sys.exit(2)
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)
loader = unittest.TestLoader()
suite = loader.loadTestsFromModule(mod)
if loader.errors:
    sys.stderr.write("\n".join(loader.errors) + "\n")
    sys.exit(3)

def iter_cases(node):
    if isinstance(node, unittest.TestSuite):
        for item in node:
            yield from iter_cases(item)
    else:
        yield node

method_files = set()
mro_files = set()
case_count = 0
for tc in iter_cases(suite):
    if tc.__class__.__name__ == "_FailedTest":
        sys.stderr.write(f"loader produced _FailedTest for {mod_path}\n")
        sys.exit(4)
    case_count += 1
    cls = type(tc)
    for base in cls.__mro__:
        if issubclass(base, unittest.TestCase) and base is not unittest.TestCase:
            try:
                sf = inspect.getsourcefile(base)
            except (TypeError, OSError):
                sf = None
            if sf:
                mro_files.add(str(Path(sf).resolve()))
    meth = getattr(cls, getattr(tc, "_testMethodName", ""), None)
    if meth is not None:
        try:
            sf = inspect.getsourcefile(inspect.unwrap(meth))
        except (TypeError, ValueError, OSError):
            sf = None
        if sf:
            method_files.add(str(Path(sf).resolve()))

print("__OCTO_ENROLL__=" + json.dumps({
    "case_count": case_count,
    "method_files": sorted(method_files),
    "mro_files": sorted(mro_files),
}))
"""

def probe_unittest_enrollment(mod_path: Path) -> tuple[bool, int, set[Path], set[Path], str]:
    try:
        proc = subprocess.run(
            [sys.executable, "-I", "-S", "-B", "-c", ENROLL_PROBE_SCRIPT, str(mod_path)],
            capture_output=True, text=True, check=False, timeout=60,
        )
    except subprocess.TimeoutExpired:
        return (False, 0, set(), set(), "timed out loading module")
    if proc.returncode != 0:
        return (False, 0, set(), set(), proc.stderr.strip() or f"exit {proc.returncode}")
    marker_lines = [line for line in proc.stdout.split("\n") if line.startswith("__OCTO_ENROLL__=")]
    if len(marker_lines) != 1:
        return (False, 0, set(), set(), "module exited without producing unittest enrollment sentinel")
    data = json.loads(marker_lines[0].split("=", 1)[1])
    return (
        True,
        int(data["case_count"]),
        {Path(p).resolve() for p in data["method_files"]},
        {Path(p).resolve() for p in data["mro_files"]},
        "",
    )

# Discover every Python file under tests/ (excluding benchmark/helpers/live) that
# defines unittest test cases, test_* functions, load_tests shims, or test names.
discovered: dict[str, dict[str, bool]] = {}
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
        discovered[rel] = {"has_tc": has_tc, "has_test_fn": has_test_fn, "has_load_tests": has_load_tests}

assert len(discovered) >= 10, f"expected >= 10 Python/fixture test modules, found {len(discovered)}"
assert manifest.is_file() and not manifest.is_symlink(), f"missing manifest: {manifest}"

seen: dict[str, tuple[str, str]] = {}
duplicates: list[str] = []
unowned: list[str] = []
unlaunched: list[str] = []
uncovered_scope: list[str] = []

raw_bytes = manifest.read_bytes()
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")

def _valid_repo_path(field: str) -> bool:
    return (
        field.startswith("tests/")
        and not field.startswith("/")
        and "\x00" not in field
        and os.path.normpath(field) == field
        and not any(part in ("", ".", "..") for part in field.split("/"))
        and not has_symlink_component(field)
    )

for lineno, line in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
    if "\r" in line:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if not line or line.startswith("#"):
        continue
    parts = line.split("\t")
    if len(parts) != 3 or any(not p for p in parts):
        malformed.append(f"line {lineno}: {line!r}")
        continue
    py_rel, owner_rel, mode = parts
    if any(p != p.strip() for p in parts):
        malformed.append(f"line {lineno}: untrimmed whitespace {line!r}")
        continue
    if not _valid_repo_path(py_rel) or not _valid_repo_path(owner_rel):
        malformed.append(f"line {lineno}: invalid path {line!r}")
        continue
    if mode != "direct":
        if not (mode.startswith(("via:", "shim:")) and _valid_repo_path(mode.split(":", 1)[1])):
            malformed.append(f"line {lineno}: invalid mode {mode!r}")
            continue
    if py_rel in seen:
        duplicates.append(py_rel)
    seen[py_rel] = (owner_rel, mode)
    if owner_rel not in reachable_suites:
        unowned.append(f"{py_rel} -> {owner_rel}")

# Verify every `direct` wrapper actually launches its registered Python module via real Bash `declare -f`.
wrapper_args_cache: dict[str, list[str]] = {}
direct_verified: dict[str, str] = {}
for py_rel, (owner_rel, mode) in sorted(seen.items()):
    if mode != "direct" or owner_rel not in reachable_suites or py_rel not in discovered:
        continue
    if owner_rel not in wrapper_args_cache:
        wrapper_args_cache[owner_rel] = extract_python_script_args(root / owner_rel)
    if wrapper_launches_py(root / owner_rel, wrapper_args_cache[owner_rel], py_rel):
        direct_verified[py_rel] = owner_rel
    else:
        unlaunched.append(f"{owner_rel} does not launch {py_rel}")

# Verify `via:<entry_py>` modules are genuinely enrolled by their directly launched <entry_py>,
# and `shim:<entry_py>` modules only delegate to their directly launched <entry_py>.
enroll_cache: dict[str, tuple[bool, int, set[Path], set[Path], str]] = {}
for py_rel, (owner_rel, mode) in sorted(seen.items()):
    if mode == "direct" or owner_rel not in reachable_suites or py_rel not in discovered:
        continue
    kind, entry_rel = mode.split(":", 1)
    if entry_rel not in direct_verified or direct_verified[entry_rel] != owner_rel:
        unlaunched.append(f"{py_rel} ({mode}) requires direct entry {entry_rel} under {owner_rel}")
        continue
    if kind == "via":
        if entry_rel not in enroll_cache:
            enroll_cache[entry_rel] = probe_unittest_enrollment(root / entry_rel)
        ok, _cnt, m_files, b_files, err_msg = enroll_cache[entry_rel]
        resolved_py = (root / py_rel).resolve()
        info = discovered[py_rel]
        enrolled = ok and (
            (resolved_py in m_files) if info["has_test_fn"] else (resolved_py in (m_files | b_files))
        )
        if not enrolled:
            unlaunched.append(f"{entry_rel} does not enroll {py_rel} ({err_msg or 'not enrolled'})")
    elif kind == "shim":
        ok, cnt, m_files, _b_files, err_msg = probe_unittest_enrollment(root / py_rel)
        if not ok or cnt == 0 or not m_files:
            unlaunched.append(f"shim {py_rel} failed to enroll tests ({err_msg or '0 cases'})")
            continue
        allowed_targets = {(root / entry_rel).resolve()} | {
            (root / p).resolve() for p, (_o, m) in seen.items() if m == f"via:{entry_rel}"
        }
        if not m_files.issubset(allowed_targets):
            unlaunched.append(f"shim {py_rel} enrolls modules outside {entry_rel}")

# Verify editing any registered Python module selects either Mode: full or its owner CI suite.
for py_rel, (owner_rel, _mode) in sorted(seen.items()):
    if owner_rel not in reachable_suites or py_rel not in discovered:
        continue
    cmd = [bash_bin, str(ci_changed), "--list", "--skip-smoke", "--changed", py_rel]
    if owner_rel.startswith("tests/unit/"):
        cmd.insert(3, "--unit-only")
    proc = subprocess.run(cmd, capture_output=True, text=False, check=False)
    out_lines = proc.stdout.decode("utf-8", errors="replace").split("\n")
    if proc.returncode != 0 or ("Mode: full" not in out_lines and f"  - {owner_rel}" not in out_lines):
        uncovered_scope.append(f"{py_rel} -> {owner_rel}")

missing = sorted(set(discovered) - set(seen))
stale = sorted(set(seen) - set(discovered))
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
if unlaunched:
    errors.append(f"unlaunched={unlaunched[:5]}")
if uncovered_scope:
    errors.append(f"uncovered_by_ci_changed={uncovered_scope[:5]}")
assert not errors, "python-suites.tsv: " + "; ".join(errors)

# Self-checks: verify wrapper_launches_py catches missing launches and non-executing forms
# independently of exact interpreter flags in the real wrapper.
ft_orig = root / "tests/unit/test-feature-tasks.sh"
assert wrapper_launches_py(ft_orig, extract_python_script_args(ft_orig), "tests/unit/feature-tasks-cases.py"), (
    "real test-feature-tasks.sh did not match feature-tasks-cases.py"
)
with tempfile.TemporaryDirectory(prefix="octo-reach-mut.", dir=str(test_tmp_dir)) as mdir:
    # Disposable negative fixture: runnable Bash wrapper without launching feature-tasks-cases.py.
    no_launch = Path(mdir) / "test-feature-tasks.sh"
    no_launch.write_text(
        '#!/usr/bin/env bash\n'
        'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"\n'
        'if true; then test_pass; else test_fail "no-op"; fi\n'
        'python3 --help "$SCRIPT_DIR/feature-tasks-cases.py"\n'
        'python3 -V "$SCRIPT_DIR/feature-tasks-cases.py"\n'
        'python3 -Bh "$SCRIPT_DIR/feature-tasks-cases.py"\n',
        encoding="utf-8",
    )
    assert not wrapper_launches_py(ft_orig, extract_python_script_args(no_launch), "tests/unit/feature-tasks-cases.py"), (
        "missing or help/version-only feature-tasks-cases.py launch was not caught"
    )
    # Confirm comments, multiline quotes, heredocs (<<"A\q", unquoted EO\ continuation), command -v,
    # command prefix, and interpreter flags (-B, -Xfaulthandler) behave like real Bash/Python.
    probe_sh = Path(mdir) / "probe.sh"
    probe_sh.write_text(
        '# python3 tests/unit/dead.py\n'
        "msg='line 1\npython3 tests/unit/dead.py'\n"
        ': <<"A\\q"\npython3 tests/unit/dead.py\nA\\q\n'
        ': <<EOF\npython3 tests/unit/dead.py\nEO\\\nF\n'
        'command -v python3 tests/unit/dead.py\n'
        'python3 --version tests/unit/dead.py\n'
        'command python3 -BXfaulthandler -BW ignore -- tests/unit/live.py\n',
        encoding="utf-8",
    )
    probe_args = extract_python_script_args(probe_sh)
    assert not wrapper_launches_py(root / "tests/unit/wrapper.sh", probe_args, "tests/unit/dead.py"), probe_args
    assert wrapper_launches_py(root / "tests/unit/wrapper.sh", probe_args, "tests/unit/live.py"), probe_args
PY
then
    test_pass
else
    test_fail "$(cat "$py_reach_out")"
fi

test_case "tests/shard-weights.tsv has no missing, duplicate, malformed, or stale unit suites"
weights_out="$TEST_TMP_DIR/shard-weights.out"
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" "${BASH:-bash}" > "$weights_out" 2>&1 <<'PY'
from __future__ import annotations
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
bash_bin = sys.argv[3]
weights_path = root / "tests/shard-weights.tsv"

out = subprocess.check_output([bash_bin, str(runner), "--unit", "--list"], text=False).decode("utf-8")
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
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" "${BASH:-bash}" > "$scope_out" 2>&1 <<'PY'
from __future__ import annotations
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
bash_bin = sys.argv[3]
real_root = os.path.realpath(root)
manifest = root / "tests/changed-scope.tsv"
seen_patterns = set()
duplicates = []
malformed = []
row_duplicates = []
stale = []
pending_globs: list[tuple[int, str, str]] = []
self_patterns: list[tuple[int, str]] = []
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

def match_self_candidates(patterns: list[str], candidates: list[str]) -> dict[int, list[str]]:
    """Match candidate repo paths using scripts/ci-changed.sh's exact Bash `[[ $path == $pattern ]]` predicate."""
    if not patterns or not candidates:
        return {}
    cand_payload = b"\0".join(c.encode("utf-8") for c in candidates) + b"\0"
    raw = subprocess.check_output(
        [
            bash_bin, "-c",
            'cands=(); while IFS= read -r -d "" c; do cands+=("$c"); done; '
            'idx=0; for pat in "$@"; do '
            'for c in "${cands[@]}"; do if [[ "$c" == $pat ]]; then printf "%d\\t%s\\0" "$idx" "$c"; fi; done; '
            'idx=$((idx + 1)); done',
            "_", *patterns,
        ],
        input=cand_payload, text=False,
    )
    matched: dict[int, list[str]] = {}
    for rec in raw.split(b"\0"):
        if not rec:
            continue
        idx_b, path_b = rec.split(b"\t", 1)
        matched.setdefault(int(idx_b), []).append(path_b.decode("utf-8"))
    return matched

assert split_suite_policy("tests/unit/a.sh tests/unit/b.sh") == ["tests/unit/a.sh", "tests/unit/b.sh"]
assert split_suite_policy("tests/unit/a.sh\u00a0tests/unit/b.sh") == ["tests/unit/a.sh\u00a0tests/unit/b.sh"]
assert is_plan_safe_suite_path("tests/unit/fixtures/validate-ok.sh")
assert not is_plan_safe_suite_path("tests/unit/fixtures/validate-\tbad.sh")
assert is_valid_self_pattern("tests/unit/test-*.sh")
assert is_valid_self_pattern("tests/unit/*.test.mjs")
assert not is_valid_self_pattern("tests/unit/*.py")
# Self-check: Bash `[[ == ]]` matches nested .test.mjs paths that compgen -G would miss.
probe_self = match_self_candidates(
    ["tests/unit/*.test.mjs"],
    ["tests/unit/test-host-manifests.test.mjs", "tests/unit/fixtures/child.test.mjs"],
)
assert probe_self.get(0) == ["tests/unit/test-host-manifests.test.mjs", "tests/unit/fixtures/child.test.mjs"], probe_self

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
        self_patterns.append((lineno, pattern))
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
        pending_globs.append((lineno, pattern, token))

def _validate_matched_suite(lineno: int, label: str, rel: str) -> None:
    if not is_plan_safe_suite_path(rel):
        malformed.append(f"line {lineno}: unsafe or non-canonical match {rel!r}")
        return
    cur = real_root
    for part in rel.split("/"):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            malformed.append(f"line {lineno}: symlink component in match {rel!r}")
            return
    if not os.path.isfile(os.path.join(real_root, rel)):
        malformed.append(f"line {lineno}: {label} matched non-file {rel!r}")
        return
    all_matched_suites.add(rel)

# Match @self patterns against all existing files under tests/ using scripts/ci-changed.sh's
# exact Bash `[[ $path == $pattern ]]` predicate (catching nested files like tests/unit/fixtures/x.test.mjs).
if self_patterns:
    repo_test_files = sorted(
        "tests/" + p.relative_to(root / "tests").as_posix()
        for p in (root / "tests").rglob("*")
        if p.is_file() or p.is_symlink()
    )
    self_matches = match_self_candidates([pat for _, pat in self_patterns], repo_test_files)
    for idx, (lineno, pat) in enumerate(self_patterns):
        for rel in self_matches.get(idx, []):
            _validate_matched_suite(lineno, f"@self {pat!r}", rel)

# Expand explicit suite globs with Bash `compgen -G` using NUL-delimited bytes so filenames
# with Unicode line separators (e.g. U+2028) are never split across records.
if pending_globs:
    token_input = ("\n".join(tok for _, _, tok in pending_globs) + "\n").encode("utf-8")
    expanded_raw = subprocess.check_output(
        [
            bash_bin, "-c",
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
    for idx, (lineno, pattern, token) in enumerate(pending_globs):
        matches = matches_by_idx.get(idx, [])
        if not matches:
            stale.append(f"{pattern} -> {token}")
            continue
        for rel in matches:
            _validate_matched_suite(lineno, f"glob {token!r}", rel)

# Verify every matched path is accepted by the real runner's --suite rules (rejects .py, non-unit .test.mjs, etc.).
if all_matched_suites:
    suite_args = [f"--suite={s}" for s in sorted(all_matched_suites)]
    check_run = subprocess.run([bash_bin, str(runner), "--list", *suite_args], capture_output=True, text=True, check=False)
    if check_run.returncode != 0:
        found_bad = False
        for s in sorted(all_matched_suites):
            one = subprocess.run([bash_bin, str(runner), "--list", f"--suite={s}"], capture_output=True, text=True, check=False)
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
if python3 -I -S - "$PROJECT_ROOT" "$RUNNER" "${BASH:-bash}" > "$symlink_out" 2>&1 <<'PY'
from __future__ import annotations
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
bash_bin = sys.argv[3]
manifest = root / "tests/symlink-sensitive.txt"

out = subprocess.check_output([bash_bin, str(runner), "--unit", "--list"], text=False).decode("utf-8")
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
