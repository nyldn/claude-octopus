#!/usr/bin/env python3
"""Behavioral fixtures for portable allocation, publication and recovery."""

import concurrent.futures
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'scripts/helpers/feature-contract.py'
SAFETY = ROOT / 'scripts/helpers/artifact-safety.py'


class Artifacts(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name).resolve() / 'repo'
        self.root.mkdir()
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        self.draft = Path(self.tmp.name).resolve() / 'draft'
        self.draft.write_text('## Purpose\nA bounded feature.\n')

    def tearDown(self):
        self.tmp.cleanup()

    def call(self, *args, success=True):
        result = subprocess.run([sys.executable, str(HELPER), *args, '--root', str(self.root)],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if success else 2, result.stderr)
        return json.loads(result.stdout)

    def allocate(self, name='example'):
        return self.call('resolve', '--create', '--name', name)

    def test_concurrent_different_slugs_and_deleted_ordinal(self):
        def create(name):
            return self.allocate(name)
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(create, [f'feature-{n}' for n in range(8)]))
        ordinals = [int(v['feature'].split('/')[1].split('-')[0]) for v in results]
        self.assertEqual(len(set(ordinals)), 8)
        maximum = max(ordinals)
        # Simulate a deleted feature while retaining its portable allocation.
        for value in results:
            feature = self.root / value['feature']
            (feature / 'feature.json').unlink()
            feature.rmdir()
        later = self.allocate('next')
        self.assertEqual(int(later['feature'].split('/')[1].split('-')[0]), maximum + 1)

    def test_allocated_punctuation_slug_is_discoverable(self):
        for name in ['Add v2.0_exports', '___...---', 'Ship CAFÉ exports!']:
            with self.subTest(name=name):
                selected = self.allocate(name)
                self.assertRegex(selected['feature'], r'^specs/[0-9]{3,9}-[a-z0-9][a-z0-9-]{0,79}$')
                self.call('publish', '--feature', selected['feature'], '--kind', 'spec', '--input', str(self.draft))
                resumed = self.call('resume', '--explicit', selected['feature'])
                self.assertEqual(resumed['feature_id'], selected['feature_id'])
                current = self.call('resolve')
                self.assertIn(selected['feature'], current.get('candidates', [current.get('feature')]))

    def test_existing_root_spec_and_legacy_flag(self):
        (self.root / 'spec.md').write_text('Existing specification')
        selected = self.allocate()
        self.assertTrue(selected['legacy'])
        self.assertFalse((self.root / 'specs').exists())
        self.assertIn('migration', selected['reason'])
        legacy = self.call('resolve', '--create', '--layout', 'legacy')
        self.assertEqual(legacy['spec_path'], 'spec.md')

    def test_nongit_and_unsafe_specs_fallback(self):
        plain = Path(self.tmp.name).resolve() / 'plain'
        plain.mkdir()
        result = subprocess.run([sys.executable, str(HELPER), 'resolve', '--root', str(plain), '--create'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        self.assertTrue(json.loads(result.stdout)['legacy'])
        (self.root / 'specs').symlink_to(plain, target_is_directory=True)
        value = self.allocate()
        self.assertTrue(value['legacy'])
        self.assertEqual(list(plain.iterdir()), [])

    def test_speckit_and_explicit_selection(self):
        (self.root / '.specify').mkdir()
        current = self.root / 'specs/023-login'
        current.mkdir(parents=True)
        (current / 'spec.md').write_text('Spec Kit specification')
        value = self.allocate('login')
        self.assertEqual(value['feature'], 'specs/023-login')
        self.assertFalse((self.root / '.octo').exists())
        explicit = self.call('resolve', '--explicit', 'specs/023-login/spec.md')
        self.assertEqual(explicit['feature'], value['feature'])

    def test_ambiguous_resume_does_not_choose_newest(self):
        for name in ('001-one', '002-two'):
            (self.root / 'specs' / name).mkdir(parents=True)
        recovered = self.call('resume')
        self.assertTrue(recovered['ambiguous'])
        self.assertIsNone(recovered['feature'])

    def test_explicit_resume_requires_the_requested_spec(self):
        feature = self.allocate()['feature']
        self.call('publish', '--feature', feature, '--kind', 'spec', '--input', str(self.draft))
        custom = f'{feature}/design.md'
        for requested in (custom, str(self.root / custom)):
            with self.subTest(missing=requested):
                self.call('resume', '--explicit', requested, success=False)
        (self.root / custom).write_text('## Purpose\nA separate design.\n')
        (self.root / feature / 'plan.md').write_text('Plan for the original specification.\n')
        for requested in (custom, str(self.root / custom)):
            with self.subTest(alternate=requested):
                self.call('resume', '--explicit', requested, success=False)
        self.assertEqual(self.call('resume', '--explicit', feature)['artifacts']['spec']['path'],
                         f'{feature}/spec.md')

    def test_all_artifact_kinds_withhold_unverifiable_credentials(self):
        feature = self.allocate()['feature']
        self.draft.write_text('SERVICE_PASSWORD="inert-secret-fixture"\n')
        for kind in ('spec', 'plan', 'tasks', 'research', 'decisions'):
            value = self.call('publish', '--feature', feature, '--kind', kind, '--input', str(self.draft), '--run-id', 'run-123')
            self.assertTrue(value['withheld'], kind)
            text = (self.root / value['path']).read_text()
            self.assertNotIn('inert-secret-fixture', text)
            self.assertNotIn(str(self.draft), text)
            self.assertIn('run-123', text)

    def test_publication_preserves_authentication_and_credential_policy_prose(self):
        feature = self.allocate()['feature']
        phrases = ('Basic authentication', 'basic usage', 'Basic example', 'the bearer of the token',
                   'Password: must contain 12 characters', 'Password: 12 characters',
                   'secret = rotated monthly')
        for kind, phrase in ((kind, phrase) for kind in
                             ('spec', 'plan', 'tasks', 'research', 'decisions')
                             for phrase in phrases):
            with self.subTest(kind=kind, phrase=phrase):
                prose = phrase + '\n'
                self.draft.write_text(prose)
                value = self.call('publish', '--feature', feature, '--kind', kind,
                                  '--input', str(self.draft), '--provider', 'codex',
                                  '--run-id', 'prose-fixture', '--distilled')
                self.assertFalse(value['withheld'])
                self.assertIn(prose, (self.root / value['path']).read_text())

    def test_scanner_prose_and_credentials_use_both_modes(self):
        cases = [
            ('Basic authentication\nbasic usage\nthe bearer of the token\n', 0, 0),
            ('Password: must contain 12 characters\nPassword: 12 characters\nsecret = rotated monthly\n', 0, 0),
            ('password: unknown-inert-value', 65, 0),
            ('secret = unknown inert words', 65, 0),
            ('token = unknown-inert-value', 65, 0),
            ('service_password=unknown-inert-value', 65, 0),
            ('password: "must contain 12 characters"', 65, 0),
            ('"password": "12 characters"', 65, 0),
            ('secret = rotated monthly-extra', 65, 0),
            ('config.secret = rotated monthly', 65, 0),
            ('PASSWORD=must contain 12 characters', 65, 0),
            ('API_KEY=${API_KEY}\npassword=[REDACTED]\n', 0, 0),
            ('authorization: bearer short', 65, 65),
            ('authorization: basic dXNlcjpwYXNz==', 65, 65),
            ('Authorization: Basic authentication', 65, 65),
            ('"authorization": "basic usage"', 65, 65),
            ('bearer short', 65, 0),
            ('basic dXNlcjpwYXNz==', 65, 0),
            ('OPENAI_API_KEY=sk-proj-' + 'a' * 20, 65, 65),
            ('-----BEGIN PRIVATE KEY-----\ninert\n-----END PRIVATE KEY-----', 65, 65),
            ('eyJ' + 'a' * 10 + '.' + 'b' * 10 + '.' + 'c' * 10, 65, 65),
            ('https://user:unknown-inert-value@example.test', 65, 65),
        ]
        for name in ('ACCESS_TOKEN', 'REFRESH_TOKEN', 'PRIVATE_KEY'):
            for field in (name, name.lower(), name.title()):
                cases.extend(((field + '=unknown-inert-value', 65, 0),
                              ('"' + field + '":"unknown-inert-value"', 65, 0),
                              (field + '=${' + name + '}', 0, 0),
                              ('"' + field + '":"[REDACTED]"', 0, 0)))
        for text, full, recognizable in cases:
            for args, expected in (([], full), (['--recognizable-only'], recognizable)):
                with self.subTest(text=text, args=args):
                    result = subprocess.run([sys.executable, str(SAFETY), *args],
                                            input=text, capture_output=True, text=True)
                    self.assertEqual(result.returncode, expected)
                    self.assertEqual(result.stdout, '')
                    self.assertEqual(result.stderr, '')

    def test_publication_retains_lowercase_credential_safety(self):
        feature = self.allocate()['feature']
        for credential in ('password=unknown-inert-value', 'secret = unknown inert words',
                           'token=unknown-inert-value', 'service_password=unknown-inert-value'):
            with self.subTest(credential=credential):
                self.draft.write_text(credential)
                value = self.call('publish', '--feature', feature, '--kind', 'spec',
                                  '--input', str(self.draft))
                self.assertTrue(value['withheld'])
                self.assertNotIn(credential.split('=', 1)[-1], (self.root / value['path']).read_text())
        for credential in ('authorization: bearer short', 'authorization: basic dXNlcjpwYXNz==',
                           'Authorization: Basic authentication', '"authorization": "basic usage"',
                           'bearer short', 'basic dXNlcjpwYXNz=='):
            with self.subTest(credential=credential):
                self.draft.write_text(credential)
                value = self.call('publish', '--feature', feature, '--kind', 'spec',
                                  '--input', str(self.draft))
                self.assertFalse(value['withheld'])
                self.assertIn('[REDACTED-AUTHORIZATION]', (self.root / value['path']).read_text())
                self.assertNotIn(credential, (self.root / value['path']).read_text())

    def test_publication_checks_bare_credential_fields_and_placeholders(self):
        feature = self.allocate()['feature']
        for name in ('ACCESS_TOKEN', 'REFRESH_TOKEN', 'PRIVATE_KEY'):
            for field in (name, name.lower(), name.title()):
                for value, withheld in (('unknown-inert-value', True),
                                        ('"unknown-inert-value"', True),
                                        ('${' + name + '}', False), ('"[REDACTED]"', False)):
                    for text in (field + '=' + value, '"' + field + '":' + value):
                        with self.subTest(text=text):
                            self.draft.write_text(text + '\n')
                            published = self.call('publish', '--feature', feature, '--kind', 'spec',
                                                  '--input', str(self.draft), '--run-id', 'bare-field-fixture')
                            self.assertEqual(published['withheld'], withheld)
                            body = (self.root / published['path']).read_text()
                            if withheld:
                                self.assertNotIn('unknown-inert-value', body)
                            else:
                                self.assertIn(text, body)

    def test_publication_redacts_each_recognizable_credential(self):
        feature = self.allocate()['feature']
        credentials = ('sk-proj-' + 'a' * 20,
                       '-----BEGIN PRIVATE KEY-----\ninert fixture\n-----END PRIVATE KEY-----',
                       'eyJ' + 'a' * 10 + '.' + 'b' * 10 + '.' + 'c' * 10,
                       'https://user:unknown-inert-value@example.test')
        for credential in credentials:
            with self.subTest(credential=credential):
                self.draft.write_text('Accepted synthesis.\n' + credential + '\n')
                value = self.call('publish', '--feature', feature, '--kind', 'spec',
                                  '--input', str(self.draft))
                self.assertFalse(value['withheld'])
                published = (self.root / value['path']).read_text()
                self.assertNotIn(credential, published)
                self.assertIn('Accepted synthesis.', published)
                self.assertIn('[REDACTED-', published)

    def test_redaction_and_research_attribution(self):
        feature = self.allocate()['feature']
        self.draft.write_text('Accepted synthesis.\n-----BEGIN PRIVATE KEY-----\ninert fixture\n-----END PRIVATE KEY-----\nBearer inert-fixture\n')
        value = self.call('publish', '--feature', feature, '--kind', 'research', '--input', str(self.draft),
                          '--provider', 'codex', '--model', 'gpt-6.1-sol', '--run-id', 'probe-exact-1', '--distilled')
        self.assertFalse(value['withheld'])
        text = (self.root / value['path']).read_text()
        self.assertIn('Provider: codex', text)
        self.assertIn('Collected:', text)
        self.assertIn('Runtime run: probe-exact-1', text)
        self.assertNotIn('inert fixture', text)
        self.assertNotIn('Bearer inert', text)

    def test_research_rejects_raw_or_unattributed_input(self):
        feature = self.allocate()['feature']
        value = self.call('publish', '--feature', feature, '--kind', 'research', '--input', str(self.draft))
        self.assertTrue(value['withheld'])

    def test_repository_only_recovery_and_historical_evidence(self):
        feature = self.allocate()['feature']
        for kind in ('spec', 'plan', 'tasks', 'decisions'):
            self.call('publish', '--feature', feature, '--kind', kind, '--input', str(self.draft), '--provider', 'claude', '--model', 'sonnet')
        env = {'PATH': os.environ['PATH'], 'HOME': str(Path(self.tmp.name) / 'fresh-home')}
        result = subprocess.run([sys.executable, str(HELPER), 'resume', '--root', str(self.root)], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        value = json.loads(result.stdout)
        self.assertEqual(value['phase'], 'develop')
        self.assertEqual(set(value['artifacts']), {'spec', 'plan', 'tasks', 'decisions'})
        self.assertTrue(value['historical_completion'])

    def test_manifest_excludes_runtime_snapshot_and_home_paths(self):
        feature = self.allocate()['feature']
        for payload in ({'policy': {'source': 'AGENTS.md', 'digest': 'abc', 'text': 'raw policy'}},
                        {'task_completion': {'path': '/Users/person/private'}}):
            self.draft.write_text(json.dumps(payload))
            value = self.call('update', '--feature', feature, '--input', str(self.draft), success=False)
            self.assertFalse(value['published'])

    def test_symlink_leaf_and_oversized_input(self):
        feature = self.allocate()['feature']
        other = Path(self.tmp.name) / 'other'
        other.write_text('preserve')
        (self.root / feature / 'spec.md').symlink_to(other)
        self.call('publish', '--feature', feature, '--kind', 'spec', '--input', str(self.draft), success=False)
        self.assertEqual(other.read_text(), 'preserve')
        (self.root / feature / 'spec.md').unlink()
        self.draft.write_bytes(b'a' * 1048577)
        value = self.call('publish', '--feature', feature, '--kind', 'spec', '--input', str(self.draft))
        self.assertTrue(value['withheld'])

    def test_unsafe_metadata_cannot_publish_a_partial_artifact(self):
        feature = self.allocate()['feature']
        artifact = self.root / feature / 'spec.md'
        artifact.write_text('Preserve this accepted spec.\n')
        metadata = self.root / feature / 'feature.json'
        value = json.loads(metadata.read_text())
        value['OPENAI_API_KEY'] = 'unknown-inert-value'
        metadata.write_text(json.dumps(value))
        before = artifact.read_bytes()
        self.call('publish', '--feature', feature, '--kind', 'spec', '--input', str(self.draft), success=False)
        self.assertEqual(artifact.read_bytes(), before)
        self.assertEqual(json.loads(metadata.read_text()), value)

    def test_safety_scanner_failure_is_silent(self):
        for text in ('API_KEY=\nsecret-next-line', '-----BEGIN PRIVATE KEY-----\nincomplete', '\x00control',
                     'TOKEN="inert fixture"', 'Authorization: Bearer fixture'):
            result = subprocess.run([sys.executable, str(SAFETY)], input=text, capture_output=True, text=True)
            self.assertEqual(result.returncode, 65)
            self.assertEqual(result.stdout, '')
            self.assertEqual(result.stderr, '')

    def test_quote_aware_assignment_redaction_and_certification(self):
        spec = importlib.util.spec_from_file_location('artifact_safety_mod', SAFETY)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        # Multiple assignments on one line: a leading placeholder must NOT exempt a subsequent secret.
        multi = 'TOKEN="[REDACTED]" PASSWORD="real-secret-value"'
        self.assertFalse(mod.certify(multi))
        redacted_multi = mod.redact_assignments(multi)
        self.assertIn('TOKEN="[REDACTED]"', redacted_multi)
        self.assertNotIn('real-secret-value', redacted_multi)
        self.assertTrue(mod.certify(redacted_multi))

        # Concatenated suffixes after a quoted placeholder must fail certify and be fully redacted.
        for concat in (
            "TOKEN='[REDACTED]'private-suffix",
            'TOKEN="[REDACTED]"private-suffix',
            'TOKEN="[REDACTED]""real-secret-value"',
            'TOKEN="[REDACTED]" + "real-secret-value"',
            'TOKEN="[REDACTED]" "real-secret-value"',
            '{"TOKEN": "[REDACTED]", "PASSWORD": "real-secret-value"}',
        ):
            with self.subTest(concat=concat):
                self.assertFalse(mod.certify(concat))
                redacted = mod.redact_assignments(concat)
                self.assertNotIn('private-suffix', redacted)
                self.assertNotIn('real-secret-value', redacted)
                self.assertTrue(mod.certify(redacted), redacted)

        # Lone placeholders and multi-placeholder lines must remain intact and certified.
        for safe in (
            'TOKEN="[REDACTED]"',
            "TOKEN='[REDACTED]' # comment",
            'TOKEN="[REDACTED]" PASSWORD="[REDACTED]"',
            '{"TOKEN": "[REDACTED]", "PASSWORD": "[REDACTED]"}',
            '{"PASSWORD": "[REDACTED]", "ok": 1}',
            'API_KEY=${API_KEY}',
        ):
            with self.subTest(safe=safe):
                self.assertTrue(mod.certify(safe))
                self.assertEqual(mod.redact_assignments(safe), safe)

        # Thread 5: JSON whitespace (including newlines) around ':' must still be detected,
        # while empty-value handling stays fail-closed.
        for json_nl in (
            '{"PASSWORD"\n: "inert-secret-value"}',
            '{"PASSWORD":\n "inert-secret-value"}',
            '{"PASSWORD"\n:\n "inert-secret-value", "ok": 1}',
        ):
            with self.subTest(json_nl=json_nl):
                self.assertFalse(mod.certify(json_nl))
                redacted = mod.redact_assignments(json_nl)
                self.assertNotIn('inert-secret-value', redacted)
                self.assertTrue(mod.certify(redacted), redacted)
        for empty_fail_closed in ('{"PASSWORD":\n}', 'API_KEY=\n[REDACTED]', 'PASSWORD:\n[REDACTED]'):
            with self.subTest(empty_fail_closed=empty_fail_closed):
                self.assertFalse(mod.certify(empty_fail_closed))

        # Unquoted shell '=' assignments must NOT truncate at commas, braces, or brackets,
        # while JSON ':' separators (',' / '}' / ']') remain intact.
        for shell_val in (
            'PASSWORD=prefix,private-suffix',
            'PASSWORD=[REDACTED],private-suffix',
            'PASSWORD=example}private-suffix',
            'PASSWORD=[REDACTED]]private-suffix',
        ):
            with self.subTest(shell_val=shell_val):
                self.assertFalse(mod.certify(shell_val))
                redacted = mod.redact_assignments(shell_val)
                self.assertEqual(redacted, 'PASSWORD=[REDACTED]')
                self.assertTrue(mod.certify(redacted))

        # Incomplete multi-line quoted values must remain unsafe (fail-closed) after redaction.
        multiline_unclosed = 'PASSWORD="prefix\nprivate-suffix"'
        self.assertFalse(mod.certify(multiline_unclosed))
        redacted_unclosed = mod.redact_assignments(multiline_unclosed)
        self.assertFalse(mod.certify(redacted_unclosed))

        # Nested JSON containers in credential fields must be redacted in full (not split at nested commas).
        nested_json = '{"PASSWORD":{"dev":"first-inert","prod":"second-inert"},"ok":1}'
        self.assertFalse(mod.certify(nested_json))
        redacted_nested = mod.redact_assignments(nested_json)
        self.assertEqual(redacted_nested, '{"PASSWORD":[REDACTED],"ok":1}')
        self.assertTrue(mod.certify(redacted_nested))

        # Escaped shell delimiters must stay part of the value; trailing backslash fails closed.
        escaped_semi = r'PASSWORD=prefix\;private-suffix'
        self.assertFalse(mod.certify(escaped_semi))
        self.assertEqual(mod.redact_assignments(escaped_semi), 'PASSWORD=[REDACTED]')
        trailing_bs = 'PASSWORD=prefix\\\nprivate-suffix'
        self.assertFalse(mod.certify(mod.redact_assignments(trailing_bs)))

        # Thousands of assignments on one line (both uppercase and lowercase) must complete linearly.
        many_same_line = ' '.join('TOKEN="[REDACTED]"' for _ in range(5000))
        self.assertTrue(mod.certify(many_same_line))
        many_lower_line = ' '.join('password=[REDACTED]' for _ in range(5000))
        self.assertTrue(mod.certify(many_lower_line))

        # Mismatched container closers must fail closed immediately without looping.
        for malformed in ('{"PASSWORD":[1}', '{"PASSWORD":{1]', '{"PASSWORD":[{"a":1}]}', '{"PASSWORD":[1,2}'):
            with self.subTest(malformed=malformed):
                if malformed == '{"PASSWORD":[{"a":1}]}':
                    self.assertEqual(mod.redact_assignments(malformed), '{"PASSWORD":[REDACTED]}')
                    self.assertTrue(mod.certify(mod.redact_assignments(malformed)))
                else:
                    self.assertFalse(mod.certify(malformed))
                    self.assertFalse(mod.certify(mod.redact_assignments(malformed)))
        json_obj = '{"PASSWORD": "inert-secret-value", "ok": 1}'
        redacted_json_obj = mod.redact_assignments(json_obj)
        self.assertEqual(redacted_json_obj, '{"PASSWORD": [REDACTED], "ok": 1}')
        self.assertTrue(mod.certify(redacted_json_obj))

        # Thread 7: Iterative parsing must handle 1,500+ words and concatenations without RecursionError.
        # Unquoted placeholders followed by trailing plain words must fail certify and redact completely.
        long_redacted_words = 'PASSWORD=[REDACTED] ' + 'word ' * 1500
        self.assertFalse(mod.certify(long_redacted_words))
        self.assertEqual(mod.redact_assignments(long_redacted_words), 'PASSWORD=[REDACTED] ')
        self.assertTrue(mod.certify(mod.redact_assignments(long_redacted_words)))

        # Unmatched ')' inside JSON unquoted value must not truncate redaction.
        paren_json = '{"PASSWORD": inert)suffix}'
        self.assertFalse(mod.certify(paren_json))
        self.assertEqual(mod.redact_assignments(paren_json), '{"PASSWORD": [REDACTED]}')
        self.assertTrue(mod.certify(mod.redact_assignments(paren_json)))

        # Quoted/expression placeholders followed by trailing plain words must fail certify and redact.
        for trailing in (
            'PASSWORD="[REDACTED]" realsecret',
            'PASSWORD=${{ secrets.PW }} realsecret',
            'PASSWORD=$(printf prefix; printf private-suffix)',
            '"PASSWORD": prefix;part=private-suffix',
        ):
            with self.subTest(trailing=trailing):
                self.assertFalse(mod.certify(trailing))
                redacted = mod.redact_assignments(trailing)
                self.assertNotIn('realsecret', redacted)
                self.assertNotIn('private-suffix', redacted)
                self.assertTrue(mod.certify(redacted), redacted)

        long_secret_words = 'PASSWORD=inert-secret ' + 'word ' * 1500
        self.assertFalse(mod.certify(long_secret_words))
        redacted_long_secret = mod.redact_assignments(long_secret_words)
        self.assertNotIn('inert-secret', redacted_long_secret)
        self.assertTrue(mod.certify(redacted_long_secret))

        long_plus_concat = 'PASSWORD="a"' + ' + "b"' * 1500
        self.assertFalse(mod.certify(long_plus_concat))
        self.assertEqual(mod.redact_assignments(long_plus_concat), 'PASSWORD=[REDACTED]')

        long_adj_concat = 'PASSWORD="[REDACTED]"' + ' "b"' * 1500
        self.assertFalse(mod.certify(long_adj_concat))
        self.assertEqual(mod.redact_assignments(long_adj_concat), 'PASSWORD=[REDACTED]')


if __name__ == '__main__':
    unittest.main()
