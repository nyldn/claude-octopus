#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Command safety regressions
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/tests/helpers/test-framework.sh"
test_suite "Command safety regressions"
test_case "deletion targets and stable guard sessions"
if python3 - "$ROOT" <<'CHECKS'
from pathlib import Path
import json, os, re, subprocess, sys, tempfile, uuid
root = Path(sys.argv[1])
sid = 'audit-' + uuid.uuid4().hex
base_env = dict(os.environ)
for key in ['CLAUDE_CODE_SESSION_ID', 'CLAUDE_SESSION_ID', 'CLAUDE_CODE_SESSION', 'CODEX_SESSION_ID', 'CODEX_TASK_ID', 'CODEX_PLUGIN_ROOT', 'CLAUDE_PLUGIN_ROOT', 'CODEX_SANDBOX', 'CODEX_HOME', 'OCTOPUS_HOST', 'PLUGIN_ROOT', 'OCTO_CAREFUL_MODE', 'OCTO_FREEZE_MODE']:
    base_env.pop(key, None)
def hook(name, data, env):
    """Run a real hook with isolated identity and return its permission decision."""
    result = subprocess.run(['bash', str(root/'hooks'/name)], input=json.dumps(data), env=env, text=True, capture_output=True, check=True)
    return json.loads(result.stdout)['hookSpecificOutput']['permissionDecision'] if result.stdout else 'allow'
