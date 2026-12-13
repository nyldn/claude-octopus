import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
    ADAPTER_BEGIN_MARKER,
    ADAPTER_END_MARKER,
    parseAdapterMarkers,
    renderRuleBlock,
} from '../../scripts/adapt.mjs';
import { MAX_PORTABLE_INSTRUCTIONS_LINES } from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

const MAX_PORTABLE_INSTRUCTIONS_BYTES = 4096;
const MAX_RENDERED_RULE_LINES = MAX_PORTABLE_INSTRUCTIONS_LINES + 2;
const MAX_RENDERED_RULE_BYTES = 4608;
const MAX_SKILL_NAME_CHARS = 64;
const MAX_SKILL_DESCRIPTION_CHARS = 1024;
const MAX_SINGLE_PORTABLE_SKILL_BYTES = 65536;
const MAX_TOTAL_PORTABLE_SKILLS_BYTES = 1572864;

/**
 * Parse simple top-level YAML frontmatter fields from a SKILL.md document.
 * @param {string} raw
 * @returns {{ name: string, description: string, frontmatter: string } | null}
 */
function parseSkillFrontmatter(raw) {
    const normalized = raw.replace(/\r\n/g, '\n');
    if (!normalized.startsWith('---\n')) {
        return null;
    }
    const endIdx = normalized.indexOf('\n---\n', 4);
    if (endIdx === -1) {
        return null;
    }
    const frontmatter = normalized.slice(4, endIdx);
    const readScalar = (key) => {
        const match = frontmatter.match(new RegExp(`^${key}:\\s*(.+)$`, 'm'));
        if (!match) {
            return '';
        }
        let val = match[1].trim();
        if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
            val = val.slice(1, -1);
        }
        return val;
    };
    return {
        name: readScalar('name'),
        description: readScalar('description'),
        frontmatter,
    };
}

test('portable/OCTOPUS.md stays within line and byte budgets, stays host-neutral, and matches synced adapter copies', () => {
    const portablePath = path.join(ROOT, 'portable', 'OCTOPUS.md');
    const rawBuf = fs.readFileSync(portablePath);
    const raw = rawBuf.toString('utf8');

    assert.equal(/\r(?!\n)/.test(raw), false, 'portable/OCTOPUS.md must not contain bare CR line endings');
    assert.ok(rawBuf.length > 200, `portable/OCTOPUS.md looks unexpectedly small (${rawBuf.length} bytes)`);
    assert.ok(
        rawBuf.length <= MAX_PORTABLE_INSTRUCTIONS_BYTES,
        `portable/OCTOPUS.md is ${rawBuf.length} bytes (max ${MAX_PORTABLE_INSTRUCTIONS_BYTES})`,
    );

    const normalized = raw.replace(/\r\n/g, '\n');
    const lines = normalized.endsWith('\n') ? normalized.slice(0, -1).split('\n') : normalized.split('\n');
    assert.ok(
        lines.length <= MAX_PORTABLE_INSTRUCTIONS_LINES,
        `portable/OCTOPUS.md is ${lines.length} lines (max ${MAX_PORTABLE_INSTRUCTIONS_LINES})`,
    );

    // Must remain host-neutral and explicit-only.
    assert.equal(normalized.startsWith('---\n'), false, 'portable/OCTOPUS.md must not depend on YAML frontmatter');
    assert.ok(normalized.includes('<OCTOPUS_ROOT>'), 'portable/OCTOPUS.md must contain <OCTOPUS_ROOT> placeholder');
    assert.match(normalized, /Stay dormant until the user explicitly asks/i, 'portable/OCTOPUS.md must state explicit-only activation');
    for (const forbidden of [
        'CLAUDE_PLUGIN_ROOT',
        'CODEX_PLUGIN_ROOT',
        'disable-model-invocation',
        'allow_implicit_invocation',
        '/octo:',
        'hooks/claude-hooks.json',
    ]) {
        assert.equal(
            normalized.includes(forbidden),
            false,
            `portable/OCTOPUS.md must not include host-specific token: ${forbidden}`,
        );
    }

    // Isolated Tier 2 host copies must stay byte-identical to portable/OCTOPUS.md.
    for (const copyRel of ['adapters/gemini/OCTOPUS.md', 'adapters/devin/AGENTS.md']) {
        const copyBuf = fs.readFileSync(path.join(ROOT, ...copyRel.split('/')));
        assert.deepEqual(copyBuf, rawBuf, `${copyRel} must match portable/OCTOPUS.md byte-for-byte`);
    }
});

test('rendered Tier 3 rule block stays within marker and size budgets and quotes shell paths safely', () => {
    const portableMd = fs.readFileSync(path.join(ROOT, 'portable', 'OCTOPUS.md'), 'utf8');
    const sampleRoot = '/opt/claude-octopus';
    const block = renderRuleBlock(portableMd, sampleRoot);

    const check = parseAdapterMarkers(block);
    assert.equal(check.state, 'valid', check.reason || 'rendered block must have a valid marker pair');
    assert.ok(block.startsWith(`${ADAPTER_BEGIN_MARKER}\n`));
    assert.ok(block.endsWith(`${ADAPTER_END_MARKER}\n`));

    const lines = block.slice(0, -1).split('\n');
    assert.ok(
        lines.length <= MAX_RENDERED_RULE_LINES,
        `rendered Tier 3 rule block is ${lines.length} lines (max ${MAX_RENDERED_RULE_LINES})`,
    );
    const bytes = Buffer.byteLength(block, 'utf8');
    assert.ok(
        bytes <= MAX_RENDERED_RULE_BYTES,
        `rendered Tier 3 rule block is ${bytes} bytes (max ${MAX_RENDERED_RULE_BYTES})`,
    );
    assert.equal(block.includes('<OCTOPUS_ROOT>'), false, 'rendered block must resolve every <OCTOPUS_ROOT>');
    assert.ok(
        block.includes(`'${sampleRoot}/scripts/orchestrate.sh'`),
        'rendered block must single-quote shell command paths',
    );
});

