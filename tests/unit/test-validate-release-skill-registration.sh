#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Validate release skill registration
c9_begin_group validate-release-skill-registration
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group validate-release-skill-registration || exit 1
set +uo pipefail
# Regression test for issue #829.
#
# validate-release.sh's skill registration check only searched
# skills/<name>/SKILL.md (depth 2 below skills/), so skills nested one level
# deeper at skills/<pack>/<name>/SKILL.md (skills/octopus-starter-pack/*) were
# reported as "does not exist" even though they were registered in
# plugin.json and present on disk.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "validate-release.sh skill registration (issue #829)"

VALIDATE_RELEASE="$PROJECT_ROOT/scripts/validate-release.sh"

test_case "validate-release.sh exists"
if [[ -f "$VALIDATE_RELEASE" ]]; then
    test_pass
else
    test_fail "missing $VALIDATE_RELEASE"
    test_summary
    exit 1
fi

test_case "find_skill_md_files locates ordinary and one-level-nested SKILL.md, ignoring other files"
FIXTURE_DIR="$TEST_TMP_DIR/skill-fixture-$$"
rm -rf "$FIXTURE_DIR"
mkdir -p "$FIXTURE_DIR/skills/plain-skill"
mkdir -p "$FIXTURE_DIR/skills/starter-pack/nested-skill"
printf -- '---\nname: plain-skill\n---\n' > "$FIXTURE_DIR/skills/plain-skill/SKILL.md"
printf -- '---\nname: nested-skill\n---\n' > "$FIXTURE_DIR/skills/starter-pack/nested-skill/SKILL.md"
printf 'not a skill file\n' > "$FIXTURE_DIR/skills/plain-skill/README.md"

FUNC_SRC=$(sed -n '/^find_skill_md_files()/,/^}/p' "$VALIDATE_RELEASE")
if [[ -z "$FUNC_SRC" ]]; then
    test_fail "find_skill_md_files() helper not found in validate-release.sh"
