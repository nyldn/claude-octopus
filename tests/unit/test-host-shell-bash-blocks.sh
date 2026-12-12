#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: host shell blocks, temp isolation and shell status hygiene.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   host-shell-bash-blocks
#   test-temp-isolation
#   stdin-timeout-guards
#   grep-c-arithmetic
#   seteleak-kill-wait-751

octo_groups=(host-shell-bash-blocks test-temp-isolation stdin-timeout-guards grep-c-arithmetic seteleak-kill-wait-751)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
host-shell-bash-blocks)
# Hosts run a command's shell blocks in the user's login shell: Claude Code's
# Bash tool uses zsh on macOS. Libraries that need bash refuse any other shell,
# and every block that loads one, or calls one of its functions, runs itself
# under bash. Blocks that share shell state use an in-place wrapper under
# Bash. Standalone blocks can start a fresh Bash process.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "host shell bash blocks"

GUARD_TEXT='must be sourced from bash'
BASH_ONLY_LIBS=()
while IFS= read -r lib; do
    BASH_ONLY_LIBS+=("$lib")
done < <(cd "$PROJECT_ROOT" && grep -rlF --include='*.sh' "$GUARD_TEXT" scripts | sort)

test_case "the bash-only libraries are found by their guard"
expected="scripts/context-manager.sh scripts/lib/consultative-advisors.sh scripts/lib/provider-allowlist.sh"
found="${BASH_ONLY_LIBS[*]:-}"
missing=""
for lib in $expected; do
    [[ " $found " == *" $lib "* ]] || missing+="$lib "
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "no bash guard in: $missing(found: ${found:-none})"
fi

test_case "a bash-only library sourced from zsh names the fix"
if command -v zsh >/dev/null 2>&1; then
    wrong=""
    for lib in ${BASH_ONLY_LIBS[@]+"${BASH_ONLY_LIBS[@]}"}; do
        rc=0
        err="$(cd "$TEST_TMP_DIR" && zsh -fc 'source "$1"' zsh "$PROJECT_ROOT/$lib" 2>&1 >/dev/null)" || rc=$?
        if [[ "$rc" -eq 0 || "$err" != *"$GUARD_TEXT"* ]]; then
            wrong+="$lib (rc=$rc: $(printf '%s' "$err" | head -2 | tr '\n' '|')) "
        fi
    done
    if [[ -z "$wrong" ]]; then
        test_pass
    else
        test_fail "$wrong"
    fi
else
    test_skip "zsh not installed"
fi

test_case "a bash-only library still sources from bash"
wrong=""
for lib in ${BASH_ONLY_LIBS[@]+"${BASH_ONLY_LIBS[@]}"}; do
    rc=0
    err="$(cd "$TEST_TMP_DIR" && HOME="$TEST_TMP_DIR" bash -c 'source "$1"' bash "$PROJECT_ROOT/$lib" 2>&1 >/dev/null)" || rc=$?
    if [[ "$rc" -ne 0 || "$err" == *"$GUARD_TEXT"* ]]; then
        wrong+="$lib (rc=$rc: $(printf '%s' "$err" | head -2 | tr '\n' '|')) "
    fi
done
if [[ -z "$wrong" ]]; then
    test_pass
else
    test_fail "$wrong"
fi

test_case "every block that loads a bash-only library runs under bash"
cat > "$TEST_TMP_DIR/scan-blocks.py" <<'CHECK'
import pathlib
import re
import sys
import textwrap

root = pathlib.Path(sys.argv[1])
libs = [root / lib for lib in sys.argv[2:]]
wrapper = 'if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<\'OCTO_BASH\''
standalone_wrapper = 'OCTO_ALLOWED_PROVIDERS="${OCTO_ALLOWED_PROVIDERS:-}" bash <<\'OCTO_BASH\''

lib_names = {lib.name for lib in libs}
functions = {}
for lib in libs:
    for name in re.findall(r'(?m)^(octo_[A-Za-z0-9_]+)\s*\(\)\s*\{', lib.read_text()):
        functions[name] = lib.name
source_re = re.compile(r'(?m)^\s*(?:if\s+!?\s*)?(?:source|\.)\s+"?([^"\s]+)')
assign_re = re.compile(r'(?m)^\s*([A-Za-z_][A-Za-z0-9_]*)="?[^"\n]*/([A-Za-z0-9_.-]+\.sh)"?\s*$')
call_re = re.compile(r'\b(' + '|'.join(sorted(functions)) + r')\b') if functions else None


def sourced_libs(block):
    paths = dict(assign_re.findall(block))
    names = set()
    for target in source_re.findall(block):
        variable = re.fullmatch(r'\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?', target)
        name = paths.get(variable.group(1), '') if variable else target.rsplit('/', 1)[-1]
        if name in lib_names:
            names.add(name)
    return names

documents = []
for pattern in ('commands/*.md', 'skills/*/SKILL.md', '.claude/skills/*/SKILL.md',
                '.cursor-plugin/commands/*.md'):
    documents.extend(sorted(root.glob(pattern)))

