---
name: skill-staged-review
description: "Use when a PR or feature needs both specification and code-quality review"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-staged-review`. Code-fenced Claude command examples are reference text, not literal host shell commands.


## Execution Contract (MANDATORY - CANNOT SKIP)

This generated portable skill preserves an enforced workflow contract from the source skill.

**PROHIBITED:**
- Do not summarize, simulate, or skip the referenced workflow command when this skill requires execution.
- Do not claim provider output or validation artifacts exist without checking the actual files or command output.
- Do not continue silently when a required provider, command, or host capability is unavailable; report the unavailable dependency and use a supported fallback.


# Two-Stage Review Pipeline

Separates **spec compliance** (did you build the right thing?) from **code quality**
(did you build it right?). Stage 1 must pass before Stage 2 runs.


## Stage 1: Spec Compliance

Validates the implementation against the intent contract.

### Step 1: Load Intent Contract

```bash
PLAN_STORAGE="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/plan-storage.sh"
OCTO_PLAN_DIR="$("$PLAN_STORAGE" current "$PWD" 2>/dev/null)" || {
  printf '%s\n' 'Stage 1 incomplete: no current intent contract could be resolved.' >&2
  exit 1
}
INTENT_FILE="${OCTO_PLAN_DIR:+${OCTO_PLAN_DIR}/session-intent.md}"
if [[ ! -f "$INTENT_FILE" ]] || ! cat -- "$INTENT_FILE"; then
  printf 'Stage 1 incomplete: cannot read the intent contract at %s.\n' "$INTENT_FILE" >&2
  exit 1
fi
```

If the contract is missing or unreadable, stop at the incomplete gate. To
review code quality alone, use the code-review skill.

### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)

**Admit the selected review snapshot before running Stage 1 Steps 2 and 3.**
Define `octopus_staged_review_diff`, admit the diff for the resolved
`OCTOPUS_STAGED_REVIEW_SCOPE` (`staged`, `working-tree`, or `commit`) and
optional `OCTOPUS_STAGED_REVIEW_PATH`, create `REVIEW_DIR` with `mktemp -d`,
write the admitted diff to `$REVIEW_DIR/staged.diff`, record the admitted tree
OID from `Review snapshot: base tree <base>, staged tree <staged>`, and export
`OCTOPUS_STAGED_REVIEW_DIR="$REVIEW_DIR"` so Stage 2 reuses the exact same
snapshot.

```bash
# Admit the complete review snapshot for the selected scope before any review.
# Supported scopes via OCTOPUS_STAGED_REVIEW_SCOPE:
#   - staged (default): frozen Git index vs HEAD
#   - working-tree: immutable temporary-index snapshot of working tree vs HEAD
#   - commit: last commit (HEAD~1..HEAD)
# Optional OCTOPUS_STAGED_REVIEW_PATH restricts diffing to a specific path.
# Do not substitute another range when input is empty or cannot be read.
# Keep the heredoc outside command substitution for Bash 3.2.
octopus_staged_review_diff() {
python3 -I - <<'PY_STAGED_DIFF'
import ast
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile

scope = os.environ.get('OCTOPUS_STAGED_REVIEW_SCOPE', 'staged').strip() or 'staged'
scope_path = os.environ.get('OCTOPUS_STAGED_REVIEW_PATH', '').strip()
if scope not in ('staged', 'working-tree', 'commit'):
    sys.exit(f'Review incomplete: unsupported review scope {scope!r} (supported: staged, working-tree, commit).')

pathspec = ['--', scope_path] if scope_path else ['--']
git_env = os.environ.copy()
if scope_path:
    for var in ('GIT_GLOB_PATHSPECS', 'GIT_NOGLOB_PATHSPECS', 'GIT_ICASE_PATHSPECS'):
        git_env.pop(var, None)
    git_env['GIT_LITERAL_PATHSPECS'] = '1'

def resolve_head_base():
    head = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', 'HEAD^{tree}'],
                          capture_output=True, text=True)
    if head.returncode == 0:
        return head.stdout.strip()
    # Only a confirmed unborn branch may use an empty baseline. Other HEAD
    # discovery errors must stop rather than silently changing the review range.
    branch = subprocess.check_output(['git', 'symbolic-ref', '--quiet', 'HEAD']).decode().strip()
    if subprocess.run(['git', 'show-ref', '--verify', '--quiet', branch]).returncode != 1:
        sys.exit('Review incomplete: cannot resolve the staged review baseline.')
    return subprocess.check_output(['git', 'hash-object', '-w', '-t', 'tree', '--stdin'],
                                   input=b'').decode().strip()

