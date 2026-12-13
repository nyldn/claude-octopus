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
if PYTHONDONTWRITEBYTECODE=1 python3 -I -S -B - "$PROJECT_ROOT" "$RUNNER" "$TEST_TMP_DIR" > "$py_reach_out" 2>&1 <<'PY'
from __future__ import annotations
import ast
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
test_tmp_dir = Path(sys.argv[3])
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

ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=.*")
SHELL_PREFIX_KEYWORDS = {"if", "elif", "then", "do", "else", "exec", "!", "time"}
SHELL_WORD_BREAK = set(" \t;|&()<>")

def _parse_heredoc_delim(line: str, pos: int) -> tuple[str, bool, int] | None:
    """Parse a complete heredoc delimiter word after '<<' with Bash quote removal."""
    n = len(line)
    i = pos + 2
    strip_tabs = False
    if i < n and line[i] == "-":
        strip_tabs = True
        i += 1
    while i < n and line[i] in (" ", "\t"):
        i += 1
    if i >= n or line[i] == "#":
        return None
    start = i
    out = []
    in_s = False
    in_d = False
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
        if ch == "'" and not in_d:
            in_s = not in_s
            i += 1
            continue
        if ch == '"' and not in_s:
            in_d = not in_d
            i += 1
            continue
        if not in_s and not in_d and ch in SHELL_WORD_BREAK:
            break
        out.append(ch)
        i += 1
    if i == start or in_s or in_d or esc:
        return None
    return ("".join(out), strip_tabs, i)

def _scan_heredoc_openers(logical_line: str) -> list[tuple[str, bool]]:
    """Scan a complete logical line (continuations and comments removed) for << heredoc openers."""
    openers: list[tuple[str, bool]] = []
    in_single = False
    in_double = False
    escaped = False
    i = 0
    n = len(logical_line)
    while i < n:
        ch = logical_line[i]
        if escaped:
            escaped = False
            i += 1
            continue
        if ch == "\\" and not in_single:
            escaped = True
            i += 1
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
            i += 1
            continue
        if ch == '"' and not in_single:
            in_double = not in_double
            i += 1
            continue
        if ch == "<" and not in_single and not in_double:
            if logical_line[i:i + 3] == "<<<":
                i += 3
                continue
            if logical_line[i:i + 2] == "<<":
                parsed = _parse_heredoc_delim(logical_line, i)
                if parsed is not None:
                    delim, strip_tabs, end_pos = parsed
                    openers.append((delim, strip_tabs))
                    i = end_pos
                    continue
        i += 1
    return openers

def strip_heredocs_and_comments(text: str) -> list[str]:
    """Remove heredoc bodies and unquoted '#' comments; return logical command lines."""
    logical_lines = []
    pending: list[tuple[str, bool]] = []
    in_single = False
    in_double = False
    cur: list[str] = []
    carry_word_end = True
    continued = False
    for raw_line in text.splitlines():
        if pending and not in_single and not in_double and not continued:
            delim, strip_tabs = pending[0]
            candidate = raw_line.lstrip("\t") if strip_tabs else raw_line
            if candidate == delim:
                pending.pop(0)
            continue
        buf = []
        escaped = False
        prev_before_bs = carry_word_end
        prev_ended_word = carry_word_end if continued else (not (in_single or in_double))
        continued = False
        i = 0
        n = len(raw_line)
        while i < n:
            ch = raw_line[i]
            if escaped:
                buf.append(ch)
                escaped = False
                prev_ended_word = False
                i += 1
                continue
            if ch == "\\" and not in_single:
                prev_before_bs = prev_ended_word
                buf.append(ch)
                escaped = True
                prev_ended_word = False
                i += 1
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                buf.append(ch)
                prev_ended_word = False
                i += 1
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                buf.append(ch)
                prev_ended_word = False
                i += 1
                continue
            if ch == "#" and not in_single and not in_double:
                if prev_ended_word:
                    break
            buf.append(ch)
            if not in_single and not in_double and ch in " \t;|&()<>":
                prev_ended_word = True
            else:
                prev_ended_word = False
            i += 1
        line_str = "".join(buf)
        if escaped:
            # Active backslash-newline outside single quotes: remove both and preserve pre-backslash word boundary.
            cur.append(line_str[:-1])
            carry_word_end = prev_before_bs
            continued = True
        elif in_single or in_double:
            cur.append(line_str + "\n")
            carry_word_end = False
        else:
            cur.append(line_str)
            logical_line = "".join(cur)
            pending.extend(_scan_heredoc_openers(logical_line))
            logical_lines.append(logical_line)
            cur = []
            carry_word_end = True
    if cur:
        logical_lines.append("".join(cur))
    return logical_lines