nested_heredoc_re = re.compile(r"<<-?'([A-Za-z_][A-Za-z0-9_]*)'\n.*?\n\1\n", re.S)
reference_re = re.compile(r'\$\{?([A-Za-z_][A-Za-z0-9_]*)')
assigned_re = re.compile(r'(?:^|[\s;!(])([A-Za-z_][A-Za-z0-9_]*)=')
loop_re = re.compile(r'\bfor\s+([A-Za-z_][A-Za-z0-9_]*)\s+in\b')
read_re = re.compile(r'\bread((?:\s+[^\s;|<>]+)+)')
environment = {'HOME', 'TMPDIR', 'PATH'}
environment_prefixes = ('CLAUDE_', 'CODEX_', 'OCTOPUS_', 'OCTO_')


def unset_inputs(block, wrapper_line):
    prefix, body = block.split(wrapper_line, 1)
    body = body.rsplit('OCTO_BASH', 1)[0]
    body = nested_heredoc_re.sub('\n', body)
    assigned = set(assigned_re.findall(body)) | set(loop_re.findall(body))
    assigned |= set(re.findall(r'(?m)^export ([A-Za-z_][A-Za-z0-9_]*)=', prefix))
    for names in read_re.findall(body):
        assigned |= {name for name in names.split()
                     if re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', name)}
    return sorted(name for name in set(reference_re.findall(body)) - assigned
                  if name not in environment and not name.startswith(environment_prefixes))


problems = []
checked = 0
for document in documents:
    lines = document.read_text().split('\n')
    i = 0
    prose_start = 0
    while i < len(lines):
        if not re.match(r'^\s*```bash\s*$', lines[i]):
            if re.match(r'^\s*```', lines[i]):
                prose_start = i + 1
            i += 1
            continue
        start = i
        j = i + 1
        while j < len(lines) and not re.match(r'^\s*```\s*$', lines[j]):
            j += 1
        block = textwrap.dedent('\n'.join(lines[start + 1:j]))
        prose = '\n'.join(lines[prose_start:start])
        i = j + 1
        prose_start = i
        where = f'{document.relative_to(root)}:{start + 1}'
        code = [line for line in block.split('\n')
                if line.strip() and not line.lstrip().startswith('#')]
        wrapper_line = next((line for line in (wrapper, standalone_wrapper) if line in code), None)
        prefix = block.split(wrapper_line, 1)[0] if wrapper_line else ''
        prefix_code = [line for line in prefix.splitlines()
                       if line.strip() and not line.lstrip().startswith('#')]
        wrapped = (wrapper_line is not None and code[-1] == 'OCTO_BASH'
                   and all(re.match(r'^export [A-Za-z_][A-Za-z0-9_]*=', line)
                           for line in prefix_code))
        if wrapped:
            missing = [name for name in unset_inputs(block, wrapper_line)
                       if 'Export' not in prose or f'`{name}`' not in prose]
            if missing:
                problems.append(f'input: {where}: uses {", ".join(missing)} without setting it '
                                'inside the heredoc or naming it for export before the block')
        sourced = sourced_libs(block)
        called = set(call_re.findall(block)) if call_re else set()
        if not sourced and not called:
            continue
        checked += 1
        if not wrapped:
            problems.append(f'wrap: {where}: not wrapped to run under bash')
        unsourced = sorted({functions[name] for name in called} - sourced)
        if unsourced:
            problems.append(f'wrap: {where}: calls functions from {", ".join(unsourced)} without sourcing it')

if checked < 9:
    problems.append(f'wrap: only {checked} blocks load a bash-only library; the scan is not finding them')
print('\n'.join(problems))
CHECK
rc=0
report="$(python3 "$TEST_TMP_DIR/scan-blocks.py" "$PROJECT_ROOT" ${BASH_ONLY_LIBS[@]+"${BASH_ONLY_LIBS[@]}"})" || rc=$?
wrap_report="$(grep '^wrap: ' <<< "$report" || true)"
if [[ "$rc" -eq 0 && -z "$wrap_report" ]]; then
    test_pass
else
    test_fail "rc=$rc $(printf '%s' "$wrap_report" | tr '\n' '|')"
fi

# Under zsh a wrapped block is a separate bash process, which sees only exported
# variables, and no host shell keeps variables between tool calls. A value set
# outside the heredoc, or by an earlier block, is empty inside it.
test_case "every wrapped block sets its inputs inside the heredoc or names them for export"
input_report="$(grep '^input: ' <<< "$report" || true)"
if [[ "$rc" -eq 0 && -z "$input_report" ]]; then
    test_pass
else
    test_fail "rc=$rc $(printf '%s' "$input_report" | tr '\n' '|')"
fi

# A heredoc inside $( ... ) is re-parsed by bash 3.2 (macOS /bin/bash), which
# joins backslash-continued lines and misreads quotes, so the wrapper reads its
# block with a plain $(cat). The block below carries both.
IFS= read -r -d '' WRAPPED_BLOCK <<'BLOCK' || true
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
BLOCK_VALUE="${OUTER_VALUE:-unset}"
joined=$(printf '%s|' one \
    two)
case "$joined" in
    'one|two|') shape=kept ;;
    *) shape="changed:$joined" ;;
