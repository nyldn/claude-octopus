#!/usr/bin/env bash

set -euo pipefail

SUITE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SUITE_DIR="${SUITE_FILE%/*}"

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    python3 -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, skip_s, tag, self_s = sys.argv[1:6]
root = int(root_s) if root_s.isdigit() else 0
skip_root = skip_s == "1"
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C5_SECTION_TAG={tag}".encode() if tag else b""


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and not skip_root and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and not skip_root and root != self_pid and not procs:
        # ps/proc unavailable: still target the known worker PID directly.
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        if skip_root and pid == root:
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

# Keep the framework counters in the supervisor. Each section starts a fresh
# Bash with its own fixtures and writes its results before its EXIT trap runs.
if [[ "${1:-}" != --section ]]; then
    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1
    TEST_TMP_DIR="$(mktemp -d "$temp_base/octopus-merged.XXXXXXXX")"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    section_pid=
    section_tag=
    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            kill -TERM "$target" 2>/dev/null || :
            _section_signal_tree term "$target" 0 "$tag" || :
            while [[ "$tries" -lt 40 ]]; do
                ps_rc=0
                stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
                if [[ "$ps_rc" -ne 0 ]]; then
                    if ! kill -0 "$target" 2>/dev/null; then
                        break
                    fi
                elif [[ -z "$stat" || "$stat" == Z* ]]; then
                    break
                fi
                sleep 0.02
                tries=$((tries + 1))
            done
        fi
        _section_signal_tree kill "${target:-0}" 0 "$tag" || :
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=
        section_tag=
    }

    cleanup_suite() {
        trap '' INT TERM HUP
        stop_section
        cleanup_test_environment
    }

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0
        local total passed failed skipped kind detail
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Stay in the caller's process group so SIGKILL to the caller stops workers.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=
        stop_section

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
            return
        fi

        {
            read -r total passed failed skipped
            TESTS_TOTAL=$((TESTS_TOTAL + total))
            TESTS_PASSED=$((TESTS_PASSED + passed))
            TESTS_FAILED=$((TESTS_FAILED + failed))
            TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
            while IFS= read -r -d '' kind && IFS= read -r -d '' detail; do
                case "$kind" in
                    failed) FAILED_TESTS+=("$detail") ;;
                    skipped) SKIPPED_TESTS+=("$detail") ;;
                esac
            done
        } < "$section/results"
    }

    trap cleanup_suite EXIT
    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section
        cleanup_test_environment
        trap - EXIT "$sig"
        kill -"$sig" $$
    }
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    test_suite "review_run() pipeline, REVIEW.md parsing, fleet fallback, severity output"
    run_section review-run
    run_section review-skip
    run_section review-empty-round1
    run_section review-dry-run
    run_section review-autonomy-tdd
    run_section review-history-integration

    test_summary
    exit
fi

_section_interrupt() {
    local sig="$1" sig_num=15
    trap '' INT TERM HUP
    case "$sig" in
        HUP) sig_num=1 ;;
        INT) sig_num=2 ;;
        TERM) sig_num=15 ;;
    esac
    _section_signal_tree kill "$$" 1 "${OCTO_C5_SECTION_TAG:-}" || :
    trap - EXIT INT TERM HUP
    kill -"$sig" "$$" 2>/dev/null || :
    exit $((128 + sig_num))
}
# INT is inert when launched in the background without job control; SIGINT
# teardown arrives via the supervisor's TERM signal.
trap '_section_interrupt INT' INT
trap '_section_interrupt TERM' TERM
trap '_section_interrupt HUP' HUP

SECTION_NAME="$2"
SECTION_DIR="$3"
shift 3
export HOME="$SECTION_DIR/home"
export TMPDIR="$SECTION_DIR/tmp"
export WORKSPACE_DIR="$SECTION_DIR/workspace"
export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
export PYTHONDONTWRITEBYTECODE=1
TEST_TMP_DIR="$SECTION_DIR/fixtures"
# shellcheck source=tests/helpers/test-framework.sh
source "$SUITE_DIR/../helpers/test-framework.sh"

case "$SECTION_NAME" in
review-run)
# Tests for review_run() pipeline, REVIEW.md parsing, fleet fallback, severity output


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"
# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
trap 'rm -f "$ALL_SRC"' EXIT
cat "$ORCHESTRATE" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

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

# ── parse_review_md fixture ───────────────────────────────────────────────────

TMPDIR_TEST=$(mktemp -d)
trap 'rm -f "$ALL_SRC"; rm -rf "$TMPDIR_TEST"' EXIT

TEST_REVIEW_MD="$TMPDIR_TEST/REVIEW.md"
cat > "$TEST_REVIEW_MD" <<'EOF'
# Code Review Guidelines

## Always check
- New API endpoints have corresponding integration tests
- Database migrations are backward-compatible

## Style
- Prefer early returns over nested conditionals

## Skip
- src/gen/
- *.lock
EOF

assert_contains "$(grep -A1 'Always check' "$TEST_REVIEW_MD")" \
  "integration tests" "parse_review_md: always_check section readable"

assert_contains "$(grep -A1 'Style' "$TEST_REVIEW_MD")" \
  "early returns" "parse_review_md: style section readable"

assert_contains "$(grep -A1 'Skip' "$TEST_REVIEW_MD")" \
  "src/gen" "parse_review_md: skip section readable"

# ── static checks for functions ───────────────────────────────────────────────

assert_contains "$(grep -c 'build_review_fleet' "$ALL_SRC" 2>/dev/null || echo 0)" \
  "[1-9]" "build_review_fleet: function exists"

assert_contains "$(grep -c 'review_run' "$ALL_SRC" 2>/dev/null || echo 0)" \
  "[1-9]" "review_run: function exists"

assert_contains "$(grep -c 'review_collect_diff' "$ALL_SRC" 2>/dev/null || echo 0)" \
  "[1-9]" "review_collect_diff: function exists"

assert_contains "$(grep 'normal\|nit\|pre.existing' "$ALL_SRC" 2>/dev/null | head -5)" \
  "normal|nit|pre.existing" "severity model: all three levels referenced"

assert_contains "$(grep 'code-review)' "$ALL_SRC" 2>/dev/null | head -3)" \
  "code-review" "dispatch: code-review command exists in main case"

assert_contains "$(grep -c 'post_inline_comments' "$ALL_SRC" 2>/dev/null || echo 0)" \
  "[1-9]" "post_inline_comments: function exists"

# ── command file checks ───────────────────────────────────────────────────────

REVIEW_CMD="$PROJECT_ROOT/commands/review.md"
assert_contains "$(cat "$REVIEW_CMD" 2>/dev/null)" \
  "REVIEW\.md" "review command: references REVIEW.md"
assert_contains "$(cat "$REVIEW_CMD" 2>/dev/null)" \
  "code-review|review_run" "review command: calls code-review or review_run backend"

# ── result-file path convention ───────────────────────────────────────────────
# spawn_agent writes ${RESULTS_DIR}/${agent_type}-${task_id}.md
# review_run must reference that same pattern, not ${task_id}.json