def _split_shell_commands(line: str) -> list[list[str]]:
    """Split a shell line into simple command word lists, stripping unquoted redirections."""
    commands = []
    cmd = []
    word = []
    have_word = False
    word_was_quoted = False
    skip_redir_target = False
    in_single = False
    in_double = False
    escaped = False
    i = 0
    n = len(line)

    def flush_word(for_redir: bool = False) -> None:
        nonlocal word, have_word, word_was_quoted, skip_redir_target
        if not have_word:
            return
        token = "".join(word)
        word = []
        have_word = False
        was_quoted = word_was_quoted
        word_was_quoted = False
        if skip_redir_target:
            skip_redir_target = False
            return
        # Drop an unquoted numeric file descriptor immediately preceding < or >.
        if for_redir and not was_quoted and token.isascii() and token.isdigit():
            return
        cmd.append(token)

    while i < n:
        ch = line[i]
        if escaped:
            word.append(ch)
            have_word = True
            word_was_quoted = True
            escaped = False
            i += 1
            continue
        if ch == "\\" and not in_single:
            escaped = True
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if ch == '"' and not in_single:
            in_double = not in_double
            have_word = True
            word_was_quoted = True
            i += 1
            continue
        if not in_single and not in_double:
            if ch in (" ", "\t"):
                flush_word()
                i += 1
                continue
            if ch == "&" and i + 1 < n and line[i + 1] == ">":
                flush_word()
                i += 3 if line[i:i + 3] == "&>>" else 2
                skip_redir_target = True
                continue
            if ch in ("<", ">"):
                flush_word(for_redir=True)
                if line[i:i + 3] in ("<<<", "<<-"):
                    i += 3
                elif line[i:i + 2] in ("<<", ">>", "<&", ">&", "<>", ">|"):
                    i += 2
                else:
                    i += 1
                skip_redir_target = True
                continue
            if ch in (";", "|", "&", "(", ")"):
                flush_word()
                skip_redir_target = False
                if cmd:
                    commands.append(cmd)
                    cmd = []
                i += 1
                continue
        word.append(ch)
        have_word = True
        i += 1
    flush_word()
    if cmd:
        commands.append(cmd)
    return commands

def _set_modifies_positional(args: list[str]) -> bool:
    """Return True if arguments to Bash builtin `set` assign positional parameters."""
    i = 0
    while i < len(args):
        arg = args[i]
        if arg in ("--", "-"):
            return True
        if arg in ("-o", "+o"):
            i += 2
            continue
        if (arg.startswith("-") or arg.startswith("+")) and len(arg) > 1:
            if arg.endswith("o"):
                i += 2
            else:
                i += 1
            continue
        return True
    return False