esac
note="it's (unbalanced"
printf 'bash=%s value=%s shape=%s note=%s\n' "${BASH_VERSION:+yes}" "$BLOCK_VALUE" "$shape" "$note"
OCTO_BASH
BLOCK
EXPECTED_LINE="bash=yes value=VALUE shape=kept note=it's (unbalanced"

test_case "the wrapper runs a block under bash from zsh, byte-exact"
if command -v zsh >/dev/null 2>&1; then
    rc=0
    out="$(cd "$TEST_TMP_DIR" && OUTER_VALUE=VALUE zsh -fc "$WRAPPED_BLOCK" 2>&1)" || rc=$?
    if [[ "$rc" -eq 0 && "$out" == "$EXPECTED_LINE" ]]; then
        test_pass
    else
        test_fail "rc=$rc output: $out"
    fi
else
    test_skip "zsh not installed"
fi

test_case "under bash the wrapper evaluates the block in the calling shell"
rc=0
out="$(cd "$TEST_TMP_DIR" && bash -c "OUTER_VALUE=VALUE
$WRAPPED_BLOCK
printf 'after=%s\n' \"\$BLOCK_VALUE\"" 2>&1)" || rc=$?
if [[ "$rc" -eq 0 && "$out" == "$EXPECTED_LINE"$'\n'"after=VALUE" ]]; then
    test_pass
else
    test_fail "rc=$rc output: $(printf '%s' "$out" | tr '\n' '|')"
fi

test_case "the wrapper passes a failing block's exit status to the host shell"
failing="$(printf '%s\n' "${WRAPPED_BLOCK%%$'\n'*}" 'exit 7' 'OCTO_BASH')"
expected="bash=7 "
command -v zsh >/dev/null 2>&1 && expected+="zsh=7 "
statuses=""
for shell in bash zsh; do
    command -v "$shell" >/dev/null 2>&1 || continue
    rc=0
    (cd "$TEST_TMP_DIR" && "$shell" -c "$failing") >/dev/null 2>&1 || rc=$?
    statuses+="$shell=$rc "
done
if [[ "$statuses" == "$expected" ]]; then
    test_pass
else
    test_fail "statuses: $statuses (expected $expected)"
fi

test_case "user values in wrapped recipes remain literal shell data"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LITERAL'
import pathlib
import re
import shlex
import subprocess
import sys

root, scratch = map(pathlib.Path, sys.argv[1:])
marker = scratch / 'unexpected-expansion'
payload = f'''a 'single' and "double" quote; $HOME $(touch {marker}) `touch {marker}`
OCTO_BASH
touch {marker}
second line \\ final'''
wrapper = 'if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<\'OCTO_BASH\''
targets = {
    '.claude/skills/flow-define/SKILL.md': ['USER_REQUEST', 'user_flow', 'approach', 'out_of_scope'],
    '.claude/skills/skill-debate/SKILL.md': ['QUESTION', 'CONTEXT', 'MAX_WORDS', 'DEBATE_DIR', 'ADVISORS', 'REQUIRED_EXTERNAL_ADVISORS', 'SUCCESSFUL_EXTERNAL_ADVISORS', 'HOST_ADVISOR_SUCCESS'],
    'commands/brainstorm.md': ['TOPIC', 'SUCCESSFUL_EXTERNAL_ADVISORS', 'HOST_ADVISOR_SUCCESS'],
}
for source, names in list(targets.items()):
    if source.startswith('.claude/'):
        targets[source.removeprefix('.claude/')] = names
targets['.cursor-plugin/commands/octo-brainstorm.md'] = targets['commands/brainstorm.md']
for source, names in targets.items():
    text = (root / source).read_text()
    for name in names:
        assignments = re.findall(rf'(?m)^(?:export )?{name}=(.*)$', text)
        literals = [value for value in assignments if value.startswith(('"[', "'[")) or 'Should we use Redis' in value]
        assert literals, (source, name, 'missing input assignment')
        for literal in literals:
            # Insert exactly the quote-escaped contents of the value into the
            # recipe's existing quote delimiters. The old double quotes execute
            # command substitutions; single quotes preserve every byte.
            quoted = shlex.quote(payload)
            assignment = 'export ' + name + '=' + literal[0] + quoted[1:-1] + literal[-1]
            # Execute the complete production wrapper. Its input assignment must
            # precede the heredoc, not become part of its shell source.
            blocks = re.findall(r'```bash\n(.*?)\n```', text, re.S)
            block = next(block for block in blocks if f'{name}={literal}' in block)
            if wrapper in block:
                prefix, body = block.split(wrapper, 1)
                assert f'export {name}={literal}' in prefix, (source, name, 'input inside heredoc')
            program = assignment + '\n' + wrapper + '\nprintf %s "$' + name + '"\nOCTO_BASH\n'
            result = subprocess.run(['bash', '-c', program], capture_output=True, text=True)
            assert result.returncode == 0 and result.stdout == payload, (source, name, result.stderr, result.stdout)
            assert not marker.exists(), (source, name, 'executed input')