state = Path('/tmp/octopus-careful-' + sid + '.txt')
try:
    state.write_text('active')
    env = dict(base_env, OCTOPUS_HOST='claude', CLAUDE_CODE_SESSION_ID=sid)
    for cmd, expected in [
        ('rm -rf /tmp/important node_modules', 'ask'),
        ('rm -rf node_modules && rm -rf /tmp/important', 'ask'),
        ('rm -fr /tmp/important', 'ask'),
        ('rm -R -f /tmp/important', 'ask'),
        ('/bin/rm --force --recursive /tmp/important', 'ask'),
        ('rm -rf node_modules dist', 'allow'),
        ("rm -rf ';' /tmp/important", 'ask'),
        ("rm -rf node_modules ';' /tmp/important", 'ask'),
        (r'rm -rf node_modules \; /tmp/important', 'ask'),
        ('rm -rf "|" /tmp/important', 'ask'),
        ('rm -rf node_modules/{dist,../src}', 'ask'),
        ('rm -rf node_modules/{1..3}', 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | bash", 'ask'),
        ("echo 'rm -rf /tmp/important' | /bin/sh", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | env zsh", 'ask'),
        ("printf '%s' 'r''m -rf /tmp/important' | bash", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | dash", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | ksh", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | env fish", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | timeout 5 tcsh", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | grep dash", 'allow'),
        ("printf '%s' 'rm -rf /tmp/important' | grep bash", 'allow'),
        ("printf '%s' 'rm -rf /tmp/important' | source /dev/stdin", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | . /dev/stdin", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | xargs", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | timeout 5 parallel", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | \"$SHELL\"", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | timeout 5 \"$SHELL\"", 'ask'),
        ("printf '%s' 'rm -rf /tmp/important' | sudo -u somebody \"$SHELL\"", 'ask'),
        ("rg 'rm -rf' README.md | sed -n '$p'", 'allow'),
        ("env sed -n '$p' README.md | grep 'rm -rf'", 'allow'),
        ("env \"$SHELL\" -c 'rm -rf /tmp/important' rm", 'ask'),
        ("sudo -u somebody \"$SHELL\" -c 'rm -rf /tmp/important' rm", 'ask'),
        ('env FOO=bar rm -rf node_modules', 'allow'),
        ('sudo -u somebody rm -rf node_modules', 'allow'),
        ('timeout --kill-after 1s 5 rm -rf node_modules', 'allow'),
        ('command -v rm', 'allow'),
        ('rtk proxy echo rm', 'allow'),
        ('CMD=rm; time "$CMD" -rf /tmp/important', 'ask'),
        ('CMD=rm; time -p "$CMD" -rf /tmp/important', 'ask'),
        ('CMD=rm; /usr/bin/time -p "$CMD" -rf /tmp/important', 'ask'),
        ('time /bin/r[m] -rf /tmp/important', 'ask'),
        ('time -p env /bin/r[m] -rf /tmp/important', 'ask'),
        ('! /bin/r[m] -rf /tmp/important', 'ask'),
        ('time -p ! /bin/r[m] -rf /tmp/important', 'ask'),
        ('time -p rm -rf node_modules', 'allow'),
        ('time -p printf ok', 'allow'),
        ('time -p VALUE="$HOME" sed -n \'$p\' README.md', 'allow'),
        ('[[ -f README.md ]]', 'allow'),
        ('time -p [[ -f README.md ]]', 'allow'),
        ('/tmp/[[ -f README.md ]]', 'ask'),
        ('/bin/r[m] -rf /tmp/important', 'ask'),
        ('env /bin/r[m] -rf /tmp/important', 'ask'),
        ('timeout 5 /bin/r? -rf /tmp/important', 'ask'),
        ('/bin/*m -rf /tmp/important', 'ask'),
        ('/bin/{r,fo}m -rf /tmp/important', 'ask'),
        ('sudo -A /bin/r[m] -rf /tmp/important', 'ask'),
        ("'/tmp/literal[command]' argument", 'allow'),
        ('"/tmp/literal?command" argument', 'allow'),
        (r'/tmp/literal\[command\] argument', 'allow'),
        ("/tmp/literal'[command]' argument", 'allow'),
        ("'/tmp/literal*command' argument", 'allow'),
        ("'/tmp/literal{command}' argument", 'allow'),
        ('[ -f README.md ]', 'allow'),
        ('/usr/bin/[ -f README.md ]', 'allow'),
        ('/tmp/plain/[ -f README.md ]', 'allow'),
        ('/tmp/[x]/[ -f README.md ]', 'ask'),
        ('rg pattern *.md', 'allow'),
        (r'''c=$(printf '\162\155'); "$c" -rf /tmp/important''', 'ask'),
        (r'''c=$(printf '\162\155'); timeout 5 "$c" -rf /tmp/important''', 'ask'),
        (r'''c=$(printf '\162\155'); sudo -u "$USER" "$c" -rf /tmp/important''', 'ask'),
        (r'''printf '\162\155 -rf /tmp/important' | bash''', 'ask'),
        (r'''printf '\162\155 -rf /tmp/important' | xargs''', 'ask'),
        (r'''result=$(printf ok); printf '%s' "$result"''', 'allow'),
        (r'''VALUE="$HOME" sed -n '$p' README.md''', 'allow'),
        ('sudo -u somebody rm -rf /tmp/important', 'ask'),
        ('if true; then rm -rf /tmp/important; fi', 'ask'),
        ('for x in once; do rm -rf /tmp/important; done', 'ask'),
        ('timeout 5 rm -rf /tmp/important', 'ask'),
        ('rtk proxy rm -rf /tmp/important', 'ask'),
        ('rtk proxy rm -rf node_modules', 'allow'),
        ('echo ignored#; rm -rf /tmp/important', 'ask'),
        ('echo "$(rm -rf /tmp/important)"', 'ask'),
        ('echo `rm -rf /tmp/important`', 'ask'),
        ("trap 'rm -rf /tmp/important' EXIT", 'ask'),
        ('cd /tmp && rm -rf node_modules', 'ask'),
        ('xargs rm -fr /tmp/important', 'ask'),
        ('rm -rf node_modules/../../important', 'ask'),
        ('rm -rf "$TARGET"', 'ask'),
        ("echo 'rm -rf /tmp/important'", 'allow'),
        ('git -C /tmp/repo push --force origin main', 'ask'),
        ('git -c color.ui=never push -f', 'ask'),
        ('git --no-pager reset --hard HEAD~1', 'ask'),
        ('git --git-dir=/tmp/repo/.git reset --hard', 'ask'),
        ('git -C /tmp/repo checkout .', 'ask'),
        ('git -C /tmp/repo push origin release-final', 'allow'),
        ('git -C /tmp/repo checkout .gitignore', 'allow'),
    ]:
        assert hook('careful-check.sh', {'tool_name':'Bash','tool_input':{'command':cmd}}, env)==expected, cmd
    # A match early in a long command must not be lost to SIGPIPE under pipefail.
    long_tail = ''.join(f'\necho line {n}' for n in range(4000))
    for cmd in ['git push --force', 'git reset --hard', 'git checkout .', 'kubectl delete pod x',
                'docker system prune', 'psql -c "DROP TABLE users"', 'psql -c "TRUNCATE users"']:
        assert hook('careful-check.sh', {'tool_name':'Bash','tool_input':{'command':cmd+long_tail}}, env)=='ask', 'long: '+cmd
    assert hook('careful-check.sh', {'tool_name':'Bash','cwd':42,'tool_input':{'command':'rm -rf node_modules'}}, env)=='deny'
    assert hook('careful-check.sh', {'tool_name':'Bash','cwd':'relative','tool_input':{'command':'rm -rf node_modules'}}, env)=='deny'
    with tempfile.TemporaryDirectory() as temporary:
        checkout = Path(temporary)/'build'/'app'; checkout.mkdir(parents=True)
        for target, expected in [('.', 'ask'), ('src', 'ask'), ('node_modules', 'allow'), ('dist/assets', 'allow'), ('../node_modules', 'ask')]:
            assert hook('careful-check.sh', {'tool_name':'Bash','cwd':str(checkout),'tool_input':{'command':'rm -rf '+target}}, env)==expected, target
        link = Path(temporary)/'node_modules'; outside = Path(temporary)/'private'; outside.mkdir(); link.symlink_to(outside)
        assert hook('careful-check.sh', {'tool_name':'Bash','tool_input':{'command':'rm -rf '+str(link)}}, env)=='ask'
finally:
    state.unlink(missing_ok=True)
with tempfile.TemporaryDirectory() as temporary:
    helper = root/'scripts/helpers/guard-state.sh'
    for existing in [False, True]:
        for failure in ['directory', 'replace']:
            careful = Path('/tmp/octopus-careful-'+sid+'.txt')
            freeze = Path('/tmp/octopus-freeze-'+sid+'.txt')
            prior = b'prior careful state\n'
            env = dict(base_env, OCTOPUS_HOST='claude', CLAUDE_CODE_SESSION_ID=sid)
            if existing:
                careful.write_bytes(prior)
            if failure == 'directory':
                freeze.mkdir()
            else:
                shim_dir = Path(temporary)/'rename-failure'; shim_dir.mkdir(exist_ok=True)
                shim = shim_dir/'python3'
                shim.write_text('#!'+sys.executable+'\nimport os,sys\noriginal=os.replace\n'
                    'def replace(source, destination):\n'
                    '    """Inject only the selected freeze publication failure."""\n'
                    '    if str(destination)==os.environ["FAIL_FREEZE_DEST"]: raise PermissionError("injected rename failure")\n'
                    '    return original(source,destination)\n'
                    'os.replace=replace\nsys.argv=sys.argv[1:]\n'
                    'exec(compile(sys.stdin.read(),"guard-replace-fixture","exec"))\n')
                shim.chmod(0o700)
                env.update(PATH=str(shim_dir)+os.pathsep+env['PATH'], FAIL_FREEZE_DEST=str(freeze))
            try:
                result = subprocess.run(['bash',str(helper),'guard-on',temporary],env=env,capture_output=True,text=True)
                assert result.returncode != 0, (existing, failure, 'guard unexpectedly succeeded')
                assert careful.read_bytes()==prior if existing else not careful.exists(), (existing, failure, 'careful state changed on failure')
                assert freeze.is_dir() if failure == 'directory' else not freeze.exists()
            finally:
                careful.unlink(missing_ok=True)
                if freeze.is_dir(): freeze.rmdir()
                else: freeze.unlink(missing_ok=True)
    for action, kind in [('careful-on', 'careful'), ('freeze-on', 'freeze')]:
        directory = Path('/tmp/octopus-'+kind+'-'+sid+'.txt')
        directory.mkdir()
        marker = directory/'preserved'; marker.write_text('existing state directory')
        env = dict(base_env, OCTOPUS_HOST='claude', CLAUDE_CODE_SESSION_ID=sid)
        try:
            args = ['bash', str(helper), action] + ([temporary] if kind == 'freeze' else [])
            result = subprocess.run(args, env=env, capture_output=True, text=True)
            assert result.returncode != 0, (action, 'directory destination reported success')
            assert list(directory.iterdir()) == [marker], 'temporary state was moved into the directory'
            assert marker.read_text() == 'existing state directory'
        finally:
            for owned in directory.iterdir():
                owned.unlink()
            directory.rmdir()
    for host, key in [('claude','CLAUDE_CODE_SESSION_ID'),('claude','CLAUDE_CODE_SESSION'),('codex','CODEX_SESSION_ID'),('codex','CODEX_TASK_ID')]:
        env = dict(base_env, OCTOPUS_HOST=host, **{key:sid, ('CLAUDE_PLUGIN_ROOT' if host=='claude' else 'CODEX_PLUGIN_ROOT'):str(root)})
        freeze = Path('/tmp/octopus-freeze-'+sid+'.txt')
        careful = Path('/tmp/octopus-careful-'+sid+'.txt')
        try:
            subprocess.run(['bash',str(helper),'guard-on',temporary],env=env,check=True,capture_output=True)
            assert hook('careful-check.sh',{'tool_name':'Bash','tool_input':{'command':"rg 'rm -rf' README.md | sed -n '$p'"}},env)=='allow'
            assert freeze.read_text().strip()==str(Path(temporary).resolve())
            assert hook('freeze-check.sh',{'tool_name':'Write','cwd':temporary,'tool_input':{'file_path':'/tmp/outside-command-audit'}},env)=='deny'
            assert hook('careful-check.sh',{'tool_name':'Bash','tool_input':{'command':'rm -rf /tmp/important'}},env)==('deny' if host=='codex' else 'ask')
            subprocess.run(['bash',str(helper),'freeze-off'],env=env,check=True,capture_output=True)
            assert not freeze.exists() and careful.exists()
            subprocess.run(['bash',str(helper),'careful-off'],env=env,check=True,capture_output=True)
            for document in ['commands/careful.md','.cursor-plugin/commands/octo-careful.md']:
                blocks = re.findall(r'```bash\n(.*?)\n```', (root/document).read_text(), re.S)
                assert len(blocks) == 2, document
                subprocess.run(['bash','-c',blocks[0]],env=env,check=True,capture_output=True)
                assert careful.exists(), (host, document, 'activation')
                subprocess.run(['bash','-c',blocks[1]],env=env,check=True,capture_output=True)
                assert not careful.exists(), (host, document, 'deactivation')
        finally:
            freeze.unlink(missing_ok=True); careful.unlink(missing_ok=True)
    result=subprocess.run(['bash',str(helper),'freeze-on',temporary],env=dict(base_env,OCTOPUS_HOST='claude'),capture_output=True,text=True)
    assert result.returncode==2 and 'no stable host session ID' in result.stderr
CHECKS
then test_pass; else test_fail "command safety regression"; fi
test_summary
)
group_status=$?
set -e
record_group command-safety-regressions "$group_status"

# Quick commit isolation
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Exercise the quick-task commit and summary recipes in disposable repositories.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Skill commit isolation and Quick Mode summary"
test_case "checkpoint and quick commits preserve unrelated work and summaries identify the task commit"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import unittest

root = Path(sys.argv[1])
entries = [root / '.claude/skills/skill-quick/SKILL.md'] + [
    root / tree / 'octopus-quick/SKILL.md'
    for tree in ('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
]


# A repository can contain a name that runs commands when a shell expands it.
SHELL_NAME = "it's $(touch injected)`touch injected`.txt"


class QuickCommit(unittest.TestCase):
    def test_recipes(self):
        for entry in entries:
            text = entry.read_text()
            primary = text.split('### Step 3: Create Atomic Commit', 1)[1]
            primary = re.search(r'```bash\n(.*?)\n```', primary, re.S)[1]
            example = text.split('## Complete Example', 1)[1]
            example = next(block for block in re.findall(r'```bash\n(.*?)\n\s*```', example, re.S)
                           if re.search(r'git(?: --literal-pathspecs)? commit', block))
            for label, recipe, filename in [('primary', primary, 'task file.txt'),
                                             ('brackets', primary, 'file[1].txt'),
                                             ('pathspec magic', primary, ':(glob)*.txt'),
                                             ('shell syntax', primary, SHELL_NAME),
                                             ('example', example, 'README.md')]:
                scenarios = ('modified', 'new', 'deleted', 'rejected')
                if label != 'example':
                    scenarios += ('staged deletion', 'staged rename', 'missing')
                for scenario in scenarios:
                    with self.subTest(entry=str(entry), recipe=label, scenario=scenario):
                        self.check_recipe(recipe, filename, scenario)

    def test_progress_checkpoint(self):
        for tree in ('.claude/skills/skill-task-management-v2', 'skills/skill-task-management',
                     'codex-skills/skill-task-management', 'portable-skills/skill-task-management',
                     'adapters/factory/skills/skill-task-management'):
            section = (root / tree / 'SKILL.md').read_text().split('**Option A: Git-based checkpoint', 1)[1]
            recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
            for filename in (':(glob)*.txt', SHELL_NAME):
                for scenario in ('modified', 'new', 'deleted', 'staged deletion', 'staged rename', 'rejected',
                                 'missing'):
                    with self.subTest(tree=tree, filename=filename, scenario=scenario):
                        self.check_recipe(recipe, filename, scenario, placeholder='path/to/checkpoint-file')

    def check_recipe(self, recipe, filename, scenario, placeholder='path/to/task-file'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            repo = Path(temporary)
            env = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                       GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                       GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=repo, env=env,
                                               stderr=subprocess.DEVNULL, text=True).strip()

            git('init', '-q', '-b', 'main')
            task = repo / filename
            other = repo / 'file1.txt'
            other.write_text('original\n')
            if scenario not in ('new', 'missing'):
                task.write_text('original\n')
            git('add', '.')
            git('commit', '-qm', 'base')
            before = git('rev-parse', 'HEAD')
            other.write_text('user staged bytes\n')
            git('add', '--', 'file1.txt')
            staged = git('show', ':file1.txt')
            other.write_text('user unstaged bytes\n')
            local_only = repo / 'local preferences.txt'
            local_only.write_text('local only\n')
            if scenario == 'deleted':
                task.unlink()
            elif scenario == 'staged deletion':
                git('--literal-pathspecs', 'rm', '--', filename)
            elif scenario == 'staged rename':
                git('mv', '--', filename, 'renamed task.txt')
            elif scenario == 'missing':
                pass
            else:
                task.write_text('quick task\n')
            if scenario == 'rejected':
                hook = repo / '.git/hooks/pre-commit'
                hook.write_text('#!/bin/sh\nexit 1\n')
                hook.chmod(0o755)
            # Paste the raw paths, as the recipe tells the agent to do.
            paths = f'{filename}\nrenamed task.txt' if scenario == 'staged rename' else filename
            recipe = recipe.replace(placeholder, paths)
            result = subprocess.run(['bash', '-c', recipe + '\nprintf done > reached-state'],
                                    cwd=repo, env=env, capture_output=True, text=True, timeout=10)
            self.assertFalse((repo / 'injected').exists(), 'a file name ran as a command')
            self.assertEqual(git('show', ':file1.txt'), staged)
            self.assertEqual(other.read_text(), 'user unstaged bytes\n')
            self.assertEqual(git('status', '--porcelain', '-z', '--', local_only.name),
                             f'?? {local_only.name}\0')
            if scenario in ('rejected', 'missing'):
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
                self.assertFalse((repo / 'reached-state').exists())
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                changed = git('diff-tree', '--no-commit-id', '--no-renames', '--name-only', '-r', 'HEAD')
                expected = [filename, 'renamed task.txt'] if scenario == 'staged rename' else [filename]
                self.assertCountEqual(changed.splitlines(), expected)
                self.assertTrue((repo / 'reached-state').exists())
                if 'git rev-parse --verify HEAD' in recipe:
                    self.assertEqual(result.stdout.splitlines()[-1], git('rev-parse', 'HEAD'))

    def test_summary(self):
        request = "Update `read me` without expanding $(false) or $HOME."
        for entry in entries:
            state, summary = entry.read_text().split('### Step 4: Record in State', 1)[1].split(
                '### Step 5: Generate Summary', 1)
            recipe = re.search(r'```bash\n(.*?)\n```', summary, re.S)[1]
            state_recipe = re.search(r'```bash\n(.*?)\n```', state, re.S)[1]
            for scenario in ('root commit', 'head advanced', 'same-second summaries',
                             'same-second summary retry', 'nested checkout directory',
                             'relative Git environment', 'checkout root ending in newline',
                             'failed summary write', 'legacy Git', 'missing commit',
                             'option-like commit',
                             'failed decision write', 'failed metric write'):
                with self.subTest(entry=str(entry), scenario=scenario):
                    self.check_summary(recipe, state_recipe, request, scenario)

    def check_summary(self, recipe, state_recipe, request, scenario):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            repo = Path(temporary)
            if scenario == 'checkout root ending in newline':
                repo = repo / 'checkout root\n'
                repo.mkdir()
            env = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                       GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                       GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            env.pop('TASK_DESCRIPTION', None)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=repo, env=env,
                                               text=True).strip()

            git('init', '-q', '-b', 'main')
            (repo / 'quick file.txt').write_text('Quick change\n')
            git('add', 'quick file.txt')
            git('commit', '-qm', 'quick: add task file')
            commit = git('rev-parse', 'HEAD')
            if scenario == 'head advanced':
                (repo / 'unrelated.txt').write_text('Later change\n')
                git('add', 'unrelated.txt')
                git('commit', '-qm', 'later change')
            if scenario in ('head advanced', 'failed decision write', 'failed metric write'):
                state_dir = repo / 'workflow-state'
                env['CLAUDE_PLUGIN_ROOT'] = str(root)
                env['OCTO_ROOT'] = str(root)
                env['OCTOPUS_WORKFLOW_STATE_DIR'] = str(state_dir)
                subprocess.run([str(root / 'scripts/state-manager.sh'), 'init_state'],
                               cwd=repo, env=env, check=True, capture_output=True, timeout=10)
                state_file = state_dir / 'state.json'
                initial = json.loads(state_file.read_text())
                if scenario == 'failed decision write':
                    initial['decisions'] = False
                if scenario == 'failed metric write':
                    initial['metrics']['total_execution_time_minutes'] = 'invalid'
                state_file.write_text(json.dumps(initial))

                rendered = state_recipe.replace('"<quick-commit-sha>"', shlex.quote(commit))
                updated = subprocess.run(['bash', '-c', rendered + '\nprintf "summary reached\\n"'],
                                         cwd=repo, env=env, capture_output=True, text=True, timeout=10)
                saved = json.loads(state_file.read_text())
                if scenario != 'head advanced':
                    self.assertEqual(git('rev-parse', 'HEAD'), commit)
                if scenario == 'failed decision write':
                    self.assertNotEqual(updated.returncode, 0, updated.stdout)
                    self.assertNotIn('summary reached', updated.stdout)
                    self.assertEqual(saved, initial)
                    return

                decision = saved['decisions'][-1]
                self.assertEqual(decision['decision'], 'quick: add task file')
                self.assertEqual(decision['commit'], commit)
                if scenario == 'failed metric write':
                    self.assertNotEqual(updated.returncode, 0, updated.stdout)
                    self.assertNotIn('summary reached', updated.stdout)
                    self.assertEqual(saved['metrics'], initial['metrics'])
                    return
                self.assertEqual(updated.returncode, 0, updated.stderr)
                self.assertIn('summary reached', updated.stdout)
            if scenario == 'missing commit':
                commit = '0' * 40
            if scenario == 'option-like commit':
                commit = '--help'
            recipe = recipe.replace('"<quick-commit-sha>"', shlex.quote(commit))
            recipe = recipe.replace('"user task description"', shlex.quote(request))
            if scenario in ('same-second summaries', 'same-second summary retry'):
                fixed_clock = "date() { printf '%s\\n' 20261222-101700; }\n"
                first = subprocess.run(['bash', '-c', fixed_clock + recipe], cwd=repo, env=env,
                                       capture_output=True, text=True, timeout=10)
                self.assertEqual(first.returncode, 0, first.stderr)
                if scenario == 'same-second summary retry':
                    retry_description = 'Retry the same commit with a corrected summary'
                    retry_recipe = recipe.replace(shlex.quote(request), shlex.quote(retry_description))
                    result = subprocess.run(['bash', '-c', fixed_clock + retry_recipe], cwd=repo, env=env,
                                            capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    summaries = list(repo.glob('.claude-octopus/quick/*-summary.md'))
                    self.assertEqual(len(summaries), 2)
                    descriptions = (path.read_text().split('## Task Description\n', 1)[1].splitlines()[0]
                                    for path in summaries)
                    self.assertCountEqual(descriptions, (request, retry_description))
                    return
                git('commit', '-qm', 'quick: second task', '--allow-empty')
                other_commit = git('rev-parse', 'HEAD')
                result = subprocess.run(['bash', '-c', fixed_clock + recipe.replace(commit, other_commit)],
                                        cwd=repo, env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                summaries = list(repo.glob('.claude-octopus/quick/*-summary.md'))
                self.assertEqual(len(summaries), 2)
                content = [path.read_text() for path in summaries]
                for expected in (commit, other_commit):
                    self.assertEqual(sum(f'## Commit\n{expected}\n' in text for text in content), 1)
                return

            if scenario == 'failed summary write':
                recipe = "cat() { printf '%s\\n' 'partial output'; return 1; }\n" + recipe
            if scenario == 'legacy Git':
                recipe = (
                    'git() {\n'
                    '    if [[ $1 == rev-parse && $3 == --end-of-options ]]; then\n'
                    '        return 129\n'
                    '    fi\n'
                    '    command git "$@"\n'
                    '}\n' + recipe
                )
            summary_cwd = repo
            if scenario in ('nested checkout directory', 'relative Git environment'):
                summary_cwd = repo / 'nested directory'
                summary_cwd.mkdir()
                git('config', 'diff.relative', 'true')
                if scenario == 'relative Git environment':
                    env.update(GIT_DIR='../.git', GIT_WORK_TREE='..')
            result = subprocess.run(['bash', '-c', recipe], cwd=summary_cwd, env=env,
                                    capture_output=True, text=True, timeout=10)
            summaries = list(repo.glob('.claude-octopus/quick/*-summary.md'))
            if summary_cwd != repo:
                self.assertFalse((summary_cwd / '.claude-octopus').exists())
            if scenario in ('missing commit', 'option-like commit', 'failed summary write'):
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(summaries)
                self.assertFalse(list(repo.glob('.claude-octopus/quick/.summary.*')))
                self.assertNotIn('Summary saved', result.stdout)
                return
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(summaries), 1)
            summary = summaries[0].read_text()
            self.assertIn('# Quick Task: quick: add task file', summary)
            self.assertIn(f'## Task Description\n{request}\n', summary)
            self.assertIn('quick file.txt | 1 +', summary)
            self.assertIn('## Files Modified\nquick file.txt\n', summary)
            self.assertIn(f'## Commit\n{commit}\n', summary)
            self.assertNotIn('unrelated.txt', summary)
            self.assertEqual(result.stderr, '')


unittest.main(argv=['quick-commit'], verbosity=1)
PY
then test_pass; else test_fail "skill commit scope or quick summary evidence did not match the task"; fi
test_summary
)
group_status=$?
set -e
record_group quick-commit-isolation "$group_status"

(( group_failures == 0 ))