test('portable-skills/ stays within size budgets, matches codex-skills/ coverage, and stays free of host-only metadata', () => {
    const portableDir = path.join(ROOT, 'portable-skills');
    const codexDir = path.join(ROOT, 'codex-skills');

    /**
     * Collect all relative SKILL.md paths beneath a skill tree and reject any symlinks.
     * @param {string} baseDir
     * @param {boolean} rejectSymlinks
     * @returns {string[]}
     */
    const collectSkillFiles = (baseDir, rejectSymlinks) => {
        /** @type {string[]} */
        const found = [];
        const walk = (dir) => {
            for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
                const abs = path.join(dir, entry.name);
                const st = fs.lstatSync(abs);
                if (rejectSymlinks) {
                    assert.equal(st.isSymbolicLink(), false, `portable-skills must not contain symlinks: ${path.relative(baseDir, abs)}`);
                }
                if (st.isDirectory()) {
                    walk(abs);
                } else if (st.isFile() && entry.name === 'SKILL.md') {
                    found.push(path.relative(baseDir, abs).split(path.sep).join('/'));
                }
            }
        };
        walk(baseDir);
        return found.sort();
    };

    const portableSkills = collectSkillFiles(portableDir, true);
    const codexSkills = collectSkillFiles(codexDir, false);
    assert.ok(portableSkills.length >= 50, `expected at least 50 portable skills, got ${portableSkills.length}`);
    assert.deepEqual(portableSkills, codexSkills, 'portable-skills/ must match codex-skills/ SKILL.md coverage 1:1');

    // Shared blocks/ directory stays host-neutral (portable-host-adapter.md, not codex-host-adapter.md).
    const portableBlocks = path.join(portableDir, 'blocks');
    assert.equal(fs.lstatSync(portableBlocks).isDirectory(), true, 'portable-skills/blocks/ must exist');
    assert.equal(
        fs.existsSync(path.join(portableBlocks, 'portable-host-adapter.md')),
        true,
        'portable-skills/blocks/portable-host-adapter.md must exist',
    );
    assert.equal(
        fs.existsSync(path.join(portableBlocks, 'codex-host-adapter.md')),
        false,
        'portable-skills/blocks/ must not leak codex-host-adapter.md',
    );

    let totalBytes = 0;
    for (const relSkill of portableSkills) {
        const skillPath = path.join(portableDir, ...relSkill.split('/'));
        const skillDir = path.dirname(skillPath);
        const label = path.dirname(relSkill);
        assert.equal(
            fs.existsSync(path.join(skillDir, 'agents', 'openai.yaml')),
            false,
            `portable-skills/${label} must not include Codex-only agents/openai.yaml`,
        );

        const rawBuf = fs.readFileSync(skillPath);
        totalBytes += rawBuf.length;
        assert.ok(
            rawBuf.length <= MAX_SINGLE_PORTABLE_SKILL_BYTES,
            `portable-skills/${relSkill} is ${rawBuf.length} bytes (max ${MAX_SINGLE_PORTABLE_SKILL_BYTES})`,
        );

        const raw = rawBuf.toString('utf8');
        const parsed = parseSkillFrontmatter(raw);
        assert.ok(parsed, `portable-skills/${relSkill} must start with valid YAML frontmatter`);
        assert.ok(
            parsed.name.length > 0 && parsed.name.length <= MAX_SKILL_NAME_CHARS,
            `portable-skills/${relSkill} frontmatter name length invalid: ${parsed.name.length}`,
        );
        assert.match(parsed.name, /^[a-zA-Z0-9_-]+$/, `portable-skills/${relSkill} name must stay Agent-Skills portable`);
        assert.ok(
            parsed.description.length > 0 && parsed.description.length <= MAX_SKILL_DESCRIPTION_CHARS,
            `portable-skills/${relSkill} description length invalid: ${parsed.description.length}`,
        );
        assert.match(
            parsed.frontmatter,
            /^disable-model-invocation:\s*true$/m,
            `portable-skills/${relSkill} frontmatter must keep disable-model-invocation: true for explicit-only activation`,
        );
        assert.equal(
            parsed.frontmatter.includes('allow_implicit_invocation'),
            false,
            `portable-skills/${relSkill} frontmatter must not leak Codex-only allow_implicit_invocation`,
        );
        assert.equal(
            raw.includes('codex-skills/'),
            false,
            `portable-skills/${relSkill} must not leak codex-skills/ paths`,
        );
    }

    assert.ok(
        totalBytes <= MAX_TOTAL_PORTABLE_SKILLS_BYTES,
        `portable-skills/ total size is ${totalBytes} bytes (max ${MAX_TOTAL_PORTABLE_SKILLS_BYTES})`,
    );
});