# Also execute the entire Define recipe against an inert context manager.
plugin = scratch / 'literal-plugin'
(plugin / 'scripts').mkdir(parents=True)
(plugin / 'scripts/context-manager.sh').write_text(
    'create_templated_context() { printf %s "$USER_REQUEST" > "$OCTO_LITERAL_CAPTURE"; }\n')
text = (root / '.claude/skills/flow-define/SKILL.md').read_text()
block = next(block for block in re.findall(r'```bash\n(.*?)\n```', text, re.S)
             if 'USER_REQUEST=' in block)
block = re.sub(r'(?m)^((?:export )?USER_REQUEST=).*$',
               lambda match: match[1] + shlex.quote(payload), block)
import os
capture = scratch / 'literal-request'
environment = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), OCTO_LITERAL_CAPTURE=str(capture))
result = subprocess.run(['bash', '-c', block], env=environment, capture_output=True, text=True)
assert result.returncode == 0 and capture.read_text() == payload, (result.returncode, result.stderr)
assert not marker.exists(), 'heredoc collision executed a host command'
PY_LITERAL
then
    test_pass
else
    test_fail "a recipe expanded or altered user input"
fi

test_case "debate setup receives settings in a fresh shell"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_HANDOFF'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

root, scratch = map(Path, sys.argv[1:])
plugin = scratch / 'handoff-plugin'
(plugin / 'scripts/lib').mkdir(parents=True)
(plugin / 'scripts/helpers').mkdir()
(plugin / 'scripts/lib/consultative-advisors.sh').write_text(
    'octo_consultative_host_allowed() { return 0; }\n'
    'octo_consultative_required_external_count() { echo 1; }\n')
selector = plugin / 'scripts/helpers/select-fleet-advisors.sh'
selector.write_text('#!/bin/sh\nprintf "%s\\n" "codex,agy"\n')
selector.chmod(0o755)
for source in ('.claude/skills/skill-debate/SKILL.md', 'skills/skill-debate/SKILL.md'):
    text = (root / source).read_text()
    blocks = re.findall(r'```bash\n(.*?)\n```', text, re.S)
    fleet = next(block for block in blocks if 'export QUESTION=' in block and 'ROUNDS=3' in block)
    setup = next(block for block in blocks if 'PY_DEBATE_STATE' in block)
    environment = {key: os.environ[key] for key in ('PATH', 'HOME')}
    environment['CLAUDE_PLUGIN_ROOT'] = str(plugin)
    result = subprocess.run(['bash', '-c', fleet], env=environment, capture_output=True, text=True)
    assert result.returncode == 0, (source, result.stderr)
    settings = dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)
    assert settings.get('ROUNDS') == '3' and settings.get('STYLE') == 'thorough', (source, settings)
    inputs = dict(settings, DEBATE_MODE='blinded', QUESTION="What's the cache?\nKeep $HOME literal", USER_GOAL='choose',
                  USER_PRIORITY='correctness', USER_CONSTRAINTS='offline')
    for name in ('QUESTION', 'ROUNDS', 'STYLE', 'DEBATE_MODE', 'ADVISORS',
                 'USER_GOAL', 'USER_PRIORITY', 'USER_CONSTRAINTS'):
        assert re.search(rf'(?m)^{name}=', setup), (source, 'missing handoff', name)
        setup = re.sub(rf'(?m)^{name}=.*$', lambda match: name + '=' + shlex.quote(inputs[name]), setup)
    directory = scratch / ('setup-native' if source.startswith('.claude') else 'setup-generated')
    setup = re.sub(r'(?m)^DEBATE_BASE_DIR=.*$', lambda match: 'DEBATE_BASE_DIR=' + shlex.quote(str(directory)), setup)
    result = subprocess.run(['bash', '-c', setup], env=environment, capture_output=True, text=True)
    assert result.returncode == 0, (source, result.stderr)
    handoff, separator, path = result.stdout.strip().partition('=')
    assert (handoff, separator) == ('DEBATE_DIR', '='), (source, result.stdout)
    debate = Path(path)
    assert debate.parent == directory, (source, debate)
    state = json.loads((debate / 'state.json').read_text())
    assert state['debate_id'] == debate.name, (source, state)
    assert state['rounds_total'] == 3 and state['question'] == inputs['QUESTION'], (source, state)
    assert state['mode'] == 'blinded', (source, state)
    assert state['advisors'] == ['codex', 'agy'] and state['user_context']['goal'] == 'choose', (source, state)
    context = (debate / 'context.md').read_text()
    assert '**Style**: thorough' in context and '**Mode**: blinded' in context
PY_HANDOFF
then
    test_pass
else
    test_fail "debate settings were lost between separate shell invocations"
fi