def extract_python3_invocations(text: str) -> list[tuple[str, list[str]]]:
    """Parse shell command tokens (excluding quotes/heredocs/comments/redirs) and return (script, args)."""
    logical_lines = strip_heredocs_and_comments(text)
    invocations: list[tuple[str, list[str]]] = []
    pos_params_modified = False
    brace_depth = 0

    for line in logical_lines:
        for cmd in _split_shell_commands(line):
            idx = 0
            while idx < len(cmd):
                tok = cmd[idx]
                if tok == "{":
                    brace_depth += 1
                    idx += 1
                    continue
                if tok == "}":
                    brace_depth = max(0, brace_depth - 1)
                    idx += 1
                    continue
                if tok in SHELL_PREFIX_KEYWORDS or ENV_ASSIGN_RE.match(tok):
                    idx += 1
                    continue
                if tok == "env":
                    idx += 1
                    while idx < len(cmd) and (cmd[idx].startswith("-") or ENV_ASSIGN_RE.match(cmd[idx])):
                        if cmd[idx] in ("-u", "-C"):
                            idx += 2
                        else:
                            idx += 1
                    continue
                break
            if idx < len(cmd):
                if cmd[idx] == "set" and _set_modifies_positional(cmd[idx + 1:]):
                    pos_params_modified = True
                exe = Path(cmd[idx]).name
                if exe in ("python3", "python"):
                    pidx = idx + 1
                    while pidx < len(cmd) and cmd[pidx].startswith("-") and cmd[pidx] != "-":
                        flag = cmd[pidx]
                        if flag in ("-c", "-m") or flag.startswith(("-c", "-m")):
                            pidx = len(cmd)
                            break
                        if flag in ("-W", "-X"):
                            pidx += 2
                        else:
                            pidx += 1
                    if pidx < len(cmd) and cmd[pidx] != "-":
                        script_arg = cmd[pidx]
                        extra = cmd[pidx + 1:]
                        # run-all-tests.sh invokes shell suites with zero arguments, so an unmodified
                        # top-level "$@" expands to empty; keep "$@" if positional params were set or inside braces.
                        if not pos_params_modified and brace_depth == 0:
                            extra = [a for a in extra if a not in ("$@", "${@}")]
                        invocations.append((script_arg, extra))
            for tok in cmd[idx + 1:]:
                if tok == "{":
                    brace_depth += 1
                elif tok == "}":
                    brace_depth = max(0, brace_depth - 1)
    return invocations

def sh_py_invocations(sh_path: Path, invocations: list[tuple[str, list[str]]], mod_path: Path) -> list[list[str]]:
    rel_from_tests = mod_path.relative_to(tests_dir).as_posix()
    same_dir = sh_path.parent == mod_path.parent
    matched: list[list[str]] = []
    for arg, extra_args in invocations:
        if arg == f"tests/{rel_from_tests}" or arg.endswith(f"/tests/{rel_from_tests}"):
            matched.append(extra_args)
            continue
        if same_dir and re.fullmatch(
            rf"(?:\$\{{?(?:SCRIPT_DIR|SUITE_DIR)\}}?)/{re.escape(mod_path.name)}", arg
        ):
            matched.append(extra_args)
    return matched

def sh_invokes_py(sh_path: Path, invocations: list[tuple[str, list[str]]], mod_path: Path) -> bool:
    return bool(sh_py_invocations(sh_path, invocations, mod_path))

def _has_top_level_cli_side_effect(tree: ast.AST) -> bool:
    """Detect top-level sys.argv reads or unguarded unittest.main() calls."""
    for stmt in getattr(tree, "body", []):
        if isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.If)):
            continue
        for node in ast.walk(stmt):
            if isinstance(node, ast.Attribute) and node.attr == "argv":
                return True
            if isinstance(node, ast.Call):
                fn = node.func
                if isinstance(fn, ast.Attribute) and fn.attr == "main":
                    return True
    return False

