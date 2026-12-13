import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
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
const MAX_SINGLE_PORTABLE_FILE_BYTES = 65536;
const MAX_TOTAL_PORTABLE_SKILLS_BYTES = 1572864;

// Direct or non-OCTO_ROOT host root variable references break host-neutral portable skills.
const HOST_ROOT_VAR_RE = /(?:\$\{(?:CLAUDE|CODEX)_PLUGIN_ROOT(?::[-+=?][^}]*)?\}|\$(?:CLAUDE|CODEX)_PLUGIN_ROOT\b)/;

/**
 * Strip balanced portable root-resolution fallback chains (`${OCTO_ROOT:-...}`
 * or multi-host `${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-...}}` chains with
 * an empty or OCTO_ROOT fallback) so only direct or non-portable references to
 * CLAUDE_PLUGIN_ROOT / CODEX_PLUGIN_ROOT remain.
 * @param {string} text
 * @returns {string}
 */
export function stripPortableRootFallbacks(text) {
    const markers = [
        '${OCTO_ROOT:-',
        '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}',
        '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-}}}',
    ];
    let out = '';
    let pos = 0;
    while (pos < text.length) {
        let nextIdx = -1;
        let matchedMarker = '';
        for (const m of markers) {
            const idx = text.indexOf(m, pos);
            if (idx !== -1 && (nextIdx === -1 || idx < nextIdx)) {
                nextIdx = idx;
                matchedMarker = m;
            }
        }
        if (nextIdx === -1) {
            out += text.slice(pos);
            break;
        }
        out += text.slice(pos, nextIdx);
        if (matchedMarker.endsWith('}')) {
            pos = nextIdx + matchedMarker.length;
            continue;
        }
        let depth = 1;
        let scan = nextIdx + 2;
        while (scan < text.length && depth > 0) {
            const ch = text[scan];
            if (ch === '\\' && scan + 1 < text.length) {
                scan += 2;
                continue;
            }
            if (ch === '$' && text[scan + 1] === '{') {
                depth += 1;
                scan += 2;
                continue;
            }
            if (ch === '}') {
                depth -= 1;
                scan += 1;
                continue;
            }
            scan += 1;
        }
        if (depth === 0) {
            pos = scan;
        } else {
            out += text.slice(nextIdx);
            break;
        }
    }
    return out;
}

/**
 * Check whether a string ends with an unescaped trailing backslash (YAML double-quoted line fold).
 * @param {string} str
 * @returns {boolean}
 */
function endsWithEscapedNewline(str) {
    let backslashes = 0;
    for (let k = str.length - 1; k >= 0 && str[k] === '\\'; k -= 1) {
        backslashes += 1;
    }
    return backslashes % 2 === 1;
}

/**
 * Decode standard YAML 1.2 double-quoted scalar escape sequences.
 * @param {string} raw
 * @returns {string}
 */