test_case "non-Bash wrappers preserve an unexported provider allowlist"
if python3 -I - "$PROJECT_ROOT" <<'PY_ALLOWLIST'
import os
from pathlib import Path
import subprocess
import sys
root = Path(sys.argv[1])
for tree in ('.claude/skills', 'skills'):
    source = (root / tree / 'flow-define/SKILL.md').read_text()
    wrapper = next(line for line in source.splitlines() if line.startswith('if [ -n "${BASH_VERSION:-}" ]; then eval'))
    program = "OCTO_ALLOWED_PROVIDERS='codex agy'\n" + wrapper + '\nprintf %s "${OCTO_ALLOWED_PROVIDERS-unset}"\nOCTO_BASH\n'
    environment = dict(os.environ)
    environment.pop('OCTO_ALLOWED_PROVIDERS', None)
    environment.pop('BASH_VERSION', None)
    result = subprocess.run(['sh', '-c', program], env=environment, capture_output=True, text=True)
    assert result.returncode == 0 and result.stdout == 'codex agy', (tree, result.stdout, result.stderr)
    result = subprocess.run(['sh', '-c', 'readonly ' + program], env=environment, capture_output=True, text=True)
    assert result.returncode == 0 and result.stdout == 'codex agy', (tree, 'readonly', result.stdout, result.stderr)
PY_ALLOWLIST
then test_pass; else test_fail "the Bash child lost the explicit provider allowlist"; fi

test_case "debate response reading, quality and synthesis restore their directory in fresh shells"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ROUNDS'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
for tree in ('.claude/skills', 'skills'):
    source = (root / tree / 'skill-debate/SKILL.md').read_text()
    for heading, kind in (('#### 5.3:', 'analysis'), ('#### 5.4:', 'quality'), ('### Step 6:', 'synthesis')):
        section = source.split(heading, 1)[1]
        block = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            directory = Path(temporary) / "quoted ' debate"
            (directory / 'rounds').mkdir(parents=True)
            (directory / 'state.json').write_text(json.dumps({'mode': 'cross-critique', 'rounds_total': 1}))
            (directory / 'rounds/r001_codex.md').write_text('codex [source]\n```code\nanswer\n```\n')
            question = "What's the cache? Keep $HOME literal"
            for name, value in [('DEBATE_DIR', str(directory)), ('QUESTION', question)]:
                block = re.sub(rf'(?m)^{name}=.*$', lambda match: name + '=' + shlex.quote(value), block)
            environment = dict(os.environ)
            environment.pop('DEBATE_DIR', None)
            environment.pop('QUESTION', None)
            if kind == 'quality':
                block += '\nprintf "quality=%s\\n" "$quality_score"'
            result = subprocess.run(['bash', '-uc', block], cwd=temporary, env=environment,
                                    capture_output=True, text=True, timeout=5)
            assert result.returncode == 0, (tree, kind, result.stderr)
            if kind == 'analysis':
                assert 'codex [source]' in result.stdout, (tree, kind, result.stdout)
                assert not (directory / 'rounds/r001_claude.md').exists(), (tree, kind)
            elif kind == 'quality':
                assert 'quality=75' in result.stdout, (tree, kind, result.stdout, result.stderr)
            else:
                assert '# Final Synthesis: ' + question in (directory / 'synthesis.md').read_text(), (tree, kind)
PY_ROUNDS
then test_pass; else test_fail "a later debate step lost its run directory"; fi

test_summary
;;
test-temp-isolation)
# Verify private TMPDIR support without sharing parent and nested fixture roots.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/tests/helpers/test-framework.sh"
test_suite "Test temporary directory isolation"
test_case "fixture placement, relative bases, nested cleanup, and explicit overrides"
if python3 - "$ROOT" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
with tempfile.TemporaryDirectory(prefix='octopus-framework-temp-') as base:
    child = Path(base) / 'child.sh'
    child.write_text('''set -eu
unset TEST_TMP_DIR
source "$1/tests/helpers/test-framework.sh"
test_suite nested >/dev/null
printf '%s' "$TEST_TMP_DIR"
''')
    parent = Path(base) / 'parent.sh'
    parent.write_text('''set -eu
unset TEST_TMP_DIR
source "$1/tests/helpers/test-framework.sh"
test_suite parent >/dev/null
[[ "$TEST_TMP_DIR" == "${TMPDIR%/}/"* && "$TEST_TMP_DIR" != *//* ]] || exit 11
mkdir -p "$TEST_TMP_DIR"
touch "$TEST_TMP_DIR/parent-marker"
child_root="$(bash "$2" "$1")"
[[ "$child_root" == "${TMPDIR%/}/"* && "$child_root" != "$TEST_TMP_DIR" ]] || exit 12
[[ ! -d "$child_root" && -f "$TEST_TMP_DIR/parent-marker" ]] || exit 13
printf '%s' "$TEST_TMP_DIR"
''')
    for supplied in [base, base + '/']:
        result = subprocess.run(['bash', str(parent), str(root), str(child)],
                                env=dict(os.environ, TMPDIR=supplied), text=True,
                                capture_output=True, check=True)
        assert not Path(result.stdout).exists(), 'parent cleanup did not run'
    explicit = str(Path(base) / 'explicit')
    result = subprocess.run(['bash', '-c', 'source "$1"; printf "%s" "$TEST_TMP_DIR"',
                             'test', str(root / 'tests/helpers/test-framework.sh')],
                            env=dict(os.environ, TMPDIR=base, TEST_TMP_DIR=explicit),
                            text=True, capture_output=True, check=True)
    assert result.stdout == explicit, 'explicit override was changed'
    launch = Path(base) / 'launch'
    (launch / 'relative-tmp').mkdir(parents=True)
    moved = launch / 'elsewhere'
    moved.mkdir()
    relative = Path(base) / 'relative.sh'
    relative.write_text('''set -eu
unset TEST_TMP_DIR
source "$1/tests/helpers/test-framework.sh"
test_suite relative >/dev/null
[[ "$TEST_TMP_DIR" == /* ]] || exit 21
decoy="$2/relative-tmp/$(basename "$TEST_TMP_DIR")"
mkdir -p "$decoy"
touch "$decoy/preserve"
printf '%s' "$TEST_TMP_DIR"
cd "$2"
''')
    result = subprocess.run(['bash', str(relative), str(root), str(moved)], cwd=launch,
                            env=dict(os.environ, TMPDIR='relative-tmp'),
                            text=True, capture_output=True, check=True)
    original = Path(result.stdout)
    assert original.parent == (launch / 'relative-tmp').resolve(), 'relative base was not anchored'
    assert not original.exists(), 'fixture survived cleanup after changing directory'
    assert (moved / 'relative-tmp' / original.name / 'preserve').is_file(), 'cleanup removed a different directory'