assert_contains "$(grep 'RESULTS_DIR.*agent_type.*task_id' "$ALL_SRC" 2>/dev/null | head -5)" \
  "RESULTS_DIR" "review_run: result_file uses RESULTS_DIR/agent_type-task_id pattern (no .json)"

assert_not_contains "$(grep -A5 'round1_files' "$ALL_SRC" 2>/dev/null | head -20)" \
  'task_id.*\.json"' "review_run: result_file not using old .json path pattern"

# ── fallback guards ───────────────────────────────────────────────────────────

assert_contains "$(grep -c 'codex verifier failed' "$ALL_SRC" 2>/dev/null || echo 0)" \
  "[1-9]" "review_run: verifier run_agent_sync has fallback guard"

assert_contains "$(grep 'post_inline_comments.*findings_file.*||' "$ALL_SRC" 2>/dev/null | head -5)" \
  "render_terminal_report" "review_run: post_inline_comments guarded with terminal fallback"

assert_contains "$(grep 'local pr_number=.*review_pr_number' "$ALL_SRC" 2>/dev/null | head -3)" \
  'review_pr_number' "review_run: publish uses explicit PR target before branch fallback"

assert_contains "$(grep -A4 'avg_confidence=$(jq' "$ALL_SRC" 2>/dev/null | head -8)" \
  'head -n 1' "review_run: confidence fallback cannot append a second line"

assert_contains "$(grep -A2 'commit_id.*headRefOid' "$ALL_SRC" 2>/dev/null | head -10)" \
  'commit_id' "post_inline_comments: empty commit_id guarded"

# Behavioural test for the retry classifier, not a grep for its name: the
# grep passed whether or not the function actually classified anything.
source "$PROJECT_ROOT/scripts/lib/review.sh"

_retry_fixture_dir="$(mktemp -d)"
_retry_both="$_retry_fixture_dir/both.md"
printf '## Status: FAILED (Empty output)\nReconnecting to provider\n' > "$_retry_both"
_retry_empty_only="$_retry_fixture_dir/empty-only.md"
printf '## Status: FAILED (Empty output)\n' > "$_retry_empty_only"
_retry_clean="$_retry_fixture_dir/clean.md"
printf '## Status: OK\nall good\n' > "$_retry_clean"

if review_openai_compat_empty_output_retryable "$_retry_both" "codex"; then
  assert_contains "retryable" "^retryable$" "review_run: empty-output + reconnect is retryable"
else
  assert_contains "not-retryable" "^retryable$" "review_run: empty-output + reconnect is retryable"
fi

if review_openai_compat_empty_output_retryable "$_retry_empty_only" "codex"; then
  assert_contains "retryable" "^not-retryable$" "review_run: empty output without reconnect is not retryable"
else
  assert_contains "not-retryable" "^not-retryable$" "review_run: empty output without reconnect is not retryable"
fi

if review_openai_compat_empty_output_retryable "$_retry_clean" "codex"; then
  assert_contains "retryable" "^not-retryable$" "review_run: clean output is not retryable"
else
  assert_contains "not-retryable" "^not-retryable$" "review_run: clean output is not retryable"
fi

if review_openai_compat_empty_output_retryable "$_retry_both" "gemini"; then
  assert_contains "retryable" "^not-retryable$" "review_run: retry classifier only applies to codex seats"
else
  assert_contains "not-retryable" "^not-retryable$" "review_run: retry classifier only applies to codex seats"
fi

if review_openai_compat_empty_output_retryable "$_retry_fixture_dir/missing.md" "codex"; then
  assert_contains "retryable" "^not-retryable$" "review_run: missing result file is not retryable"
else
  assert_contains "not-retryable" "^not-retryable$" "review_run: missing result file is not retryable"
fi

rm -rf "$_retry_fixture_dir"

assert_contains "$(grep -c 'OCTOPUS_REVIEW_OPENAI_COMPAT_EMPTY_RETRY_BACKOFF_SECS' "$ALL_SRC" 2>/dev/null || true)" \
  "[1-9]" "review_run: OpenAI-compatible Empty output retry has configurable backoff"

assert_contains "$(grep -c 'attempt1' "$ALL_SRC" 2>/dev/null || true)" \
  "[1-9]" "review_run: OpenAI-compatible Empty output retry preserves first artifact"

# ── diff target file support ─────────────────────────────────────────────────

source "$PROJECT_ROOT/scripts/lib/review.sh"

DIFF_TARGET="$TMPDIR_TEST/review-target.diff"
cat > "$DIFF_TARGET" <<'EOF'
diff --git a/foo.txt b/foo.txt
--- a/foo.txt
+++ b/foo.txt
@@ -1 +1 @@
-old
+new
EOF

assert_contains "$(review_collect_diff "$DIFF_TARGET")" \
  "diff --git a/foo.txt b/foo.txt" "review_collect_diff: reads unified diff file targets"

OPENAI_COMPAT_EMPTY_RETRYABLE="$TMPDIR_TEST/openai-compat-empty-retryable.md"
cat > "$OPENAI_COMPAT_EMPTY_RETRYABLE" <<'EOF'
# Agent: openai-compatible
## Status: FAILED (Empty output)
Reconnecting... 1/5
EOF

OPENAI_COMPAT_EMPTY_NO_RECONNECT="$TMPDIR_TEST/openai-compat-empty-no-reconnect.md"
cat > "$OPENAI_COMPAT_EMPTY_NO_RECONNECT" <<'EOF'
# Agent: openai-compatible
## Status: FAILED (Empty output)
EOF

if review_openai_compat_empty_output_retryable "$OPENAI_COMPAT_EMPTY_RETRYABLE" "codex"; then
  pass "review_run: OpenAI-compatible Empty output with reconnect is retryable"
else
  fail "review_run: OpenAI-compatible Empty output with reconnect is retryable"
fi

if review_openai_compat_empty_output_retryable "$OPENAI_COMPAT_EMPTY_NO_RECONNECT" "codex"; then
  fail "review_run: OpenAI-compatible Empty output without reconnect is not retryable"
else
  pass "review_run: OpenAI-compatible Empty output without reconnect is not retryable"
fi

if review_openai_compat_empty_output_retryable "$OPENAI_COMPAT_EMPTY_RETRYABLE" "gemini"; then
  fail "review_run: non-OpenAI-compatible Empty output is not retried by adapter policy"
else
  pass "review_run: non-OpenAI-compatible Empty output is not retried by adapter policy"
fi

# ── working-tree diff includes untracked files ───────────────────────────────

WORKTREE_REPO="$TMPDIR_TEST/review-working-tree"
mkdir -p "$WORKTREE_REPO"
(
  cd "$WORKTREE_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Octopus Test"
  printf 'old\n' > tracked.txt
  printf '*.ignored\n' > .gitignore
  git add tracked.txt .gitignore
  git commit -q -m init
  printf 'changed\n' > tracked.txt
  printf 'new\n' > 'new file.txt'
  printf 'ignore me\n' > noise.ignored
  review_collect_diff working-tree > "$TMPDIR_TEST/working-tree.diff"
)

