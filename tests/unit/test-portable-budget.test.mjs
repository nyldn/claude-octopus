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
const HOST_ROOT_VAR_RE = /(?:\$\{#?(?:CLAUDE|CODEX)_PLUGIN_ROOT(?![A-Za-z0-9_])|\$(?:CLAUDE|CODEX)_PLUGIN_ROOT\b)/;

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
 * Decode standard YAML double-quoted scalar escape sequences, returning null
 * on unknown escapes or out-of-range Unicode code points.
 * @param {string} raw
 * @returns {string | null}
 */
function decodeYamlDoubleQuoted(raw) {
    let out = '';
    for (let i = 0; i < raw.length; i += 1) {
        const ch = raw[i];
        if (ch !== '\\') {
            out += ch;
            continue;
        }
        if (i + 1 >= raw.length) {
            return null;
        }
        const esc = raw[i + 1];
        i += 1;
        switch (esc) {
            case '\\': out += '\\'; break;
            case '"': out += '"'; break;
            case '/': out += '/'; break;
            case '0': out += '\0'; break;
            case 'a': out += '\x07'; break;
            case 'b': out += '\b'; break;
            case 't':
            case '\t': out += '\t'; break;
            case 'n': out += '\n'; break;
            case 'v': out += '\v'; break;
            case 'f': out += '\f'; break;
            case 'r': out += '\r'; break;
            case 'e': out += '\x1b'; break;
            case ' ': out += ' '; break;
            case 'N': out += '\u0085'; break;
            case '_': out += '\u00a0'; break;
            case 'L': out += '\u2028'; break;
            case 'P': out += '\u2029'; break;
            case 'x':
            case 'u':
            case 'U': {
                const width = esc === 'x' ? 2 : esc === 'u' ? 4 : 8;
                const hex = raw.slice(i + 1, i + 1 + width);
                if (hex.length !== width || !/^[0-9a-fA-F]+$/.test(hex)) {
                    return null;
                }
                const cp = Number.parseInt(hex, 16);
                if (cp > 0x10ffff) {
                    return null;
                }
                out += String.fromCodePoint(cp);
                i += width;
                break;
            }
            default:
                return null;
        }
    }
    return out;
}

// Exact implicit-tag regexes from PyYAML 6.0.3 yaml.resolver.Resolver so the
// strict single-line JS fallback classifies plain scalars identically to yaml.safe_load.
const PYYAML_NULL_RE = /^(?:~|null|Null|NULL|)$/;
const PYYAML_BOOL_RE = /^(?:yes|Yes|YES|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF)$/;
const PYYAML_INT_RE = /^(?:[-+]?0b[0-1_]+|[-+]?0[0-7_]+|[-+]?(?:0|[1-9][0-9_]*)|[-+]?0x[0-9a-fA-F_]+|[-+]?[1-9][0-9_]*(?::[0-5]?[0-9])+)$/;
const PYYAML_FLOAT_RE = /^(?:[-+]?(?:[0-9][0-9_]*)\.[0-9_]*(?:[eE][-+][0-9]+)?|\.[0-9][0-9_]*(?:[eE][-+][0-9]+)?|[-+]?[0-9][0-9_]*(?::[0-5]?[0-9])+\.[0-9_]*|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN))$/;
const PYYAML_TIMESTAMP_RE = /^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}(?:[Tt]|[ \t]+)[0-9]{1,2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]*)?(?:[ \t]*(?:Z|[-+][0-9]{1,2}(?::[0-9]{2})?))?)$/;
const PYYAML_SPECIAL_RE = /^(?:<<|=)$/;

/**
 * Return true if an unquoted single-line YAML plain scalar resolves to a non-string
 * type under PyYAML 6.0.3 (null, bool, int, float, timestamp, merge/value) or uses
 * syntax invalid in a single-line plain value.
 * @param {string} val
 * @returns {boolean}
 */