PY
then
    test_pass
else
    test_fail "temporary fixture ownership or cleanup regression"
fi
test_summary
;;
stdin-timeout-guards)
# Tests for stdin timeout guards — verify all hook files use timeout-guarded cat reads
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "stdin timeout guards — verify all hook files use timeout-guarded cat reads"

HOOKS_DIR="$PROJECT_ROOT/hooks"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Verify timeout-guarded cat in each hook file ────────────────────────────

# Note: octopus-statusline.sh is excluded — Claude Code cancels in-flight statusline
# scripts on new updates, so timeout guard is unnecessary there (removed in v9.7.4).
for hook in context-reinforcement.sh context-awareness.sh user-prompt-submit.sh \
            subagent-result-capture.sh budget-gate.sh task-completion-checkpoint.sh; do
    hook_file="$HOOKS_DIR/$hook"
    if [[ ! -f "$hook_file" ]]; then
        fail "$hook exists" "file not found: $hook_file"
        continue
    fi

    if grep -q 'timeout.*cat' "$hook_file" 2>/dev/null; then
        pass "$hook has timeout-guarded cat"
    else
        fail "$hook has timeout-guarded cat" "no 'timeout.*cat' pattern found"
    fi
done

# ── Verify no bare INPUT=$(cat) without timeout remains ─────────────────────

for hook in context-reinforcement.sh octopus-statusline.sh user-prompt-submit.sh \
            subagent-result-capture.sh task-completion-checkpoint.sh; do
    hook_file="$HOOKS_DIR/$hook"
    [[ ! -f "$hook_file" ]] && continue

    # Match bare cat without timeout while skipping comments. Keep this in one
    # process: `grep -v | grep -q` is racy under pipefail when grep exits early.
    if awk '!/^[[:space:]]*#/ && /\$\(cat\)$|=\$\(cat\)/ { found = 1 } END { exit !found }' \
        "$hook_file" 2>/dev/null; then
        fail "$hook has no bare cat" "found unguarded \$(cat)"
    else
        pass "$hook has no bare cat"
    fi
done

# ── budget-gate uses timeout on cat drain ───────────────────────────────────

if awk '!/^[[:space:]]*#/ && /timeout.*cat.*dev\/null/ { found = 1 } END { exit !found }' \
    "$HOOKS_DIR/budget-gate.sh" 2>/dev/null; then
    pass "budget-gate.sh drains stdin with timeout"
else
    fail "budget-gate.sh drains stdin with timeout" "expected timeout cat > /dev/null pattern"
fi
test_summary
;;
grep-c-arithmetic)
# `grep -c ... || echo 0` breaks arithmetic on no-match (#786, #787).
#
# grep -c prints "0" AND exits 1 when nothing matches, so the `||` fires and
# appends a second zero. The variable becomes the two-line value $'0\n0', and
# the next numeric comparison dies:
#
#     hooks/done-criteria.sh: line 69: [[: 0
#     0: syntax error in expression (error token is "0")
#
# Reported twice against 9.60.0 on macOS Bash 3.2.57, in two different hooks
# that both run on ordinary user input: done-criteria.sh on any prompt over 30
# characters with no bullet lines, and output-compressor.sh on any verbose
# output with no timestamps.
#
# The correct form puts the fallback on the assignment, not inside the command
# substitution, so a no-match leaves a single clean zero:
#
#     n=$(grep -c ...) || n=0
#
# scripts/lib/heuristics.sh:24 already documented this exact trap and fixed it
# locally with safe_count(); the pattern survived everywhere else. This suite
# is the repo-wide guard that comment could not be.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "grep -c arithmetic safety (#786, #787)"

