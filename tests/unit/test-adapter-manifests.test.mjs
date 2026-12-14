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
// Resolve python3 before tests sanitize PATH to /usr/bin:/bin, so Homebrew or pyenv installs still work.
const PYTHON3 = (process.env.PATH || '').split(path.delimiter).filter(Boolean)
    .map((dir) => path.join(dir, 'python3'))
    .find((candidate) => {
        try {
            fs.accessSync(candidate, fs.constants.X_OK);
            return fs.statSync(candidate).isFile();
        } catch {
            return false;
        }
    }) || 'python3';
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

    const badRulePrecedenceDup = structuredClone(base);
    badRulePrecedenceDup.adapters.find((a) => a.id === 'junie').rule_target.precedence = ['.junie/guidelines.md', '.junie/guidelines.md'];
    assert.throws(() => validateAdapterRegistry(ROOT, badRulePrecedenceDup), /duplicate entry/);

    const badRulePrecedenceMissingFallback = structuredClone(base);
    badRulePrecedenceMissingFallback.adapters.find((a) => a.id === 'junie').rule_target.precedence = ['AGENTS.md'];
    assert.throws(() => validateAdapterRegistry(ROOT, badRulePrecedenceMissingFallback), /must include rule_target\.project/);

    const badRulePrecedenceTraversal = structuredClone(base);
    badRulePrecedenceTraversal.adapters.find((a) => a.id === 'junie').rule_target.precedence = ['../escape.md', '.junie/guidelines.md'];
    assert.throws(() => validateAdapterRegistry(ROOT, badRulePrecedenceTraversal), /rule_target\.precedence/);

    const badRulePrecedenceDot = structuredClone(base);
    badRulePrecedenceDot.adapters.find((a) => a.id === 'zed').rule_target.precedence = ['.', '.rules'];
    assert.throws(() => validateAdapterRegistry(ROOT, badRulePrecedenceDot), /not the project root/);

    const badRuleProjectDot = structuredClone(base);
    badRuleProjectDot.adapters.find((a) => a.id === 'goose').rule_target.project = '.';
    assert.throws(() => validateAdapterRegistry(ROOT, badRuleProjectDot), /not the project root/);

    // Symlinked registry root must also reject '.' in rule_target.project and rule_target.precedence.
    const symlinkRootTmp = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapter-root-link-'));
    try {
        const linkedRoot = path.join(symlinkRootTmp, 'repo-link');
        fs.symlinkSync(ROOT, linkedRoot);
        assert.throws(() => validateAdapterRegistry(linkedRoot, badRulePrecedenceDot), /not the project root/);
        assert.throws(() => validateAdapterRegistry(linkedRoot, badRuleProjectDot), /not the project root/);
    } finally {
        fs.rmSync(symlinkRootTmp, { recursive: true, force: true });
    }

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
        fs.mkdirSync(path.join(scratch, 'adapters', 'gemini'), { recursive: true });
        fs.writeFileSync(path.join(scratch, 'portable', 'OCTOPUS.md'), 'line\n'.repeat(61), 'utf8');
        fs.writeFileSync(path.join(scratch, '.codex-plugin', 'plugin.json'), JSON.stringify({ name: 'x', hooks: {} }), 'utf8');
        fs.writeFileSync(path.join(scratch, 'adapters', 'gemini', 'gemini-extension.json'), '{malformed', 'utf8');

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
    const okVal = spawnSync(PYTHON3, [validator, '--root', ROOT], { encoding: 'utf8', timeout: 30000 });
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

        const badVal = spawnSync(PYTHON3, [validator, '--root', scratch], { encoding: 'utf8', timeout: 10000 });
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