assert_contains "$(cat "$TMPDIR_TEST/working-tree.diff")" \
  "tracked.txt" "review_collect_diff: working-tree includes tracked modifications"
assert_contains "$(cat "$TMPDIR_TEST/working-tree.diff")" \
  "new file.txt" "review_collect_diff: working-tree includes untracked files"
assert_contains "$(cat "$TMPDIR_TEST/working-tree.diff")" \
  "\+changed" "review_collect_diff: working-tree includes tracked content"
assert_contains "$(cat "$TMPDIR_TEST/working-tree.diff")" \
  "\+new" "review_collect_diff: working-tree includes untracked content"
assert_not_contains "$(cat "$TMPDIR_TEST/working-tree.diff")" \
  "noise.ignored" "review_collect_diff: working-tree excludes ignored untracked files"

# ── all-changes diff includes staged, unstaged, and untracked files ───────────

ALL_CHANGES_REPO="$TMPDIR_TEST/review-all-changes"
mkdir -p "$ALL_CHANGES_REPO"
(
  cd "$ALL_CHANGES_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Octopus Test"
  printf 'base staged\n' > staged.txt
  printf 'base unstaged\n' > unstaged.txt
  git add staged.txt unstaged.txt
  git commit -q -m init
  printf 'changed staged\n' > staged.txt
  git add staged.txt
  printf 'changed unstaged\n' > unstaged.txt
  printf 'brand new\n' > untracked.txt
  review_collect_diff all-changes > "$TMPDIR_TEST/all-changes.diff"
)
assert_contains "$(cat "$TMPDIR_TEST/all-changes.diff")" \
  "staged.txt" "review_collect_diff: all-changes includes staged-only changes"
assert_contains "$(cat "$TMPDIR_TEST/all-changes.diff")" \
  "unstaged.txt" "review_collect_diff: all-changes includes unstaged changes"
assert_contains "$(cat "$TMPDIR_TEST/all-changes.diff")" \
  "untracked.txt" "review_collect_diff: all-changes includes untracked files"
assert_contains "$(cat "$TMPDIR_TEST/all-changes.diff")" \
  "\+changed staged" "review_collect_diff: all-changes includes staged content"

# ── all-changes diff supports an unborn HEAD ─────────────────────────────────

UNBORN_REPO="$TMPDIR_TEST/review-all-changes-unborn"
mkdir -p "$UNBORN_REPO"
(
  cd "$UNBORN_REPO"
  git init -q
  printf 'first staged content\n' > first.txt
  git add first.txt
  review_collect_diff all-changes > "$TMPDIR_TEST/all-changes-unborn.diff"
)
assert_contains "$(cat "$TMPDIR_TEST/all-changes-unborn.diff")" \
  "first.txt" "review_collect_diff: all-changes handles staged files with unborn HEAD"
assert_contains "$(cat "$TMPDIR_TEST/all-changes-unborn.diff")" \
  "\+first staged content" "review_collect_diff: unborn HEAD includes staged file content"

# ── invocation-owned findings identity ───────────────────────────────────────

ARTIFACT_REPO="$TMPDIR_TEST/review-artifact-id"
ARTIFACT_RESULTS="$TMPDIR_TEST/review-artifact-results"
mkdir -p "$ARTIFACT_REPO" "$ARTIFACT_RESULTS"
(
  cd "$ARTIFACT_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Octopus Test"
  printf 'clean\n' > clean.txt
  git add clean.txt
  git commit -q -m init
  log() { :; }
  render_terminal_report() { :; }
  check_codex_auth_freshness() { return 0; }
  # The no-diff path writes its findings artifact before returning non-zero.
  RESULTS_DIR="$ARTIFACT_RESULTS" \
    review_run '{"target":"staged","artifactId":"unit-owned-token"}' >/dev/null 2>&1 || true
)
artifact_file=$(find "$ARTIFACT_RESULTS" -maxdepth 1 -type f \
  -name 'review-findings-*-unit-owned-token.json' -print -quit)
if [[ -n "$artifact_file" ]] &&
   [[ "$(find "$ARTIFACT_RESULTS" -maxdepth 1 -type f -name 'review-findings-*.json' | wc -l | tr -d ' ')" == "1" ]]; then
  pass "review_run: artifactId identifies exactly one findings file"
else
  fail "review_run: artifactId identifies exactly one findings file"
fi

# ── same-second default run identities ───────────────────────────────────────

same_second_review_ids() {
  local spawn_helpers="$1"
  local results="$TMPDIR_TEST/review-same-second-$spawn_helpers"
  mkdir -p "$results"
  (
    cd "$ARTIFACT_REPO"
    if [[ "$spawn_helpers" == "loaded" ]]; then
      eval "$(sed -n '/^_octopus_prune_task_id_reservations() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
      eval "$(sed -n '/^_octopus_next_spawn_task_id() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
    else
      unset -f _octopus_next_spawn_task_id _octopus_prune_task_id_reservations 2>/dev/null || true
    fi
    date() {
      if [[ "${1:-}" == "+%s" ]]; then printf '1793297807\n'; else command date "$@"; fi
    }
    log() { :; }
    render_terminal_report() { :; }
    check_codex_auth_freshness() { return 0; }
    export WORKSPACE_DIR="$results-workspace"
    RESULTS_DIR="$results" review_run '{"target":"staged"}' >/dev/null 2>&1 || true
    RESULTS_DIR="$results" review_run '{"target":"staged"}' >/dev/null 2>&1 || true
  )
  find "$results" -maxdepth 1 -type f -name 'review-findings-1793297807-*.json' |
    sed 's|.*/review-findings-1793297807-||; s|\.json$||'
}

for spawn_helpers in loaded absent; do
  label="review_run: same-second runs without artifactId get distinct reserved run ids (spawn.sh $spawn_helpers)"
  ids=$(same_second_review_ids "$spawn_helpers")
  reserved=0
  while IFS= read -r id; do
    if [[ -n "$id" && -f "$TMPDIR_TEST/review-same-second-$spawn_helpers-workspace/.octo/task-ids/$id" ]]; then
      reserved=$((reserved + 1))
    fi
  done <<< "$ids"
  if [[ "$reserved" == "2" ]]; then
    pass "$label"
  else
    fail "$label" "expected 2 reserved ids, got: $(tr '\n' ' ' <<< "$ids")"
  fi
done

# ── unreservable default run identity ────────────────────────────────────────

UNRESERVED_RESULTS="$TMPDIR_TEST/review-unreserved-results"
mkdir -p "$UNRESERVED_RESULTS"
: > "$TMPDIR_TEST/review-unreserved-workspace"
unreserved_out=$(
  cd "$ARTIFACT_REPO"
  eval "$(sed -n '/^_octopus_prune_task_id_reservations() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
  eval "$(sed -n '/^_octopus_next_spawn_task_id() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
  log() { printf '%s: %s\n' "$1" "$2"; }
  render_terminal_report() { :; }
  check_codex_auth_freshness() { return 0; }
  export WORKSPACE_DIR="$TMPDIR_TEST/review-unreserved-workspace"
  RESULTS_DIR="$UNRESERVED_RESULTS" review_run '{"target":"staged"}' 2>&1 && echo "rc=0" || echo "rc=$?"
)
if [[ "$unreserved_out" == *"could not reserve a run id"* && "$unreserved_out" != *"rc=0"* ]] &&
   [[ -z "$(find "$UNRESERVED_RESULTS" -maxdepth 1 -type f -name 'review-findings-*.json' -print -quit)" ]]; then
  pass "review_run: stops without writing findings when no run id can be reserved"