# Demonstrates the trap itself, so the suite documents why the rule exists
# rather than just asserting a grep. If a future bash makes grep -c exit 0 on
# no-match this fails loudly and the rule can be revisited.
test_case "the broken idiom really does produce a two-line value"
broken="$(echo "haystack" | grep -c "needle" || echo 0)"
if [[ "$broken" == *$'\n'* ]]; then
    test_pass
else
    test_fail "expected \$'0\\n0' from the broken idiom, got '${broken}' — the premise of this suite no longer holds"
fi

test_case "the corrected idiom produces a single usable zero"
fixed="$(echo "haystack" | grep -c "needle")" || fixed=0
if [[ "$fixed" == "0" ]] && [[ "$fixed" -eq 0 ]] 2>/dev/null; then
    test_pass
else
    test_fail "corrected idiom yielded '${fixed}', which is not arithmetic-safe"
fi

# The guard. Scans shipped code; tests/ is excluded because a miscount there
# fails the test that owns it rather than corrupting a user-facing decision.
test_case "no shipped script uses the broken idiom"
offenders="$(grep -rnE 'grep -c[^|#]*\|\|[[:space:]]*echo[[:space:]]+"?0"?' \
    "$PROJECT_ROOT/scripts" "$PROJECT_ROOT/hooks" 2>/dev/null \
    | grep -v '^[^:]*:[0-9]*:[[:space:]]*#' || true)"
count="$(printf '%s' "$offenders" | grep -c . || true)"
if [[ "${count:-0}" -eq 0 ]]; then
    test_pass
else
    test_fail "${count} occurrence(s) of 'grep -c ... || echo 0'; use 'n=\$(grep -c ...) || n=0' instead:
$(printf '%s' "$offenders" | head -5)"
fi

# Guards a vacuous pass: if the scan roots move, the assertion above would
# report clean having examined nothing.
test_case "the scan actually covers shipped code"
scanned="$(find "$PROJECT_ROOT/scripts" "$PROJECT_ROOT/hooks" -name '*.sh' -type f 2>/dev/null | grep -c . || true)"
if [[ "${scanned:-0}" -ge 50 ]]; then
    test_pass
else
    test_fail "only ${scanned} shell files found under scripts/ and hooks/ — the paths are wrong, so the guard proves nothing"
fi

# The two reported entry points, pinned by name and exercised end to end. A
# static grep alone would not prove the hooks recovered.
test_case "done-criteria.sh handles a bullet-free prompt without an arithmetic error"
out="$(printf '%s' '{"prompt":"Please inspect the hooks carefully and report the result after testing."}' \
    | bash "$PROJECT_ROOT/hooks/done-criteria.sh" 2>&1 || true)"
if grep -qi "syntax error" <<<"$out"; then
    test_fail "arithmetic error still raised: $(grep -i 'syntax error' <<<"$out" | head -1)"
else
    test_pass
fi

test_case "output-compressor.sh handles timestamp-free output without an arithmetic error"
out="$(printf '%s' '{"tool_output":"verbose output with no timestamps at all here"}' \
    | bash "$PROJECT_ROOT/hooks/output-compressor.sh" 2>&1 || true)"
if grep -qi "syntax error" <<<"$out"; then
    test_fail "arithmetic error still raised: $(grep -i 'syntax error' <<<"$out" | head -1)"
else
    test_pass
fi

test_summary
;;
seteleak-kill-wait-751)
# Group: seteleak-kill-wait-751
# Regression coverage for #751: bare `kill`/`wait`/`pkill` on an
# already-reaped PID returns non-zero and, under `set -eo pipefail`
# (orchestrate.sh:6), aborts the enclosing function immediately after
# the signal/reap work already succeeded — same defect class as #738/#739.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "set -e status leaks on bare kill/wait/pkill (#751)"