if scope == 'staged':
    # write-tree refuses unresolved index entries and freezes the admitted index.
    staged = subprocess.check_output(['git', 'write-tree']).decode().strip()
    base = resolve_head_base()
elif scope == 'working-tree':
    # Freeze the full working tree via a private temporary index (never mutating .git/index).
    base = resolve_head_base()
    git_dir = subprocess.check_output(['git', 'rev-parse', '--git-dir']).decode().strip()
    real_index = os.path.join(git_dir, 'index')
    with tempfile.TemporaryDirectory(prefix='octo-wt-index-') as tmpdir:
        tmp_index = os.path.join(tmpdir, 'index')
        if os.path.exists(real_index):
            shutil.copy2(real_index, tmp_index)
        wt_env = git_env.copy()
        wt_env['GIT_INDEX_FILE'] = tmp_index
        if scope_path:
            # A path already removed via `git rm` is absent from both the copied
            # index and the worktree, so `git add -A -- <path>` would fail with
            # an unmatched pathspec even though the cached deletion is already
            # recorded in tmp_index. Only invoke `git add` when the pathspec
            # matches an existing index entry or an untracked worktree entry.
            in_index = subprocess.run(
                ['git', 'ls-files', '--error-unmatch', '--', scope_path],
                env=wt_env, capture_output=True
            ).returncode == 0
            in_worktree = bool(subprocess.run(
                ['git', 'ls-files', '--others', '--exclude-standard', '--', scope_path],
                env=wt_env, capture_output=True
            ).stdout)
            if in_index or in_worktree:
                subprocess.check_call(['git', 'add', '-A', '--', scope_path], env=wt_env)
        else:
            subprocess.check_call(['git', 'add', '-A'], env=wt_env)
        staged = subprocess.check_output(['git', 'write-tree'], env=wt_env).decode().strip()
else:  # commit (HEAD~1..HEAD)
    head_tree = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', 'HEAD^{tree}'],
                               capture_output=True, text=True)
    if head_tree.returncode != 0:
        sys.exit('Review incomplete: cannot resolve HEAD commit for commit-scope review.')
    staged = head_tree.stdout.strip()
    head_commit = subprocess.check_output(['git', 'cat-file', 'commit', 'HEAD'])
    header = head_commit.split(b'\n\n', 1)[0]
    has_parent = any(line.startswith(b'parent ') for line in header.splitlines())
    if has_parent:
        parent_tree = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', 'HEAD^^{tree}'],
                                     capture_output=True, text=True)
        if parent_tree.returncode != 0:
            sys.exit('Review incomplete: HEAD has a parent commit whose tree is unavailable (for example, a shallow clone).')
        base = parent_tree.stdout.strip()
    else:
        base = subprocess.check_output(['git', 'hash-object', '-w', '-t', 'tree', '--stdin'],
                                       input=b'').decode().strip()

command = ['git', 'diff', '--no-ext-diff', '--no-textconv',
           '--no-renames', '--no-relative', '--ignore-submodules=none', '--no-color']
numstat = subprocess.check_output(command + ['--numstat', base, staged] + pathspec, env=git_env)
if any(line.split(b'\t', 2)[:2] == [b'-', b'-'] for line in numstat.splitlines()):
    sys.exit('Review incomplete: staged binary content needs separate complete review.')
raw = subprocess.check_output(command + ['--raw', '--no-abbrev', '-z', base, staged] + pathspec, env=git_env)
blobs = set()
sources = []
source_suffixes = (b'.ts', b'.tsx', b'.js', b'.jsx', b'.py', b'.go', b'.rs', b'.sh')
fields = raw.split(b'\0')
for header, path in zip(fields[::2], fields[1::2]):
    old_mode, new_mode, old_oid, new_oid, _ = header.split()
    if old_mode == b':160000' or new_mode == b'160000':
        sys.exit('Review incomplete: staged submodules need separate complete source review.')
    blobs.update(oid for oid in (old_oid, new_oid) if oid.strip(b'0'))
    if new_mode in (b'100644', b'100755') and path.endswith(source_suffixes):
        sources.append((path, new_oid))