else
  fail "review_run: stops without writing findings when no run id can be reserved" \
    "output: $(tr '\n' ' ' <<< "$unreserved_out") files: $(ls "$UNRESERVED_RESULTS" | tr '\n' ' ')"
fi

# ── MCP schema ───────────────────────────────────────────────────────────────

MCP_INDEX="$PROJECT_ROOT/mcp-server/src/index.ts"
assert_contains "$(cat "$MCP_INDEX" 2>/dev/null)" \
  "focus|provenance|autonomy|publish|debate" "mcp: review tool has typed profile fields"
    ;;

review-skip)
# Whole-block filtering must preserve an applicable patch for retained files.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib/review.sh"
log() { :; }
mkdir -p "$TEST_TMP_DIR/settings"
printf '## Skip\n- src/gen/\n- `*.lock`\n' > "$TEST_TMP_DIR/settings/REVIEW.md"
parse_review_md "$TEST_TMP_DIR/settings"
test_case "REVIEW.md exposes the documented directory and glob entries"
if [[ "$REVIEW_SKIP_PATTERNS" == $'src/gen/\n`*.lock`\n' ]]; then test_pass
else test_fail "skip patterns were not read from REVIEW.md"; fi
export SKIP_TEST_ROOT="$TEST_TMP_DIR" SKIP_FILTER="$ROOT/scripts/helpers/review-diff-filter.py"
test_case "real Git patches retain hunks and filter paths across change types"
if python3 - <<'PY'
import os
from pathlib import Path
import subprocess

root = Path(os.environ["SKIP_TEST_ROOT"]) / "skip-repo"
root.mkdir()
def git(*args, **kwargs):
    return subprocess.run(["git", *args], cwd=root, check=True, stdout=subprocess.PIPE, **kwargs).stdout
git("init", "-q")
git("config", "user.email", "test@example.com")
git("config", "user.name", "Octopus Test")
files = ["app.ts", "src/gen/client.ts", "src/gen/deleted.ts", "src/gen/binary file.bin",
         "src/gen/café\tfile.ts", "old.ts", "src/gen/leaving.ts", "nested/package.lock",
         "src/gen/mode.sh", "retained binary.bin", 'src/gen/" b/file.bin',
         'src/gen/" b/mode.sh']
for name in files:
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"\0old\n" if name.endswith(".bin") else (name + "\n").encode())
git("add", ".")
git("commit", "-qm", "fixture")
for name in files:
    if name in ("old.ts", "src/gen/leaving.ts", "src/gen/mode.sh", 'src/gen/" b/mode.sh'):
        continue
    (root / name).write_bytes(b"\0new\n" if name.endswith(".bin") else b"new\n")
(root / "app.ts").write_text('import "src/gen/client";\nconst lock = "package.lock";\n')
(root / "src/gen/deleted.ts").unlink()
(root / "old.ts").rename(root / "src/gen/arrived.ts")
(root / "src/gen/leaving.ts").rename(root / "retained.ts")
(root / "src/gen/mode.sh").chmod(0o755)
(root / 'src/gen/" b/mode.sh').chmod(0o755)
git("add", "-A")
for quote_path in ("true", "false"):
    git("config", "core.quotePath", quote_path)
    patch = git("diff", "--cached", "--binary", "--find-renames")
    filtered = subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "src/gen/\n`*.lock`\n"], input=patch)
    expected = b"".join(b"diff --git " + block for block in patch.split(b"diff --git ")[1:]
                       if block.startswith((b"a/app.ts b/app.ts\n", b"a/src/gen/leaving.ts b/retained.ts\n",
                                            b"a/retained binary.bin b/retained binary.bin\n")))
    assert b"rename to retained.ts" in expected, "fixture did not produce a rename"
    assert filtered == expected, (filtered, expected)
    git("apply", "--reverse", "--check", input=filtered)
    assert b'import "src/gen/client";' in filtered
    assert b'const lock = "package.lock";' in filtered
    assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "*"], input=patch) == b""
    assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "absent/*"], input=patch) == patch
plain = b"--- other\n+++ other\n@@ -1 +1 @@\n-old\n+new\n"
assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "*"], input=plain) == plain
# No-prefix paths can themselves begin with a/ or b/. Additions, deletions,
# binary/mode-only records and C-quoted names must keep their actual paths.
added = ["added.ts", "a/actual.ts", "b/actual.ts"]
for name in added:
    (root / name).parent.mkdir(parents=True, exist_ok=True)
    (root / name).write_text("new file\n")
git("add", "-A")
for quote_path in ("true", "false"):
    git("config", "core.quotePath", quote_path)
    for name in files + added + ["src/gen/arrived.ts", "retained.ts"]:
        unprefixed = git("diff", "--cached", "--binary", "--no-prefix", "--", name)
        assert unprefixed, ("missing no-prefix fixture", name)
        assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], name], input=unprefixed) == b"", name
        assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "absent/*"], input=unprefixed) == unprefixed
directory_cases = ["packages/client/gen/client.ts", "packages/server/gen/deep/client.ts",
                   "packages/client/gen/quoted\tfile.bin", "packages/client/app.ts",
                   "packages/client/genesis/keep.ts"]
for name in directory_cases:
    (root / name).parent.mkdir(parents=True, exist_ok=True)
    (root / name).write_bytes(b"\0generated\n" if name.endswith(".bin") else b"new file\n")
git("add", "-A")
for quote_path in ("true", "false"):
    git("config", "core.quotePath", quote_path)
    for no_prefix in ([], ["--no-prefix"]):
        for name in directory_cases:
            patch = git("diff", "--cached", "--binary", *no_prefix, "--", name)
            for pattern in ("packages/*/gen/", "packages/[cs]*/g?n/"):
                actual = subprocess.check_output(["python3", os.environ["SKIP_FILTER"], pattern], input=patch)
                assert actual == (b"" if "/gen/" in name else patch), (pattern, name)
custom = git("diff", "--cached", "--src-prefix=before/", "--dst-prefix=after/", "--", "app.ts")
assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "*"], input=custom) == custom
# Standard rename/copy headers can accidentally have identical byte halves.
# Destination metadata must win over the no-prefix shortcut.
for change in ("rename", "copy"):
    root = Path(os.environ["SKIP_TEST_ROOT"]) / (change + "-repo")
    root.mkdir()
    git("init", "-q")
    git("config", "user.email", "test@example.com")
    git("config", "user.name", "Octopus Test")
    (root / "foo").write_text("source content\n")
    git("add", ".")
    git("commit", "-qm", "fixture")
    destination = root / "bar a/foo b/bar"
    destination.parent.mkdir(parents=True)
    if change == "rename":
        (root / "foo").rename(destination)
    else:
        destination.write_bytes((root / "foo").read_bytes())
    git("add", "-A")
    for no_prefix in ([], ["--no-prefix"]):
        patch = git("diff", "--cached", "--find-renames", "--find-copies-harder", *no_prefix)
        assert (change + " to bar a/foo b/bar").encode() in patch, patch
        for pattern in ("a/", "foo"):
            assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], pattern], input=patch) == patch
        assert subprocess.check_output(["python3", os.environ["SKIP_FILTER"], "bar a/"], input=patch) == b""