# Sanity check: prove the general failure mode is real, independent of any
# specific file, before asserting the five sites are guarded against it.
test_bare_kill_wait_aborts_under_sete() {
    test_case "bare kill on an already-reaped PID aborts a set -e function before it completes"

    local out
    out=$(bash -c '
        set -e
        ( sleep 0.05 ) & m=$!
        wait "$m"
        kill "$m" 2>/dev/null
        echo REACHED-END
    ' 2>/dev/null || true)

    assert_not_contains "$out" "REACHED-END" \
        "expected the unguarded reproduction to abort before REACHED-END (proves the defect is real)" || return
    test_pass
}

test_guarded_kill_wait_survives_sete() {
    test_case "the || true guard pattern used in the fix prevents the abort"

    local out
    out=$(bash -c '
        set -e
        ( sleep 0.05 ) & m=$!
        wait "$m" 2>/dev/null || true
        kill "$m" 2>/dev/null || true
        echo REACHED-END
    ')

    assert_contains "$out" "REACHED-END" \
        "expected the guarded reproduction to reach the end under set -e" || return
    test_pass
}

# workflows.sh:692-693 — synthesis monitor kill/wait guard (probe_discover()).
# probe_discover() has too much external state (provider dispatch, run
# artifacts) to exercise directly in a unit test; assert statically that the
# specific lines carry the guard, same as the sibling assertions below.
test_workflows_synthesis_monitor_guarded() {
    test_case "workflows.sh: synthesis_monitor_pid kill/wait guarded with || true"

    local file="$PROJECT_ROOT/scripts/lib/workflows.sh"
    local snippet
    snippet=$(grep -A2 'kill "\$synthesis_monitor_pid"' "$file")

    assert_contains "$snippet" 'kill "$synthesis_monitor_pid" 2>/dev/null || true' \
        "kill on synthesis_monitor_pid must be guarded" || return
    assert_contains "$snippet" 'wait "$synthesis_monitor_pid" 2>/dev/null || true' \
        "wait on synthesis_monitor_pid must be guarded" || return
    test_pass
}

# heartbeat.sh — run_with_timeout()'s TERM-then-KILL escalation.
# This one is directly callable and lets us reproduce the exact race from
# the issue: the wrapped command finishes before the monitor's first signal
# fires, so kill -TERM targets an already-dead PID and must not skip the
# pkill/KILL escalation lines that follow it in the same subshell.
test_heartbeat_run_with_timeout_survives_early_exit_race() {
    test_case "heartbeat.sh: run_with_timeout completes cleanup when the target exits before the monitor's first signal"

    local out
    out=$(
        bash -c '
            set -eo pipefail
            source "'"$PROJECT_ROOT"'/scripts/lib/heartbeat.sh"
            fast_ok() { return 0; }
            # timeout_secs=1 with an instantly-returning command guarantees
            # the monitor subshell fires kill -TERM against a PID that is
            # already gone by the time it runs. Capture via `|| rc=$?`
            # (not a bare call) so *this test harness* does not itself
            # trip set -e on a non-zero return — same idiom as the fix.
            rc=0
            run_with_timeout 1 fast_ok || rc=$?
            echo "RC=$rc"
            echo REACHED-END
        ' 2>&1
    ) || true

    assert_contains "$out" "REACHED-END" \
        "run_with_timeout must not abort under set -e when the monitor's kill -TERM races an exited target" || return
    assert_contains "$out" "RC=0" \
        "run_with_timeout must still report the wrapped command's real exit code" || return
    test_pass
}

test_heartbeat_kill_lines_guarded() {
    test_case "heartbeat.sh: process-group TERM/KILL helper is guarded against set -e leaks"

    local file="$PROJECT_ROOT/scripts/lib/heartbeat.sh"
    local snippet
    if ! snippet=$(grep -m1 -A22 '^_octo_timeout_stop_process_group()' "$file"); then
        test_fail "could not locate the process-group signal helper in heartbeat.sh"
        return
    fi

    assert_contains "$snippet" 'kill -"$initial_signal" -- "-$process_group" 2>/dev/null || true' \
        "initial process-group signal must be guarded" || return
    assert_contains "$snippet" 'kill -KILL -- "-$process_group" 2>/dev/null || true' \
        "process-group KILL must be guarded" || return
    if grep -q '_octo_timeout_stop_process_group "$provider_pid"' "$file"; then
        test_pass
    else
        test_fail "timeout fallback must invoke the guarded process-group helper"
    fi
}

# Cursor delegates timeout ownership to heartbeat.sh instead of maintaining a
# second watchdog. The adapter must preserve the shared helper's arguments and
# exit status under the repository's set -e execution mode.
test_cursor_agent_delegates_timeout_and_survives_sete() {
    test_case "cursor-agent.sh: timeout adapter delegates to the shared portable supervisor"

    local out
    out=$(
        bash -c '
            set -eo pipefail
            source "'"$PROJECT_ROOT"'/scripts/lib/cursor-agent.sh"
            run_with_timeout() {
                printf "SHARED_ARGS=%s\n" "$*"
                return 7
            }
            rc=0
            _cursor_agent_run_with_timeout 9 agent --version </dev/null || rc=$?
            echo "RC=$rc"
            echo REACHED-END
        ' 2>&1
    ) || true

    assert_contains "$out" "REACHED-END" \
        "_cursor_agent_run_with_timeout must not abort under set -e" || return
    assert_contains "$out" "SHARED_ARGS=--portable-supervisor 9 agent --version" \
        "_cursor_agent_run_with_timeout must delegate to the shared supervisor" || return
    assert_contains "$out" "RC=7" \
        "_cursor_agent_run_with_timeout must preserve the shared helper's exit status" || return
    test_pass
}

test_bare_kill_wait_aborts_under_sete
test_guarded_kill_wait_survives_sete
test_workflows_synthesis_monitor_guarded
test_heartbeat_run_with_timeout_survives_early_exit_race
test_heartbeat_kill_lines_guarded
test_cursor_agent_delegates_timeout_and_survives_sete

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