ENROLL_PROBE_SCRIPT = r"""
import contextlib, importlib.util, inspect, io, json, sys, unittest
from pathlib import Path

mod_path = Path(sys.argv[1]).resolve()
extra_args = json.loads(sys.argv[2])
script_dir = str(mod_path.parent)
if script_dir not in sys.path:
    sys.path.insert(0, script_dir)
spec = importlib.util.spec_from_file_location("_octo_reach_probe", mod_path)
if spec is None or spec.loader is None:
    sys.exit(2)
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)

# Preserve real module names on imported classes while matching CLI __main__ names
# for classes defined in mod (without executing mod's __main__ block).
rebound_classes = []
mod.__name__ = "__main__"
for obj in list(vars(mod).values()):
    if isinstance(obj, type) and getattr(obj, "__module__", None) == "_octo_reach_probe":
        obj.__module__ = "__main__"
        rebound_classes.append(obj)

state = {"in_create": False}

class DryProgram(unittest.TestProgram):
    def createTests(self, *args, **kwargs):
        state["in_create"] = True
        return super().createTests(*args, **kwargs)
    def runTests(self):
        pass

captured = io.StringIO()
help_exit = False
prog = None
with contextlib.redirect_stdout(captured), contextlib.redirect_stderr(captured):
    try:
        prog = DryProgram(module=mod, argv=[str(mod_path), *extra_args], exit=False)
    except SystemExit as exc:
        if not state["in_create"] and exc.code in (0, None):
            help_exit = True
        else:
            if captured.getvalue():
                sys.stderr.write(captured.getvalue())
            sys.exit(exc.code if isinstance(exc.code, int) and exc.code != 0 else 5)
    finally:
        mod.__name__ = "_octo_reach_probe"
        for obj in rebound_classes:
            obj.__module__ = "_octo_reach_probe"

if help_exit:
    print("__OCTO_ENROLL__=" + json.dumps({"case_count": 0, "method_files": [], "mro_files": []}))
    sys.exit(0)

loader = prog.testLoader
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
for tc in iter_cases(prog.test):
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
            if sf is None and getattr(base, "__module__", None) == "__main__":
                sf = str(mod_path)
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

def probe_unittest_enrollment(
    mod_path: Path,
    extra_args: list[str] | tuple[str, ...] = (),
) -> tuple[bool, int, set[Path], set[Path], str]:
    """Load mod_path via real unittest.TestProgram in an isolated subprocess without running tests."""
    args_list = list(extra_args)
    if mod_path.name == "test-feature-workflow.py" and args_list[:1] == ["--fixture-child"]:
        args_list = args_list[1:]
    try:
        proc = subprocess.run(
            [
                sys.executable, "-I", "-S", "-B", "-c", ENROLL_PROBE_SCRIPT,
                str(mod_path), json.dumps(args_list),
            ],
            capture_output=True, text=True, check=False, timeout=60,
        )
    except subprocess.TimeoutExpired:
        return (False, 0, set(), set(), "timed out loading module in enrollment probe")
    if proc.returncode != 0:
        return (False, 0, set(), set(), proc.stderr.strip() or f"exit {proc.returncode}")
    marker_lines = [line for line in proc.stdout.splitlines() if line.startswith("__OCTO_ENROLL__=")]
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

reachable_direct: dict[Path, set[tuple[str, ...]]] = {}
sh_sources = [
    (p, extract_python3_invocations(p.read_text(encoding="utf-8", errors="replace")))
    for p in sorted(reachable_suites)
    if p.suffix == ".sh"
]
for mod_path in py_modules:
    arg_sets: set[tuple[str, ...]] = set()
    for sh_path, invocations in sh_sources:
        for extra_args in sh_py_invocations(sh_path, invocations, mod_path):
            arg_sets.add(tuple(extra_args))
    if arg_sets:
        reachable_direct[mod_path] = arg_sets

enrolled_method_files: set[Path] = set()
enrolled_mro_files: set[Path] = set()
enrolled_direct_modules: set[Path] = set()
for mod_path in sorted(reachable_direct):
    if _has_top_level_cli_side_effect(py_modules[mod_path]["tree"]):
        enrolled_direct_modules.add(mod_path)
        continue
    mod_case_total = 0
    for extra_args in sorted(reachable_direct[mod_path]):
        ok, count, m_files, b_files, err_msg = probe_unittest_enrollment(mod_path, extra_args)
        assert ok, f"failed to load CI-launched Python suite tests/{py_modules[mod_path]['rel']}: {err_msg}"
        if count > 0:
            mod_case_total += count
            enrolled_method_files |= m_files
            enrolled_mro_files |= b_files
    if mod_case_total > 0:
        enrolled_direct_modules.add(mod_path)

reachable_resolved = {p.resolve() for p in enrolled_direct_modules} | enrolled_method_files | enrolled_mro_files

unreachable = []
for mod_path, info in sorted(py_modules.items()):
    resolved = mod_path.resolve()
    if mod_path in enrolled_direct_modules:
        continue
    if info["has_test_fn"]:
        if resolved in enrolled_method_files:
            continue
    elif info["has_tc"]:
        if resolved in enrolled_mro_files:
            continue
    elif info["has_load_tests"]:
        ok, count, m_files, _b_files, err_msg = probe_unittest_enrollment(mod_path)
        if not ok:
            unreachable.append(f"tests/{info['rel']} ({err_msg})")
            continue
        if count > 0 and m_files and m_files.issubset(reachable_resolved):
            continue
    unreachable.append("tests/" + info["rel"])

assert not unreachable, f"unreachable Python/fixture test module(s): {', '.join(unreachable)}"

# Negative and positive self-checks for shell launcher parsing and real unittest enrollment.
unwired_fixture = tests_dir / "fixtures/unwired/fixture.py"
assert not any(sh_invokes_py(p, invocations, unwired_fixture) for p, invocations in sh_sources), (
    "basename substring falsely marked tests/fixtures/unwired/fixture.py reachable"
)
dead_unit = tests_dir / "unit/dead_test.py"
fake_sh = """
# python3 "$SCRIPT_DIR/dead_test.py"
printf '%s\\n' 'example; python3 tests/unit/dead_test.py'
printf '%s\\n' note;#tag; python3 tests/unit/dead_test.py
printf '%s\\n' a \\
#b; python3 tests/unit/dead_test.py
msg='line 1
python3 tests/unit/dead_test.py
line 3'
cat <<'EOF'
python3 tests/unit/dead_test.py
EOF
: <<\\
EOF
python3 tests/unit/dead_test.py
EOF
: <<''
python3 tests/unit/dead_test.py