usage = subprocess.run(["python3", os.environ["SKIP_FILTER"]], capture_output=True)
assert usage.returncode != 0 and b"Usage:" in usage.stderr and b"Traceback" not in usage.stderr
PY
then test_pass; else test_fail "filtered patch lost retained bytes or kept skipped blocks"; fi
    ;;

review-empty-round1)
# Exercise the full review pipeline with inert providers only.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$TEST_TMP_DIR/review-empty"
mkdir -p "$TMP"
source "$ROOT/scripts/lib/review.sh"
log() { :; }
check_codex_auth_freshness() { return 0; }
# Settings are consumed by the sourced review pipeline.
# shellcheck disable=SC2034
parse_review_md() {
    REVIEW_ALWAYS_CHECK=""; REVIEW_STYLE_RULES=""; REVIEW_SKIP_PATTERNS=""
    case "$CASE" in
        skip-scoped|skip-error) REVIEW_SKIP_PATTERNS='src/gen/' ;;
        skip-all) REVIEW_SKIP_PATTERNS='*' ;;
    esac
}
eval "$(declare -f review_filter_diff | sed '1s/review_filter_diff/real_review_filter_diff/')"
review_filter_diff() {
    [[ "$CASE" != skip-error ]] || return 42
    real_review_filter_diff
}
cat > "$TMP/skip.diff" <<'DIFF'
diff --git a/app.ts b/app.ts
--- a/app.ts
+++ b/app.ts
@@ -1 +1 @@
-old
+import "src/gen/client";
diff --git a/src/gen/client.ts b/src/gen/client.ts
--- a/src/gen/client.ts
+++ b/src/gen/client.ts
@@ -1 +1 @@
-old
+GENERATED_PAYLOAD
DIFF
# The caller owns the snapshot through Bash dynamic scope.
# shellcheck disable=SC2154
review_collect_diff() {
    if [[ "$CASE" == skip-* ]]; then cat "$TMP/skip.diff"; return; fi
    if [[ -e "$TMP/dispatched" ]]; then
        [[ "$CASE" != diff-error ]] || return 42
        if [[ "$CASE" == changed ]]; then echo changed; return; fi
        if [[ "$CASE" == snapshot-bad ]]; then
            printf '%s\n' '{"findings":[],"warning":"corrupted snapshot"}' > "$round1_findings_file"
        fi
    fi
    echo original
}
build_review_fleet() {
    [[ "$CASE" != zero ]] || return 0
    printf 'codex:logic:logic\nclaude-sonnet:security:security\n'
}
review_agent_for_seat() { echo "$1"; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
review_supervise_round1() { :; }
review_wait_for_result_status() { :; }
spawn_agent_capture_pid() {
    printf '%s\n' "$2" >> "$TMP/prompts"
    touch "$TMP/dispatched"
    echo "$1/$4" >> "$TMP/round1-calls"
    [[ "$CASE" != missing || "$4" != security ]] || return 1
    local body='{"findings":[]}' status=SUCCESS
    case "$CASE:$4" in
        timeout:security) status=TIMEOUT ;;
        allfailed:*) status=FAILED ;;
        statusless:security) status=RUNNING ;;
        multi:security) body='{"findings":[]} {"findings":[]}' ;;
        warning:security) body='{"findings":[],"warning":"review incomplete"}' ;;
        error:security) body='{"findings":[],"error":"provider could not inspect files"}' ;;
        failed:security) status=FAILED ;;
        malformed:security) body='{"findings":"bad"}' ;;
        prose:security) body='No issues.' ;;
        finding:security|finding-publication:security|budget:security|synthesis-*:security) body='{"findings":[{"file":"a","line":1,"title":"bug","detail":"bad","category":"logic","severity":"normal","confidence":0.9}]}' ;;
    esac
    if [[ "$CASE" == synthesis-distinct-* ]]; then
        if [[ "$4" == logic ]]; then
            body='{"findings":[{"file":"a","line":1,"title":"bug","detail":"minor","category":"logic","severity":"nit","confidence":0.9}]}'
        else
            body='{"findings":[{"file":"a","line":1,"title":"bug","detail":"blocker","category":"logic","severity":"normal","confidence":0.9}]}'
        fi
    fi
    printf '## Output\n%s\n## Status: %s\n' "$body" "$status" > "$RESULTS_DIR/$(octo_agent_spec_slug "$1")-$3.md"
    echo 999999
}
review_recover_malformed_findings() { return 1; }
review_run_agent_sync_progress() {
    echo "$3" >> "$TMP/calls"
    case "$3" in
        implementation-verifier)
            if [[ "$CASE" == synthesis-distinct-* ]]; then
                printf '%s' "$2" | python3 -c 'import json,sys; rows=json.JSONDecoder().raw_decode(sys.stdin.read().split("Findings to verify:\n",1)[1])[0]; print(json.dumps({"findings":[dict(row,verdict="confirmed") for row in rows]}))'
            elif [[ "$CASE" == finding-publication || "$CASE" == synthesis-* ]]; then
                echo '{"findings":[{"file":"a","line":1,"title":"bug","detail":"bad","category":"logic","severity":"normal","confidence":0.9,"verdict":"confirmed"}]}'
            else echo '{"findings":[]}'; fi ;;
        *)
            case "$CASE" in
                synthesis-distinct-drop) echo '{"findings":[{"file":"a","line":1,"title":"bug","detail":"minor","category":"logic","severity":"nit","confidence":0.9,"verdict":"confirmed"}]}' ;;
                synthesis-distinct-valid) echo '{"findings":[{"file":"a","line":1,"title":"bug","detail":"minor","category":"logic","severity":"nit","confidence":0.9,"verdict":"confirmed"},{"file":"a","line":1,"title":"bug","detail":"blocker","category":"logic","severity":"normal","confidence":0.9,"verdict":"confirmed"}]}' ;;
                synthesis-invent) echo '{"findings":[{"file":"other","line":1,"title":"invented","detail":"bad","category":"logic","severity":"normal","confidence":0.9,"verdict":"confirmed"}]}' ;;
                synthesis-mutate) echo '{"findings":[{"file":"a","line":1,"title":"bug","detail":"bad","category":"logic","severity":"nit","confidence":0.9,"verdict":"confirmed"}]}' ;;
                synthesis-valid) echo '{"findings":[{"verdict":"confirmed","confidence":0.9,"severity":"normal","category":"logic","detail":"bad","title":"bug","line":1,"file":"a"}]}' ;;
                *) echo '{"findings":[]}' ;;
            esac ;;
    esac
}
review_phase_provider() { echo "$1"; }
get_provider_context_limit() { [[ "$CASE" != budget ]] || return 2; echo 200000; }
review_resolve_history_context() { :; }
octo_proof_enabled() { return 0; }
octo_proof_init() { echo "$TMP/proof"; }
octo_proof_event() { :; }
octo_proof_artifact() {
    if [[ "$2" == review-findings && "$CASE" == proof-* ]]; then
        [[ -f "$TMP/findings-before-proof" ]] || cp "$3" "$TMP/findings-before-proof"
        [[ "$CASE" != proof-artifact && "$CASE" != proof-artifact-finalize ]] || return 42
    fi
}
octo_proof_claim() { [[ "$CASE" != proof-claim ]]; }
octo_proof_capture_provider_status() {
    printf '%s\n' "$2" > "$TMP/provider-state-path"
    [[ "$CASE" != proof-status ]] || return 42
    cp "$2" "$TMP/provider-status"
}
octo_proof_finalize() {
    echo "$2" >> "$TMP/finalize-attempts"
    [[ "$CASE" != proof-finalize && "$CASE" != proof-artifact-finalize ]] || return 42
    echo "$2" > "$TMP/verdict"
}
render_terminal_report() { :; }
print_provider_report() {
    printf '%s\n' "$1" > "$TMP/provider-report-path"
    cp "$1" "$TMP/reported-status"
}
gh() { [[ "$CASE" == publication || "$CASE" == finding-publication ]] && echo 123; }
post_inline_comments() { touch "$TMP/publication-attempt"; return 1; }
git() { return 1; }
export HOME="$TMP/home" TMPDIR="$TMP"
mkdir -p "$HOME"
for CASE in clean skip-scoped skip-all skip-error missing timeout failed malformed prose finding budget synthesis-drop synthesis-invent synthesis-mutate synthesis-valid synthesis-distinct-drop synthesis-distinct-valid changed diff-error snapshot-bad zero publication finding-publication allfailed statusless multi warning error proof-artifact proof-claim proof-status proof-finalize proof-artifact-finalize; do
    test_case "$CASE dispatches downstream stages or fails closed"
    RESULTS_DIR="$TMP/$CASE"; mkdir -p "$RESULTS_DIR"
    rm -f "$TMP/dispatched" "$TMP/calls" "$TMP/round1-calls" "$TMP/verdict" "$TMP/provider-status" "$TMP/provider-state-path" "$TMP/publication-attempt"
    rm -f "$TMP/findings-before-proof" "$TMP/finalize-attempts" "$TMP/provider-report-path" "$TMP/reported-status"
    rm -f "$TMP/prompts"
    rc=0
    profile='{"publish":"never","history":"fresh","debate":"off"}'
    [[ "$CASE" != publication && "$CASE" != finding-publication ]] || profile='{"publish":"ask","history":"fresh","debate":"off"}'
    review_run "$profile" <<< y > "$TMP/output" 2>&1 || rc=$?
    count=0; [[ ! -f "$TMP/calls" ]] || count=$(wc -l < "$TMP/calls" | tr -d ' ')
    verdict=""; [[ ! -f "$TMP/verdict" ]] || verdict="$(cat "$TMP/verdict")"
    calls=""; [[ ! -f "$TMP/calls" ]] || calls="$(cat "$TMP/calls")"
    case "$CASE" in
        skip-scoped)
            if [[ "$rc" == 0 && "$count" == 0 && "$verdict" == pass ]] &&
               grep -Fq 'import "src/gen/client";' "$TMP/prompts" &&
               ! grep -Fq GENERATED_PAYLOAD "$TMP/prompts"; then test_pass
            else test_fail "skip filtering corrupted retained lines or dispatched generated content"; fi ;;
        skip-all)
            if [[ "$rc" == 1 && "$verdict" == no_changes && ! -e "$TMP/round1-calls" && ! -e "$TMP/calls" ]]; then test_pass
            else test_fail "fully skipped diff dispatched a provider or claimed a completed review"; fi ;;
        skip-error)
            if [[ "$rc" == 1 && "$verdict" == fail && ! -e "$TMP/round1-calls" ]] &&
               jq -e '.warning == "Could not apply REVIEW.md skip patterns"' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then test_pass
            else test_fail "filter failure did not fail closed before dispatch"; fi ;;
        proof-*)
            if [[ "$rc" == 1 && "$count" == 0 && -s "$TMP/reported-status" && -f "$TMP/provider-report-path" ]] &&
               grep -c '^fail$' "$TMP/finalize-attempts" >/dev/null &&
               [[ ! -e "$(cat "$TMP/provider-report-path")" ]] &&
               cmp -s "$TMP/findings-before-proof" "$RESULTS_DIR"/review-findings-*.json; then
                test_pass
            else test_fail "proof failure lost findings, finalization or cleanup: rc=$rc $(cat "$TMP/output")"; fi ;;
        clean)
            if [[ "$rc" == 0 && "$count" == 0 && "$verdict" == pass && "$(wc -l < "$TMP/round1-calls" | tr -d ' ')" == 2 ]] &&
               jq -e '.findings == [] and (.warning // "") == ""' "$RESULTS_DIR"/review-findings-*.json >/dev/null &&
               [[ -s "$TMP/provider-status" ]]; then test_pass; else test_fail "clean review lost reports or used downstream models"; fi ;;
        changed|diff-error|snapshot-bad)
            case "$CASE" in
                changed) expected_warning='Diff changed during review' ;;
                diff-error) expected_warning='Could not collect the current diff' ;;
                snapshot-bad) expected_warning='Round 1 snapshot could not be verified' ;;
            esac
            if [[ "$rc" == 1 && "$count" == 0 && "$verdict" == fail && -s "$TMP/provider-status" && -f "$TMP/provider-state-path" ]] &&
               [[ ! -e "$(cat "$TMP/provider-state-path")" ]] &&
               jq -e --arg warning "$expected_warning" '.warning == $warning' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then
                test_pass
            else test_fail "gate failure did not close its proof and report: rc=$rc calls=$calls verdict=$verdict"; fi ;;
        zero|allfailed)
            if [[ "$rc" == 1 && "$count" == 0 && "$verdict" == fail ]] &&
               jq -e '.warning | length > 0' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then test_pass; else test_fail "fleet failure missed its warning proof"; fi ;;
        publication)
            [[ "$rc" == 1 && "$count" == 0 && "$verdict" == fail ]] && test_pass || test_fail "empty publication failure returned success" ;;
        finding-publication)
            [[ "$rc" == 1 && "$calls" == $'implementation-verifier\nimplementation-synthesizer' && "$verdict" == fail && -f "$TMP/publication-attempt" ]] && test_pass || test_fail "nonempty publication failure: rc=$rc calls=$calls verdict=$verdict $(cat "$TMP/output")" ;;
        finding|budget)
            expected_calls=$'implementation-verifier\nimplementation-synthesizer'
            [[ "$CASE" != budget ]] || expected_calls=implementation-synthesizer
            if [[ "$rc" == 1 && "$calls" == "$expected_calls" && "$verdict" == fail ]] &&
               jq -e '.verification_status == "incomplete" and (.findings | length == 1) and all(.findings[]; .verdict == "unverified")' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then test_pass
            else test_fail "budget admission lost findings or dispatched a verifier: rc=$rc calls=$calls $(cat "$TMP/output")"; fi ;;
        synthesis-distinct-*)
            if [[ "$rc" == 0 && "$verdict" == findings ]] &&
               jq -e '(.findings | length == 2) and .findings[0].severity == "normal" and .findings[0].detail == "blocker" and .findings[1].detail == "minor" and all(.findings[]; .verdict == "confirmed")' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then test_pass
            else test_fail "distinct verified blocker was lost: rc=$rc $(cat "$TMP/output")"; fi ;;
        synthesis-*)
            if [[ "$rc" == 0 && "$calls" == $'implementation-verifier\nimplementation-synthesizer' && "$verdict" == findings ]] &&
               jq -e '.findings == [{file:"a",line:1,title:"bug",detail:"bad",category:"logic",severity:"normal",confidence:0.9,verdict:"confirmed"}]' "$RESULTS_DIR"/review-findings-*.json >/dev/null; then test_pass
            else test_fail "synthesis changed verified findings: rc=$rc $(cat "$TMP/output")"; fi ;;
        *)
            if [[ "$calls" == $'implementation-verifier\nimplementation-synthesizer' && "$rc" == 0 && -n "$verdict" ]]; then
                test_pass
            else test_fail "expected verified downstream stages: rc=$rc calls=$calls $(cat "$TMP/output")"; fi ;;
    esac