function isYamlPlainNonString(val) {
    return PYYAML_NULL_RE.test(val)
        || PYYAML_BOOL_RE.test(val)
        || PYYAML_INT_RE.test(val)
        || PYYAML_FLOAT_RE.test(val)
        || PYYAML_TIMESTAMP_RE.test(val)
        || PYYAML_SPECIAL_RE.test(val)
        || /^[\[\]{},&*!|>'"%@`]/.test(val)
        || /^[-?:](?:[ \t\r\n]|$)/.test(val)
        || /:(?:[ \t\r\n]|$)/.test(val)
        || /\t/.test(val);
}

/**
 * Extract the inner text of a single-line closed YAML double- or single-quoted scalar,
 * allowing an optional trailing `# comment` separated by ASCII spaces.
 * Returns null if unclosed or followed by invalid trailing text or tabs.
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
                if (tail === '' || /^[ ]*$/.test(tail) || /^[ ]+#.*$/.test(tail)) {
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
            if (tail === '' || /^[ ]*$/.test(tail) || /^[ ]+#.*$/.test(tail)) {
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
 * Trim ASCII spaces only, preserving Unicode characters such as U+00A0 non-breaking space.
 * @param {string} str
 * @returns {string}
 */
function trimYamlSpaces(str) {
    return str.replace(/^[ ]+|[ ]+$/g, '');
}

/**
 * Trim trailing ASCII spaces only.
 * @param {string} str
 * @returns {string}
 */
function trimYamlSpacesEnd(str) {
    return str.replace(/[ ]+$/, '');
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
    '    dmi = data.get("disable-model-invocation")',
    '    dmi_ok = False',
    '    if dmi is True:',
    '        node = yaml.compose(raw, Loader=yaml.SafeLoader)',
    '        if isinstance(node, yaml.MappingNode):',
    '            for k_node, v_node in node.value:',
    '                if isinstance(k_node, yaml.ScalarNode) and k_node.value == "disable-model-invocation":',
    '                    dmi_ok = isinstance(v_node, yaml.ScalarNode) and v_node.style is None and v_node.value in ("true", "True", "TRUE")',
    '    if not isinstance(name, str) or not isinstance(desc, str):',
    '        out.append(None)',
    '        continue',
    '    out.append({"name": name, "description": desc, "disableModelInvocation": dmi_ok})',
    'json.dump(out, sys.stdout)',
].join('\n');

/**
 * Parse a batch of YAML frontmatter strings via PyYAML in one Python invocation.
 * Throws if PyYAML execution fails after HAS_PYYAML was confirmed.
 * @param {string[]} frontmatters
 * @param {{ spawnFn?: typeof spawnSync }} [opts]
 * @returns {Array<{ name: string, description: string, disableModelInvocation: boolean } | null>}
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
 * Strict fail-closed fallback parser used only when PyYAML is unavailable.
 * Accepts the canonical single-line frontmatter emitted by build-codex-skills.sh
 * (`name`, `description`, `disable-model-invocation`, blank lines, and `#` comments)
 * and returns null on any non-canonical or multiline YAML construct (blocks,
 * multiline quotes, anchors, tags, flow collections, unknown keys, or duplicate keys)
 * so bare hosts cannot bypass budget checks with unsupported YAML syntax.
 * @param {string} raw
 * @returns {{ name: string, description: string, disableModelInvocation: boolean, frontmatter: string } | null}
 */
// Exact printable character set allowed by PyYAML 6.0.3 yaml.reader.Reader.NON_PRINTABLE,
// further excluding raw CR, NEL (U+0085), LS (U+2028), and PS (U+2029) line breaks.
const ALLOWED_RAW_YAML_RE = /^[\t\n\x20-\x7e\u00a0-\u2027\u202a-\ud7ff\ue000-\ufffd\u{10000}-\u{10ffff}]*$/u;

export function parseSkillFrontmatterJs(raw) {
    const frontmatter = extractFrontmatterText(raw);
    if (frontmatter === null) {
        return null;
    }
    if (!ALLOWED_RAW_YAML_RE.test(frontmatter)) {
        return null;
    }
    const lines = (frontmatter.endsWith('\n') ? frontmatter.slice(0, -1) : frontmatter).split('\n');
    /** @type {Map<string, { value: string, kind: 'plain' | 'quoted' }>} */
    const entries = new Map();

    for (const rawLine of lines) {
        if (/^[ ]*$/.test(rawLine) || /^[ ]*#/.test(rawLine)) {
            continue;
        }
        const keyMatch = rawLine.match(/^(name|description|disable-model-invocation):(?:[ ]+(.*)|[ ]*)$/);
        if (!keyMatch) {
            return null;
        }
        const key = keyMatch[1];
        if (entries.has(key)) {
            return null;
        }
        const rawVal = trimYamlSpaces(keyMatch[2] ?? '');
        if (rawVal === '' || rawVal.startsWith('#')) {
            return null;
        }
        if (rawVal.startsWith('"')) {
            const inner = extractClosedQuotedScalar(rawVal, '"');
            if (inner === null) {
                return null;
            }
            const decoded = decodeYamlDoubleQuoted(inner);
            if (decoded === null) {
                return null;
            }
            entries.set(key, { value: decoded, kind: 'quoted' });
            continue;
        }
        if (rawVal.startsWith("'")) {
            const inner = extractClosedQuotedScalar(rawVal, "'");
            if (inner === null) {
                return null;
            }
            entries.set(key, { value: inner.replace(/''/g, "'"), kind: 'quoted' });
            continue;
        }
        const plainVal = trimYamlSpacesEnd(rawVal.replace(/[ ]+#.*$/, ''));
        if (plainVal === '' || /\t/.test(plainVal)) {
            return null;
        }
        if (key === 'disable-model-invocation') {
            if (!PYYAML_BOOL_RE.test(plainVal)) {
                return null;
            }
            entries.set(key, { value: plainVal, kind: 'plain' });
            continue;
        }
        if (isYamlPlainNonString(plainVal)) {
            return null;
        }
        entries.set(key, { value: plainVal, kind: 'plain' });
    }

    const nameRaw = entries.get('name') ?? null;
    const descRaw = entries.get('description') ?? null;
    if (nameRaw === null || descRaw === null) {
        return null;
    }
    const dmiRaw = entries.get('disable-model-invocation') ?? null;
    const disableModelInvocation = dmiRaw !== null
        && dmiRaw.kind === 'plain'
        && /^(?:true|True|TRUE)$/.test(dmiRaw.value);

    return {
        name: nameRaw.value,
        description: descRaw.value,
        disableModelInvocation,
        frontmatter,
    };
}

/**
 * Parse top-level YAML frontmatter scalars from a SKILL.md document, using
 * PyYAML when available and falling back to the strict canonical JS parser otherwise.
 * @param {string} raw
 * @returns {{ name: string, description: string, disableModelInvocation: boolean, frontmatter: string } | null}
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
        assert.equal(
            parsed.disableModelInvocation,
            true,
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

test('portable-skills/ stays within size budgets, matches codex-skills/ coverage, and enforces canonical frontmatter and host-neutrality checks', () => {
    const portableDir = path.join(ROOT, 'portable-skills');
    const codexDir = path.join(ROOT, 'codex-skills');
    const summary = assertPortableSkillsBudget(portableDir, codexDir);
    assert.ok(summary.fileCount > summary.skillCount, 'portable-skills/ budget must include blocks/ and supporting files');

    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-portable-budget-neg-'));
    try {
        // 1. Direct bare, unrelated-fallback, and colon-free host root expansions are rejected.
        for (const [idx, expr] of [
            '$CLAUDE_PLUGIN_ROOT',
            '${OTHER:-$CLAUDE_PLUGIN_ROOT}',
            '${OTHER:-${CLAUDE_PLUGIN_ROOT}}',
            '${OTHER:-$CODEX_PLUGIN_ROOT}',
            '${OTHER:-${CODEX_PLUGIN_ROOT}}',
            '${CLAUDE_PLUGIN_ROOT-}',
            '${CODEX_PLUGIN_ROOT-}',
        ].entries()) {
            const hostVarDir = path.join(scratch, `host-var-${idx}`);
            fs.mkdirSync(path.join(hostVarDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(hostVarDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "${expr}/scripts/x.sh"\n`,
                'utf8',
            );
            assert.throws(
                () => assertPortableSkillsBudget(hostVarDir, null),
                /direct \$CLAUDE_PLUGIN_ROOT/,
                `host root expression ${expr} must be rejected`,
            );
        }

        // 2. Oversized supporting file under blocks/ trips per-file byte budget.
        const blocksDir = path.join(scratch, 'oversized-block');
        fs.mkdirSync(path.join(blocksDir, 'blocks'), { recursive: true });
        fs.writeFileSync(path.join(blocksDir, 'blocks', 'huge.md'), 'x'.repeat(MAX_SINGLE_PORTABLE_FILE_BYTES + 1), 'utf8');
        assert.throws(() => assertPortableSkillsBudget(blocksDir, null), /bytes \(max 65536\)/);

        // 3. Escaped double-quoted YAML description of 1024 decoded chars passes; 1025 decoded chars fails.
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

        // 4. Unicode supplementary characters count by code point (1023 + emoji = 1024 passes; 1024 + emoji = 1025 fails).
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

        // 5. Valid single-line quoted descriptions with trailing YAML comments pass.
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

        // 6. Empty quoted description and unclosed quoted scalar are rejected.
        const emptyQuotedDir = path.join(scratch, 'empty-quoted');
        fs.mkdirSync(path.join(emptyQuotedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emptyQuotedDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: ""\ndisable-model-invocation: true\n---\n\nBody.\n',
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(emptyQuotedDir, null), /description length 0 exceeds limit/);

        const unclosedQuotedDir = path.join(scratch, 'unclosed-quoted');
        fs.mkdirSync(path.join(unclosedQuotedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(unclosedQuotedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "Short\n\n  ${'x'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(unclosedQuotedDir, null), /valid YAML frontmatter/);

        // 7. Non-`true` single-line disable-model-invocation values are rejected.
        for (const [idx, dmiVal] of ['"true"', 'on', 'yes', 'false'].entries()) {
            const badDmiDir = path.join(scratch, `bad-dmi-${idx}`);
            fs.mkdirSync(path.join(badDmiDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(badDmiDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: ${dmiVal}\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(badDmiDir, null), /disable-model-invocation: true/);
        }

        // 8. Strict canonical JS fallback: single-line scalar classification, escapes, and missing keys.
        for (const nonStrVal of [
            'null', 'Null', 'NULL', '~', '', 'false', 'true', 'yes', 'on',
            '123', '0b101', '077', '0x1f', '1:20', '2026-12-13', '=', '<<',
            'short: invalid', 'short:', '- item', '? key', 'foo\tbar', 'a\t#b',
        ]) {
            const badDoc = `---\nname: demo-skill\ndescription: ${nonStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatterJs(badDoc), null, `JS fallback unquoted ${JSON.stringify(nonStrVal)} must fail closed`);
        }
        for (const plainStrVal of ['y', 'Y', 'n', 'N', '0o7', '08', '1e5', '0:20', '2026-1-2', 'https://example.com', 'a:b', '\u00a0#topic']) {
            const strDoc = `---\nname: demo-skill\ndescription: ${plainStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatterJs(strDoc)?.description, plainStrVal, `JS fallback plain string ${plainStrVal} must stay a string`);
        }
        for (const quotedStr of ['"null"', "'null'", '"~"', '"false"', "'false'", '"123"', '"short: valid"']) {
            const quotedDoc = `---\nname: demo-skill\ndescription: ${quotedStr}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatterJs(quotedDoc)?.description, quotedStr.slice(1, -1), `JS fallback quoted ${quotedStr} must stay a string`);
        }
        for (const missingDoc of [
            '---\ndescription: "No name"\ndisable-model-invocation: true\n---\n\nBody.\n',
            '---\nname: demo-skill\ndisable-model-invocation: true\n---\n\nBody.\n',
        ]) {
            assert.equal(parseSkillFrontmatterJs(missingDoc), null);
        }
        for (const badEsc of [
            '"\\q" # note',
            '"\\u12"',
            '"\\U00110000"',
            '"Short"\t# note',
            '"a\x00b"',
            '"a\x7fb"',
            '"a\u0080b"',
            '"a\u009fb"',
            '"a\ud800b"',
            '"a\udfffb"',
            '"a\ufffeb"',
            '"a\uffffb"',
        ]) {
            const badEscDoc = `---\nname: demo-skill\ndescription: ${badEsc}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatterJs(badEscDoc), null, `JS fallback invalid quoted scalar ${JSON.stringify(badEsc)} must fail closed`);
        }
        // Non-printable raw chars fail closed even inside comments, and padded keys before `:` fail closed.
        for (const [label, badRawDoc] of [
            ['comment-c1-control', '---\n# \u0080\nname: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['comment-lone-surrogate', '---\n# \ud800\nname: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['comment-nonchar-fffe', '---\n# \ufffe\nname: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['padded-key-colon', `---\nname${' '.repeat(1030)}: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n`],
            ['spaced-key-colon', '---\nname : demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n'],
        ]) {
            assert.equal(parseSkillFrontmatterJs(badRawDoc), null, `JS fallback must fail closed on ${label}`);
        }
        assert.equal(
            parseSkillFrontmatterJs('---\nname: demo-skill\ndescription: "a\\\\b" # note\ndisable-model-invocation: true\n---\n\nBody.\n')?.description,
            'a\\b',
        );

        // 9. Strict canonical JS fallback fails closed on all non-canonical / multiline YAML constructs
        // (blocks, multiline quotes, duplicate keys, unknown keys, anchors, tags, flow collections).
        for (const [label, nonCanonicalDoc] of [
            ['folded-block', '---\nname: demo-skill\ndescription: >-\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['literal-block', '---\nname: demo-skill\ndescription: |\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['multiline-quote', '---\nname: demo-skill\ndescription: "hello\n  world"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['duplicate-key', '---\nname: demo-skill\ndescription: Short\ndescription: Longer\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['unknown-key', '---\nname: demo-skill\ndescription: Short\nnotes: ok\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['quoted-key', '---\nname: demo-skill\n"description": "Short"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['anchor-prop', '---\nname: demo-skill\ndescription: &a Short\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['tag-prop', '---\nname: demo-skill\ndescription: !!str false\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['bare-bang-tag', '---\nname: demo-skill\ndescription: ! "false"\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['flow-value', '---\nname: demo-skill\ndescription: Short\nnotes: ["ok"]\ndisable-model-invocation: true\n---\n\nBody.\n'],
            ['multiline-dmi', '---\nname: demo-skill\ndescription: Short\ndisable-model-invocation: true\n  extra\n---\n\nBody.\n'],
            ['anchored-dmi', '---\nname: demo-skill\ndescription: Short\ndisable-model-invocation: &a true\n---\n\nBody.\n'],
        ]) {
            assert.equal(
                parseSkillFrontmatterJs(nonCanonicalDoc),
                null,
                `JS canonical fallback must fail closed on ${label}`,
            );
        }

        // 10. PyYAML batch parser fails closed when Python execution fails.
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

test(
    'PyYAML full-YAML frontmatter handling covers blocks, multiline quotes, comments, duplicate keys, and fallback parity',
    { skip: !HAS_PYYAML && 'PyYAML unavailable' },
    () => {
        /** @param {string} doc */
        const parsePy = (doc) => {
            const fm = extractFrontmatterText(doc);
            assert.notEqual(fm, null);
            return parseFrontmattersWithPyYaml([/** @type {string} */ (fm)])[0];
        };

        // 1. Parity on every shipped portable-skills/**/SKILL.md between PyYAML and the strict JS fallback.
        const portableDir = path.join(ROOT, 'portable-skills');
        /** @type {Array<{ rel: string, raw: string, fm: string }>} */
        const shipped = [];
        const walkShipped = (dir) => {
            for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
                const abs = path.join(dir, entry.name);
                if (entry.isDirectory()) {
                    walkShipped(abs);
                } else if (entry.isFile() && entry.name === 'SKILL.md') {
                    const raw = fs.readFileSync(abs, 'utf8');
                    const fm = extractFrontmatterText(raw);
                    assert.notEqual(fm, null, `${abs} missing frontmatter`);
                    shipped.push({ rel: path.relative(portableDir, abs), raw, fm: /** @type {string} */ (fm) });
                }
            }
        };
        walkShipped(portableDir);
        const pyShipped = parseFrontmattersWithPyYaml(shipped.map((s) => s.fm));
        for (let i = 0; i < shipped.length; i += 1) {
            const jsEntry = parseSkillFrontmatterJs(shipped[i].raw);
            assert.ok(jsEntry, `JS fallback failed on shipped ${shipped[i].rel}`);
            assert.deepEqual(
                {
                    name: jsEntry.name,
                    description: jsEntry.description,
                    disableModelInvocation: jsEntry.disableModelInvocation,
                },
                pyShipped[i],
                `PyYAML and JS fallback must match on shipped ${shipped[i].rel}`,
            );
        }

        // 2. Parity on canonical single-line scalars (plain strings, quoted strings, non-strings, invalid escapes).
        for (const plainStrVal of ['y', 'Y', 'n', 'N', '0o7', '08', '1e5', '0:20', '2026-1-2', 'https://example.com', 'a:b', '\u00a0#topic']) {
            const doc = `---\nname: demo-skill\ndescription: ${plainStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parsePy(doc)?.description, plainStrVal);
            assert.equal(parseSkillFrontmatterJs(doc)?.description, plainStrVal);
        }
        for (const nonStrVal of ['null', 'Null', 'NULL', '~', '', 'false', 'true', 'yes', 'on', '123', '0b101', '077', '0x1f', '1:20', '2026-12-13', '=', '<<', 'short: invalid', 'short:', 'foo\tbar', 'a\t#b']) {
            const doc = `---\nname: demo-skill\ndescription: ${nonStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parsePy(doc), null);
            assert.equal(parseSkillFrontmatterJs(doc), null);
        }
        for (const badEsc of [
            '"\\q" # note',
            '"\\u12"',
            '"\\U00110000"',
            '"Short"\t# note',
            '"a\x00b"',
            '"a\x7fb"',
            '"a\u0080b"',
            '"a\u009fb"',
            '"a\ufffeb"',
            '"a\uffffb"',
        ]) {
            const doc = `---\nname: demo-skill\ndescription: ${badEsc}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parsePy(doc), null);
            assert.equal(parseSkillFrontmatterJs(doc), null);
        }
        for (const badRawDoc of [
            '---\n# \u0080\nname: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n',
            '---\n# \ufffe\nname: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n',
            `---\nname${' '.repeat(1030)}: demo-skill\ndescription: "Short"\ndisable-model-invocation: true\n---\n\nBody.\n`,
        ]) {
            assert.equal(parsePy(badRawDoc), null);
            assert.equal(parseSkillFrontmatterJs(badRawDoc), null);
        }

        // 3. Full-YAML constructs handled via PyYAML in assertPortableSkillsBudget.
        const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-portable-budget-pyyaml-'));
        try {
            // Folded multiline YAML description exceeding 1,024 chars is rejected.
            const foldedDir = path.join(scratch, 'folded');
            fs.mkdirSync(path.join(foldedDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(foldedDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: >-\n  ${'a'.repeat(520)}\n  ${'b'.repeat(510)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(foldedDir, null), /description length 1031 exceeds limit/);

            // Clip/keep block scalars (`>`, `>+`, `|`, `|+`) count trailing newline (1024 + \n = 1025).
            for (const [idx, indicator] of ['>', '>+', '|', '|+'].entries()) {
                const blockDir = path.join(scratch, `block-${idx}`);
                fs.mkdirSync(path.join(blockDir, 'demo-skill'), { recursive: true });
                fs.writeFileSync(
                    path.join(blockDir, 'demo-skill', 'SKILL.md'),
                    `---\nname: demo-skill\ndescription: ${indicator}\n  ${'a'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                    'utf8',
                );
                assert.throws(() => assertPortableSkillsBudget(blockDir, null), /description length 1025 exceeds limit/);
            }

            // Final `description: |` right before closing `---` retains its trailing newline (1025 chars).
            const finalBlockDir = path.join(scratch, 'final-block');
            fs.mkdirSync(path.join(finalBlockDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(finalBlockDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndisable-model-invocation: true\ndescription: |\n  ${'x'.repeat(1024)}\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(finalBlockDir, null), /description length 1025 exceeds limit/);

            // Empty space-only block (`>` followed only by spaces) decodes to empty and fails.
            const emptyBlockDir = path.join(scratch, 'empty-block');
            fs.mkdirSync(path.join(emptyBlockDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(emptyBlockDir, 'demo-skill', 'SKILL.md'),
                '---\nname: demo-skill\ndescription: >\n    \ndisable-model-invocation: true\n---\n\nBody.\n',
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(emptyBlockDir, null), /description length 0 exceeds limit/);

            // Multiline double-quoted scalar with blank line is measured in full (1106 chars).
            const quotedBlankDir = path.join(scratch, 'quoted-blank');
            fs.mkdirSync(path.join(quotedBlankDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(quotedBlankDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "prefix\n\n  ${'b'.repeat(1099)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(quotedBlankDir, null), /description length 1106 exceeds limit/);

            // Leading comments before block scalar do not mask an over-budget description.
            const commentBlockDir = path.join(scratch, 'comment-block');
            fs.mkdirSync(path.join(commentBlockDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(commentBlockDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: # first\n# second\n  |-\n    #${'x'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(commentBlockDir, null), /description length 1025 exceeds limit/);

            // Multiline disable-model-invocation (`true\n  extra`) is rejected.
            const multilineDmiDir = path.join(scratch, 'multiline-dmi');
            fs.mkdirSync(path.join(multilineDmiDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(multilineDmiDir, 'demo-skill', 'SKILL.md'),
                '---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n  extra\n---\n\nBody.\n',
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(multilineDmiDir, null), /disable-model-invocation: true/);

            // Duplicate keys follow YAML last-key-wins semantics; sibling keys and quoted content do not overwrite.
            const dupShortThenLongDir = path.join(scratch, 'dup-short-long');
            fs.mkdirSync(path.join(dupShortThenLongDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(dupShortThenLongDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: Short\n"description": "${'a'.repeat(1025)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(dupShortThenLongDir, null), /description length 1025 exceeds limit/);

            const siblingKeyDir = path.join(scratch, 'sibling-key');
            fs.mkdirSync(path.join(siblingKeyDir, 'demo-skill'), { recursive: true });
            const siblingRaw = `---\nname: demo-skill\ndescription: Short\ndescription:fr: ${'a'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            fs.writeFileSync(path.join(siblingKeyDir, 'demo-skill', 'SKILL.md'), siblingRaw, 'utf8');
            assert.doesNotThrow(() => assertPortableSkillsBudget(siblingKeyDir, null));
            assert.equal(parsePy(siblingRaw)?.description, 'Short');

            const quotedNotesDir = path.join(scratch, 'quoted-notes');
            fs.mkdirSync(path.join(quotedNotesDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(quotedNotesDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: ${'a'.repeat(1025)}\nnotes: "hello\ndescription: Short\nend"\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(quotedNotesDir, null), /description length 1025 exceeds limit/);

            // Malformed flow/tag/anchor YAML fails closed in PyYAML.
            for (const badDoc of [
                '---\nname: demo-skill\ndescription: Short\nnotes: ["\\q"]\ndisable-model-invocation: true\n---\n\nBody.\n',
                '---\nname: demo-skill\ndescription: Short\nnotes: ["ok" "bad"]\ndisable-model-invocation: true\n---\n\nBody.\n',
                '---\nname: demo-skill\ndescription: Short\nnotes: [&a &b ok]\ndisable-model-invocation: true\n---\n\nBody.\n',
                '---\nname: demo-skill\ndescription: Short\nnotes: !!timestamp nope\ndisable-model-invocation: true\n---\n\nBody.\n',
                '---\nname: demo-skill\ndescription: ! "false"\ndisable-model-invocation: true\n---\n\nBody.\n',
            ]) {
                assert.equal(parsePy(badDoc), null);
            }
        } finally {
            fs.rmSync(scratch, { recursive: true, force: true });
        }
    },
);