"""
assert not sh_invokes_py(tests_dir / "unit/wrapper.sh", extract_python3_invocations(fake_sh), dead_unit), (
    "comment, backslash-newline after space, quoted string, or heredoc body (including continued <<\\) falsely marked dead_test.py reachable"
)
for label, pos_sh in [
    ("here-string", 'read -r x <<< "$v"\ngrep foo <<< word\npython3 tests/unit/dead_test.py\n'),
    ("compound-heredoc-delim", ": <<'END'SUFFIX\nbody\nENDSUFFIX\npython3 tests/unit/dead_test.py\n"),
    ("hash-in-heredoc-delim", ": <<A#B\nbody\nA#B\npython3 tests/unit/dead_test.py\n"),
    ("escaped-semicolon-before-hash", "printf '%s\\n' note\\;#tag; python3 tests/unit/dead_test.py\n"),
    ("backslash-newline-joins-word", "printf '%s\\n' a\\\n#b; python3 tests/unit/dead_test.py\n"),
    ("adjacent-operators", "(:); python3 tests/unit/dead_test.py\n"),
    ("attached-redirection", "python3 tests/unit/dead_test.py>output\n"),
    ("fd-redirection-before-script", "python3 2>/dev/null tests/unit/dead_test.py 2>&1\n"),
]:
    assert sh_invokes_py(tests_dir / "unit/wrapper.sh", extract_python3_invocations(pos_sh), dead_unit), (
        f"{label} prevented detection of python3 invocation"
    )

# Unmodified top-level "$@" expands to empty; after `set --`, "$@" is preserved.
unmod_at = sh_py_invocations(
    tests_dir / "unit/wrapper.sh",
    extract_python3_invocations('set -euo pipefail\npython3 "$SCRIPT_DIR/dead_test.py" "$@"\n'),
    dead_unit,
)
assert unmod_at == [[]], unmod_at
mod_at = sh_py_invocations(
    tests_dir / "unit/wrapper.sh",
    extract_python3_invocations('set -euo pipefail\nset -- Parent.test_parent\npython3 "$SCRIPT_DIR/dead_test.py" "$@"\n'),
    dead_unit,
)
assert mod_at == [["$@"]], mod_at

with tempfile.TemporaryDirectory(prefix="octo-reach-probe.", dir=str(test_tmp_dir)) as probe_dir:
    pdir = Path(probe_dir)
    dead_mod = pdir / "dead_mod.py"
    dead_mod.write_text(
        "import unittest\n"
        "HELPER = 1\n"
        "class InheritedMixin:\n"
        "    def test_inherited(self): pass\n"
        "class DeadCase(unittest.TestCase):\n"
        "    def test_dead(self): pass\n",
        encoding="utf-8",
    )
    # 1. Dead-branch import and helper-only import must NOT enroll dead_mod's test methods.
    import_only = pdir / "import_only.py"
    import_only.write_text(
        "import unittest\n"
        "if False:\n"
        "    import dead_mod\n"
        "from dead_mod import HELPER\n"
        "class LiveCase(unittest.TestCase):\n"
        "    def test_live(self): self.assertEqual(HELPER, 1)\n",
        encoding="utf-8",
    )
    # Also verifies sibling module import works without manual sys.path edits.
    ok, count, m_files, _b_files, err_msg = probe_unittest_enrollment(import_only)
    assert ok and count == 1 and dead_mod.resolve() not in m_files, (ok, count, m_files, err_msg)

    # 2. A shim calling sys.exit(0) must be rejected (no sentinel emitted).
    exit_shim = pdir / "exit_shim.py"
    exit_shim.write_text("import sys\ndef load_tests(loader, tests, pattern): sys.exit(0)\n", encoding="utf-8")
    ok_exit, *_ = probe_unittest_enrollment(exit_shim)
    assert not ok_exit, "sys.exit(0) shim was falsely accepted"

    # 3. Real unittest.TestProgram semantics: whole-module load_tests, --help, selectors, -k __main__, -k NoSuchTest.
    append_shim = pdir / "append_shim.py"
    append_shim.write_text(
        "import unittest\n"
        "import dead_mod\n"
        "class ParentCase(dead_mod.InheritedMixin, unittest.TestCase):\n"
        "    def test_parent(self): pass\n"
        "def load_tests(loader, standard_tests, pattern):\n"
        "    standard_tests.addTests(loader.loadTestsFromModule(dead_mod))\n"
        "    return standard_tests\n",
        encoding="utf-8",
    )
    ok_app, count_app, m_app, _, err_app = probe_unittest_enrollment(append_shim)
    assert ok_app and count_app == 3 and dead_mod.resolve() in m_app, (ok_app, count_app, m_app, err_app)
    ok_help, count_help, m_help, _, err_help = probe_unittest_enrollment(append_shim, ["--help"])
    assert ok_help and count_help == 0 and not m_help, (ok_help, count_help, m_help, err_help)
    ok_sel, count_sel, m_sel, _, err_sel = probe_unittest_enrollment(append_shim, ["ParentCase.test_parent"])
    assert ok_sel and count_sel == 1 and dead_mod.resolve() not in m_sel and append_shim.resolve() in m_sel, (
        ok_sel, count_sel, m_sel, err_sel
    )
    ok_main, count_main, m_main, _, err_main = probe_unittest_enrollment(append_shim, ["-k", "__main__"])
    assert ok_main and count_main == 2 and dead_mod.resolve() in m_main and append_shim.resolve() in m_main, (
        ok_main, count_main, m_main, err_main
    )
    ok_zero, count_zero, m_zero, _, err_zero = probe_unittest_enrollment(append_shim, ["-k", "NoSuchTest"])
    assert ok_zero and count_zero == 0 and not m_zero, (ok_zero, count_zero, m_zero, err_zero)

    # 4. A decorated test method (e.g. @unittest.mock.patch) must unwrap back to its fixture file.
    decorated_mod = pdir / "decorated_mod.py"
    decorated_mod.write_text(
        "import unittest\n"
        "from unittest import mock\n"
        "class DecoratedCase(unittest.TestCase):\n"
        "    @mock.patch('os.getcwd', return_value='/tmp')\n"
        "    def test_decorated(self, _mock): pass\n",
        encoding="utf-8",
    )
    dec_wrapper = pdir / "dec_wrapper.py"
    dec_wrapper.write_text("from decorated_mod import DecoratedCase\n", encoding="utf-8")
    ok_dec, count_dec, m_dec, _, err_dec = probe_unittest_enrollment(dec_wrapper)
    assert ok_dec and count_dec == 1 and decorated_mod.resolve() in m_dec, (ok_dec, count_dec, m_dec, err_dec)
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
import re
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
raw_bytes = weights_path.read_bytes()
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")
for lineno, line in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
    if "\r" in line:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    if not line or line.startswith("#"):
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
pending_tokens = []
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

assert split_suite_policy("tests/unit/a.sh tests/unit/b.sh") == ["tests/unit/a.sh", "tests/unit/b.sh"]
assert split_suite_policy("tests/unit/a.sh\u00a0tests/unit/b.sh") == ["tests/unit/a.sh\u00a0tests/unit/b.sh"]
assert is_plan_safe_suite_path("tests/unit/fixtures/validate-ok.sh")
assert not is_plan_safe_suite_path("tests/unit/fixtures/validate-\tbad.sh")

raw_bytes = manifest.read_bytes()
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")

for lineno, raw in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
    if "\r" in raw:
        malformed.append(f"line {lineno}: CRLF line ending")
        continue
    line = raw
    if not line or line.startswith("#"):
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
        pending_tokens.append((lineno, pattern, token))

# Expand globs with Bash `compgen -G` (exact same single-pass expansion as scripts/ci-changed.sh).
if pending_tokens:
    token_input = "\n".join(tok for _, _, tok in pending_tokens) + "\n"
    expanded_raw = subprocess.check_output(
        [
            "bash", "-c",
            'cd "$1" && idx=0; while IFS= read -r tok; do '
            'while IFS= read -r m; do [[ -n "$m" ]] && printf "%d\\t%s\\n" "$idx" "$m"; done < <(compgen -G "$tok" | LC_ALL=C sort || true); '
            'idx=$((idx + 1)); done',
            "_", str(root),
        ],
        input=token_input, text=True,
    )
    matches_by_idx = {}
    for row in expanded_raw.splitlines():
        idx_s, match_path = row.split("\t", 1)
        matches_by_idx.setdefault(int(idx_s), []).append(match_path)
    for idx, (lineno, pattern, token) in enumerate(pending_tokens):
        matches = matches_by_idx.get(idx, [])
        if not matches:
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
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
runner = Path(sys.argv[2])
manifest = root / "tests/symlink-sensitive.txt"

out = subprocess.check_output(["bash", str(runner), "--unit", "--list"], text=True)
# The symlink-sensitive runner only accepts unit/test-*.sh suites.
discovered = {
    line[4:] for line in out.splitlines()
    if line.startswith("  - unit/test-") and line.endswith(".sh")
}

seen = set()
duplicates = []
malformed = []
raw_bytes = manifest.read_bytes()
if raw_bytes and not raw_bytes.endswith(b"\n"):
    malformed.append("manifest must end with a trailing newline")
for lineno, raw in enumerate(raw_bytes.decode("utf-8").split("\n"), 1):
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