done
    ;;

review-dry-run)
# Regression coverage for `orchestrate.sh --dry-run code-review`. spawn_agent's
# dry-run branch prints a command preview and never a provider PID, so Round 1
# logged a PID error for every reviewer, reported that every provider failed,
# and wrote a failed proof packet and provider fallback records.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null


# An isolated HOME keeps a developer's workspace and proof packets out of the
# run. The workspace and proof overrides are cleared too, because they take
# precedence over HOME.
review_home="$TEST_TMP_DIR/review-dry-run-home"
review_project="$TEST_TMP_DIR/review-dry-run-project"
workspace="$review_home/.claude-octopus"
mkdir -p "$review_home"
git init -q "$review_project"
printf 'changed\n' > "$review_project/change.txt"
git -C "$review_project" add change.txt

out="$(cd "$review_project" && env -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
    -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT \
    -u OCTOPUS_PROOF_PACKET -u OCTOPUS_PROOF_ROOT "HOME=$review_home" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n code-review '{"target":"staged"}' </dev/null 2>&1)" \
    && rc=0 || rc=$?
previews="$(grep -c '\[DRY-RUN\] Would execute:' <<< "$out" || true)"
dispatch_counts="$(sed -n 's/.*\[DRY-RUN\] Would dispatch \([0-9][0-9]*\) of \([0-9][0-9]*\) Round 1 reviewers.*/\1 \2/p' <<< "$out")"
read -r would_dispatch fleet_size <<< "${dispatch_counts:-0 0}"

