import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    MAX_PORTABLE_INSTRUCTIONS_LINES,
    TABLE_BEGIN_MARKER,
    TABLE_END_MARKER,
    loadAdapterRegistry,
    main,
    renderCompatibilityTable,
    spliceCompatibilityTable,
    validateAdapterRegistry,
} from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const GENERATOR = path.join(ROOT, 'scripts', 'generate-compatibility-table.mjs');

test('config/adapters.json passes registry validation, covers all 3 adapter tiers, and ships portable/ in npm package', () => {
    const registry = loadAdapterRegistry(ROOT);
    assert.doesNotThrow(() => validateAdapterRegistry(ROOT, registry));

    const ids = new Set(registry.adapters.map((a) => a.id));
    for (const expectedId of [
        'claude-code', 'codex',
        'cursor', 'factory', 'opencode', 'copilot-cli', 'gemini-cli', 'qwen-code', 'devin', 'pi',
        'windsurf', 'cline', 'antigravity', 'goose', 'kiro', 'zed', 'amp', 'junie', 'jules',
    ]) {
        assert.ok(ids.has(expectedId), `missing adapter entry: ${expectedId}`);
    }

    const tier1 = registry.adapters.filter((a) => a.tier === 1).map((a) => a.id);
    assert.deepEqual(tier1, ['claude-code', 'codex']);

    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    for (const requiredEntry of ['config/', 'portable/', 'portable-skills/', 'scripts/']) {
        assert.ok(pkg.files.includes(requiredEntry), `package.json files must include ${requiredEntry}`);
    }
});

test('zero bundled hooks exist outside Claude Code and root hooks/hooks.json stays absent', () => {
    const registry = loadAdapterRegistry(ROOT);
    const hooked = registry.adapters.filter((a) => a.bundled_hooks || a.hooks_manifest !== null).map((a) => a.id);
    assert.deepEqual(hooked, ['claude-code']);
    assert.equal(fs.lstatSync(path.join(ROOT, 'hooks', 'hooks.json'), { throwIfNoEntry: false }), undefined);
});

test('portable/OCTOPUS.md stays within 60 lines, remains host-neutral, and keeps AGENTS.md intact', () => {
    const portablePath = path.join(ROOT, 'portable', 'OCTOPUS.md');
    const agentsPath = path.join(ROOT, 'AGENTS.md');
    assert.ok(fs.existsSync(portablePath), 'portable/OCTOPUS.md must exist');
    assert.ok(fs.existsSync(agentsPath), 'root AGENTS.md must remain intact');

    const raw = fs.readFileSync(portablePath, 'utf8').replace(/\r\n/g, '\n');
    const lines = raw.endsWith('\n') ? raw.slice(0, -1).split('\n') : raw.split('\n');
    assert.ok(lines.length > 10, `portable/OCTOPUS.md looks unexpectedly short (${lines.length} lines)`);
    assert.ok(
        lines.length <= MAX_PORTABLE_INSTRUCTIONS_LINES,
        `portable/OCTOPUS.md has ${lines.length} lines (max ${MAX_PORTABLE_INSTRUCTIONS_LINES})`,
    );
    assert.ok(!raw.startsWith('---\n'), 'portable/OCTOPUS.md must not depend on Claude-specific YAML frontmatter');
    assert.ok(!raw.includes('disable-model-invocation'), 'portable/OCTOPUS.md must stay host-neutral');
    assert.ok(!raw.includes('CLAUDE_PLUGIN_ROOT'), 'portable/OCTOPUS.md must not assume CLAUDE_PLUGIN_ROOT');
    assert.ok(!raw.includes('/octo:'), 'portable/OCTOPUS.md must not assume Claude /octo: slash syntax');
});