test('Phase 2 PR 2.3 static zero-hook Tier 2 manifests isolate Gemini/Qwen and Devin roots, ship in npm pack, and fail closed on hook, null, symlink, or path violations', () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    const registry = loadAdapterRegistry(ROOT);
    const version = pkg.version;
    const portableDocBytes = fs.readFileSync(path.join(ROOT, 'portable', 'OCTOPUS.md'));

    // 0. Auto-discovered root hook files and root Gemini/Devin manifests stay absent.
    assert.equal(fs.lstatSync(path.join(ROOT, 'hooks.json'), { throwIfNoEntry: false }), undefined);
    assert.equal(fs.lstatSync(path.join(ROOT, 'hooks', 'hooks.json'), { throwIfNoEntry: false }), undefined);
    assert.equal(fs.lstatSync(path.join(ROOT, 'gemini-extension.json'), { throwIfNoEntry: false }), undefined);
    assert.equal(fs.lstatSync(path.join(ROOT, '.devin-plugin', 'plugin.json'), { throwIfNoEntry: false }), undefined);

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

    // 3. Isolated Gemini CLI / Qwen Code extension root (adapters/gemini/).
    const geminiRoot = path.join(ROOT, 'adapters', 'gemini');
    const geminiExt = JSON.parse(fs.readFileSync(path.join(geminiRoot, 'gemini-extension.json'), 'utf8'));
    assert.equal(geminiExt.name, 'claude-octopus');
    assert.equal(geminiExt.version, version);
    assert.equal(geminiExt.contextFileName, 'OCTOPUS.md');
    assert.equal(Object.hasOwn(geminiExt, 'hooks'), false);
    assert.equal(Object.hasOwn(geminiExt, 'hooksFile'), false);
    assert.equal(Object.hasOwn(geminiExt, 'hooksPath'), false);
    assert.deepEqual(fs.readFileSync(path.join(geminiRoot, 'OCTOPUS.md')), portableDocBytes);
    assert.equal(fs.lstatSync(path.join(geminiRoot, 'skills'), { throwIfNoEntry: false }), undefined, 'adapters/gemini must not expose Claude skills/');
    assert.equal(fs.lstatSync(path.join(geminiRoot, 'agents'), { throwIfNoEntry: false }), undefined, 'adapters/gemini must not expose Claude agents/');
    assert.equal(fs.lstatSync(path.join(geminiRoot, 'hooks.json'), { throwIfNoEntry: false }), undefined);
    assert.equal(fs.lstatSync(path.join(geminiRoot, 'hooks'), { throwIfNoEntry: false }), undefined);

    // 4. Isolated Devin plugin root (adapters/devin/).
    const devinRoot = path.join(ROOT, 'adapters', 'devin');
    const devinPlugin = JSON.parse(fs.readFileSync(path.join(devinRoot, '.devin-plugin', 'plugin.json'), 'utf8'));
    assert.equal(devinPlugin.name, 'claude-octopus');
    assert.equal(devinPlugin.version, version);
    assert.equal(Object.hasOwn(devinPlugin, 'hooks'), false);
    const devinAgentsBuf = fs.readFileSync(path.join(devinRoot, 'AGENTS.md'));
    assert.deepEqual(devinAgentsBuf, portableDocBytes, 'adapters/devin/AGENTS.md must match portable/OCTOPUS.md');
    const devinAgentsText = devinAgentsBuf.toString('utf8');
    assert.ok(!devinAgentsText.includes('make sync'), 'adapters/devin/AGENTS.md must not include repo contributor maintenance commands');
    assert.ok(!devinAgentsText.includes('make ci-quick'), 'adapters/devin/AGENTS.md must not include repo contributor CI commands');
    assert.equal(fs.lstatSync(path.join(devinRoot, 'skills'), { throwIfNoEntry: false }), undefined, 'adapters/devin must not expose Claude skills/');
    assert.equal(fs.lstatSync(path.join(devinRoot, 'hooks.json'), { throwIfNoEntry: false }), undefined);
    assert.equal(fs.lstatSync(path.join(devinRoot, 'hooks'), { throwIfNoEntry: false }), undefined);

    // 5. Pi / omp package.json skills declaration.
    assert.ok(pkg.pi && typeof pkg.pi === 'object' && !Array.isArray(pkg.pi), 'package.json must declare pi object');
    assert.deepEqual(pkg.pi.skills, ['./portable-skills']);
    assert.equal(Object.hasOwn(pkg.pi, 'hooks'), false);

    // 6. octopus adapt inspects all five hosts cleanly without writing files.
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
        'adapters/gemini/gemini-extension.json',
        'adapters/gemini/OCTOPUS.md',
        'adapters/devin/.devin-plugin/plugin.json',
        'adapters/devin/AGENTS.md',
        'portable/OCTOPUS.md',
        'portable-skills/INDEX.md',
    ]) {
        assert.ok(packedPaths.has(mustShip), `npm pack tarball missing ${mustShip}`);
    }
    for (const packedPath of packedPaths) {
        assert.ok(!packedPath.startsWith('.github/workflows/'), `npm pack must not include workflow file: ${packedPath}`);
    }

    // 8. validate-plugin-assembly.py rejects hooks, escaping paths, JSON null, directory SKILL.md,
    //    symlinked skill subdirs, invalid marketplace source shapes, root hooks.json, and doc drift.
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier2-val-'));
    try {
        fs.mkdirSync(path.join(scratch, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, '.github', 'plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'adapters', 'gemini', 'skills'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'adapters', 'devin', '.devin-plugin'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'portable'), { recursive: true });
        fs.writeFileSync(path.join(scratch, 'portable', 'OCTOPUS.md'), '# Portable\n');
        fs.writeFileSync(path.join(scratch, 'hooks.json'), '{"hooks":{}}\n');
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
                plugins: [
                    { name: 'demo', version: '1.0.0', source: '../escape', hooks: {} },
                    { name: 'bad-num', version: '1.0.0', source: 123 },
                    { name: 'bad-obj', version: '1.0.0', source: { unknown: 'x' } },
                    { name: 'bad-gh', version: '1.0.0', source: { source: 'github', repo: '/' } },
                    { name: 'ok-gh-pin', version: '1.0.0', source: { source: 'github', repo: 'nyldn/claude-octopus', ref: 'v11.33.6' } },
                ],
            }),
        );
        fs.writeFileSync(
            path.join(scratch, 'adapters', 'gemini', 'gemini-extension.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', contextFileName: '../outside.md', hooks: {} }),
        );
        fs.writeFileSync(
            path.join(scratch, 'adapters', 'devin', '.devin-plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', hooks: {} }),
        );
        fs.writeFileSync(path.join(scratch, 'adapters', 'devin', 'AGENTS.md'), '# Drifted\n');
        fs.writeFileSync(
            path.join(scratch, 'package.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', pi: { skills: ['../escape'], hooks: {} } }),
        );

        const badVal = spawnSync(PYTHON3, [validator, '--root', scratch], { encoding: 'utf8', timeout: 10000 });
        assert.notEqual(badVal.status, 0, 'validate-plugin-assembly.py must reject invalid Tier 2 manifests');
        assert.ok(badVal.stderr.includes('hooks.json: auto-discovered hook manifest must not exist'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/plugin.json: Copilot CLI plugin must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/plugin.json: target path does not exist or is a dangling symlink: ./missing/'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/marketplace.json: plugins[0] must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/marketplace.json: plugins[0]: path escapes plugin root: ../escape'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/marketplace.json: plugins[1]: source must be a relative directory path or supported source object'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/marketplace.json: plugins[2]: unsupported or malformed source object'), badVal.stderr);
        assert.ok(badVal.stderr.includes('.github/plugin/marketplace.json: plugins[3]: unsupported or malformed source object'), badVal.stderr);
        assert.ok(!badVal.stderr.includes('.github/plugin/marketplace.json: plugins[4]'), `valid pinned github source must pass: ${badVal.stderr}`);
        assert.ok(badVal.stderr.includes('adapters/gemini/skills: isolated Gemini/Qwen extension root must not contain auto-discovered skills/'), badVal.stderr);
        assert.ok(badVal.stderr.includes('adapters/gemini/gemini-extension.json: Gemini/Qwen extension must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('adapters/gemini/gemini-extension.json: path escapes plugin root: ../outside.md'), badVal.stderr);
        assert.ok(badVal.stderr.includes('adapters/devin/.devin-plugin/plugin.json: Devin plugin must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('adapters/devin/AGENTS.md: must match portable/OCTOPUS.md byte-for-byte'), badVal.stderr);
        assert.ok(badVal.stderr.includes('package.json: pi section must not bundle hooks'), badVal.stderr);
        assert.ok(badVal.stderr.includes('package.json (pi.skills): path escapes plugin root: ../escape'), badVal.stderr);

        // JSON null manifest, directory named SKILL.md, and symlinked child dir inside skills tree must fail closed.
        const edgeScratch = path.join(scratch, 'edge');
        fs.mkdirSync(path.join(edgeScratch, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(edgeScratch, '.github', 'plugin'), { recursive: true });
        fs.mkdirSync(path.join(edgeScratch, 'adapters', 'gemini'), { recursive: true });
        fs.mkdirSync(path.join(edgeScratch, 'fake-skills', 'dir-skill', 'SKILL.md'), { recursive: true });
        fs.mkdirSync(path.join(edgeScratch, 'outside-target'), { recursive: true });
        if (process.platform !== 'win32') {
            fs.symlinkSync(path.join(edgeScratch, 'outside-target'), path.join(edgeScratch, 'fake-skills', 'linked-dir'));
        }
        fs.writeFileSync(
            path.join(edgeScratch, '.claude-plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }),
        );
        fs.writeFileSync(path.join(edgeScratch, 'adapters', 'gemini', 'gemini-extension.json'), 'null\n');
        fs.writeFileSync(
            path.join(edgeScratch, '.github', 'plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', skills: './fake-skills/' }),
        );
        const edgeVal = spawnSync(PYTHON3, [validator, '--root', edgeScratch], { encoding: 'utf8', timeout: 10000 });
        assert.notEqual(edgeVal.status, 0, 'validator must reject JSON null manifest and directory SKILL.md');
        assert.ok(edgeVal.stderr.includes('adapters/gemini/gemini-extension.json: manifest must be a JSON object'), edgeVal.stderr);
        assert.ok(edgeVal.stderr.includes('SKILL.md must be a regular file, not a directory'), edgeVal.stderr);
        assert.ok(edgeVal.stderr.includes('skills directory contains no valid SKILL.md files'), edgeVal.stderr);
        if (process.platform !== 'win32') {
            assert.ok(edgeVal.stderr.includes('unsafe symlink inside skills directory'), edgeVal.stderr);
        }

        // Symlinked packaged paths (which npm pack drops) and isolated adapter hook manifests must fail closed.
        if (process.platform !== 'win32') {
            const symScratch = path.join(scratch, 'sym-pkg');
            fs.mkdirSync(path.join(symScratch, '.claude-plugin'), { recursive: true });
            fs.mkdirSync(path.join(symScratch, '.github', 'plugin'), { recursive: true });
            fs.mkdirSync(path.join(symScratch, 'adapters', 'gemini'), { recursive: true });
            fs.mkdirSync(path.join(symScratch, 'adapters', 'devin', '.devin-plugin'), { recursive: true });
            fs.mkdirSync(path.join(symScratch, 'real-skills', 'demo'), { recursive: true });
            fs.mkdirSync(path.join(symScratch, 'portable'), { recursive: true });
            fs.writeFileSync(path.join(symScratch, 'portable', 'OCTOPUS.md'), '# Portable\n');
            fs.writeFileSync(
                path.join(symScratch, '.claude-plugin', 'plugin.json'),
                JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }),
            );
            fs.writeFileSync(
                path.join(symScratch, 'real-skills', 'demo', 'SKILL.md'),
                '---\nname: demo\ndescription: "Demo"\ndisable-model-invocation: true\n---\n\nBody\n',
            );
            fs.writeFileSync(path.join(symScratch, 'adapters', 'gemini', 'real-octopus.md'), '# Portable\n');
            fs.symlinkSync(path.join(symScratch, 'real-skills'), path.join(symScratch, 'portable-skills'));
            fs.symlinkSync(path.join(symScratch, 'adapters', 'gemini', 'real-octopus.md'), path.join(symScratch, 'adapters', 'gemini', 'OCTOPUS.md'));
            fs.writeFileSync(
                path.join(symScratch, '.github', 'plugin', 'plugin.json'),
                JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', skills: './portable-skills/' }),
            );
            fs.writeFileSync(
                path.join(symScratch, 'adapters', 'gemini', 'gemini-extension.json'),
                JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', contextFileName: 'OCTOPUS.md' }),
            );
            fs.writeFileSync(
                path.join(symScratch, 'adapters', 'devin', '.devin-plugin', 'plugin.json'),
                JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }),
            );
            fs.symlinkSync(path.join(symScratch, 'portable', 'OCTOPUS.md'), path.join(symScratch, 'adapters', 'devin', 'AGENTS.md'));
            fs.writeFileSync(path.join(symScratch, 'adapters', 'devin', 'hooks.json'), '{"hooks":{}}\n');
            fs.mkdirSync(path.join(symScratch, 'adapters', 'gemini', 'hooks'), { recursive: true });
            fs.writeFileSync(path.join(symScratch, 'adapters', 'gemini', 'hooks', 'hooks.json'), '{"hooks":{}}\n');

            const symVal = spawnSync(PYTHON3, [validator, '--root', symScratch], { encoding: 'utf8', timeout: 10000 });
            assert.notEqual(symVal.status, 0, 'assembly validator must reject in-repo symlinks that npm pack drops');
            assert.ok(symVal.stderr.includes('.github/plugin/plugin.json: symlink not allowed in packaged path: ./portable-skills/'), symVal.stderr);
            assert.ok(symVal.stderr.includes('adapters/gemini/gemini-extension.json: symlink not allowed in packaged path: OCTOPUS.md'), symVal.stderr);
            assert.ok(symVal.stderr.includes('adapters/devin/.devin-plugin/plugin.json: symlink not allowed in packaged path: AGENTS.md'), symVal.stderr);

            // Adapter registry validator (and therefore octopus adapt) must also reject hooks.json under isolated roots.
            const regWithHook = {
                schema_version: 1,
                portable_instructions: 'portable/OCTOPUS.md',
                portable_skills_dir: 'portable-skills',
                tiers: registry.tiers,
                adapters: [
                    registry.adapters.find((a) => a.id === 'devin'),
                    registry.adapters.find((a) => a.id === 'gemini-cli'),
                ],
            };
            assert.throws(
                () => validateAdapterRegistry(symScratch, regWithHook),
                (err) => err instanceof Error
                    && err.message.includes('adapters/devin/hooks.json')
                    && err.message.includes('adapters/gemini/hooks/hooks.json'),
            );
        }

        // Adapter registry validator must also reject nested hooks in package.json (pi.hooks) and marketplace plugins[*].hooks.
        const nestedHookScratch = path.join(scratch, 'nested-hooks');
        fs.mkdirSync(path.join(nestedHookScratch, 'portable'), { recursive: true });
        fs.mkdirSync(path.join(nestedHookScratch, 'portable-skills'), { recursive: true });
        fs.mkdirSync(path.join(nestedHookScratch, '.github', 'plugin'), { recursive: true });
        fs.writeFileSync(path.join(nestedHookScratch, 'portable', 'OCTOPUS.md'), '# Portable\n');
        fs.writeFileSync(
            path.join(nestedHookScratch, 'package.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', pi: { skills: ['./portable-skills'], hooks: './hooks.json' } }),
        );
        fs.writeFileSync(
            path.join(nestedHookScratch, '.github', 'plugin', 'plugin.json'),
            JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo', skills: './portable-skills/' }),
        );
        fs.writeFileSync(
            path.join(nestedHookScratch, '.github', 'plugin', 'marketplace.json'),
            JSON.stringify({
                name: 'demo-market',
                metadata: { version: '1.0.0' },
                plugins: [{ name: 'demo', source: './', version: '1.0.0', hooks: './hooks.json' }],
            }),
        );
        const regNestedPi = {
            schema_version: 1,
            portable_instructions: 'portable/OCTOPUS.md',
            portable_skills_dir: 'portable-skills',
            tiers: registry.tiers,
            adapters: [registry.adapters.find((a) => a.id === 'pi')],
        };
        assert.throws(
            () => validateAdapterRegistry(nestedHookScratch, regNestedPi),
            (err) => err instanceof Error && err.message.includes('pi.hooks'),
            'validateAdapterRegistry must reject package.json pi.hooks',
        );
        const regNestedCopilot = {
            schema_version: 1,
            portable_instructions: 'portable/OCTOPUS.md',
            portable_skills_dir: 'portable-skills',
            tiers: registry.tiers,
            adapters: [registry.adapters.find((a) => a.id === 'copilot-cli')],
        };
        assert.throws(
            () => validateAdapterRegistry(nestedHookScratch, regNestedCopilot),
            (err) => err instanceof Error && err.message.includes('plugins[0].hooks'),
            'validateAdapterRegistry must reject Copilot marketplace plugins[0].hooks',
        );

        // provider-registry.sh wildcard aliases (gemini-*) must not glob-expand when gemini-* files exist in CWD.
        const globCwd = path.join(scratch, 'glob-cwd');
        fs.mkdirSync(globCwd, { recursive: true });
        fs.writeFileSync(path.join(globCwd, 'gemini-extension.json'), '{}\n');
        const regRes = spawnSync(
            'bash',
            ['-c', `source "${path.join(ROOT, 'scripts', 'lib', 'provider-registry.sh')}" && octo_provider_canonical gemini-fast`],
            { cwd: globCwd, env: cleanEnv, encoding: 'utf8', timeout: 5000 },
        );
        assert.equal(regRes.status, 0, regRes.stderr);
        assert.equal(regRes.stdout.trim(), 'agy', 'gemini-fast alias must still resolve to agy when gemini-* file exists in cwd');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('Phase 2 PR 2.4 root opencode.json is static, zero-hook, portable-only, and validators fail closed on hook, null, escape, symlink, or Claude skills/ violations', () => {
    // 1. Root opencode.json content, registry entry, and npm packaging.
    const opencode = JSON.parse(fs.readFileSync(path.join(ROOT, 'opencode.json'), 'utf8'));
    assert.deepEqual(opencode, {
        $schema: 'https://opencode.ai/config.json',
        instructions: ['portable/OCTOPUS.md'],
        skills: ['portable-skills'],
    });
    for (const forbidden of ['hooks', 'hooksFile', 'hooksPath', 'plugin', 'plugins']) {
        assert.equal(Object.hasOwn(opencode, forbidden), false, `opencode.json must not declare ${forbidden}`);
    }
    const entry = loadAdapterRegistry(ROOT).adapters.find((a) => a.id === 'opencode');
    assert.deepEqual(entry.manifest_paths, ['opencode.json', '.opencode/INSTALL.md']);
    assert.equal(entry.skills_dir, 'portable-skills');
    assert.equal(entry.target_skills_dir, 'portable-skills');
    assert.equal(entry.context_file, 'portable/OCTOPUS.md');
    assert.equal(entry.bundled_hooks, false);
    assert.equal(entry.hooks_manifest, null);
    assert.equal(entry.implemented, true);
    assert.equal(entry.status, 'static');
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    assert.ok(pkg.files.includes('opencode.json'), 'package.json files must include opencode.json');
    const install = fs.readFileSync(path.join(ROOT, '.opencode', 'INSTALL.md'), 'utf8');
    assert.ok(install.includes('octopus adapt opencode'), 'INSTALL.md must document octopus adapt opencode');
    assert.ok(install.includes('octopus doctor --host opencode'));
    assert.ok(!/ln -s|mklink/.test(install), 'INSTALL.md must not recommend symlinking Claude skills/');
    assert.ok(!/[\u2013\u2014]/.test(install), 'INSTALL.md must avoid em and en dashes');

    // 2. Scratch roots exercising both validators against bad opencode.json variants.
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-opencode-val-'));
    const registry = structuredClone(loadAdapterRegistry(ROOT));
    registry.adapters = registry.adapters.filter((a) => a.id === 'opencode');
    const mkRoot = (name, config) => {
        const r = path.join(scratch, name);
        fs.mkdirSync(path.join(r, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(r, '.opencode'), { recursive: true });
        fs.mkdirSync(path.join(r, 'portable'), { recursive: true });
        fs.mkdirSync(path.join(r, 'portable-skills', 'demo'), { recursive: true });
        fs.mkdirSync(path.join(r, 'skills'), { recursive: true });
        fs.writeFileSync(path.join(r, '.claude-plugin', 'plugin.json'), JSON.stringify({ name: 'demo', version: '1.0.0', description: 'demo' }));
        fs.writeFileSync(path.join(r, '.opencode', 'INSTALL.md'), '# Install\n');
        fs.writeFileSync(path.join(r, 'portable', 'OCTOPUS.md'), '# Portable\n');
        fs.writeFileSync(path.join(r, 'portable-skills', 'demo', 'SKILL.md'), '---\nname: demo\ndescription: d\n---\n');
        if (config !== undefined) {
            fs.writeFileSync(path.join(r, 'opencode.json'), typeof config === 'string' ? config : JSON.stringify(config));
        }
        return r;
    };
    const runPy = (r) => spawnSync(PYTHON3, [validator, '--root', r], { encoding: 'utf8', timeout: 10000 });
    const good = { $schema: 'https://opencode.ai/config.json', instructions: ['portable/OCTOPUS.md'], skills: ['portable-skills'] };
    try {
        const okRoot = mkRoot('ok', good);
        assert.ok(!runPy(okRoot).stderr.includes('opencode.json'), runPy(okRoot).stderr);
        assert.doesNotThrow(() => validateAdapterRegistry(okRoot, registry));

        const missing = runPy(mkRoot('missing'));
        assert.ok(missing.stderr.includes('opencode.json: missing; required'), missing.stderr);

        const cases = [
            ['null', 'null\n', /opencode\.json: manifest must be a JSON object/, /must contain a JSON object/],
            ['hooks', { ...good, hooks: {} }, /must not bundle hooks or plugins \(hooks\)/, /must not declare hooks/],
            ['hooksFile', { ...good, hooksFile: 'h.json' }, /\(hooksFile\)/, /must not declare hooksFile/],
            ['hooksPath', { ...good, hooksPath: 'h' }, /\(hooksPath\)/, /must not declare hooksPath/],
            ['plugin', { ...good, plugin: ['x'] }, /\(plugin\)/, /must not declare plugin/],
            ['unknown-key', { ...good, skillz: ['portable-skills'] }, /unsupported top-level key\(s\) in OpenCode config: skillz/, /declares unsupported top-level key\(s\): skillz/],
            ['escape', { ...good, instructions: ['portable/OCTOPUS.md', '../outside.md'] }, /path escapes plugin root: \.\.\/outside\.md/, /escapes repository root/],
            ['claude-skills', { ...good, skills: ['portable-skills', 'skills'] }, /must not expose Claude-specific skills: skills/, /must not expose Claude-specific skills/],
            ['claude-skills-dotdot', { ...good, skills: ['portable-skills', '././skills'] }, /must not expose Claude-specific skills: \.\/\.\/skills/, /must not expose Claude-specific skills/],
            ['claude-skills-parent-alias', { ...good, skills: ['portable-skills', 'portable-skills/../skills'] }, /must not expose Claude-specific skills: portable-skills\/\.\.\/skills/, /must not expose Claude-specific skills/],
            ['dot-claude-skills', { ...good, skills: ['portable-skills', '.claude/skills'] }, /Claude-specific skills/, /Claude-specific skills/],
            ['dot-claude-ancestor', { ...good, skills: ['portable-skills', '.claude'] }, /must not expose Claude-specific skills: \.claude/, /must not expose Claude-specific skills/],
            ['repo-root-ancestor', { ...good, skills: ['portable-skills', '.'] }, /must not expose Claude-specific skills: \./, /must not expose Claude-specific skills/],
            ['no-portable', { ...good, instructions: ['README.md'] }, /instructions must include portable\/OCTOPUS\.md/, /instructions must include portable\/OCTOPUS\.md/],
            ['bad-schema', { ...good, $schema: 'https://example.com' }, /\$schema must be/, /\$schema must be/],
        ];
        for (const [name, config, pyRe, jsRe] of cases) {
            const r = mkRoot(name, config);
            if (name === 'no-portable') {
                fs.writeFileSync(path.join(r, 'README.md'), '# r\n');
            }
            if (name === 'dot-claude-skills' || name === 'dot-claude-ancestor') {
                fs.mkdirSync(path.join(r, '.claude', 'skills'), { recursive: true });
            }
            const res = runPy(r);
            assert.notEqual(res.status, 0, `${name}: validator must fail`);
            assert.match(res.stderr, pyRe, `${name}: ${res.stderr}`);
            assert.throws(() => validateAdapterRegistry(r, registry), jsRe, `${name}: registry must fail`);
        }

        if (process.platform !== 'win32') {
            const symRoot = mkRoot('symlink', { ...good, skills: ['portable-skills', 'linked-skills'] });
            fs.symlinkSync(path.join(symRoot, 'portable-skills'), path.join(symRoot, 'linked-skills'));
            assert.match(runPy(symRoot).stderr, /symlink not allowed in packaged path: linked-skills/);
            assert.throws(() => validateAdapterRegistry(symRoot, registry), /must not traverse symlinks: linked-skills/);

            // Nested symlink beneath portable-skills/ pointing into .claude/skills/ must be caught by both validators.
            const nestedSymRoot = mkRoot('nested-symlink', good);
            fs.mkdirSync(path.join(nestedSymRoot, '.claude', 'skills', 'secret'), { recursive: true });
            fs.symlinkSync(
                path.join(nestedSymRoot, '.claude', 'skills', 'secret'),
                path.join(nestedSymRoot, 'portable-skills', 'leaked'),
            );
            const nestedPy = runPy(nestedSymRoot);
            assert.notEqual(nestedPy.status, 0);
            assert.match(nestedPy.stderr, /unsafe symlink inside skills directory: portable-skills\/leaked/);
            assert.throws(() => validateAdapterRegistry(nestedSymRoot, registry), /must not contain symlinks: portable-skills\/leaked/);
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('validate-plugin-assembly.py rejects folded newline names, commented droid clauses, and escaped-blank disable-model-invocation', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-vpa-fm-'));
    const runVpa = (dir) => spawnSync(PYTHON3, [path.join(ROOT, 'scripts', 'validate-plugin-assembly.py'), '--root', dir], {
        encoding: 'utf8',
    });
    const mkBase = (label) => {
        const r = path.join(scratch, label);
        fs.mkdirSync(path.join(r, '.claude-plugin'), { recursive: true });
        fs.mkdirSync(path.join(r, 'skills', 'demo'), { recursive: true });
        fs.writeFileSync(
            path.join(r, '.claude-plugin', 'plugin.json'),
            JSON.stringify({ name: 'test-plugin', version: '1.0.0', description: 'test', skills: ['./skills/demo'] }),
        );
        fs.writeFileSync(
            path.join(r, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        return r;
    };

    try {
        // 1. Quoted agent name folding a blank line into trailing newline ("demo\n") must fail kebab-case check.
        const r1 = mkBase('trailing-nl-name');
        fs.mkdirSync(path.join(r1, 'agents', 'personas'), { recursive: true });
        fs.writeFileSync(
            path.join(r1, 'agents', 'personas', 'demo.md'),
            '---\nname: "demo\n\n  "\ndescription: "Agent"\n---\n',
        );
        const res1 = runVpa(r1);
        assert.notEqual(res1.status, 0, 'trailing newline agent name must fail assembly');
        assert.match(res1.stderr, /name must be kebab-case/);

        // 2. Plain continuation comment cannot satisfy explicit-workflow droid description check.
        const r2 = mkBase('comment-droid');
        fs.mkdirSync(path.join(r2, 'agents', 'droids'), { recursive: true });
        fs.writeFileSync(
            path.join(r2, 'agents', 'droids', 'worker.md'),
            '---\nname: worker\ndescription: Worker\n  helper # explicitly starts an Octopus workflow\n---\n',
        );
        const res2 = runVpa(r2);
        assert.notEqual(res2.status, 0, 'commented explicit-workflow phrase must fail assembly');
        assert.match(res2.stderr, /subagent description must require an explicit Octopus workflow/);

        // 3. Escaped newline followed by blank line in disable-model-invocation ("tr\\\n\n  ue") must fail.
        const r3 = mkBase('escaped-blank-dmi');
        fs.writeFileSync(
            path.join(r3, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: "Valid"\ndisable-model-invocation: "tr\\\n\n  ue"\n---\n',
        );
        const res3 = runVpa(r3);
        assert.notEqual(res3.status, 0, 'escaped blank line in disable-model-invocation must fail');
        assert.match(res3.stderr, /frontmatter disable-model-invocation must be true/);

        // 4. Dedented comment after a block-scalar skill name passes cleanly.
        const r4 = mkBase('dedented-block-comment');
        fs.writeFileSync(
            path.join(r4, 'skills', 'demo', 'SKILL.md'),
            '---\nname: |-\n    demo\n  # label\ndescription: "Valid"\ndisable-model-invocation: true\n---\n',
        );
        const res4 = runVpa(r4);
        assert.equal(res4.status, 0, `dedented comment after block scalar must pass: ${res4.stderr}`);

        // 5. Unterminated quoted scalar must fail assembly instead of assembling partial text.
        const r5 = mkBase('unterminated-quote');
        fs.writeFileSync(
            path.join(r5, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: "Valid"\ndisable-model-invocation: "tr\\\n  ue\n---\n',
        );
        const res5 = runVpa(r5);
        assert.notEqual(res5.status, 0, 'unterminated quoted scalar must fail assembly');
        assert.match(res5.stderr, /unterminated quoted frontmatter scalar/);

        // 6. Block scalar preserves content indentation beyond block_indent (`|2-` with 4 spaces -> "  demo" fails, 2 spaces passes).
        const r6a = mkBase('block-extra-indent');
        fs.mkdirSync(path.join(r6a, 'agents', 'personas'), { recursive: true });
        fs.writeFileSync(
            path.join(r6a, 'agents', 'personas', 'demo.md'),
            '---\nname: |2-\n    demo\ndescription: Agent\n---\n',
        );
        const res6a = runVpa(r6a);
        assert.notEqual(res6a.status, 0, 'block scalar name with extra content indentation must fail kebab-case');
        assert.match(res6a.stderr, /name must be kebab-case/);

        const r6b = mkBase('block-exact-indent');
        fs.mkdirSync(path.join(r6b, 'agents', 'personas'), { recursive: true });
        fs.writeFileSync(
            path.join(r6b, 'agents', 'personas', 'demo.md'),
            '---\nname: |2-\n  demo\ndescription: Agent\n---\n',
        );
        const res6b = runVpa(r6b);
        assert.equal(res6b.status, 0, `block scalar name at exact block_indent must pass: ${res6b.stderr}`);

        // 7. Indented "---" inside a multiline quoted description does not terminate frontmatter early.
        const r7 = mkBase('indented-dashes-in-quote');
        fs.writeFileSync(
            path.join(r7, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: "First\n  ---\n  last"\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res7 = runVpa(r7);
        assert.equal(res7.status, 0, `indented --- inside multiline quoted description must pass: ${res7.stderr}`);

        // 8. Unrecognized colon-bearing top-level key (`description:fr: |`) ends the preceding scalar (`name`).
        const r8 = mkBase('sibling-colon-block-key');
        fs.writeFileSync(
            path.join(r8, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription:fr: |\n  Court\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res8 = runVpa(r8);
        assert.equal(res8.status, 0, `colon-bearing sibling key must end preceding name scalar: ${res8.stderr}`);

        // 9. Leading blank line in block scalar (`name: |-\n\n  demo` and `disable-model-invocation: |-\n\n  true`) is preserved and rejected.
        const r9 = mkBase('block-leading-blank-name');
        fs.writeFileSync(
            path.join(r9, 'skills', 'demo', 'SKILL.md'),
            '---\nname: |-\n\n  demo\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res9 = runVpa(r9);
        assert.notEqual(res9.status, 0, 'name: |- with leading blank line must fail kebab-case check');

        const r10 = mkBase('block-leading-blank-dmi');
        fs.writeFileSync(
            path.join(r10, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: "Valid"\ndisable-model-invocation: |-\n\n  true\n---\n\nBody.\n',
        );
        const res10 = runVpa(r10);
        assert.notEqual(res10.status, 0, 'disable-model-invocation: |- with leading blank line must fail exact true check');

        // 10. Block chomping (`|+`, `|`, `|2`) preserves trailing newline so `name` fails kebab-case, while `|2-` passes.
        for (const hdr of ['|+', '|', '|2']) {
            const rChomp = mkBase(`block-chomp-${hdr.replace(/[^a-z0-9]/gi, 'x')}`);
            fs.writeFileSync(
                path.join(rChomp, 'skills', 'demo', 'SKILL.md'),
                `---\nname: ${hdr}\n  demo\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            );
            const resChomp = runVpa(rChomp);
            assert.notEqual(resChomp.status, 0, `name: ${hdr} must retain trailing newline and fail kebab-case check`);
        }

        const r11 = mkBase('block-strip-explicit-indent-valid');
        fs.writeFileSync(
            path.join(r11, 'skills', 'demo', 'SKILL.md'),
            '---\nname: |2-\n  demo\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res11 = runVpa(r11);
        assert.equal(res11.status, 0, `name: |2- with exact 2-space indent must pass: ${res11.stderr}`);

        // 11. Boolean expected fields (`disable-model-invocation: true`) reject string-typed block and quoted scalars.
        for (const [slug, dmiBlock] of [
            ['dmi-block-strip', 'disable-model-invocation: |-\n  true'],
            ['dmi-quoted', 'disable-model-invocation: "true"'],
            ['dmi-nextline-quoted', 'disable-model-invocation:\n  "true"'],
        ]) {
            const rDmi = mkBase(slug);
            fs.writeFileSync(
                path.join(rDmi, 'skills', 'demo', 'SKILL.md'),
                `---\nname: demo\ndescription: "Valid"\n${dmiBlock}\n---\n\nBody.\n`,
            );
            const resDmi = runVpa(rDmi);
            assert.notEqual(resDmi.status, 0, `${slug} must fail boolean disable-model-invocation check`);
        }

        // 12. Leading space-only line wider than auto-detected block indent is rejected, while indented tab content is preserved.
        const r12 = mkBase('block-wider-leading-spaces');
        fs.writeFileSync(
            path.join(r12, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: |-\n    \n  demo\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res12 = runVpa(r12);
        assert.notEqual(res12.status, 0, '4-space blank line before 2-space block content must be rejected');

        const r13 = mkBase('block-tab-content');
        fs.writeFileSync(
            path.join(r13, 'skills', 'demo', 'SKILL.md'),
            '---\nname: demo\ndescription: |-\n  \t\ndisable-model-invocation: true\n---\n\nBody.\n',
        );
        const res13 = runVpa(r13);
        assert.equal(res13.status, 0, `indented tab inside block scalar is valid content: ${res13.stderr}`);
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('Phase 2 PR 2.6 retargets Cursor to portable-skills/, isolates Factory under adapters/factory/, and keeps docs/PLUGIN-COMPATIBILITY.md in sync', () => {
    // 1. Generated compatibility matrix is current.
    const docCheck = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--require-markers', '--check', path.join(ROOT, 'docs', 'PLUGIN-COMPATIBILITY.md')], { encoding: 'utf8' });
    assert.equal(docCheck.status, 0, `docs/PLUGIN-COMPATIBILITY.md is stale; run make sync: ${docCheck.stderr}`);

    // 2. Cursor points at portable-skills/; Factory ships a convention-scanned, hook-free package root.
    const hookKeys = ['hooks', 'hooksFile', 'hooksPath'];
    const cursor = JSON.parse(fs.readFileSync(path.join(ROOT, '.cursor-plugin/plugin.json'), 'utf8'));
    assert.equal(cursor.skills, './portable-skills/');
    const factoryRel = 'adapters/factory/.factory-plugin/plugin.json';
    const factory = JSON.parse(fs.readFileSync(path.join(ROOT, factoryRel), 'utf8'));
    assert.equal(Object.hasOwn(factory, 'skills'), false, 'Droid ignores a manifest skills path');
    for (const hookKey of hookKeys) {
        assert.equal(Object.hasOwn(cursor, hookKey), false, `cursor must not declare ${hookKey}`);
        assert.equal(Object.hasOwn(factory, hookKey), false, `factory must not declare ${hookKey}`);
    }
    const market = JSON.parse(fs.readFileSync(path.join(ROOT, '.factory-plugin/marketplace.json'), 'utf8'));
    assert.deepEqual(market.plugins.map((p) => p.source), ['./adapters/factory']);
    assert.equal(factory.name, 'claude-octopus', 'Droid installs claude-octopus@claude-octopus');
    assert.equal(factory.name, market.plugins[0].name);
    assert.equal(fs.existsSync(path.join(ROOT, '.factory-plugin/plugin.json')), false, 'root Factory plugin manifest must not exist');
    assert.ok(fs.statSync(path.join(ROOT, 'adapters/factory/skills/flow-spec/SKILL.md')).isFile());
    assert.ok(fs.statSync(path.join(ROOT, 'adapters/factory/commands/octo-setup.md')).isFile());
    assert.ok(fs.statSync(path.join(ROOT, 'adapters/factory/droids/octo-debugger.md')).isFile());

    // 3. Registry honesty: all 19 adapters implemented, only Tier 1 verified.
    const registry = loadAdapterRegistry(ROOT);
    assert.equal(registry.adapters.length, 19);
    for (const adapter of registry.adapters) {
        assert.equal(adapter.implemented, true, `${adapter.id} must be implemented`);
        assert.equal(adapter.status, adapter.tier === 1 ? 'verified' : 'static', `${adapter.id} status`);
    }
    assert.deepEqual(registry.adapters.filter((a) => a.status === 'verified').map((a) => a.id), ['claude-code', 'codex']);
    const cursorEntry = registry.adapters.find((a) => a.id === 'cursor');
    const factoryEntry = registry.adapters.find((a) => a.id === 'factory');
    assert.equal(cursorEntry.skills_dir, 'portable-skills');
    assert.deepEqual(factoryEntry.manifest_paths, ['.factory-plugin/marketplace.json', factoryRel]);
    assert.equal(factoryEntry.skills_dir, 'adapters/factory/skills');
    assert.equal(factoryEntry.invocation, '/octo-<command>');
    for (const entry of [cursorEntry, factoryEntry]) {
        assert.equal(entry.target_skills_dir, 'portable-skills');
        assert.equal(entry.bundled_hooks, false);
        assert.equal(entry.hooks_manifest, null);
        assert.ok(!entry.notes.includes('PR 2.6'), `${entry.id} notes still carry the PR 2.6 placeholder`);
    }

    // 4. Negative: skills drift or hook declarations fail assembly validation and registry validation.
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-p2-6-'));
    try {
        for (const [rel, cases] of [
            ['.cursor-plugin/plugin.json', [
                ['skills drift', { skills: './skills/' }, '.cursor-plugin/plugin.json: skills must target ./portable-skills/'],
                ['hooks', { hooks: {} }, '.cursor-plugin/plugin.json: Tier 2 plugin must not bundle hooks (hooks)'],
            ]],
            [factoryRel, [
                ['skills drift', { skills: './skills/' }, `${factoryRel}: Factory discovers components by convention; remove skills`],
                ['hooks', { hooks: {} }, `${factoryRel}: Factory discovers components by convention; remove hooks`],
            ]],
        ]) {
            for (const [label, patch, expected] of cases) {
                const fixture = path.join(scratch, `${rel.split('/')[0]}-${label.replace(' ', '-')}`);
                fs.mkdirSync(path.join(fixture, path.dirname(rel)), { recursive: true });
                const manifest = JSON.parse(fs.readFileSync(path.join(ROOT, rel), 'utf8'));
                fs.writeFileSync(path.join(fixture, rel), JSON.stringify({ ...manifest, ...patch }));
                const res = spawnSync(PYTHON3, [validator, '--root', fixture], { encoding: 'utf8', timeout: 10000 });
                assert.notEqual(res.status, 0, `${rel} ${label} must fail validate-plugin-assembly.py`);
                assert.ok(res.stderr.includes(expected), `${rel} ${label}: ${res.stderr}`);
            }

            const hookedRoot = path.join(scratch, `${rel.split('/')[0]}-registry`);
            fs.cpSync(path.join(ROOT, 'config'), path.join(hookedRoot, 'config'), { recursive: true });
            for (const other of registry.adapters.flatMap((a) => a.manifest_paths)) {
                const src = path.join(ROOT, other);
                if (!fs.existsSync(src)) continue;
                fs.mkdirSync(path.dirname(path.join(hookedRoot, other)), { recursive: true });
                fs.copyFileSync(src, path.join(hookedRoot, other));
            }
            const hooked = JSON.parse(fs.readFileSync(path.join(ROOT, rel), 'utf8'));
            hooked.hooks = './hooks.json';
            fs.writeFileSync(path.join(hookedRoot, rel), JSON.stringify(hooked));
            const clone = structuredClone(registry);
            assert.throws(() => validateAdapterRegistry(hookedRoot, clone), new RegExp(`manifest ${rel.replace(/\./g, '\\.')} must not declare hooks`));
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

function copyRegularFiles(srcRoot, rels, destRoot) {
    const walk = (rel) => {
        const src = path.join(srcRoot, rel);
        const st = fs.lstatSync(src, { throwIfNoEntry: false });
        if (st?.isDirectory()) {
            for (const name of fs.readdirSync(src)) {
                if (name !== '.git' && name !== 'node_modules') walk(path.join(rel, name));
            }
        } else if (st?.isFile()) {
            fs.mkdirSync(path.dirname(path.join(destRoot, rel)), { recursive: true });
            fs.copyFileSync(src, path.join(destRoot, rel));
        }
    };
    for (const rel of rels) walk(rel.replace(/\/+$/, ''));
}

// Droid caches adapters/factory/ (no scripts/) and points CLAUDE_PLUGIN_ROOT and
// DROID_PLUGIN_ROOT at it, so commands must reach the separate local runtime.
const FACTORY_FORBIDDEN_ROOT_RE = /\$\{CLAUDE_PLUGIN_ROOT(?:\}|:-\$\{)|\$\{?CLAUDE_PLUGIN_ROOT\S*\/(?:scripts|\.claude)\//;

test('Factory commands resolve the local Octopus runtime, not the isolated Droid cache', () => {
    const commandsDir = path.join(ROOT, 'adapters/factory/commands');
    const offenders = fs.readdirSync(commandsDir)
        .filter((name) => FACTORY_FORBIDDEN_ROOT_RE.test(fs.readFileSync(path.join(commandsDir, name), 'utf8')));
    assert.deepEqual(offenders, [], 'Factory commands must not resolve scripts/ or .claude/ from CLAUDE_PLUGIN_ROOT');

    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-factory-runtime-'));
    try {
        const cache = path.join(scratch, 'droid-cache');
        fs.cpSync(path.join(ROOT, 'adapters/factory'), cache, { recursive: true });
        assert.equal(fs.existsSync(path.join(cache, 'scripts')), false, 'the Droid package must not ship scripts/');
        const makeRuntime = (dir, { withOrchestrate = true, withFactoryReceipt = true } = {}) => {
            fs.mkdirSync(path.join(dir, 'scripts/helpers'), { recursive: true });
            fs.writeFileSync(path.join(dir, 'scripts/helpers/preflight.sh'), '');
            fs.writeFileSync(path.join(dir, 'scripts/helpers/readiness-contract.py'), '');
            fs.writeFileSync(
                path.join(dir, 'scripts/helpers/setup-state.py'),
                withFactoryReceipt ? 'HOSTS = ("claude", "codex", "factory")\n' : 'HOSTS = ("claude", "codex")\n',
            );
            if (withOrchestrate) {
                fs.writeFileSync(path.join(dir, 'scripts/orchestrate.sh'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });
            }
            return dir;
        };
        const home = path.join(scratch, 'home');
        const runtime = makeRuntime(path.join(home, '.claude-octopus/plugin'));
        const explicit = makeRuntime(path.join(scratch, 'explicit-runtime'));
        const incomplete = makeRuntime(path.join(scratch, 'incomplete-runtime'), { withOrchestrate: false });
        const preFactory = makeRuntime(path.join(scratch, 'pre-factory-runtime'), { withFactoryReceipt: false });
        const emptyHome = path.join(scratch, 'empty-home');
        fs.mkdirSync(emptyHome);
        const cliBin = path.join(scratch, 'bin');
        fs.mkdirSync(cliBin);
        fs.writeFileSync(path.join(cliBin, 'octopus'), `#!/bin/sh\n[ "$1" = root ] && printf '%s\\n' '${explicit}'\n`, { mode: 0o755 });
        const staleRuntime = makeRuntime(path.join(scratch, 'stale-runtime'));
        const failingBin = path.join(scratch, 'failing-bin');
        fs.mkdirSync(failingBin);
        fs.writeFileSync(path.join(failingBin, 'octopus'), `#!/bin/sh\nprintf '%s\\n' '${staleRuntime}'\nexit 7\n`, { mode: 0o755 });

        const setup = fs.readFileSync(path.join(cache, 'commands/octo-setup.md'), 'utf8');
        const block = setup.split('### 1. Resolve the installed plugin\n')[1].split('```bash\n')[1].split('\n```')[0];
        const resolve = (env) => spawnSync('bash', ['-c', `${block}\nprintf '%s\\n' "$OCTO_ROOT"`], {
            encoding: 'utf8',
            timeout: 10000,
            env: { PATH: '/usr/bin:/bin', CLAUDE_PLUGIN_ROOT: cache, DROID_PLUGIN_ROOT: cache, ...env },
        });
        for (const [label, env, expected] of [
            ['stable runtime checkout', { HOME: home }, runtime],
            ['OCTOPUS_PLUGIN_ROOT', { HOME: home, OCTOPUS_PLUGIN_ROOT: explicit }, explicit],
            ['incoming OCTO_ROOT preserved', { HOME: emptyHome, OCTO_ROOT: explicit }, explicit],
            ['incomplete OCTOPUS_PLUGIN_ROOT skipped', { HOME: home, OCTOPUS_PLUGIN_ROOT: incomplete }, runtime],
            ['pre-Factory OCTOPUS_PLUGIN_ROOT skipped', { HOME: home, OCTOPUS_PLUGIN_ROOT: preFactory }, runtime],
            ['octopus on PATH', { HOME: emptyHome, PATH: `${cliBin}:/usr/bin:/bin` }, explicit],
            ['failing octopus shim with stale stdout', { HOME: home, PATH: `${failingBin}:/usr/bin:/bin` }, runtime],
        ]) {
            const res = resolve(env);
            assert.equal(res.status, 0, `${label}: ${res.stderr}${res.stdout}`);
            assert.equal(res.stdout.trim(), expected, `${label} must resolve the runtime, not the Droid cache`);
        }
        const missing = resolve({ HOME: emptyHome });
        assert.notEqual(missing.status, 0, 'a missing runtime must fail');
        assert.ok(missing.stdout.includes('Octopus runtime not found. Install Claude Octopus at ~/.claude-octopus/plugin'), missing.stdout);
        assert.ok(!missing.stdout.includes('octo@nyldn-plugins'), missing.stdout);

        // Droid setup must use installed /octo-* command names and its own setup receipt host.
        assert.ok(setup.includes('/octo-auto "describe your task"'), 'Droid quick-start must list /octo-auto');
        assert.ok(setup.includes('/octo-doctor'), 'Droid quick-start must list /octo-doctor');
        assert.ok(setup.includes('/octo-setup'), 'Droid quick-start must list /octo-setup');
        assert.equal(/\/octo:(?:auto|skill-doctor|setup|guide|model-config)\b/.test(setup), false, 'Droid setup must not advertise Claude /octo:* names');

        const stateBlock = setup.split('### 1.5 Read resumable setup state\n')[1].split('```bash\n')[1].split('\n```')[0];
        const hostCheck = spawnSync('bash', ['-c', `${stateBlock.split('SETUP_ROOT=')[0]}\nprintf '%s\\n' "$SETUP_HOST"`], {
            encoding: 'utf8',
            timeout: 10000,
            env: {
                PATH: '/usr/bin:/bin',
                OCTO_ROOT: ROOT,
                CODEX_THREAD_ID: 'inherited-codex-thread',
            },
        });
        assert.equal(hostCheck.status, 0, hostCheck.stderr);
        assert.equal(hostCheck.stdout.trim(), 'factory', 'Droid setup must record SETUP_HOST=factory even with CODEX_THREAD_ID inherited');

        // Claude Code-specific command references must keep their Claude Code host spelling.
        const securityCmd = fs.readFileSync(path.join(cache, 'commands/octo-security.md'), 'utf8');
        const sentinelCmd = fs.readFileSync(path.join(cache, 'commands/octo-sentinel.md'), 'utf8');
        const doctorCmd = fs.readFileSync(path.join(cache, 'commands/octo-doctor.md'), 'utf8');
        const reviewCmd = fs.readFileSync(path.join(cache, 'commands/octo-review.md'), 'utf8');
        assert.ok(securityCmd.includes('schedule `/octo:security run a read-only security audit'), 'Claude Code web task in octo-security.md must keep /octo:security');
        assert.ok(sentinelCmd.includes('Use `/octo:sentinel` for the normal scan'), 'Claude Code web task in octo-sentinel.md must keep /octo:sentinel');
        assert.ok(doctorCmd.includes('`/octo:doctor` was removed in v9.41.0'), 'Historical Claude Code note in octo-doctor.md must keep /octo:doctor');
        assert.ok(doctorCmd.includes('| `/octo-doctor` | Run all 15 categories inside Factory Droid |'), 'Quick Reference in octo-doctor.md must map to /octo-doctor inside Factory Droid');
        assert.ok(reviewCmd.includes('| `/octo:review` (`/octo-review` in Droid) |'), 'Claude Code review comparison table must preserve /octo:review alongside the Droid spelling');

        // Confirm setup-state.py separates factory and claude receipts on a shared runtime checkout.
        const receiptHome = path.join(scratch, 'receipt-home');
        fs.mkdirSync(receiptHome);
        const setupStateHelper = path.join(ROOT, 'scripts/helpers/setup-state.py');
        const callSetupState = (payload) => spawnSync(PYTHON3, [setupStateHelper, '--input', '-'], {
            encoding: 'utf8',
            input: JSON.stringify(payload),
            timeout: 10000,
            env: { PATH: '/usr/bin:/bin', HOME: receiptHome },
        });
        const sharedRoot = fs.realpathSync(runtime);
        const factoryRec = callSetupState({
            schema_version: 1,
            action: 'record',
            host: 'factory',
            plugin_root: sharedRoot,
            expected_revision: 0,
            flow: 'host-only',
            provider: '',
            stage: 'selected',
            verification: null,
        });
        assert.equal(factoryRec.status, 0, `factory receipt must persist: ${factoryRec.stderr}`);
        const claudeRead = callSetupState({
            schema_version: 1,
            action: 'read',
            host: 'claude',
            plugin_root: sharedRoot,
        });
        assert.equal(claudeRead.status, 0, claudeRead.stderr);
        assert.equal(JSON.parse(claudeRead.stdout).revision, 0, 'Claude receipt must stay separate from Factory receipt on a shared runtime');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('validate-plugin-assembly.py requires regular in-package Cursor and Factory manifests and an exact Factory package', () => {
    const validator = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-p2-6-pkg-'));
    const pkg = path.join(scratch, 'pkg');
    const external = path.join(scratch, 'external');
    try {
        // Copy the published file set without git so this also runs from a `git archive` tarball.
        const published = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8')).files;
        copyRegularFiles(ROOT, [...published, 'package.json', 'scripts/validate-plugin-assembly.py'], pkg);
        fs.mkdirSync(external);
        const run = () => spawnSync(PYTHON3, [validator, '--root', pkg], { encoding: 'utf8', timeout: 30000 });
        const baseline = run();
        assert.equal(baseline.status, 0, `copied package must validate: ${baseline.stderr}`);

        const manifests = [
            '.cursor-plugin/plugin.json',
            '.factory-plugin/marketplace.json',
            'adapters/factory/.factory-plugin/plugin.json',
        ];
        for (const rel of manifests) {
            const target = path.join(pkg, rel);
            const original = fs.readFileSync(target);
            const outside = path.join(external, rel.replace(/\//g, '_'));
            fs.writeFileSync(outside, original);
            for (const [label, mutate] of [
                ['deleted', () => fs.rmSync(target)],
                ['dangling symlink', () => { fs.rmSync(target); fs.symlinkSync(path.join(external, 'missing.json'), target); }],
                ['symlink to external manifest', () => { fs.rmSync(target); fs.symlinkSync(outside, target); }],
                ['symlink inside package', () => {
                    const inside = path.join(pkg, 'config', `copy-${path.basename(rel)}`);
                    fs.writeFileSync(inside, original);
                    fs.rmSync(target);
                    fs.symlinkSync(inside, target);
                }],
            ]) {
                mutate();
                const res = run();
                assert.notEqual(res.status, 0, `${rel} ${label} must fail validation`);
                assert.ok(res.stderr.includes(rel), `${rel} ${label}: ${res.stderr}`);
                fs.rmSync(target, { force: true });
                fs.writeFileSync(target, original);
            }
        }

        const rootFactory = path.join(pkg, '.factory-plugin', 'plugin.json');
        fs.copyFileSync(path.join(pkg, 'adapters/factory/.factory-plugin/plugin.json'), rootFactory);
        let res = run();
        assert.notEqual(res.status, 0, 'root .factory-plugin/plugin.json must fail validation');
        assert.ok(res.stderr.includes('.factory-plugin/plugin.json: root .factory-plugin/plugin.json'), res.stderr);
        fs.rmSync(rootFactory);

        const marketFile = path.join(pkg, '.factory-plugin/marketplace.json');
        const marketOriginal = fs.readFileSync(marketFile, 'utf8');
        fs.writeFileSync(marketFile, marketOriginal.replace('"./adapters/factory"', '"./"'));
        res = run();
        assert.ok(res.status !== 0 && res.stderr.includes('source must be ./adapters/factory'), res.stderr);
        fs.writeFileSync(marketFile, marketOriginal);

        const factoryManifest = path.join(pkg, 'adapters/factory/.factory-plugin/plugin.json');
        const factoryManifestOriginal = fs.readFileSync(factoryManifest, 'utf8');
        fs.writeFileSync(factoryManifest, factoryManifestOriginal.replace('"name": "claude-octopus"', '"name": "octo"'));
        res = run();
        assert.ok(res.status !== 0 && res.stderr.includes('name must match .factory-plugin/marketplace.json plugins[0].name'), res.stderr);
        fs.writeFileSync(factoryManifest, factoryManifestOriginal);

        const marketJson = JSON.parse(marketOriginal);
        marketJson.plugins.push(17);
        fs.writeFileSync(marketFile, JSON.stringify(marketJson, null, 2));
        res = run();
        assert.notEqual(res.status, 0, 'a non-object marketplace plugins entry must fail validation');
        assert.ok(res.stderr.includes(`.factory-plugin/marketplace.json: plugins[${marketJson.plugins.length - 1}] must be an object`), res.stderr);
        fs.writeFileSync(marketFile, marketOriginal);

        const factoryCommand = path.join(pkg, 'adapters/factory/commands/octo-council.md');
        const factoryCommandOriginal = fs.readFileSync(factoryCommand);
        for (const [label, mutate, expected] of [
            ['cache-rooted script', () => fs.appendFileSync(factoryCommand, '"$CLAUDE_PLUGIN_ROOT/scripts/orchestrate.sh"\n'), 'resolves the runtime from CLAUDE_PLUGIN_ROOT'],
            ['cache-rooted default', () => fs.appendFileSync(factoryCommand, '${CLAUDE_PLUGIN_ROOT:-${HOME}/x}/.claude/skills/a.md\n'), 'resolves the runtime from CLAUDE_PLUGIN_ROOT'],
            ['extra command', () => fs.writeFileSync(path.join(pkg, 'adapters/factory/commands/octo-extra.md'), '---\n---\n'), 'file names must match .cursor-plugin/commands/'],
            ['$ARGUMENTS property', () => fs.appendFileSync(factoryCommand, 'Feature: $ARGUMENTS.feature\n'), 'uses $ARGUMENTS.<property>'],
            ['Claude-only reviewer', () => fs.appendFileSync(factoryCommand, 'subagent_type: "feature-dev:code-reviewer"\n'), 'use octo-code-reviewer'],
            ['Claude skill path', () => fs.appendFileSync(factoryCommand, 'Read ~/.claude-octopus/plugin/.claude/skills/skill-tdd/SKILL.md\n'), 'reads Claude skill skill-tdd'],
        ]) {
            mutate();
            res = run();
            assert.ok(res.status !== 0 && res.stderr.includes(expected), `${label}: ${res.stderr}`);
            fs.writeFileSync(factoryCommand, factoryCommandOriginal);
            fs.rmSync(path.join(pkg, 'adapters/factory/commands/octo-extra.md'), { force: true });
        }

        const droid = path.join(pkg, 'adapters/factory/droids/octo-debugger.md');
        const droidOriginal = fs.readFileSync(droid);
        for (const [label, mutate, expected] of [
            ['drift', () => fs.appendFileSync(droid, 'drift\n'), 'adapters/factory/droids: must match agents/droids/'],
            ['symlink', () => { fs.rmSync(droid); fs.symlinkSync(path.join(pkg, 'agents/droids/octo-debugger.md'), droid); }, 'symlink not allowed'],
            ['hooks.json', () => fs.writeFileSync(path.join(pkg, 'adapters/factory/hooks.json'), '{}'), 'adapters/factory/hooks.json'],
            ['nested hooks dir', () => fs.mkdirSync(path.join(pkg, 'adapters/factory/skills/hooks')), 'hooks must not ship'],
            ['bare model alias', () => fs.writeFileSync(droid, droidOriginal.toString('utf8').replace('model: inherit', 'model: opus')), 'model must not be empty or a bare Claude alias'],
        ]) {
            mutate();
            res = run();
            assert.ok(res.status !== 0 && res.stderr.includes(expected), `${label}: ${res.stderr}`);
            fs.rmSync(droid, { force: true });
            fs.writeFileSync(droid, droidOriginal);
            fs.rmSync(path.join(pkg, 'adapters/factory/hooks.json'), { force: true });
            fs.rmSync(path.join(pkg, 'adapters/factory/skills/hooks'), { recursive: true, force: true });
        }
        const packagedPortable = path.join(pkg, 'adapters/factory/portable/OCTOPUS.md');
        const packagedReadme = path.join(pkg, 'adapters/factory/README.md');
        const portableOriginal = fs.readFileSync(packagedPortable);
        const readmeOriginal = fs.readFileSync(packagedReadme, 'utf8');
        for (const [label, mutate, expected] of [
            ['portable drift', () => fs.appendFileSync(packagedPortable, 'drift\n'), 'adapters/factory/portable/OCTOPUS.md: must match portable/OCTOPUS.md'],
            ['portable missing', () => fs.rmSync(packagedPortable), 'adapters/factory/portable/OCTOPUS.md: missing'],
            ['readme missing', () => fs.rmSync(packagedReadme), 'adapters/factory/README.md: missing'],
            ['readme link', () => fs.writeFileSync(packagedReadme, readmeOriginal.replace('](commands/octo-council.md)', '](commands/missing.md)')), 'adapters/factory/README.md: must link commands/octo-council.md'],
        ]) {
            mutate();
            res = run();
            assert.ok(res.status !== 0 && res.stderr.includes(expected), `${label}: ${res.stderr}`);
            fs.writeFileSync(packagedPortable, portableOriginal);
            fs.writeFileSync(packagedReadme, readmeOriginal);
        }
        assert.equal(run().status, 0, 'restored package must validate again');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('generate-compatibility-table --require-markers fails closed without touching the target', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-compat-markers-'));
    try {
        const current = fs.readFileSync(path.join(ROOT, 'docs', 'PLUGIN-COMPATIBILITY.md'));
        const externalCopy = path.join(scratch, 'external-current.md');
        fs.writeFileSync(externalCopy, current);
        const noMarkers = path.join(scratch, 'no-markers.md');
        const fixtures = {
            'missing markers': () => { fs.writeFileSync(noMarkers, '# Guide\n\nHand-written text.\n'); return noMarkers; },
            'reversed markers': () => {
                const file = path.join(scratch, 'reversed.md');
                fs.writeFileSync(file, `${TABLE_END_MARKER}\n${TABLE_BEGIN_MARKER}\n`);
                return file;
            },
            'missing file': () => path.join(scratch, 'absent.md'),
            'dangling symlink': () => {
                const link = path.join(scratch, 'dangling.md');
                fs.symlinkSync(path.join(scratch, 'nowhere.md'), link);
                return link;
            },
            'valid symlink to current external copy': () => {
                const link = path.join(scratch, 'linked.md');
                fs.symlinkSync(externalCopy, link);
                return link;
            },
        };
        for (const [label, make] of Object.entries(fixtures)) {
            const target = make();
            const before = fs.lstatSync(target, { throwIfNoEntry: false });
            const beforeText = before && before.isFile() ? fs.readFileSync(target, 'utf8') : null;
            for (const mode of ['--out', '--check']) {
                const res = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, '--require-markers', mode, target], { encoding: 'utf8' });
                assert.equal(res.status, 1, `${label} ${mode} must fail closed: ${res.stderr}`);
                const after = fs.lstatSync(target, { throwIfNoEntry: false });
                assert.equal(Boolean(after), Boolean(before), `${label} ${mode} must not create or remove the target`);
                if (after) assert.equal(after.isSymbolicLink(), before.isSymbolicLink(), `${label} ${mode} must not replace a symlink`);
                if (beforeText !== null) assert.equal(fs.readFileSync(target, 'utf8'), beforeText, `${label} ${mode} must not rewrite the guide`);
            }
        }
        assert.deepEqual(fs.readFileSync(externalCopy), current, 'external copy must be untouched');
        // Without --require-markers, a symlinked target is still rejected for both modes.
        for (const mode of ['--out', '--check']) {
            const res = spawnSync(process.execPath, [GENERATOR, '--root', ROOT, mode, path.join(scratch, 'linked.md')], { encoding: 'utf8' });
            assert.equal(res.status, 1, `plain ${mode} must reject a symlinked target`);
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
