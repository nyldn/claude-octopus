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
    renderCompatibilityTable,
    validateAdapterRegistry,
} from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const GENERATOR = path.join(ROOT, 'scripts', 'generate-compatibility-table.mjs');

test('config/adapters.json passes registry validation and covers all 3 adapter tiers', () => {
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

test('compatibility table generator is deterministic and marks only verified CLI-tested hosts as verified', () => {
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
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('adapter registry validation fails closed on bundled non-Claude hooks, fake verified claims, oversized portable doc, and path traversal', () => {
    const base = loadAdapterRegistry(ROOT);

    // 1. Reject bundled_hooks=true on non-Claude adapter.
    const withHookedCodex = structuredClone(base);
    withHookedCodex.adapters.find((a) => a.id === 'codex').bundled_hooks = true;
    assert.throws(() => validateAdapterRegistry(ROOT, withHookedCodex), /bundled_hooks=false/);

    // 2. Reject verified status without verification_basis.
    const fakeVerified = structuredClone(base);
    const cursor = fakeVerified.adapters.find((a) => a.id === 'cursor');
    cursor.status = 'verified';
    cursor.verification_basis = null;
    assert.throws(() => validateAdapterRegistry(ROOT, fakeVerified), /verification_basis/);

    // 3. Reject path traversal in manifest_paths.
    const traversal = structuredClone(base);
    traversal.adapters.find((a) => a.id === 'codex').manifest_paths = ['../escape.json'];
    assert.throws(() => validateAdapterRegistry(ROOT, traversal), /escapes repository root/);

    // 4. Reject non-Claude JSON manifest on disk containing a hooks field, and oversized portable doc.
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapter-neg-'));
    try {
        fs.mkdirSync(path.join(scratch, 'portable'), { recursive: true });
        fs.mkdirSync(path.join(scratch, 'config'), { recursive: true });
        fs.mkdirSync(path.join(scratch, '.codex-plugin'), { recursive: true });
        fs.writeFileSync(path.join(scratch, 'portable', 'OCTOPUS.md'), 'line\n'.repeat(61), 'utf8');
        fs.writeFileSync(path.join(scratch, '.codex-plugin', 'plugin.json'), JSON.stringify({ name: 'x', hooks: {} }), 'utf8');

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
            ],
        };
        assert.throws(
            () => validateAdapterRegistry(scratch, fixtureRegistry),
            (err) => err instanceof Error && err.message.includes('61 lines') && err.message.includes('must not declare hooks'),
        );
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