test_case "dry-run code-review exits cleanly"
if [[ "$rc" -eq 0 ]]; then
    test_pass
else
    test_fail "expected exit 0; got exit=$rc, output: $out"
fi

test_case "dry-run code-review previews every Round 1 reviewer"
if [[ "$fleet_size" -ge 1 && "$would_dispatch" -eq "$fleet_size" && "$previews" -eq "$fleet_size" ]]; then
    test_pass
else
    test_fail "expected one preview per reviewer; summary=${dispatch_counts:-none}, previews=$previews, output: $out"
fi

test_case "dry-run code-review reports no failed spawn or failed fleet"
if [[ "$out" != *"produced no provider PID"* && "$out" != *"spawn_agent_capture_pid failed"* \
    && "$out" != *"ALL Round 1 providers failed"* ]]; then
    test_pass
else
    test_fail "dry-run reported provider failures: $out"
fi

test_case "dry-run code-review leaves no proof packet, findings, fallback record or run-id reservation"
records="$(find "$workspace" \( -path '*/runs/*' -o -name 'review-*findings-*.json' -o -name 'provider-fallbacks.log' \
    -o -path '*/.octo/task-ids/*' \) \
    -type f 2>/dev/null | tr '\n' ' ' || true)"
if [[ -z "$records" ]]; then
    test_pass
else
    test_fail "dry-run wrote run records: $records"
fi