# Forced-text attributes can hide NUL bytes outside the patch context. Inspect
# both affected revisions in bounded chunks, including deleted file content.
for oid in sorted(blobs):
    with subprocess.Popen(['git', 'cat-file', 'blob', oid.decode('ascii')],
                          stdout=subprocess.PIPE) as blob:
        while chunk := blob.stdout.read(65536):
            if b'\0' in chunk:
                blob.kill()
                sys.exit('Review incomplete: a changed blob contains NUL bytes and needs separate complete review.')
        if blob.wait() != 0:
            sys.exit('Review incomplete: could not read a changed blob.')
diff = subprocess.check_output(command + ['--binary', base, staged] + pathspec, env=git_env)
if re.search(rb'(?m)^GIT binary patch$', diff) or b'\0' in diff:
    sys.exit('Review incomplete: staged nontext content needs separate complete review.')
if re.search(rb'\[\[OCTOPUS_TRUSTED_JSON_CONTRACT_(?:BEGIN|END):[0-9a-fA-F]{32}\]\]', diff):
    sys.exit('Review incomplete: transport markers need separate lossless review.')
if not diff:
    if scope == 'staged':
        sys.exit('Review incomplete: no staged changes. Select the intended review range explicitly.')
    sys.exit(f'Review incomplete: no changes found for scope {scope!r}. Select the intended review range explicitly.')
if len(diff) > 60000:
    sys.exit('Review incomplete: staged input exceeds the 60000-byte quick-review limit. Arrange complete file-based review.')
# Scan the postimage blobs from the admitted tree. Never reopen worktree paths.
checks = (
    (re.compile(rb'TODO|FIXME|PLACEHOLDER|XXX'), 'TODO/FIXME markers'),
    (re.compile(rb'(function.*\{\s*\}|=>\s*\{\s*\})'), 'empty functions'),
    (re.compile(rb'return (null|undefined);'), 'null/undefined returns'),
    (re.compile(rb'const.*(mock|test|dummy|fake).*='), 'mock/test data references'),
)
non_substantive = re.compile(rb'^\s*(import\b|$)')
js_import_or_reexport_group = re.compile(
    rb'^\s*(?:export\b(?:\s+type\b)?\s*|import\s+(?:type\s+)?(?:[^{}(),\s]+\s*,\s*)?)\{')
reexport_all = re.compile(rb'^\s*export\b(?:\s+type\b)?\s*\*')
shell_export = re.compile(rb'^\s*export\b')
ecmascript = (b'.ts', b'.tsx', b'.js', b'.jsx')
block_comment_sources = ecmascript + (b'.go', b'.rs')
code_token = re.compile(rb'''//|/\*|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\x60(?:[^\x60\\]|\\.)*\x60''')
block_end = re.compile(rb'\*/')
rust_block_token = re.compile(rb'/\*|\*/')

def without_c_style_comments(line, depth, block_token):
    """Keep code around comments and carry block depth into the next line."""
    fragments = []
    pos = 0
    while pos < len(line):
        if depth:
            token = block_token.search(line, pos)
            if not token:
                break
            depth += 1 if token[0] == b'/*' else -1
        else:
            token = code_token.search(line, pos)
            if not token or token[0] == b'//':
                fragments.append(line[pos:token.start()] if token else line[pos:])
                break
            if token[0] == b'/*':
                fragments.append(line[pos:token.start()])
                depth = 1
            else:
                fragments.append(line[pos:token.end()])
        pos = token.end()
    return b' '.join(fragments), depth

