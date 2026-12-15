#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Codex plugin manifest"

test_case "Codex default prompts stay within the host limit of three"
if jq -e '.interface.defaultPrompt | (type == "array" and length <= 3)' \
    "$PROJECT_ROOT/.codex-plugin/plugin.json" >/dev/null; then
    test_pass
else
    test_fail "Codex supports at most three interface.defaultPrompt entries"
fi

test_case "Codex listing copy, explicit starter routes and complete skill blurbs are valid"
if python3 - "$PROJECT_ROOT" <<'PY_META'
import json, re, sys
from pathlib import Path
root = Path(sys.argv[1])
manifest = json.loads((root / '.codex-plugin/plugin.json').read_text())
interface = manifest['interface']
skill_root = root / manifest['skills']
assert 0 < len(interface['shortDescription']) <= 30
assert 0 < len(interface['longDescription']) <= 4000
assert 'provider accounts' in interface['longDescription']
assert 'charges' in interface['longDescription']
assert not re.search(r'\b\d+ (providers|personas|commands|skills)\b', interface['longDescription'])
names = set()
for skill in skill_root.rglob('SKILL.md'):
    match = re.search(r'^name:\s*["\']?([^\n"\']+)', skill.read_text(), re.M)
    if match:
        names.add(match[1])
for prompt in interface['defaultPrompt']:
    assert len(prompt) <= 128
    references = re.findall(r'\$([a-z][a-z0-9-]+)', prompt)
    assert references and all(name in names for name in references), prompt
for metadata in skill_root.rglob('agents/openai.yaml'):
    text = metadata.read_text()
    description = json.loads(re.search(r'^  short_description: (.*)$', text, re.M)[1])
    assert 25 <= len(description) <= 64, metadata
    assert not description.endswith(('...', '…')), metadata
    assert '/octo:' not in description, metadata
    assert 'allow_implicit_invocation: false' in text, metadata
print('Listing limits, registered starter routes and all skill blurbs checked')
PY_META
then test_pass; else test_fail "Codex listing or skill presentation metadata is invalid"; fi

test_case "Codex plugin bundles no hooks and leaves root hooks/hooks.json absent"
if jq -e 'has("hooks") | not' "$PROJECT_ROOT/.codex-plugin/plugin.json" >/dev/null \
    && [[ ! -e "$PROJECT_ROOT/hooks/hooks.json" ]]; then
    test_pass
else
    test_fail "Codex plugin must not declare hooks or ship an auto-discovered root hooks/hooks.json"
fi

test_summary