else
    eval "$FUNC_SRC"
    found=$(find_skill_md_files "$FIXTURE_DIR/skills" | sed "s|^$FIXTURE_DIR/skills/||;s|/SKILL.md\$||" | sort)
    expected=$'plain-skill\nstarter-pack/nested-skill'
    if [[ "$found" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected:\n$expected\ngot:\n$found"
    fi
fi
rm -rf "$FIXTURE_DIR"

test_case "real octopus-starter-pack nested skills are reported registered, not missing"
CURRENT_VERSION=$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")
OUTPUT=$(cd "$PROJECT_ROOT" && bash "$VALIDATE_RELEASE" "$CURRENT_VERSION" 2>&1 || true)

if grep -cF -- "Registered skill 'octopus-starter-pack" <<< "$OUTPUT" >/dev/null; then
    test_fail "validate-release.sh still reports registered nested skills as missing:\n$(grep -F -- "octopus-starter-pack" <<< "$OUTPUT")"
elif grep -cE -- "All [0-9]+ skills properly registered" <<< "$OUTPUT" >/dev/null; then
    test_pass
else
    test_fail "could not confirm skill registration passed; output:\n$OUTPUT"
fi

test_case "release registration accepts the same leaf, scalar and container forms as assembly"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REGISTRATION_FORMS'
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
root = Path(sys.argv[1])
temp_root = sys.argv[2]
source = (root / 'scripts/validate-release.sh').read_text()
section = source[source.index('find_skill_md_files()'):source.index('# 7. SKILL FRONTMATTER FORMAT CHECK')]
with tempfile.TemporaryDirectory(prefix='octopus[1] with spaces ', dir=temp_root) as temporary:
    fixture = Path(temporary)
    (fixture / '.claude-plugin').mkdir()
    (fixture / 'scripts').mkdir()
    shutil.copyfile(root / 'scripts/validate-plugin-assembly.py', fixture / 'scripts/validate-plugin-assembly.py')
    for name in ('one', 'pack/two'):
        path = fixture / 'skills' / name
        path.mkdir(parents=True)
        (path / 'SKILL.md').write_text('---\nname: ' + name.split('/')[-1] +
            '\ndescription: Fixture\ndisable-model-invocation: true\n---\nNative skill\n')
    shutil.copytree(fixture / 'skills', fixture / '.claude/skills')
    manifest = fixture / '.claude-plugin/plugin.json'
    valid = [['./skills/one/', './skills/pack/two/'], './skills/', ['./skills/'],
             ['./skills/one', './skills/pack/'], ['./skills/', './skills/one/'],
             None, [], ['./skills/one/']]
    invalid = [['./skills/missing/'], ['../escape'], [7], {'path': './skills/'}]
    for registrations in valid + invalid:
        data = dict(name='octo', version='1.0.0', description='Fixture')
        if registrations is not None:
            data['skills'] = registrations
        manifest.write_text(json.dumps(data))
        command = 'set -euo pipefail\nROOT_DIR="$1"\nerrors=0\nGREEN=\nNC=\nlog() { printf "%s\\n" "$*" >&2; }\n' + section + '\nexit "$errors"\n'
        result = subprocess.run(['bash', '-c', command, 'registration-check', str(fixture)], capture_output=True, text=True)
        assert (result.returncode == 0) == (registrations in valid), (registrations, result.stdout, result.stderr)
        if registrations in valid:
            assert 'All 2 skills properly registered' in result.stdout, (registrations, result.stdout)
print('8 supported and 4 invalid registration forms checked through the release section')
PY_REGISTRATION_FORMS
then test_pass; else test_fail "release and assembly disagree on supported registration forms"; fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group validate-release-skill-registration "$group_pid"
set -e

# Validate release tag scope
c9_begin_group validate-release-tag-scope
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group validate-release-tag-scope || exit 1
set +uo pipefail
# Feature branches may validate release contents without impersonating a release commit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VALIDATE_RELEASE="$PROJECT_ROOT/scripts/validate-release.sh"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "validate-release tag mismatch scope"

# Load only the tag-scope function so fixtures cannot run the whole validator.
load_tag_scope_helper() {
    local helper
    helper=$(awk '
        /^tag_mismatch_is_fatal\(\)/ { capture = 1 }
        capture { print }
        capture && /^}/ { exit }
    ' "$VALIDATE_RELEASE")
    [[ -n "$helper" ]] || return 1
    eval "$helper"
}

test_case "tag scope helper is available"
if load_tag_scope_helper; then
    test_pass
else
    test_fail "tag_mismatch_is_fatal helper not found"
fi

test_case "tag mismatch remains fatal on main"
CURRENT_BRANCH=main
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "main could ignore a mismatched release tag"
fi

test_case "tag mismatch remains fatal on a release branch"
CURRENT_BRANCH=release/v10.1.0
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "release branch could ignore a mismatched release tag"
fi

test_case "tag mismatch remains fatal on detached HEAD"
CURRENT_BRANCH=
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "detached HEAD could ignore a mismatched release tag"
fi

test_case "ordinary feature branch treats an existing release tag as validation-only"
# shellcheck disable=SC2034 # Used by the sourced fixture.
CURRENT_BRANCH=feat/simplify-install-setup-use
if ! tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "feature branch incorrectly requires the existing release tag at HEAD"
fi

test_case "mismatched-tag branch is guarded by the tag scope helper"
tag_block=$(sed -n '/if git tag -l/,/^    fi$/p' "$VALIDATE_RELEASE")
if grep -q 'tag_mismatch_is_fatal' <<< "$tag_block"; then
    test_pass
else
    test_fail "tag mismatch handling does not consult tag scope"
fi

test_case "release validation never writes tags or GitHub releases, including on clean main"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'READ_ONLY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

source = Path(sys.argv[1]) / 'scripts/validate-release.sh'
with tempfile.TemporaryDirectory(prefix='release-readonly-', dir=sys.argv[2]) as temporary:
    root = Path(temporary) / 'plugin'
    root.mkdir()
    (root / 'scripts/helpers').mkdir(parents=True)
    shutil.copyfile(source, root / 'scripts/validate-release.sh')
    shutil.copyfile(source.with_name('validate-plugin-assembly.py'),
                    root / 'scripts/validate-plugin-assembly.py')
    audit = root / 'scripts/helpers/audit-provider-contracts.sh'
    audit.write_text('#!/usr/bin/env bash\nprintf "SUMMARY fixture audit passed\\n"\n')
    audit.chmod(0o755)
    for directory in [
        '.claude-plugin', '.codex-plugin', '.cursor-plugin/commands', '.factory-plugin', 'agents/droids',
        'adapters/factory/.factory-plugin', 'adapters/factory/commands', 'adapters/factory/droids',
        'adapters/factory/skills/flow-fixture',
        '.github/plugin', 'adapters/gemini', 'adapters/devin/.devin-plugin',
        'portable', 'portable-skills/flow-fixture',
        'commands', 'skills/flow-fixture', '.claude/skills/flow-fixture', 'codex-skills/flow-fixture',
    ]:
        (root / directory).mkdir(parents=True)
    version = '99.1.0'
    plugin = {'name': 'octo', 'description': 'Native fixture plugin', 'version': version, 'commands': ['./commands/fixture.md'],
              'skills': ['./skills/flow-fixture']}
    (root / '.claude-plugin/plugin.json').write_text(json.dumps(plugin, indent=2))
    (root / '.claude-plugin/marketplace.json').write_text(json.dumps({'plugins': [
        {'name': 'octo', 'version': version, 'description': 'v' + version}]}, indent=2))
    for directory in ['.codex-plugin', '.cursor-plugin', 'adapters/factory/.factory-plugin']:
        (root / directory / 'plugin.json').write_text(json.dumps({'name': 'claude-octopus', 'version': version}, indent=2))
    (root / '.factory-plugin/marketplace.json').write_text(json.dumps({'plugins': [
        {'name': 'claude-octopus', 'source': './adapters/factory', 'version': version}]}, indent=2))
    (root / '.github/plugin/plugin.json').write_text(json.dumps({
        'name': 'claude-octopus', 'description': 'Native fixture plugin', 'version': version, 'skills': './portable-skills/'}, indent=2))
    (root / '.github/plugin/marketplace.json').write_text(json.dumps({
        'name': 'claude-octopus-marketplace', 'metadata': {'version': version},
        'plugins': [{'name': 'claude-octopus', 'source': './', 'version': version}]}, indent=2))
    (root / 'adapters/gemini/gemini-extension.json').write_text(json.dumps({
        'name': 'claude-octopus', 'description': 'Native fixture plugin', 'version': version, 'contextFileName': 'OCTOPUS.md'}, indent=2))
    (root / 'adapters/devin/.devin-plugin/plugin.json').write_text(json.dumps({
        'name': 'claude-octopus', 'description': 'Native fixture plugin', 'version': version}, indent=2))
    (root / 'portable/OCTOPUS.md').write_text('# Portable fixture\n')
    (root / 'adapters/gemini/OCTOPUS.md').write_text('# Portable fixture\n')
    (root / 'adapters/devin/AGENTS.md').write_text('# Portable fixture\n')
    (root / 'package.json').write_text(json.dumps({'version': version, 'files': [
        '.claude-plugin/', '.codex-plugin/', '.cursor-plugin/', '.factory-plugin/',
        '.github/plugin/', '.opencode/', 'opencode.json', '.mcp.json', 'adapters/', 'bin/', 'managed-settings.d/',
        'portable/', 'portable-skills/', 'skills/', 'docs/']}, indent=2))
    (root / 'README.md').write_text('Version-' + version + '\n')
    (root / 'CHANGELOG.md').write_text('## [' + version + '] - 2026-01-01\n\nFixture release.\n')
    (root / 'commands/fixture.md').write_text('---\ncommand: fixture\n---\n')
    (root / 'skills/flow-fixture/SKILL.md').write_text(
        '---\nname: flow-fixture\ndescription: Native release fixture\ndisable-model-invocation: true\n---\n')
    fixture_skill = (root / 'skills/flow-fixture/SKILL.md').read_text()
    (root / '.claude/skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    (root / 'codex-skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    (root / 'portable-skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    (root / 'adapters/factory/skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    codex_manifest = root / '.codex-plugin/plugin.json'
    codex_data = json.loads(codex_manifest.read_text())
    codex_data['skills'] = './codex-skills/'
    codex_manifest.write_text(json.dumps(codex_data, indent=2))
    for portable_manifest in ('.cursor-plugin/plugin.json',):
        portable_data = json.loads((root / portable_manifest).read_text())
        portable_data['skills'] = './portable-skills/'
        (root / portable_manifest).write_text(json.dumps(portable_data, indent=2))
    binaries = Path(temporary) / 'bin'
    binaries.mkdir()
    cli = r'''
import json
import os
from pathlib import Path
import sys

name = Path(sys.argv[0]).name
args = sys.argv[1:]
with Path(os.environ['FIXTURE_COMMAND_LOG']).open('a') as log:
    log.write(json.dumps([name, args]) + '\n')
if name == 'claude':
    if args == ['--help']:
        print('--plugin-url --plugin-dir .zip')
    raise SystemExit(0)
if name == 'git':
    if args[:1] == ['-C']:
        args = args[2:]
    if args == ['rev-parse', '--is-inside-work-tree']:
        print('true')
    elif args == ['rev-parse', 'HEAD'] or args[:1] == ['rev-list']:
        print('b' * 40 if os.environ['FIXTURE_TAG'] == 'mismatch' and args[:1] == ['rev-list'] else 'a' * 40)
    elif args == ['branch', '--show-current']:
        print('main')
    elif args == ['status', '--porcelain']:
        pass
    elif args[:1] == ['show-ref']:
        raise SystemExit(0 if os.environ['FIXTURE_TAG'] != 'missing' else 1)
    elif args[:2] == ['tag', '-l']:
        if os.environ['FIXTURE_TAG'] != 'missing':
            print('v99.1.0')
    elif args[:1] == ['ls-remote']:
        print('a' * 40 + '\trefs/tags/v99.1.0')
    else:
        print('Forbidden git operation: ' + repr(args), file=sys.stderr)
        raise SystemExit(88)
    raise SystemExit(0)
if name == 'gh':
    if args == ['auth', 'status']:
        raise SystemExit(0)
    if args[:2] == ['release', 'view']:
        raise SystemExit(0 if os.environ['FIXTURE_RELEASE'] == 'present' else 1)
    print('Forbidden gh operation: ' + repr(args), file=sys.stderr)
    raise SystemExit(88)
raise SystemExit(89)
'''
    for name in ['git', 'gh', 'claude']:
        path = binaries / name
        path.write_text('#!' + sys.executable + '\n' + cli)
        path.chmod(0o755)
    for tag, release, expected in [('missing', 'missing', 0), ('present', 'missing', 0),
                                   ('present', 'present', 0), ('mismatch', 'missing', 1)]:
        log = Path(temporary) / (tag + '-' + release + '.jsonl')
        env = dict(os.environ, PATH=str(binaries) + os.pathsep + os.environ['PATH'],
                   HOME=str(Path(temporary) / 'home'), FIXTURE_COMMAND_LOG=str(log),
                   FIXTURE_TAG=tag, FIXTURE_RELEASE=release, OCTOPUS_RELEASE_RUNTIME_SMOKE='0')
        result = subprocess.run(['bash', str(root / 'scripts/validate-release.sh')],
                                cwd=root, env=env, capture_output=True, text=True)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        calls = [(name, args[2:] if name == 'git' and args[:1] == ['-C'] else args)
                 for name, args in calls]
        assert all(name != 'git' or args in [
            ['rev-parse', '--is-inside-work-tree'], ['rev-parse', 'HEAD'],
            ['branch', '--show-current'], ['status', '--porcelain'],
            ['tag', '-l', 'v99.1.0'], ['rev-list', '-n', '1', 'v99.1.0'],
            ['show-ref', '--verify', '--quiet', 'refs/tags/v99.1.0'],
            ['show-ref', '--verify', '--quiet', 'refs/tags/99.1.0'],
            ['ls-remote', 'origin', 'refs/tags/v99.1.0'],
            ['ls-remote', 'origin', 'refs/tags/v99.1.0^{}']]
            for name, args in calls), calls
        assert not any(name == 'gh' and args[:2] != ['release', 'view'] and
                       args != ['auth', 'status'] for name, args in calls), calls
        assert result.returncode == expected, (tag, release, result.returncode, result.stdout, result.stderr)
        if tag == 'missing' or release == 'missing':
            assert 'scripts/release.sh' in result.stdout, result.stdout
        if tag == 'mismatch':
            assert "doesn't point to HEAD" in result.stdout, result.stdout
READ_ONLY
then test_pass; else test_fail "validator mutated release state or lost validation behavior"; fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group validate-release-tag-scope "$group_pid"
set -e

(( group_failures == 0 ))