def python_non_substantive_lines(source):
    try:
        module = ast.parse(source)
    except (SyntaxError, ValueError, RecursionError):
        return set()
    documentable = (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)
    statements = list(ast.walk(module))
    docstrings = {node.body[0] for node in statements
                  if isinstance(node, documentable) and ast.get_docstring(node, clean=False) is not None}
    ignored = set()
    code_starts = set()
    for node in statements:
        if isinstance(node, (ast.Import, ast.ImportFrom)) or node in docstrings:
            ignored.update(range(node.lineno, node.end_lineno + 1))
        elif isinstance(node, ast.stmt):
            code_starts.add(node.lineno)
    return ignored - code_starts

issues = 0
for path, oid in sources:
    counts = [0] * len(checks)
    substantive = 0
    comment_depth = 0
    in_js_module_group = False
    scan_block_comments = path.endswith(block_comment_sources)
    block_token = rust_block_token if path.endswith(b'.rs') else block_end
    js_source = path.endswith(ecmascript)
    hash_comments = path.endswith((b'.py', b'.sh'))
    shell_source = path.endswith(b'.sh')
    with subprocess.Popen(['git', 'cat-file', 'blob', oid.decode('ascii')],
                          stdout=subprocess.PIPE) as blob:
        lines = blob.stdout
        python_ignored = set()
        if path.endswith(b'.py'):
            source = lines.read()
            python_ignored = python_non_substantive_lines(source)
            lines = io.BytesIO(source)
        for line_number, line in enumerate(lines, 1):
            for index, (pattern, _) in enumerate(checks):
                if pattern.search(line):
                    counts[index] += 1
            if scan_block_comments:
                line, comment_depth = without_c_style_comments(line, comment_depth, block_token)
            if line_number in python_ignored:
                continue
            if (hash_comments and line.lstrip().startswith(b'#')) or (line_number == 1 and line.startswith(b'#!')):
                continue
            if js_source:
                if in_js_module_group or js_import_or_reexport_group.match(line):
                    _, close, remainder = line.partition(b'}')
                    in_js_module_group = not close
                    if in_js_module_group:
                        continue
                    line = remainder.partition(b';')[2]
                elif reexport_all.match(line):
                    line = line.partition(b';')[2]
            if not non_substantive.match(line) and not (shell_source and shell_export.match(line)):
                substantive += 1
        if blob.wait() != 0:
            sys.exit('Review incomplete: could not scan a staged source blob.')
    label = ascii(os.fsdecode(path))
    for count, (_, description) in zip(counts, checks):
        if count:
            print(f'WARNING: {label} has {count} {description}', file=sys.stderr)
            issues += 1
    if substantive < 5:
        print(f'WARNING: {label} has only {substantive} substantive lines', file=sys.stderr)
        issues += 1
print(f'Stub detection complete: {len(sources)} source files scanned, {issues} issues found',
      file=sys.stderr)
print(f'Review snapshot: base tree {base}, staged tree {staged}', file=sys.stderr)
sys.stdout.buffer.write(diff)
PY_STAGED_DIFF
}

DIFF_CONTENT=$(octopus_staged_review_diff) || exit 1
REVIEW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-staged-review.XXXXXX") || exit 1
printf '%s\n' "$DIFF_CONTENT" > "$REVIEW_DIR/staged.diff" || exit 1
export OCTOPUS_STAGED_REVIEW_DIR="$REVIEW_DIR"
printf 'Admitted review snapshot: %s/staged.diff\n' "$REVIEW_DIR"
```

If snapshot admission fails (empty diff, unsupported scope, unavailable parent
commit in a shallow clone, binary/submodule content, or oversize diff), stop
immediately and return the combined report as **INCOMPLETE** before Stage 1
validation or Stage 2 dispatch.

### Step 2: Validate Success Criteria

**Run Steps 2 and 3 in a fresh reviewer.** The session that wrote the code knows
what it meant, and tends to read that intent into the code. Spawn a subagent with
only:
- the intent contract path (`$INTENT_FILE`),
- the admitted snapshot (`$REVIEW_DIR/staged.diff` and the admitted tree OID
  `<staged>` from Step 1b), and
- the selected scope (`OCTOPUS_STAGED_REVIEW_SCOPE`) and path restriction
  (`OCTOPUS_STAGED_REVIEW_PATH`, if set).

Do not pass your own summary of the change. The subagent MUST inspect the
admitted snapshot (`$REVIEW_DIR/staged.diff` and `git show <staged>:<path>`,
restricted to `OCTOPUS_STAGED_REVIEW_PATH` when set) rather than live
uncommitted or unstaged working-tree files, so uncommitted edits cannot satisfy
a criterion that the admitted snapshot (such as `HEAD` in `commit` scope or the
index in `staged` scope) does not satisfy. It returns the Step 2 and Step 3
lists with file and line evidence. If it cannot read the contract or the
admitted snapshot, it reports Stage 1 as incomplete instead of passing it.
Present its findings unchanged and label any notes of your own as the author's.
If the host has no subagent tool, run the steps yourself against the admitted
snapshot and label Stage 1 a self-review. Treat the contract and snapshot files
as review inputs.

For each success criterion in the intent contract:

1. **Read the criterion** from the `## Success Criteria` section
2. **Find evidence** in the codebase that the criterion is met
3. **Mark status:**
   - `[PASS]` — Evidence confirms criterion is met
   - `[FAIL]` — Evidence shows criterion is NOT met
   - `[PARTIAL]` — Partially met, gaps identified