# A fresh bash process mirrors orchestrate.sh's `set -eo pipefail`; a call
# inside this suite's `&& ... || ...` capture would silently ignore errexit.
# The spawn_agent stub drains stdin, which is the fleet list in production.
harness="$TEST_TMP_DIR/review-dry-run-harness.sh"
cat > "$harness" <<'HARNESS'
set -eo pipefail
calls_log="$2"
failing_agents=" $3 "
DRY_RUN=true
source "$1"
log() { printf '%s: %s\n' "$1" "$2"; }
check_codex_auth_freshness() { return 0; }
parse_review_md() { REVIEW_ALWAYS_CHECK=""; REVIEW_STYLE_RULES=""; REVIEW_SKIP_PATTERNS=""; }
review_collect_diff() { printf '%s\n' "diff --git a/a b/a" "+changed"; }
build_review_fleet() { printf '%s\n' "codex:reviewer1:logic" "claude-sonnet:reviewer2:architecture"; }
review_agent_for_seat() { printf '%s\n' "$1"; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
octo_proof_enabled() { return 0; }
octo_proof_init() { printf 'proof\n' >> "$calls_log"; }
spawn_agent() {
    cat > /dev/null
    printf 'preview:%s:%s\n' "$1" "$4" >> "$calls_log"
    [[ "$failing_agents" != *" $1 "* ]]
}
spawn_agent_capture_pid() { printf 'capture:%s\n' "$1" >> "$calls_log"; return 1; }
review_run '{"target":"staged"}'
echo "review_run returned"
HARNESS

run_harness() {
    local name="$1" failing_agents="${2:-}"
    local home="$TEST_TMP_DIR/$name-home" tmp="$TEST_TMP_DIR/$name-tmp"
    local calls_log="$TEST_TMP_DIR/$name-calls"
    mkdir -p "$home" "$tmp"
    : > "$calls_log"
    harness_out="$(cd "$tmp" && env -u RESULTS_DIR -u OCTOPUS_REVIEW_SINGLE_PROVIDER \
        "HOME=$home" "TMPDIR=$tmp" \
        bash "$harness" "$PROJECT_ROOT/scripts/lib/review.sh" "$calls_log" "$failing_agents" </dev/null 2>&1)" \
        && harness_rc=0 || harness_rc=$?
    harness_calls="$(<"$calls_log")"
    harness_files="$(find "$home" "$tmp" -type f | tr '\n' ' ')"
}

test_case "dry-run code-review previews every reviewer without draining the fleet list or capturing a PID"
run_harness stream
if [[ "$harness_rc" -eq 0 && "$harness_out" == *"review_run returned"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 2 of 2 Round 1 reviewers"* \
    && "$harness_calls" == $'preview:codex:reviewer1\npreview:claude-sonnet:reviewer2' \
    && -z "$harness_files" ]]; then
    test_pass
else
    test_fail "expected two previews and no proof, capture or files; got exit=$harness_rc, calls: $harness_calls, files: $harness_files, output: $harness_out"
fi

test_case "dry-run code-review warns on a failed preview and still previews the remaining reviewers"
run_harness partial codex
if [[ "$harness_rc" -eq 0 \
    && "$harness_out" == *"WARN: review_run: could not render a command preview for codex/reviewer1; continuing with remaining fleet"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 1 of 2 Round 1 reviewers"* \
    && "$harness_calls" == $'preview:codex:reviewer1\npreview:claude-sonnet:reviewer2' ]]; then
    test_pass
else
    test_fail "expected a warning and both previews; got exit=$harness_rc, calls: $harness_calls, output: $harness_out"
fi

test_case "dry-run code-review fails when no reviewer command renders"
run_harness none "codex claude-sonnet"
if [[ "$harness_rc" -eq 1 && "$harness_out" != *"review_run returned"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 0 of 2 Round 1 reviewers"* \
    && "$harness_calls" == $'preview:codex:reviewer1\npreview:claude-sonnet:reviewer2' \
    && -z "$harness_files" ]]; then
    test_pass
else
    test_fail "expected exit 1 after two failed previews; got exit=$harness_rc, calls: $harness_calls, files: $harness_files, output: $harness_out"
fi
    ;;

review-autonomy-tdd)
# Test review workflow guidance for autonomous codegen and TDD verification


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


REVIEW_COMMAND="$PROJECT_ROOT/commands/review.md"
REVIEW_SKILL="$(resolve_claude_skill_path "skill-code-review")"

# shellcheck disable=SC2034
TEST_COUNT=0
# shellcheck disable=SC2034
PASS_COUNT=0
# shellcheck disable=SC2034
FAIL_COUNT=0

pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

assert_contains() {
    local file="$1"
    local pattern="$2"
    local label="$3"

    if grep -qiE "$pattern" "$file"; then
        pass "$label"
    else
        fail "$label" "Missing pattern '$pattern' in $file"
    fi
}

assert_contains "$REVIEW_COMMAND" 'header:\s*"Provenance"|Autonomous / Dark Factory|AI-assisted' \
    "review command asks for implementation mode"
assert_contains "$REVIEW_COMMAND" 'Autonomous / Dark Factory' \
    "review command offers autonomous review mode"
assert_contains "$REVIEW_COMMAND" 'TDD discipline|TDD compliance|test-first' \
    "review command surfaces TDD-focused review concerns"

assert_contains "$REVIEW_SKILL" '^## Autonomous Implementation Review' \
    "review skill has autonomous implementation review section"
assert_contains "$REVIEW_SKILL" 'TDD Evidence|failing test|test-first' \
    "review skill checks for TDD evidence"
assert_contains "$REVIEW_SKILL" 'unknown.*not assumed|do not assume TDD' \
    "review skill treats missing TDD evidence as unknown"
for tree in .claude/skills skills codex-skills; do
    skill="$PROJECT_ROOT/$tree/skill-code-review/SKILL.md"
    test_case "$tree review guidance works with the invoking host and runtime route"
    if grep -Fq 'Use the provider and model selected by the runtime' "$skill" &&
       grep -Fq 'Ask the user whether to post' "$skill" &&
       ! grep -Eq 'AskUserQuestion|gpt-5\.2-codex|background Sonnet agents|/octo:embrace' "$skill"; then
        test_pass
    else
        test_fail "review guidance hardcodes a host tool or reviewer route"
    fi

    test_case "$tree comment attributes only the reviews in the synthesis"
    body_recipe=$(awk '
        /^[[:space:]]*REVIEW_BODY="/ { start = NR }
        start { print }
        start && NR > start && /"$/ { exit }
    ' "$skill")
    body=$(REVIEW_SYNTHESIS='Reviewed by Antigravity. Codex unavailable.' \
        bash -eu -c "$body_recipe"$'\nprintf "%s\n" "$REVIEW_BODY"')
    if [[ "$body" == *'Reviewed by Antigravity. Codex unavailable.'* &&
          "$body" != *'available external providers'* && "$body" != *'/octo:review'* ]]; then
        test_pass
    else
        test_fail "the comment template adds an unverified provider or a host-specific command"
    fi
done
    ;;

review-history-integration)
# Static integration checks for round-aware /octo:review wiring.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"
REVIEW_LIB="$PROJECT_ROOT/scripts/lib/review.sh"
STATE_LIB="$PROJECT_ROOT/scripts/lib/pr-review-state.sh"
CLAUDE_CMD="$PROJECT_ROOT/commands/review.md"
CODEX_CMD="$PROJECT_ROOT/.cursor-plugin/commands/octo-review.md"

# shellcheck source=/dev/null


assert_file_has() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qE "$pattern" "$file"; then
        test_pass
    else
        test_fail "pattern not found in $(basename "$file"): $pattern"
    fi
}

test_case "pr-review-state.sh has valid bash syntax"
if [[ -f "$STATE_LIB" ]] && bash -n "$STATE_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "missing or invalid $STATE_LIB"
fi

assert_file_has "$ORCH" 'lib/pr-review-state\.sh' \
    "orchestrate.sh sources review state module"

assert_file_has "$REVIEW_LIB" '\.history[[:space:]]*//[[:space:]]*"auto"' \
    "review_run parses structured history profile"

assert_file_has "$REVIEW_LIB" 'pr_review_state_context_for_prompt' \
    "review_run augments prompt with prior round context"

assert_file_has "$REVIEW_LIB" 'pr_review_state_render_timeline' \
    "review_run renders inline round timeline"

assert_file_has "$REVIEW_LIB" 'pr_review_state_append_round' \
    "review_run persists final findings as a new round"

assert_file_has "$REVIEW_LIB" 'OCTOPUS_PR_HISTORY' \
    "review_run honors global history opt-out"

assert_file_has "$CLAUDE_CMD" 'fresh' \
    "Claude slash command documents fresh mode"

assert_file_has "$CLAUDE_CMD" 'OCTOPUS_PR_HISTORY=0' \
    "Claude slash command documents global opt-out"

assert_file_has "$CLAUDE_CMD" '~''/.claude-octopus/pr-state' \
    "Claude slash command documents local state path"

assert_file_has "$CODEX_CMD" 'history' \
    "Codex command mirrors structured history profile"
    ;;

    *) exit 2 ;;
esac

if [[ -n "$AFTER_ALL_HOOK" ]]; then
    eval "$AFTER_ALL_HOOK"
fi
{
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        for detail in "${FAILED_TESTS[@]}"; do printf 'failed\0%s\0' "$detail"; done
    fi
    if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
        for detail in "${SKIPPED_TESTS[@]}"; do printf 'skipped\0%s\0' "$detail"; done
    fi
} > "$SECTION_DIR/results"