function decodeYamlDoubleQuoted(raw) {
    return raw.replace(
        /\\(\\|"|\/|0|a|b|t|n|v|f|r|e| |N|_|L|P|x[0-9a-fA-F]{2}|u[0-9a-fA-F]{4}|U[0-9a-fA-F]{8})/g,
        (_m, esc) => {
            switch (esc) {
                case '\\': return '\\';
                case '"': return '"';
                case '/': return '/';
                case '0': return '\0';
                case 'a': return '\x07';
                case 'b': return '\b';
                case 't': return '\t';
                case 'n': return '\n';
                case 'v': return '\v';
                case 'f': return '\f';
                case 'r': return '\r';
                case 'e': return '\x1b';
                case ' ': return ' ';
                case 'N': return '\u0085';
                case '_': return '\u00a0';
                case 'L': return '\u2028';
                case 'P': return '\u2029';
                default:
                    if (esc.startsWith('x') || esc.startsWith('u') || esc.startsWith('U')) {
                        return String.fromCodePoint(parseInt(esc.slice(1), 16));
                    }
                    return esc;
            }
        },
    );
}

/**
 * Extract the inner text of a closed YAML double- or single-quoted scalar,
 * allowing an optional trailing `# comment` separated by whitespace.
 * Returns null if the scalar is unclosed or has invalid trailing non-comment text.
 * @param {string} str
 * @param {'"' | "'"} quoteChar
 * @returns {string | null}
 */
function extractClosedQuotedScalar(str, quoteChar) {
    if (str.length < 2 || !str.startsWith(quoteChar)) {
        return null;
    }
    let idx = 1;
    while (idx < str.length) {
        const ch = str[idx];
        if (quoteChar === '"') {
            if (ch === '\\') {
                if (idx + 1 >= str.length) {
                    return null;
                }
                idx += 2;
                continue;
            }
            if (ch === '"') {
                const tail = str.slice(idx + 1);
                if (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) {
                    return str.slice(1, idx);
                }
                return null;
            }
        } else if (ch === "'") {
            if (str[idx + 1] === "'") {
                idx += 2;
                continue;
            }
            const tail = str.slice(idx + 1);
            if (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) {
                return str.slice(1, idx);
            }
            return null;
        }
        idx += 1;
    }
    return null;
}

/**
 * Count Unicode code points (matching UTF-8 character counts used by build-codex-skills.sh).
 * @param {string} str
 * @returns {number}
 */
function codePointLength(str) {
    return Array.from(str).length;
}

/**
 * Trim only YAML horizontal whitespace (ASCII space and tab), preserving Unicode
 * characters such as U+00A0 non-breaking space that are valid scalar content.
 * @param {string} str
 * @returns {string}
 */
function trimYamlHorizontal(str) {
    return str.replace(/^[ \t]+|[ \t]+$/g, '');
}

/**
 * Trim trailing YAML horizontal whitespace (ASCII space and tab) only.
 * @param {string} str
 * @returns {string}
 */
function trimYamlHorizontalEnd(str) {
    return str.replace(/[ \t]+$/, '');
}

/**
 * Extract the raw YAML frontmatter text between leading `---\n` and `\n---\n`,
 * preserving the trailing newline so final block scalars keep YAML chomping semantics.
 * @param {string} raw
 * @returns {string | null}
 */
function extractFrontmatterText(raw) {
    const normalized = raw.replace(/\r\n/g, '\n');
    if (!normalized.startsWith('---\n')) {
        return null;
    }
    const endIdx = normalized.indexOf('\n---\n', 4);
    if (endIdx === -1) {
        return null;
    }
    return normalized.slice(4, endIdx + 1);
}

const HAS_PYYAML = (() => {
    const probe = spawnSync('python3', ['-c', 'import yaml'], {
        encoding: 'utf8',
        env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' },
    });
    return probe.status === 0;
})();

const PYYAML_BATCH_SCRIPT = [
    'import json, sys, yaml',
    'items = json.load(sys.stdin)',
    'out = []',
    'for raw in items:',
    '    try:',
    '        data = yaml.safe_load(raw)',
    '    except Exception:',
    '        out.append(None)',
    '        continue',
    '    if not isinstance(data, dict):',
    '        out.append(None)',
    '        continue',
    '    name = data.get("name")',
    '    desc = data.get("description")',
    '    if not isinstance(name, str) or not isinstance(desc, str):',
    '        out.append(None)',
    '        continue',
    '    out.append({"name": name, "description": desc})',
    'json.dump(out, sys.stdout)',
].join('\n');

/**
 * Parse a batch of YAML frontmatter strings via PyYAML in one Python invocation.
 * Throws if PyYAML execution fails after HAS_PYYAML was confirmed.
 * @param {string[]} frontmatters
 * @param {{ spawnFn?: typeof spawnSync }} [opts]
 * @returns {Array<{ name: string, description: string } | null>}
 */
export function parseFrontmattersWithPyYaml(frontmatters, opts = {}) {
    if (frontmatters.length === 0) {
        return [];
    }
    const spawnFn = opts.spawnFn || spawnSync;
    const res = spawnFn('python3', ['-c', PYYAML_BATCH_SCRIPT], {
        input: JSON.stringify(frontmatters),
        encoding: 'utf8',
        maxBuffer: 16 * 1024 * 1024,
        env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' },
    });
    if (res.error) {
        throw new Error(`PyYAML batch execution failed: ${res.error.message}`);
    }
    if (res.status !== 0 || !res.stdout) {
        throw new Error(`PyYAML batch parser exited ${res.status}: ${(res.stderr || '').trim() || 'no stdout'}`);
    }
    let parsed;
    try {
        parsed = JSON.parse(res.stdout);
    } catch (err) {
        throw new Error(`PyYAML batch parser emitted invalid JSON: ${err instanceof Error ? err.message : String(err)}`);
    }
    if (!Array.isArray(parsed) || parsed.length !== frontmatters.length) {
        throw new Error(`PyYAML batch parser returned ${Array.isArray(parsed) ? parsed.length : typeof parsed} items for ${frontmatters.length} inputs`);
    }
    return parsed;
}

/**
 * Parse a YAML block scalar starting at line `headerLineIdx` given `headerNoComment`.
 * @param {string[]} lines
 * @param {number} headerLineIdx
 * @param {string} headerNoComment
 * @returns {string}
 */
function parseYamlBlockScalar(lines, headerLineIdx, headerNoComment) {
    const folded = headerNoComment.startsWith('>');
    const chompStrip = headerNoComment.includes('-');
    const chompKeep = headerNoComment.includes('+');
    const explicitIndentMatch = headerNoComment.match(/(\d+)/);
    const explicitIndent = explicitIndentMatch ? Number.parseInt(explicitIndentMatch[1], 10) : null;
    /** @type {Array<{ raw: string, spaceOnly: boolean }>} */
    const rawBlockLines = [];
    let baseIndent = explicitIndent;
    for (let j = headerLineIdx + 1; j < lines.length; j += 1) {
        const line = lines[j];
        if (/^[ ]*$/.test(line)) {
            rawBlockLines.push({ raw: line, spaceOnly: true });
            continue;
        }
        const indentMatch = line.match(/^([ ]+)/);
        if (!indentMatch) {
            break;
        }
        if (baseIndent === null) {
            baseIndent = indentMatch[1].length;
        }
        if (indentMatch[1].length < baseIndent) {
            break;
        }
        rawBlockLines.push({ raw: line, spaceOnly: false });
    }
    if (baseIndent === null) {
        return chompKeep ? '\n'.repeat(rawBlockLines.length) : '';
    }
    const effectiveIndent = baseIndent;
    /** @type {string[]} */
    const blockLines = rawBlockLines.map((entry) => {
        if (entry.spaceOnly && entry.raw.length <= effectiveIndent) {
            return '';
        }
        return entry.raw.slice(effectiveIndent);
    });
    let trailingBlanks = 0;
    while (blockLines.length > 0 && blockLines[blockLines.length - 1] === '') {
        blockLines.pop();
        trailingBlanks += 1;
    }
    if (blockLines.length === 0) {
        return chompKeep ? '\n'.repeat(trailingBlanks) : '';
    }
    let joined;
    if (folded) {
        const parts = [];
        let blankRun = 0;
        let prevMoreIndented = false;
        for (let k = 0; k < blockLines.length; k += 1) {
            const cur = blockLines[k];
            if (cur === '') {
                blankRun += 1;
            } else {
                const curMoreIndented = /^[ \t]/.test(cur);
                if (parts.length === 0) {
                    if (blankRun > 0) {
                        parts.push('\n'.repeat(blankRun));
                    }
                } else if (prevMoreIndented || curMoreIndented) {
                    parts.push('\n'.repeat(blankRun + 1));
                } else if (blankRun > 0) {
                    parts.push('\n'.repeat(blankRun));
                } else {
                    parts.push(' ');
                }
                blankRun = 0;
                prevMoreIndented = curMoreIndented;
                parts.push(cur);
            }
        }
        joined = parts.join('');
    } else {
        joined = blockLines.join('\n');
    }
    if (chompStrip) {
        return joined;
    }
    if (chompKeep) {
        return `${joined}\n${'\n'.repeat(trailingBlanks)}`;
    }
    return `${joined}\n`;
}

/**
 * Pure-JS fallback frontmatter parser used when PyYAML is unavailable (e.g. bare Windows).
 * @param {string} raw
 * @returns {{ name: string, description: string, frontmatter: string } | null}
 */
export function parseSkillFrontmatterJs(raw) {
    const frontmatter = extractFrontmatterText(raw);
    if (frontmatter === null) {
        return null;
    }
    const lines = (frontmatter.endsWith('\n') ? frontmatter.slice(0, -1) : frontmatter).split('\n');

    /**
     * Read a single-line or multiline YAML scalar for a top-level key.
     * @param {string} key
     * @returns {string | null}
     */
    const readScalar = (key) => {
        const prefixRe = new RegExp(`^${key}:(?:[ \\t]*(.*))?$`);
        for (let i = 0; i < lines.length; i += 1) {
            const match = lines[i].match(prefixRe);
            if (!match) {
                continue;
            }
            const rest = trimYamlHorizontal(match[1] || '');
            const headerNoComment = trimYamlHorizontalEnd(rest.replace(/[ \t]+#.*$/, ''));
            if (/^[>|](?:[+-]?\d*|\d*[+-]?)$/.test(headerNoComment)) {
                return parseYamlBlockScalar(lines, i, headerNoComment);
            }

            let val = rest;
            let quotedDouble = val.startsWith('"');
            let quotedSingle = val.startsWith("'");
            if (!quotedDouble && !quotedSingle) {
                val = trimYamlHorizontalEnd(val.replace(/(?:^|[ \t]+)#.*$/, ''));
            }
            const isClosed = () => (quotedDouble && extractClosedQuotedScalar(val, '"') !== null)
                || (quotedSingle && extractClosedQuotedScalar(val, "'") !== null);
            if (!isClosed()) {
                let blankRun = 0;
                for (let j = i + 1; j < lines.length; j += 1) {
                    const line = lines[j];
                    if (/^[ \t]*$/.test(line)) {
                        blankRun += 1;
                        continue;
                    }
                    if (!quotedDouble && !quotedSingle && val === '' && /^[ \t]*#/.test(line)) {
                        blankRun = 0;
                        continue;
                    }
                    if (!/^[ \t]+/.test(line)) {
                        break;
                    }
                    const trimmed = trimYamlHorizontal(line);
                    if (!quotedDouble && !quotedSingle && trimmed.startsWith('#')) {
                        break;
                    }
                    if (val === '') {
                        const nextHeader = trimYamlHorizontalEnd(trimmed.replace(/[ \t]+#.*$/, ''));
                        if (/^[>|](?:[+-]?\d*|\d*[+-]?)$/.test(nextHeader)) {
                            return parseYamlBlockScalar(lines, j, nextHeader);
                        }
                        val = trimmed;
                        quotedDouble = val.startsWith('"');
                        quotedSingle = val.startsWith("'");
                        if (!quotedDouble && !quotedSingle) {
                            val = trimYamlHorizontalEnd(val.replace(/(?:^|[ \t]+)#.*$/, ''));
                        }
                    } else if (quotedDouble && endsWithEscapedNewline(val)) {
                        val = `${val.slice(0, -1)}${blankRun > 0 ? '\n'.repeat(blankRun) : ''}${trimmed}`;
                    } else if (quotedDouble || quotedSingle) {
                        val = `${val}${blankRun > 0 ? '\n'.repeat(blankRun) : ' '}${trimmed}`;
                    } else {
                        const plainPart = trimYamlHorizontalEnd(trimmed.replace(/[ \t]+#.*$/, ''));
                        const hadComment = plainPart.length !== trimmed.length;
                        if (plainPart) {
                            val = `${val}${blankRun > 0 ? '\n'.repeat(blankRun) : ' '}${plainPart}`;
                        }
                        if (hadComment) {
                            break;
                        }
                    }
                    blankRun = 0;
                    if (isClosed()) {
                        break;
                    }
                }
            }
            if (quotedDouble) {
                const inner = extractClosedQuotedScalar(val, '"');
                if (inner === null) {
                    return null;
                }
                return decodeYamlDoubleQuoted(inner);
            }
            if (quotedSingle) {
                const inner = extractClosedQuotedScalar(val, "'");
                if (inner === null) {
                    return null;
                }
                return inner.replace(/''/g, "'");
            }
            if (val === '' || /^(?:~|null|Null|NULL)$/.test(val)) {
                return null;
            }
            return val;
        }
        return null;
    };

    const name = readScalar('name');
    const description = readScalar('description');
    if (name === null || description === null) {
        return null;
    }

    return {
        name,
        description,
        frontmatter,
    };
}

/**
 * Parse top-level YAML frontmatter scalars from a SKILL.md document, using
 * PyYAML when available and falling back to the zero-dep JS parser otherwise.
 * @param {string} raw
 * @returns {{ name: string, description: string, frontmatter: string } | null}
 */
export function parseSkillFrontmatter(raw) {
    const frontmatter = extractFrontmatterText(raw);
    if (frontmatter === null) {
        return null;
    }
    if (HAS_PYYAML) {
        const entry = parseFrontmattersWithPyYaml([frontmatter])[0];
        return entry ? { ...entry, frontmatter } : null;
    }
    return parseSkillFrontmatterJs(raw);
}

/**
 * Validate a portable-skills directory tree against size, frontmatter, symlink,
 * and host-neutrality budgets. Throws AssertionError on any violation.
 * @param {string} portableDir
 * @param {string | null} codexDir
 * @returns {{ skillCount: number, fileCount: number, totalBytes: number }}
 */
export function assertPortableSkillsBudget(portableDir, codexDir) {
    /** @type {string[]} */
    const allFiles = [];
    /** @type {string[]} */
    const skillFiles = [];

    const walk = (dir) => {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            const abs = path.join(dir, entry.name);
            const st = fs.lstatSync(abs);
            const rel = path.relative(portableDir, abs).split(path.sep).join('/');
            assert.equal(st.isSymbolicLink(), false, `portable-skills must not contain symlinks: ${rel}`);
            if (st.isDirectory()) {
                walk(abs);
            } else if (st.isFile()) {
                allFiles.push(rel);
                if (entry.name === 'SKILL.md') {
                    skillFiles.push(rel);
                }
            }
        }
    };
    walk(portableDir);
    allFiles.sort();
    skillFiles.sort();

    if (codexDir !== null) {
        /** @type {string[]} */
        const codexSkills = [];
        const walkCodex = (dir) => {
            for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
                const abs = path.join(dir, entry.name);
                const st = fs.lstatSync(abs);
                if (st.isDirectory()) {
                    walkCodex(abs);
                } else if (st.isFile() && entry.name === 'SKILL.md') {
                    codexSkills.push(path.relative(codexDir, abs).split(path.sep).join('/'));
                }
            }
        };
        walkCodex(codexDir);
        codexSkills.sort();
        assert.ok(skillFiles.length >= 50, `expected at least 50 portable skills, got ${skillFiles.length}`);
        assert.deepEqual(skillFiles, codexSkills, 'portable-skills/ must match codex-skills/ SKILL.md coverage 1:1');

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
    }

    let totalBytes = 0;
    /** @type {Array<{ rel: string, raw: string, frontmatter: string }>} */
    const skillDocs = [];
    for (const rel of allFiles) {
        const abs = path.join(portableDir, ...rel.split('/'));
        assert.equal(
            rel.endsWith('/agents/openai.yaml') || rel === 'agents/openai.yaml',
            false,
            `portable-skills/${rel} must not include Codex-only agents/openai.yaml`,
        );

        const rawBuf = fs.readFileSync(abs);
        totalBytes += rawBuf.length;
        assert.ok(
            rawBuf.length <= MAX_SINGLE_PORTABLE_FILE_BYTES,
            `portable-skills/${rel} is ${rawBuf.length} bytes (max ${MAX_SINGLE_PORTABLE_FILE_BYTES})`,
        );

        const raw = rawBuf.toString('utf8');
        assert.equal(
            raw.includes('codex-skills/'),
            false,
            `portable-skills/${rel} must not leak codex-skills/ paths`,
        );
        assert.equal(
            HOST_ROOT_VAR_RE.test(stripPortableRootFallbacks(raw)),
            false,
            `portable-skills/${rel} must not contain a direct $CLAUDE_PLUGIN_ROOT or $CODEX_PLUGIN_ROOT dependency without OCTO_ROOT fallback`,
        );
        assert.equal(
            raw.includes('hooks/claude-hooks.json'),
            false,
            `portable-skills/${rel} must not depend on hooks/claude-hooks.json`,
        );

        if (rel.endsWith('/SKILL.md') || rel === 'SKILL.md') {
            const frontmatter = extractFrontmatterText(raw);
            assert.notEqual(frontmatter, null, `portable-skills/${rel} must start with valid YAML frontmatter`);
            skillDocs.push({ rel, raw, frontmatter: /** @type {string} */ (frontmatter) });
        }
    }

    const pyBatch = HAS_PYYAML
        ? parseFrontmattersWithPyYaml(skillDocs.map((d) => d.frontmatter))
        : null;
    for (let idx = 0; idx < skillDocs.length; idx += 1) {
        const { rel, raw, frontmatter } = skillDocs[idx];
        const parsed = pyBatch !== null
            ? (pyBatch[idx] ? { ...pyBatch[idx], frontmatter } : null)
            : parseSkillFrontmatterJs(raw);
        assert.ok(parsed, `portable-skills/${rel} must start with valid YAML frontmatter`);
        const nameLen = codePointLength(parsed.name);
        const descLen = codePointLength(parsed.description);
        assert.ok(
            nameLen > 0 && nameLen <= MAX_SKILL_NAME_CHARS,
            `portable-skills/${rel} frontmatter name length invalid: ${nameLen}`,
        );
        assert.match(parsed.name, /^[a-zA-Z0-9_-]+$/, `portable-skills/${rel} name must stay Agent-Skills portable`);
        assert.ok(
            descLen > 0 && descLen <= MAX_SKILL_DESCRIPTION_CHARS,
            `portable-skills/${rel} description length ${descLen} exceeds limit (1..${MAX_SKILL_DESCRIPTION_CHARS})`,
        );
        assert.match(
            parsed.frontmatter,
            /^disable-model-invocation:\s*true$/m,
            `portable-skills/${rel} frontmatter must keep disable-model-invocation: true for explicit-only activation`,
        );
        assert.equal(
            parsed.frontmatter.includes('allow_implicit_invocation'),
            false,
            `portable-skills/${rel} frontmatter must not leak Codex-only allow_implicit_invocation`,
        );
    }

    assert.ok(
        totalBytes <= MAX_TOTAL_PORTABLE_SKILLS_BYTES,
        `portable-skills/ total size is ${totalBytes} bytes (max ${MAX_TOTAL_PORTABLE_SKILLS_BYTES})`,
    );

    return { skillCount: skillFiles.length, fileCount: allFiles.length, totalBytes };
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

test('portable-skills/ stays within size budgets, matches codex-skills/ coverage, and rejects folded-YAML, bare env var, and blocks/ budget violations', () => {
    const portableDir = path.join(ROOT, 'portable-skills');
    const codexDir = path.join(ROOT, 'codex-skills');
    const summary = assertPortableSkillsBudget(portableDir, codexDir);
    assert.ok(summary.fileCount > summary.skillCount, 'portable-skills/ budget must include blocks/ and supporting files');

    // Negative checks prove the budget validator actually fails on each violation class.
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-portable-budget-neg-'));
    try {
        // 1. Folded multiline YAML description exceeding 1,024 chars is rejected.
        const foldedDir = path.join(scratch, 'folded');
        fs.mkdirSync(path.join(foldedDir, 'demo-skill'), { recursive: true });
        const longDesc = `${'a'.repeat(520)}\n  ${'b'.repeat(510)}`;
        fs.writeFileSync(
            path.join(foldedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >-\n  ${longDesc}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(foldedDir, null), /description length 1031 exceeds limit/);

        // 2. Direct bare $CLAUDE_PLUGIN_ROOT dependency without OCTO_ROOT fallback is rejected.
        const bareEnvDir = path.join(scratch, 'bare-env');
        fs.mkdirSync(path.join(bareEnvDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(bareEnvDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "$CLAUDE_PLUGIN_ROOT/scripts/x.sh"\n',
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(bareEnvDir, null), /direct \$CLAUDE_PLUGIN_ROOT/);

        // 3. Oversized supporting file under blocks/ trips per-file and total byte budgets.
        const blocksDir = path.join(scratch, 'oversized-block');
        fs.mkdirSync(path.join(blocksDir, 'blocks'), { recursive: true });
        fs.writeFileSync(path.join(blocksDir, 'blocks', 'huge.md'), 'x'.repeat(MAX_SINGLE_PORTABLE_FILE_BYTES + 1), 'utf8');
        assert.throws(() => assertPortableSkillsBudget(blocksDir, null), /bytes \(max 65536\)/);

        // 4. Escaped double-quoted YAML description of 1024 decoded chars passes; 1025 decoded chars fails.
        const escapedOkDir = path.join(scratch, 'escaped-ok');
        fs.mkdirSync(path.join(escapedOkDir, 'demo-skill'), { recursive: true });
        const exact1024Escaped = `${'a'.repeat(1021)}\\"\\\\b`; // decodes to 1021 + '"' + '\' + 'b' = 1024 chars
        fs.writeFileSync(
            path.join(escapedOkDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${exact1024Escaped}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(escapedOkDir, null));

        const escapedTooLongDir = path.join(scratch, 'escaped-too-long');
        fs.mkdirSync(path.join(escapedTooLongDir, 'demo-skill'), { recursive: true });
        const over1024Escaped = `${'a'.repeat(1022)}\\"\\\\b`; // decodes to 1025 chars
        fs.writeFileSync(
            path.join(escapedTooLongDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${over1024Escaped}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(escapedTooLongDir, null), /description length 1025 exceeds limit/);

        // 5. Clip/keep block scalars (`>`, `>+`, `|`, `|+`) count trailing newline (1024 chars + \n = 1025).
        for (const [idx, indicator] of ['>', '>+', '|', '|+'].entries()) {
            const blockDir = path.join(scratch, `block-${idx}`);
            fs.mkdirSync(path.join(blockDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(blockDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: ${indicator}\n  ${'a'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(
                () => assertPortableSkillsBudget(blockDir, null),
                /description length 1025 exceeds limit/,
                `block indicator ${indicator} must include its trailing newline in length check`,
            );
        }

        // 6. Multiline double-quoted scalar containing a blank line is measured in full (1106 chars).
        const quotedBlankDir = path.join(scratch, 'quoted-blank');
        fs.mkdirSync(path.join(quotedBlankDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(quotedBlankDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "prefix\n\n  ${'b'.repeat(1099)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(quotedBlankDir, null), /description length 1106 exceeds limit/);

        // 7. Unrelated fallback expressions like ${OTHER:-$CLAUDE_PLUGIN_ROOT} are rejected for both Claude and Codex vars.
        for (const [idx, expr] of [
            '${OTHER:-$CLAUDE_PLUGIN_ROOT}',
            '${OTHER:-${CLAUDE_PLUGIN_ROOT}}',
            '${OTHER:-$CODEX_PLUGIN_ROOT}',
            '${OTHER:-${CODEX_PLUGIN_ROOT}}',
        ].entries()) {
            const otherFallbackDir = path.join(scratch, `other-fallback-${idx}`);
            fs.mkdirSync(path.join(otherFallbackDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(otherFallbackDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "${expr}/scripts/x.sh"\n`,
                'utf8',
            );
            assert.throws(
                () => assertPortableSkillsBudget(otherFallbackDir, null),
                /direct \$CLAUDE_PLUGIN_ROOT/,
                `unrelated fallback ${expr} must be rejected`,
            );
        }

        // 8. Folded block scalar with blank line before a more-indented line preserves both newlines (1025 chars).
        const moreIndentedDir = path.join(scratch, 'folded-more-indented');
        fs.mkdirSync(path.join(moreIndentedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(moreIndentedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >\n  ${'a'.repeat(1019)}\n\n    b\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(moreIndentedDir, null), /description length 1025 exceeds limit/);

        // 9. Unclosed quoted scalar fails closed instead of measuring only the opening fragment.
        const unclosedQuotedDir = path.join(scratch, 'unclosed-quoted');
        fs.mkdirSync(path.join(unclosedQuotedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(unclosedQuotedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "Short\n\n  ${'x'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(unclosedQuotedDir, null), /valid YAML frontmatter/);

        // 10. Unicode supplementary characters count by code point (1023 ASCII + emoji = 1024 passes; 1024 + emoji = 1025 fails).
        const emojiOkDir = path.join(scratch, 'emoji-ok');
        fs.mkdirSync(path.join(emojiOkDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emojiOkDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${'a'.repeat(1023)}😀"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(emojiOkDir, null));

        const emojiOverDir = path.join(scratch, 'emoji-over');
        fs.mkdirSync(path.join(emojiOverDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emojiOverDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${'a'.repeat(1024)}😀"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(emojiOverDir, null), /description length 1025 exceeds limit/);

        // 11. Space-only line wider than block indentation counts as more-indented content (1025 chars).
        const widerSpacesDir = path.join(scratch, 'folded-wider-spaces');
        fs.mkdirSync(path.join(widerSpacesDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(widerSpacesDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >\n  ${'a'.repeat(1019)}\n    \n  b\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(widerSpacesDir, null), /description length 1025 exceeds limit/);

        // 12. Valid quoted descriptions with trailing YAML comments pass for both double and single quotes.
        for (const [idx, descLine] of [
            'description: "Short" # note',
            "description: 'Short' # note",
            'description: "Short \\"q\\"" # note',
            "description: 'Short ''q''' # note",
        ].entries()) {
            const commentDir = path.join(scratch, `quoted-comment-${idx}`);
            fs.mkdirSync(path.join(commentDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(commentDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\n${descLine}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.doesNotThrow(() => assertPortableSkillsBudget(commentDir, null), `${descLine} should pass`);
        }

        // 13. Empty space-only block description (`>` followed only by spaces) decodes to empty and fails.
        const emptyBlockDir = path.join(scratch, 'empty-space-block');
        fs.mkdirSync(path.join(emptyBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emptyBlockDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: >\n    \ndisable-model-invocation: true\n---\n\nBody.\n',
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(emptyBlockDir, null), /description length 0 exceeds limit/);

        // 14. Leading comments (both indented and column-1) before a multiline scalar do not mask or truncate it.
        const leadingCommentDir = path.join(scratch, 'leading-comment-plain');
        fs.mkdirSync(path.join(leadingCommentDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(leadingCommentDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: # first\n  # second\n  ${'a'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(leadingCommentDir, null), /description length 1025 exceeds limit/);

        const col1CommentDir = path.join(scratch, 'col1-comment-valid');
        fs.mkdirSync(path.join(col1CommentDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(col1CommentDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: # first\n# second\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n',
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(col1CommentDir, null));

        // 15. Indented block header (`|-`) after leading comments is decoded and rejected when over 1,024 chars.
        const commentBlockRaw = `---\nname: demo-skill\ndescription: # first\n# second\n  |-\n    #${'x'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`;
        const commentBlockDir = path.join(scratch, 'comment-then-block');
        fs.mkdirSync(path.join(commentBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(path.join(commentBlockDir, 'demo-skill', 'SKILL.md'), commentBlockRaw, 'utf8');
        assert.throws(() => assertPortableSkillsBudget(commentBlockDir, null), /description length 1025 exceeds limit/);
        assert.equal(parseSkillFrontmatterJs(commentBlockRaw)?.description.length, 1025);

        // 16. Leading non-breaking space (U+00A0) before `#` is scalar content, not a YAML comment.
        const nbspRaw = '---\nname: demo-skill\ndescription: # first\n  \u00a0#topic\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n';
        const nbspDir = path.join(scratch, 'nbsp-plain');
        fs.mkdirSync(path.join(nbspDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(path.join(nbspDir, 'demo-skill', 'SKILL.md'), nbspRaw, 'utf8');
        assert.doesNotThrow(() => assertPortableSkillsBudget(nbspDir, null));
        assert.equal(parseSkillFrontmatterJs(nbspRaw)?.description, '\u00a0#topic hello');

        // 17. Final `description: |` right before closing `---` retains its trailing newline (1024 + \n = 1025).
        const finalBlockDir = path.join(scratch, 'final-block-field');
        fs.mkdirSync(path.join(finalBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(finalBlockDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndisable-model-invocation: true\ndescription: |\n  ${'x'.repeat(1024)}\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(finalBlockDir, null), /description length 1025 exceeds limit/);

        // 18. Explicit YAML null fails closed in both PyYAML and JS fallback while quoted "null" stays a string;
        // PyYAML batch failures throw instead of falling back.
        for (const nullVal of ['null', 'Null', 'NULL', '~', '']) {
            const nullDoc = `---\nname: demo-skill\ndescription: ${nullVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(nullDoc), null, `unquoted ${JSON.stringify(nullVal)} must fail closed`);
            assert.equal(parseSkillFrontmatterJs(nullDoc), null, `JS fallback unquoted ${JSON.stringify(nullVal)} must fail closed`);
        }
        for (const quotedNull of ['"null"', "'null'", '"~"']) {
            const quotedDoc = `---\nname: demo-skill\ndescription: ${quotedNull}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            const expected = quotedNull.slice(1, -1);
            assert.equal(parseSkillFrontmatter(quotedDoc)?.description, expected, `quoted ${quotedNull} must stay a string`);
            assert.equal(parseSkillFrontmatterJs(quotedDoc)?.description, expected, `JS fallback quoted ${quotedNull} must stay a string`);
        }
        assert.throws(
            () => parseFrontmattersWithPyYaml(['name: demo\ndescription: ok\n'], {
                spawnFn: () => ({ status: 1, stdout: '', stderr: 'boom' }),
            }),
            /PyYAML batch parser exited 1/,
        );
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