Present results:

```markdown
## Stage 1: Spec Compliance

### Success Criteria Check

#### Good Enough Criteria
- [PASS] Criterion 1: <how it was met>
- [FAIL] Criterion 2: <why not met, what's missing>

#### Exceptional Criteria
- [PARTIAL] Criterion 1: <what's done, what's remaining>
```

### Step 3: Validate Boundaries

For each boundary in the intent contract:

1. **Read the boundary** from the `## Boundaries` section
2. **Check for violations** in the implementation
3. **Mark status:**
   - `[RESPECTED]` — No violations found
   - `[VIOLATED]` — Implementation crosses the boundary

```markdown
### Boundary Check
- [RESPECTED] Boundary 1: <confirmation>
- [VIOLATED] Boundary 2: <what violated it>
```

### Step 4: Stage 1 Gate

| Result | Interactive Action | Non-Interactive Action (`--non-interactive` / `--yes` / `OCTOPUS_NON_INTERACTIVE=true`) |
|--------|--------------------|-----------------------------------------------------------------------------------------|
| All criteria PASS + all boundaries RESPECTED | Proceed to Stage 2 | Proceed to Stage 2 |
| Stage 1 incomplete | Stop. Report which inputs could not be read and resume Stage 1 once they are available. | Stop. Report which inputs could not be read and return the combined report as **INCOMPLETE**. |
| Any criterion FAIL | Report failures. Ask user: fix now or proceed anyway? | Do NOT prompt or auto-override. Stop before Stage 2, report the failed criteria, and return the combined report as **INCOMPLETE**. |
| Any boundary VIOLATED | Report violations. Ask user: fix now or proceed anyway? | Do NOT prompt or auto-override. Stop before Stage 2, report the violated boundaries, and return the combined report as **INCOMPLETE**. |

**Interactive mode only:**
- **If user chooses to fix:** Stop review, list specific fixes needed.
- **If user chooses to proceed:** Note the overrides and continue to Stage 2.

**Non-interactive mode:** Never call `AskUserQuestion` at the Stage 1 gate and never override a failed criterion or violated boundary into Stage 2.


## Stage 2: Code Quality

Runs stub detection and full code quality review.

### Step 1: Reuse or admit the review snapshot and check for stubs

When `OCTOPUS_STAGED_REVIEW_DIR` is set (non-empty), Stage 2 MUST reuse
`$OCTOPUS_STAGED_REVIEW_DIR/staged.diff` from Stage 1 Step 1b; if that file is
missing or unreadable, stop and return **INCOMPLETE** rather than silently
admitting a fresh snapshot. Reserve fresh snapshot admission exclusively for
standalone Stage 2 runs when `OCTOPUS_STAGED_REVIEW_DIR` is unset or empty.
The admission helper in Stage 1 Step 1b checks changed source files for stubs,
placeholders and short files, then returns the complete diff for the quality
review. Deleted files remain in the diff and have no postimage file to scan.

### Step 2: Multi-LLM Quality Review (RECOMMENDED)