test('compatibility table generator is deterministic, enforces single marker pairs, preserves CRLF, and cleans up failed writes', () => {
    const registry = loadAdapterRegistry(ROOT);
    const first = renderCompatibilityTable(registry);
    const second = renderCompatibilityTable(registry);
    assert.equal(first, second);

    const verifiedRows = first.split('\n').filter((line) => line.includes('| `verified` |'));
    assert.equal(verifiedRows.length, 2, `expected exactly 2 verified hosts (Claude Code, Codex CLI), got:\n${verifiedRows.join('\n')}`);
    assert.ok(verifiedRows.some((line) => line.includes('| Claude Code |')));
    assert.ok(verifiedRows.some((line) => line.includes('| Codex CLI |')));

    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-compat-gen-'));
    try {
        const target = path.join(scratch, 'COMPAT.md');
        fs.writeFileSync(
            target,
            `# Compatibility\n\n${TABLE_BEGIN_MARKER}\nstale\n${TABLE_END_MARKER}\n\nFooter.\n`,
            'utf8',
        );

        const staleCheck = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--check', target], { encoding: 'utf8' });
        assert.equal(staleCheck.status, 1, 'stale compatibility file must fail --check');

        const writeOut = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--out', target], { encoding: 'utf8' });
        assert.equal(writeOut.status, 0, `expected --out exit 0: ${writeOut.stderr}`);

        const freshCheck = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--check', target], { encoding: 'utf8' });
        assert.equal(freshCheck.status, 0, `expected --check exit 0 after --out: ${freshCheck.stderr}`);

        const written = fs.readFileSync(target, 'utf8');
        assert.ok(written.startsWith('# Compatibility\n\n' + TABLE_BEGIN_MARKER + '\n'));
        assert.ok(written.endsWith(TABLE_END_MARKER + '\n\nFooter.\n'));

        // Restrictive destination file permissions (e.g. 0600) must be preserved across --out.
        if (process.platform !== 'win32') {
            const privateTarget = path.join(scratch, 'PRIVATE.md');
            fs.writeFileSync(
                privateTarget,
                `Private\n${TABLE_BEGIN_MARKER}\nstale\n${TABLE_END_MARKER}\n`,
                { encoding: 'utf8', mode: 0o600 },
            );
            fs.chmodSync(privateTarget, 0o600);
            const privOut = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--out', privateTarget], { encoding: 'utf8' });
            assert.equal(privOut.status, 0, `private --out failed: ${privOut.stderr}`);
            assert.equal(fs.statSync(privateTarget).mode & 0o777, 0o600, '--out must preserve restrictive destination file mode');
        }

        // Manifest paths and rule targets containing GFM pipes must be escaped in rendered rows.
        const pipeRegistry = structuredClone(registry);
        pipeRegistry.adapters.find((a) => a.id === 'devin').manifest_paths = ['config/host|preview.json'];
        pipeRegistry.adapters.find((a) => a.id === 'goose').rule_target.project = '.goose|hints';
        const pipeTable = renderCompatibilityTable(pipeRegistry);
        const devinRow = pipeTable.split('\n').find((line) => line.startsWith('| Devin |'));
        const gooseRow = pipeTable.split('\n').find((line) => line.startsWith('| Goose |'));
        assert.ok(devinRow && devinRow.includes('`config/host\\|preview.json`'), `expected escaped pipe in Devin row: ${devinRow}`);
        assert.ok(gooseRow && gooseRow.includes('`.goose\\|hints`'), `expected escaped pipe in Goose row: ${gooseRow}`);
        assert.equal(devinRow.replace(/\\\|/g, '').split('|').length - 2, 7, 'escaped pipe must not shift GFM columns');

        // Duplicate marker pairs must fail closed instead of ignoring the second block.
        const dupFile = path.join(scratch, 'DUP.md');
        fs.writeFileSync(
            dupFile,
            `${TABLE_BEGIN_MARKER}\n${first}${TABLE_END_MARKER}\n${TABLE_BEGIN_MARKER}\nold\n${TABLE_END_MARKER}\n`,
            'utf8',
        );
        const dupCheck = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--check', dupFile], { encoding: 'utf8' });
        assert.equal(dupCheck.status, 1, 'duplicate marker pairs must fail --check');
        assert.throws(() => spliceCompatibilityTable(fs.readFileSync(dupFile, 'utf8'), first), /Malformed or duplicate/);

        // CRLF files stay CRLF on --out and pass --check.
        const crlfFile = path.join(scratch, 'CRLF.md');
        fs.writeFileSync(
            crlfFile,
            `# Compatibility\r\n\r\n${TABLE_BEGIN_MARKER}\r\nstale\r\n${TABLE_END_MARKER}\r\n`,
            'utf8',
        );
        const crlfOut = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--out', crlfFile], { encoding: 'utf8' });
        assert.equal(crlfOut.status, 0, `CRLF --out failed: ${crlfOut.stderr}`);
        const crlfContent = fs.readFileSync(crlfFile, 'utf8');
        assert.equal(crlfContent.replace(/\r\n/g, '').includes('\n'), false, 'CRLF file must not contain bare LF');
        const crlfCheck = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--check', crlfFile], { encoding: 'utf8' });
        assert.equal(crlfCheck.status, 0, `CRLF --check failed: ${crlfCheck.stderr}`);

        // A failed rename must clean up the unique temporary file without touching unrelated files.
        const failTarget = path.join(scratch, 'rename-fail.md');
        const preExistingTmp = `${failTarget}.tmp.${process.pid}`;
        fs.writeFileSync(preExistingTmp, 'keep-me\n', 'utf8');
        const origRename = fs.renameSync;
        fs.renameSync = () => {
            throw new Error('simulated rename failure');
        };
        try {
            assert.throws(() => main(['--root', ROOT, '--out', failTarget]), /simulated rename failure/);
        } finally {
            fs.renameSync = origRename;
        }
        const leftovers = fs.readdirSync(scratch).filter((f) => f.startsWith('rename-fail.md.tmp.'));
        assert.deepEqual(leftovers, [`rename-fail.md.tmp.${process.pid}`], 'failed rename must remove only its own temp file');
        assert.equal(fs.readFileSync(preExistingTmp, 'utf8'), 'keep-me\n');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('adapter registry validation fails closed on bundled non-Claude hooks, Tier 2 verified claims, malformed planned manifests, bad paths/types, and symlink escapes', () => {
    const base = loadAdapterRegistry(ROOT);

    // 1. Reject bundled_hooks=true on non-Claude adapter.
    const withHookedCodex = structuredClone(base);
    withHookedCodex.adapters.find((a) => a.id === 'codex').bundled_hooks = true;
    assert.throws(() => validateAdapterRegistry(ROOT, withHookedCodex), /bundled_hooks=false/);

    // 2. Reject verified status on a Tier 2 host even with non-empty verification_basis.
    const tier2Verified = structuredClone(base);
    Object.assign(tier2Verified.adapters.find((a) => a.id === 'cursor'), {
        status: 'verified',
        verification_basis: 'Static manifest inspection only',
    });
    assert.throws(() => validateAdapterRegistry(ROOT, tier2Verified), /Tier 1/);

    // 3. Reject verified status without verification_basis on a Tier 1 host.
    const missingBasis = structuredClone(base);
    missingBasis.adapters.find((a) => a.id === 'codex').verification_basis = null;
    assert.throws(() => validateAdapterRegistry(ROOT, missingBasis), /verification_basis/);

    // 4. Reject path traversal and bad field types across rule_target, context_file, target_skills_dir, invocation.
    const traversal = structuredClone(base);
    traversal.adapters.find((a) => a.id === 'codex').manifest_paths = ['../escape.json'];
    assert.throws(() => validateAdapterRegistry(ROOT, traversal), /escapes repository root/);

    const badRuleProject = structuredClone(base);
    badRuleProject.adapters.find((a) => a.id === 'goose').rule_target.project = '../../etc/passwd';
    assert.throws(() => validateAdapterRegistry(ROOT, badRuleProject), /rule_target\.project/);

    const badRuleUser = structuredClone(base);
    badRuleUser.adapters.find((a) => a.id === 'goose').rule_target.user = 23;
    assert.throws(() => validateAdapterRegistry(ROOT, badRuleUser), /rule_target\.user/);

    const badRuleUserTraversal = structuredClone(base);
    badRuleUserTraversal.adapters.find((a) => a.id === 'goose').rule_target.user = '~/../escape';
    assert.throws(() => validateAdapterRegistry(ROOT, badRuleUserTraversal), /rule_target\.user/);

    const missingContext = structuredClone(base);
    missingContext.adapters.find((a) => a.id === 'opencode').context_file = 'missing-file.md';
    assert.throws(() => validateAdapterRegistry(ROOT, missingContext), /implemented context_file missing/);

    const badTargetSkills = structuredClone(base);
    badTargetSkills.adapters.find((a) => a.id === 'codex').target_skills_dir = 12;
    assert.throws(() => validateAdapterRegistry(ROOT, badTargetSkills), /target_skills_dir/);

    const badInvocation = structuredClone(base);
    badInvocation.adapters.find((a) => a.id === 'codex').invocation = 123;
    assert.throws(() => validateAdapterRegistry(ROOT, badInvocation), /codex: invocation/);

    const badTiersFalse = structuredClone(base);
    badTiersFalse.tiers = false;
    assert.throws(() => validateAdapterRegistry(ROOT, badTiersFalse), /tiers must be a JSON object/);

    const badTierDesc = structuredClone(base);
    badTierDesc.tiers['1'] = 42;
    assert.throws(() => validateAdapterRegistry(ROOT, badTierDesc), /tiers\["1"\]/);

    const badCursorBasis = structuredClone(base);
    badCursorBasis.adapters.find((a) => a.id === 'cursor').verification_basis = {};
    assert.throws(() => validateAdapterRegistry(ROOT, badCursorBasis), /cursor: verification_basis/);

    const badDevinBasis = structuredClone(base);
    badDevinBasis.adapters.find((a) => a.id === 'devin').verification_basis = [];
    assert.throws(() => validateAdapterRegistry(ROOT, badDevinBasis), /devin: verification_basis/);

    // 5. Reject malformed or hooked planned manifests, oversized portable doc, and symlink escapes.
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapter-neg-'));
    const outsideDir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapter-outside-'));
    try {
        fs.mkdirSync(path.join(scratch, 'portable'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'config'), { recursive: true });
        fs.mkdirSync(path.join(scratch, '.codex-plugin'), { recursive: true });
        fs.writeFileSync(path.join(scratch, 'portable', 'OCTOPUS.md'), 'line\n'.repeat(61), 'utf8');
        fs.writeFileSync(path.join(scratch, '.codex-plugin', 'plugin.json'), JSON.stringify({ name: 'x', hooks: {} }), 'utf8');
        fs.writeFileSync(path.join(scratch, 'gemini-extension.json'), '{malformed', 'utf8');

        const fixtureRegistry = {
            schema_version: 1,
            portable_instructions: 'portable/OCTOPUS.md',
            portable_skills_dir: 'portable-skills',
            tiers: base.tiers,
            adapters: [
                {
                    ...base.adapters.find((a) => a.id === 'codex'),
                    skills_dir: null,
                },
                {
                    ...base.adapters.find((a) => a.id === 'gemini-cli'),
                    implemented: false,
                    status: 'planned',
                    skills_dir: null,
                },
            ],
        };
        assert.throws(
            () => validateAdapterRegistry(scratch, fixtureRegistry),
            (err) => err instanceof Error
                && err.message.includes('61 lines')
                && err.message.includes('must not declare hooks')
                && err.message.includes('gemini-cli:'),
        );

        // Symlinked parent escaping root for a planned leaf and dangling symlinks must be rejected.
        if (process.platform !== 'win32') {
            fs.writeFileSync(path.join(scratch, 'portable', 'OCTOPUS.md'), 'line\n'.repeat(20), 'utf8');
            fs.symlinkSync(outsideDir, path.join(scratch, 'escaped-parent'));
            fs.symlinkSync(path.join(outsideDir, 'missing.json'), path.join(scratch, 'dangling.json'));

            const symlinkRegistry = {
                schema_version: 1,
                portable_instructions: 'portable/OCTOPUS.md',
                portable_skills_dir: 'portable-skills',
                tiers: base.tiers,
                adapters: [
                    {
                        ...base.adapters.find((a) => a.id === 'devin'),
                        implemented: false,
                        status: 'planned',
                        skills_dir: null,
                        manifest_paths: ['escaped-parent/planned.json', 'dangling.json'],
                    },
                ],
            };
            assert.throws(
                () => validateAdapterRegistry(scratch, symlinkRegistry),
                (err) => err instanceof Error
                    && err.message.includes('Resolved symlink escapes repository root')
                    && err.message.includes('Dangling symlink not allowed'),
            );
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
        fs.rmSync(outsideDir, { recursive: true, force: true });
    }
});

test('portable-skills/ matches codex-skills/ skill coverage, stays host-neutral, passes --target portable --check, and fails closed on Codex/hook leaks', () => {
    const portableRoot = path.join(ROOT, 'portable-skills');
    const codexRoot = path.join(ROOT, 'codex-skills');
    assert.ok(fs.existsSync(portableRoot), 'portable-skills/ must exist');
    assert.ok(
        fs.existsSync(path.join(portableRoot, 'blocks', 'portable-host-adapter.md')),
        'portable-skills/blocks/portable-host-adapter.md must exist',
    );
    assert.equal(
        fs.existsSync(path.join(portableRoot, 'blocks', 'codex-host-adapter.md')),
        false,
        'portable-skills/ must not ship codex-host-adapter.md',
    );

    const collectSkills = (dir, base = dir) => {
        const out = [];
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            assert.ok(!entry.isSymbolicLink(), `unexpected symlink in ${dir}: ${entry.name}`);
            const abs = path.join(dir, entry.name);
            if (entry.isDirectory()) {
                out.push(...collectSkills(abs, base));
            } else if (entry.name === 'SKILL.md') {
                out.push(path.relative(base, abs).split(path.sep).join('/'));
            }
        }
        return out.sort();
    };

    const portableSkills = collectSkills(portableRoot);
    const codexSkills = collectSkills(codexRoot);
    assert.deepEqual(portableSkills, codexSkills, 'portable-skills/ and codex-skills/ must cover the exact same SKILL.md entries');

    for (const relSkill of portableSkills) {
        const txt = fs.readFileSync(path.join(portableRoot, relSkill), 'utf8');
        assert.ok(!txt.includes('Host: Codex CLI'), `${relSkill} must not contain Codex preamble`);
        assert.ok(!txt.includes('codex-skills/'), `${relSkill} must not reference codex-skills/`);
        assert.ok(!txt.includes('codex-host-adapter.md'), `${relSkill} must not reference codex-host-adapter.md`);
        assert.ok(!txt.includes('${OCTO_ROOT:-${OCTO_ROOT:'), `${relSkill} must not double-wrap OCTO_ROOT`);
        assert.ok(txt.includes('disable-model-invocation: true'), `${relSkill} must keep explicit-only invocation`);
    }

    // Confirm zero openai.yaml or *hooks.json files exist anywhere under portable-skills/.
    const walkForbidden = (dir) => {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            const abs = path.join(dir, entry.name);
            if (entry.isDirectory()) {
                walkForbidden(abs);
            } else {
                assert.notEqual(entry.name, 'openai.yaml', `unexpected Codex openai.yaml in portable-skills: ${abs}`);
                assert.ok(!entry.name.endsWith('hooks.json'), `unexpected hook manifest in portable-skills: ${abs}`);
            }
        }
    };
    walkForbidden(portableRoot);

    const builder = path.join(ROOT, 'scripts', 'build-codex-skills.sh');
    const checkPortable = spawnSync('bash', [builder, '--target', 'portable', '--check'], {
        cwd: ROOT,
        encoding: 'utf8',
        timeout: 60000,
    });
    assert.equal(checkPortable.status, 0, `build-codex-skills.sh --target portable --check failed: ${checkPortable.stderr}`);

    const badTarget = spawnSync('bash', [builder, '--target', 'bogus'], {
        cwd: ROOT,
        encoding: 'utf8',
        timeout: 5000,
    });
    assert.equal(badTarget.status, 2, 'unsupported --target must exit 2');

    // validate-plugin-assembly.py passes on repo root and rejects leaked openai.yaml / hooks in portable-skills/.
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const okVal = spawnSync('python3', [validator, '--root', ROOT], { encoding: 'utf8', timeout: 30000 });
    assert.equal(okVal.status, 0, `validate-plugin-assembly.py failed on repo root: ${okVal.stderr}`);

    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-portable-val-'));
    try {
        fs.mkdirSync(path.join(scratch, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'config'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'portable-skills', 'demo-skill', 'agents'), { recursive: true });
        fs.writeFileSync(
            path.join(scratch, '.claude-plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }),
        );
        fs.writeFileSync(
            path.join(scratch, 'config', 'adapters.json'),
            JSON.stringify({ schema_version: 1, portable_skills_dir: 'portable-skills' }),
        );
        fs.writeFileSync(
            path.join(scratch, 'portable-skills', 'demo-skill', 'SKILL.md'),
            '---\nname: wrong-name\ndescription: "Demo"\ndisable-model-invocation: true\n---\n\nClean body\n',
        );
        fs.mkdirSync(path.join(scratch, 'portable-skills', 'blocks'), { recursive: true });
        fs.writeFileSync(
            path.join(scratch, 'portable-skills', 'blocks', 'portable-host-adapter.md'),
            '> **Host: Codex CLI**\n',
        );
        fs.writeFileSync(path.join(scratch, 'portable-skills', 'demo-skill', 'agents', 'openai.yaml'), 'policy:\n  allow_implicit_invocation: false\n');
        fs.writeFileSync(path.join(scratch, 'portable-skills', 'demo-skill', 'hooks.json'), '{"hooks":{}}\n');

        const badVal = spawnSync('python3', [validator, '--root', scratch], { encoding: 'utf8', timeout: 10000 });
        assert.notEqual(badVal.status, 0, 'validate-plugin-assembly.py must reject Codex/hook leaks in portable-skills/');
        assert.ok(badVal.stderr.includes('openai.yaml'), badVal.stderr);
        assert.ok(badVal.stderr.includes('bundled hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('Codex host preamble'), badVal.stderr);
        assert.ok(badVal.stderr.includes('must match directory'), badVal.stderr);

        // Canonical skills/flow-discover/SKILL.md takes precedence over a stale .claude/skills mirror in --target portable.
        const canonFixture = path.join(scratch, 'canon-fixture');
        fs.mkdirSync(path.join(canonFixture, 'scripts'), { recursive: true });
        fs.mkdirSync(path.join(canonFixture, 'skills', 'flow-discover'), { recursive: true });
        fs.mkdirSync(path.join(canonFixture, '.claude', 'skills', 'flow-discover'), { recursive: true });
        fs.copyFileSync(builder, path.join(canonFixture, 'scripts', 'build-codex-skills.sh'));
        fs.writeFileSync(
            path.join(canonFixture, 'skills', 'flow-discover', 'SKILL.md'),
            '---\nname: flow-discover\ndescription: "Canonical flow-discover"\ndisable-model-invocation: true\n---\n\nCANONICAL_MARKER_V2\n',
        );
        fs.writeFileSync(
            path.join(canonFixture, '.claude', 'skills', 'flow-discover', 'SKILL.md'),
            '---\nname: flow-discover\ndescription: "Stale mirror"\ndisable-model-invocation: true\n---\n\nSTALE_MIRROR_V1\n',
        );
        const genCanon = spawnSync('bash', [path.join(canonFixture, 'scripts', 'build-codex-skills.sh'), '--target', 'portable'], {
            cwd: canonFixture,
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(genCanon.status, 0, `portable generation on canonical fixture failed: ${genCanon.stderr}`);
        const genPortableText = fs.readFileSync(path.join(canonFixture, 'portable-skills', 'flow-discover', 'SKILL.md'), 'utf8');
        assert.ok(genPortableText.includes('CANONICAL_MARKER_V2'), `expected canonical skills/ content, got: ${genPortableText}`);
        assert.ok(!genPortableText.includes('STALE_MIRROR_V1'), 'stale .claude/skills mirror must not overwrite canonical skills/');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
    const doctorPortable = fs.readFileSync(path.join(portableRoot, 'skill-doctor', 'SKILL.md'), 'utf8');
    assert.ok(!doctorPortable.includes('## First use in Codex'), 'portable skill-doctor must use host-neutral First use heading');

    // Generated portable-skills/INDEX.md is linked from CLAUDE.md and indexes every portable SKILL.md.
    const indexPath = path.join(portableRoot, 'INDEX.md');
    assert.ok(fs.existsSync(indexPath), 'portable-skills/INDEX.md must exist');
    const indexText = fs.readFileSync(indexPath, 'utf8');
    for (const relSkill of portableSkills) {
        assert.ok(indexText.includes(`(${relSkill})`), `portable-skills/INDEX.md must link ${relSkill}`);
    }
    assert.ok(
        fs.readFileSync(path.join(ROOT, 'CLAUDE.md'), 'utf8').includes('[portable-skills/INDEX.md](portable-skills/INDEX.md)'),
        'CLAUDE.md must link portable-skills/INDEX.md',
    );
    const flowSpecPortable = fs.readFileSync(path.join(portableRoot, 'flow-spec', 'SKILL.md'), 'utf8');
    assert.ok(flowSpecPortable.includes('export OCTO_ROOT'), 'portable preamble must instruct exporting OCTO_ROOT for child shells');
    assert.ok(flowSpecPortable.includes('helpers/check-providers.sh'), 'portable preamble must allow direct helper script calls under OCTO_ROOT/scripts/');
});

test('Phase 2 PR 2.3 static zero-hook Tier 2 manifests validate cleanly, ship in npm pack, and fail closed on hook or path violations', () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const registry = loadAdapterRegistry(ROOT);
    const version = pkg.version;

    // 1. All five PR 2.3 Tier 2 hosts are marked implemented=true, status=static, bundled_hooks=false.
    for (const id of ['copilot-cli', 'gemini-cli', 'qwen-code', 'devin', 'pi']) {
        const entry = registry.adapters.find((a) => a.id === id);
        assert.ok(entry, `missing adapter entry: ${id}`);
        assert.equal(entry.tier, 2);
        assert.equal(entry.implemented, true, `${id} must be implemented`);
        assert.equal(entry.status, 'static', `${id} must stay status=static (only CLI-verified Tier 1 is verified)`);
        assert.equal(entry.bundled_hooks, false, `${id} must not bundle hooks`);
        assert.equal(entry.hooks_manifest, null, `${id} hooks_manifest must be null`);
    }

    // 2. Copilot CLI manifests (.github/plugin/plugin.json and .github/plugin/marketplace.json).
    const copilotPlugin = JSON.parse(fs.readFileSync(path.join(ROOT, '.github', 'plugin', 'plugin.json'), 'utf8'));
    assert.equal(copilotPlugin.name, 'claude-octopus');
    assert.equal(copilotPlugin.version, version);
    assert.equal(copilotPlugin.skills, './portable-skills/');
    assert.equal(Object.hasOwn(copilotPlugin, 'hooks'), false);

    const copilotMarket = JSON.parse(fs.readFileSync(path.join(ROOT, '.github', 'plugin', 'marketplace.json'), 'utf8'));
    assert.equal(copilotMarket.metadata.version, version);
    assert.equal(Object.hasOwn(copilotMarket, 'hooks'), false);
    const copilotListing = copilotMarket.plugins.find((p) => p.name === 'claude-octopus');
    assert.ok(copilotListing, 'Copilot marketplace must list claude-octopus');
    assert.equal(copilotListing.version, version);
    assert.equal(copilotListing.source, './');
    assert.equal(Object.hasOwn(copilotListing, 'hooks'), false);

    // 3. Gemini CLI / Qwen Code extension manifest (gemini-extension.json).
    const geminiExt = JSON.parse(fs.readFileSync(path.join(ROOT, 'gemini-extension.json'), 'utf8'));
    assert.equal(geminiExt.name, 'claude-octopus');
    assert.equal(geminiExt.version, version);
    assert.equal(geminiExt.contextFileName, 'portable/OCTOPUS.md');
    assert.equal(Object.hasOwn(geminiExt, 'hooks'), false);
    assert.equal(Object.hasOwn(geminiExt, 'hooksFile'), false);
    assert.equal(Object.hasOwn(geminiExt, 'hooksPath'), false);

    // 4. Devin manifest (.devin-plugin/plugin.json).
    const devinPlugin = JSON.parse(fs.readFileSync(path.join(ROOT, '.devin-plugin', 'plugin.json'), 'utf8'));
    assert.equal(devinPlugin.name, 'claude-octopus');
    assert.equal(devinPlugin.version, version);
    assert.equal(devinPlugin.skills, './portable-skills/');
    assert.equal(Object.hasOwn(devinPlugin, 'hooks'), false);

    // 5. Pi / omp package.json skills declaration.
    assert.ok(pkg.pi && typeof pkg.pi === 'object' && !Array.isArray(pkg.pi), 'package.json must declare pi object');
    assert.deepEqual(pkg.pi.skills, ['./portable-skills']);
    assert.equal(Object.hasOwn(pkg.pi, 'hooks'), false);

    // 6. octopus adapt and doctor --host inspect all five hosts cleanly without writing files.
    const octoBin = path.join(ROOT, 'bin', 'octopus');
    const cleanEnv = { ...process.env };
    for (const k of Object.keys(cleanEnv)) {
        if (k.startsWith('CLAUDE_') || k.startsWith('CODEX_') || k.startsWith('OCTOPUS_') || k.startsWith('DROID_')) {
            delete cleanEnv[k];
        }
    }
    for (const host of ['copilot-cli', 'gemini-cli', 'qwen-code', 'devin', 'pi']) {
        const adaptRes = spawnSync(octoBin, ['adapt', host, '--json'], {
            cwd: ROOT,
            env: cleanEnv,
            encoding: 'utf8',
            timeout: 10000,
        });
        assert.equal(adaptRes.status, 0, `octopus adapt ${host} failed: ${adaptRes.stderr}`);
        const adaptOut = JSON.parse(adaptRes.stdout);
        assert.equal(adaptOut.host, host);
        assert.equal(adaptOut.written, false);
        assert.equal(adaptOut.bundled_hooks, false);
        assert.ok(Array.isArray(adaptOut.manifests) && adaptOut.manifests.length > 0, `${host} must report manifests`);
        for (const m of adaptOut.manifests) {
            assert.equal(m.exists, true, `${host} manifest missing: ${m.path}`);
        }
    }

    // 7. npm pack --dry-run includes all Tier 2 manifests and excludes .github/workflows/.
    const npmBin = process.platform === 'win32' ? 'npm.cmd' : 'npm';
    const packRes = spawnSync(npmBin, ['pack', '--dry-run', '--json'], {
        cwd: ROOT,
        env: cleanEnv,
        encoding: 'utf8',
        timeout: 30000,
    });
    assert.equal(packRes.status, 0, `npm pack --dry-run --json failed: ${packRes.stderr}`);
    const packInfo = JSON.parse(packRes.stdout);
    const packedPaths = new Set(packInfo[0].files.map((f) => f.path));
    for (const mustShip of [
        '.github/plugin/plugin.json',
        '.github/plugin/marketplace.json',
        '.devin-plugin/plugin.json',
        'gemini-extension.json',
        'portable/OCTOPUS.md',
        'portable-skills/INDEX.md',
    ]) {
        assert.ok(packedPaths.has(mustShip), `npm pack tarball missing ${mustShip}`);
    }
    for (const packedPath of packedPaths) {
        assert.ok(!packedPath.startsWith('.github/workflows/'), `npm pack must not include workflow file: ${packedPath}`);
    }

    // 8. validate-plugin-assembly.py rejects hooks and escaping paths in Tier 2 manifests.
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier2-val-'));
    try {
        fs.mkdirSync(path.join(scratch, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, '.github', 'plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, '.devin-plugin'), { recursive: true });
        fs.writeFileSync(
            path.join(scratch, '.claude-plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }),
        );
        fs.writeFileSync(
            path.join(scratch, '.github', 'plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', skills: './missing/', hooks: {} }),
        );
        fs.writeFileSync(
            path.join(scratch, '.github', 'plugin', 'marketplace.json'),
            JSON.stringify({
                name: 'm',
                metadata: { version: '1.0.0' },
                plugins: [{ name: 'demo', version: '1.0.0', source: '../escape', hooks: {} }],
            }),
        );
        fs.writeFileSync(
            path.join(scratch, 'gemini-extension.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', contextFileName: '../outside.md', hooks: {} }),
        );
        fs.writeFileSync(
            path.join(scratch, '.devin-plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', skills: '../outside', hooks: {} }),
        );
        fs.writeFileSync(
            path.join(scratch, 'package.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', pi: { skills: ['../escape'], hooks: {} } }),
        );

        const badVal = spawnSync('python3', [validator, '--root', scratch], { encoding: 'utf8', timeout: 10000 });
        assert.notEqual(badVal.status, 0, 'validate-plugin-assembly.py must reject invalid Tier 2 manifests');
        assert.ok(badVal.stderr.includes('Copilot CLI plugin must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('marketplace.json: plugins[0] must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('Gemini/Qwen extension must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('Devin plugin must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('pi section must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('escapes plugin root'), badVal.stderr);
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