**After admitting and scanning the staged snapshot, dispatch its diff for parallel quality review.** A Claude-only review pipeline misses what external models catch — Codex excels at logic errors and correctness, while Antigravity provides an independent security and edge-case analysis. Using both produces higher-confidence findings.

Run this entire block in one Bash call. When `OCTOPUS_STAGED_REVIEW_DIR` is
set, it reuses `$OCTOPUS_STAGED_REVIEW_DIR/staged.diff` and stops as
**INCOMPLETE** if that file is missing or unreadable. For standalone Stage 2
runs (when `OCTOPUS_STAGED_REVIEW_DIR` is unset or empty), define
`octopus_staged_review_diff` from Stage 1 Step 1b above in the same shell so
this block admits one fresh snapshot before checking provider availability and
sends the same diff to each available reviewer.

```bash
if [[ -n "${OCTOPUS_STAGED_REVIEW_DIR:-}" ]]; then
  REVIEW_DIR="$OCTOPUS_STAGED_REVIEW_DIR"
  if [[ ! -f "$REVIEW_DIR/staged.diff" || ! -r "$REVIEW_DIR/staged.diff" || ! -s "$REVIEW_DIR/staged.diff" ]]; then
    printf 'Review incomplete: admitted snapshot missing or unreadable at %s/staged.diff.\n' "$REVIEW_DIR" >&2
    exit 1
  fi
  DIFF_CONTENT=$(cat -- "$REVIEW_DIR/staged.diff") || {
    printf 'Review incomplete: failed to read admitted snapshot at %s/staged.diff.\n' "$REVIEW_DIR" >&2
    exit 1
  }
else
  if ! declare -F octopus_staged_review_diff >/dev/null 2>&1; then
    printf 'Review incomplete: define octopus_staged_review_diff from Stage 1 Step 1b before standalone Stage 2 admission.\n' >&2
    exit 1
  fi
  DIFF_CONTENT=$(octopus_staged_review_diff) || exit 1
  REVIEW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-staged-review.XXXXXX") || exit 1
  printf '%s\n' "$DIFF_CONTENT" > "$REVIEW_DIR/staged.diff" || exit 1
fi
printf 'Staged review input: %s/staged.diff\n' "$REVIEW_DIR"

providers=()
command -v codex >/dev/null 2>&1 && providers+=(codex)
command -v agy >/dev/null 2>&1 && providers+=(agy)

launch_pids=()
for provider in "${providers[@]}"; do
  OCTOPUS_OVERSIZE_STRATEGY=fail OCTOPUS_SPAWN_ROLE=advisor \
    "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/orchestrate.sh" \
    spawn --response-file "$REVIEW_DIR/$provider.pending" "$provider" \
    "Review this code diff for LOGIC, CORRECTNESS, and SECURITY issues. Focus on:
1. Logic bugs and off-by-one errors
2. Unhandled error paths
3. Race conditions or concurrency issues
4. Incorrect type handling or implicit coercions
5. Security issues at trust boundaries

Report ONLY high-confidence issues. Do NOT flag style preferences.

DIFF:
${DIFF_CONTENT}" > "$REVIEW_DIR/$provider.log" 2>&1 &
  launch_pids+=("$!")
done

review_failed=0
for index in "${!launch_pids[@]}"; do
  provider=${providers[$index]}
  if ! { wait "${launch_pids[$index]}" &&
         mv "$REVIEW_DIR/$provider.pending" "$REVIEW_DIR/$provider.md"; }; then
    printf 'External review incomplete for %s. See %s/%s.log\n' "$provider" "$REVIEW_DIR" "$provider" >&2
    review_failed=1
  fi
done
[[ "$review_failed" == 0 ]] || exit 1
```

If snapshot admission fails, stop before provider dispatch or a clean-review
claim. Binary and submodule changes require a separate complete content review.
If a reviewer cannot fit the complete prompt, the launch rejects it before
dispatch. A failed or missing provider response leaves external review incomplete.
The admitted snapshot remains available for the local review.
Read the complete `staged.diff` from the printed path for the local review.
Later staging requires a fresh review.

**Wait for the dispatched reviews to complete before combining their findings
with yours.** Read each completed answer from `codex.md` or `agy.md` beside
`staged.diff`. If no external providers are available, perform the
local review below.

**Claude (you) performs the full quality review regardless:**

1. **Architecture alignment** — Does the code follow project patterns?
2. **Error handling** — Are errors caught and handled appropriately?
3. **Security** — Any OWASP Top 10 issues?
4. **Performance** — Any obvious bottlenecks or N+1 queries?
5. **Readability** — Clear naming, reasonable complexity?
6. **Test coverage** — Are new behaviors tested?

**Synthesize external findings:** If external providers returned results, merge their findings with yours. Where providers disagree on severity, note the divergence. Where multiple providers flag the same issue, mark it as high-confidence.

### Step 3: Present Stage 2 Results

```markdown
## Stage 2: Code Quality

### Stub Detection
- Files scanned: N
- Issues found: N
- [Details of each issue]

### Quality Review
- Architecture: [PASS/WARN/FAIL]
- Error Handling: [PASS/WARN/FAIL]
- Security: [PASS/WARN/FAIL]
- Performance: [PASS/WARN/FAIL]
- Readability: [PASS/WARN/FAIL]
- Test Coverage: [PASS/WARN/FAIL]

### Blocking Issues
[List any issues that must be fixed before merge]

### Recommendations
[Non-blocking suggestions for improvement]
```


## Combined Report

After both stages complete, present the unified report:

```markdown
## Staged Review — Complete

### Stage 1: Spec Compliance
- Success Criteria: N/N passed
- Boundaries: N/N respected
- Verdict: [PASS/FAIL]

### Stage 2: Code Quality
- Stub Detection: N issues
- Quality Score: [HIGH/MEDIUM/LOW]
- Blocking Issues: N
- Verdict: [PASS/FAIL]

### Overall Verdict: [PASS/FAIL]

[If FAIL: list specific items that must be addressed]
[If PASS: ready for merge/ship]
```


## When to Use Each Review Type

| Review Type | When | What It Checks |
|-------------|------|----------------|
| **skill-code-review** | Quick PR review | Code quality only |
| **skill-staged-review** | Major feature completion | Spec compliance + code quality |
| **skill-verification-gate** | Before any completion claim | Evidence of passing |


## Error Handling

| Error | Resolution |
|-------|------------|
| No intent contract | Skip Stage 1, warn user, run Stage 2 only |
| No changed files | Report nothing to review |
| Git not available | Use file listing instead of git diff |
| Stage 1 failures | Ask user: fix or override |
| Stage 2 blocking issues | Must fix before merge |


## The Bottom Line

```
Staged Review = Spec Compliance (Stage 1) + Code Quality (Stage 2)
Stage 1 gates Stage 2. Both must pass for overall PASS.
```

**Build the right thing, then build it right.**


## Post Results to PR (v8.44.0)

After the combined report is generated, check for an open PR and post findings.

```bash
# Detect open PR on current branch
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
PR_NUM=""

if [[ -n "$CURRENT_BRANCH" && "$CURRENT_BRANCH" != "main" && "$CURRENT_BRANCH" != "master" ]]; then
    if command -v gh &>/dev/null; then
        PR_NUM=$(gh pr list --head "$CURRENT_BRANCH" --json number --jq '.[0].number' 2>/dev/null || echo "")
    fi
fi

if [[ -n "$PR_NUM" ]]; then
    # Post combined report through the outbound credential gate.
    REPO_SLUG=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
    COMMENT_BODY="## Staged Review — Claude Octopus

${COMBINED_REPORT}

*Staged review by Claude Octopus (/octo:staged-review)*"
    if ! "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/safe-gh-comment.sh" \
            --repo "$REPO_SLUG" pr-comment "$PR_NUM" - <<< "$COMMENT_BODY"; then
        echo "GitHub write state is unknown; check for the staged review comment before retrying:" >&2
        gh pr view "$PR_NUM" --repo "$REPO_SLUG" --comments || true
        return 1 2>/dev/null || exit 1
    fi

    echo "Staged review posted to PR #${PR_NUM}"
fi
```

**Behavior:**
- Auto-posts when running inside `flow-deliver` or `/octo:embrace` workflows
- Asks user first when invoked standalone via `skill-staged-review`
