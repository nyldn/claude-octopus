#!/usr/bin/env node
// @ts-check
/**
 * Generate and verify the host adapter compatibility Markdown table from
 * config/adapters.json.
 *
 * Usage:
 *   node scripts/generate-compatibility-table.mjs [--root <dir>] [--out <file>] [--check <file>]
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_ROOT = path.resolve(SCRIPT_DIR, '..');

export const TABLE_BEGIN_MARKER = '<!-- BEGIN:ADAPTER_COMPAT_TABLE -->';
export const TABLE_END_MARKER = '<!-- END:ADAPTER_COMPAT_TABLE -->';
export const MAX_PORTABLE_INSTRUCTIONS_LINES = 60;

const VALID_TIERS = new Set([1, 2, 3]);
const VALID_MODES = new Set(['native-plugin', 'static-manifest', 'package-key', 'rule-file']);
const VALID_STATUSES = new Set(['verified', 'static', 'planned']);
const KEBAB_ID_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

/**
 * @typedef {Object} RuleTarget
 * @property {string} project
 * @property {string | null} user
 * @property {string} format
 */

/**
 * @typedef {Object} AdapterEntry
 * @property {string} id
 * @property {string} name
 * @property {number} tier
 * @property {string} integration_mode
 * @property {boolean} bundled_hooks
 * @property {string | null} hooks_manifest
 * @property {string[]} manifest_paths
 * @property {string | null} skills_dir
 * @property {string | null} target_skills_dir
 * @property {string | null} context_file
 * @property {RuleTarget | null} rule_target
 * @property {string} invocation
 * @property {boolean} implemented
 * @property {string} status
 * @property {string | null} verification_basis
 * @property {string} notes
 */

/**
 * @typedef {Object} AdapterRegistry
 * @property {number} schema_version
 * @property {string} portable_instructions
 * @property {string} portable_skills_dir
 * @property {Record<string, string>} tiers
 * @property {AdapterEntry[]} adapters
 */

/**
 * Resolve a repo-relative path and fail closed if it escapes root.
 * @param {string} root
 * @param {string} entry
 * @returns {string}
 */
export function resolveRepoRelativePath(root, entry) {
    if (typeof entry !== 'string' || !entry) {
        throw new Error(`Expected non-empty repo-relative path, got: ${JSON.stringify(entry)}`);
    }
    if (path.posix.isAbsolute(entry) || path.win32.isAbsolute(entry) || /[:\\]/.test(entry)) {
        throw new Error(`Path must be repo-relative POSIX: ${entry}`);
    }
    const realRoot = fs.realpathSync(root);
    const resolved = path.resolve(realRoot, entry);
    const rel = path.relative(realRoot, resolved);
    if (rel === '..' || rel.startsWith(`..${path.sep}`) || path.isAbsolute(rel)) {
        throw new Error(`Path escapes repository root: ${entry}`);
    }
    if (fs.existsSync(resolved)) {
        const realTarget = fs.realpathSync(resolved);
        const realRel = path.relative(realRoot, realTarget);
        if (realRel === '..' || realRel.startsWith(`..${path.sep}`) || path.isAbsolute(realRel)) {
            throw new Error(`Resolved symlink escapes repository root: ${entry}`);
        }
        return realTarget;
    }
    return resolved;
}

/**
 * Load config/adapters.json from root.
 * @param {string} [root]
 * @returns {AdapterRegistry}
 */
export function loadAdapterRegistry(root = DEFAULT_ROOT) {
    const filePath = resolveRepoRelativePath(root, 'config/adapters.json');
    if (!fs.existsSync(filePath) || !fs.statSync(filePath).isFile()) {
        throw new Error(`Missing adapter registry: ${filePath}`);
    }
    return JSON.parse(fs.readFileSync(filePath, 'utf8'));
}

/**
 * Validate adapter registry invariants and shipped manifest contracts.
 * Throws an Error with all collected violations on failure.
 * @param {string} root
 * @param {AdapterRegistry} registry
 * @returns {void}
 */
export function validateAdapterRegistry(root, registry) {
    /** @type {string[]} */
    const errors = [];

    if (!registry || typeof registry !== 'object') {
        throw new Error('Adapter registry must be a JSON object');
    }
    if (registry.schema_version !== 1) {
        errors.push(`Unsupported schema_version: ${registry.schema_version} (expected 1)`);
    }

    // Root hooks/hooks.json must never exist (Codex auto-discovery hazard).
    const rootAutoHooks = path.join(root, 'hooks', 'hooks.json');
    if (fs.lstatSync(rootAutoHooks, { throwIfNoEntry: false })) {
        errors.push('Root hooks/hooks.json must not exist');
    }

    // Validate portable instructions path and line budget.
    if (typeof registry.portable_instructions !== 'string' || !registry.portable_instructions) {
        errors.push('portable_instructions must be a non-empty repo-relative path');
    } else {
        try {
            const portableFile = resolveRepoRelativePath(root, registry.portable_instructions);
            if (!fs.existsSync(portableFile) || !fs.statSync(portableFile).isFile()) {
                errors.push(`portable_instructions file not found: ${registry.portable_instructions}`);
            } else {
                const raw = fs.readFileSync(portableFile, 'utf8').replace(/\r\n/g, '\n');
                const trimmedLines = raw.endsWith('\n') ? raw.slice(0, -1).split('\n') : raw.split('\n');
                if (trimmedLines.length > MAX_PORTABLE_INSTRUCTIONS_LINES) {
                    errors.push(
                        `${registry.portable_instructions} has ${trimmedLines.length} lines (max ${MAX_PORTABLE_INSTRUCTIONS_LINES})`,
                    );
                }
            }
        } catch (err) {
            errors.push(err instanceof Error ? err.message : String(err));
        }
    }

    if (!Array.isArray(registry.adapters) || registry.adapters.length === 0) {
        errors.push('adapters must be a non-empty array');
    } else {
        const seenIds = new Set();
        for (const adapter of registry.adapters) {
            const label = adapter?.id || '<missing-id>';
            if (typeof adapter?.id !== 'string' || !KEBAB_ID_RE.test(adapter.id)) {
                errors.push(`Invalid adapter id: ${JSON.stringify(adapter?.id)}`);
                continue;
            }
            if (seenIds.has(adapter.id)) {
                errors.push(`Duplicate adapter id: ${adapter.id}`);
            }
            seenIds.add(adapter.id);

            if (typeof adapter.name !== 'string' || !adapter.name.trim()) {
                errors.push(`${label}: name must be a non-empty string`);
            }
            if (!VALID_TIERS.has(adapter.tier)) {
                errors.push(`${label}: invalid tier ${JSON.stringify(adapter.tier)}`);
            }
            if (!VALID_MODES.has(adapter.integration_mode)) {
                errors.push(`${label}: invalid integration_mode ${JSON.stringify(adapter.integration_mode)}`);
            }
            if (typeof adapter.bundled_hooks !== 'boolean') {
                errors.push(`${label}: bundled_hooks must be boolean`);
            }
            if (typeof adapter.implemented !== 'boolean') {
                errors.push(`${label}: implemented must be boolean`);
            }
            if (!VALID_STATUSES.has(adapter.status)) {
                errors.push(`${label}: invalid status ${JSON.stringify(adapter.status)}`);
            }

            // Hard policy: zero bundled hooks outside Claude Code.
            if (adapter.id === 'claude-code') {
                if (adapter.bundled_hooks !== true || adapter.hooks_manifest !== 'hooks/claude-hooks.json') {
                    errors.push('claude-code must declare bundled_hooks=true and hooks_manifest=hooks/claude-hooks.json');
                }
            } else {
                if (adapter.bundled_hooks !== false) {
                    errors.push(`${label}: non-Claude adapters must set bundled_hooks=false`);
                }
                if (adapter.hooks_manifest !== null) {
                    errors.push(`${label}: non-Claude adapters must set hooks_manifest=null`);
                }
            }

            // Strict verification honesty.
            if (adapter.status === 'verified') {
                if (!adapter.implemented) {
                    errors.push(`${label}: status=verified requires implemented=true`);
                }
                if (typeof adapter.verification_basis !== 'string' || !adapter.verification_basis.trim()) {
                    errors.push(`${label}: status=verified requires non-empty verification_basis`);
                }
            } else if (adapter.status === 'static' && !adapter.implemented) {
                errors.push(`${label}: status=static requires implemented=true`);
            } else if (adapter.status === 'planned' && adapter.implemented) {
                errors.push(`${label}: status=planned requires implemented=false`);
            }

            // Validate manifest_paths.
            if (!Array.isArray(adapter.manifest_paths)) {
                errors.push(`${label}: manifest_paths must be an array`);
            } else {
                for (const relPath of adapter.manifest_paths) {
                    try {
                        const resolved = resolveRepoRelativePath(root, relPath);
                        if (adapter.implemented) {
                            if (!fs.existsSync(resolved) || !fs.statSync(resolved).isFile()) {
                                errors.push(`${label}: implemented manifest missing: ${relPath}`);
                            } else if (adapter.id !== 'claude-code' && relPath.endsWith('.json')) {
                                const parsed = JSON.parse(fs.readFileSync(resolved, 'utf8'));
                                if (parsed && typeof parsed === 'object' && Object.hasOwn(parsed, 'hooks')) {
                                    errors.push(`${label}: non-Claude manifest ${relPath} must not declare hooks`);
                                }
                            }
                        }
                    } catch (err) {
                        errors.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
                    }
                }
            }

            // Validate Tier 3 rule_target metadata.
            if (adapter.tier === 3) {
                if (
                    !adapter.rule_target
                    || typeof adapter.rule_target.project !== 'string'
                    || !adapter.rule_target.project.trim()
                    || adapter.rule_target.format !== 'marker-block'
                ) {
                    errors.push(`${label}: Tier 3 adapter must declare rule_target with project path and format=marker-block`);
                }
            }

            // Validate optional skills_dir when implemented.
            if (adapter.implemented && adapter.skills_dir !== null) {
                try {
                    const resolvedSkills = resolveRepoRelativePath(root, adapter.skills_dir);
                    if (!fs.existsSync(resolvedSkills) || !fs.statSync(resolvedSkills).isDirectory()) {
                        errors.push(`${label}: implemented skills_dir missing: ${adapter.skills_dir}`);
                    }
                } catch (err) {
                    errors.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
                }
            }
        }
    }

    if (errors.length > 0) {
        throw new Error(`Adapter registry validation failed:\n- ${errors.join('\n- ')}`);
    }
}

/**
 * Escape Markdown table cell pipes and newlines.
 * @param {string} value
 * @returns {string}
 */
function escapeCell(value) {
    return value.replace(/\|/g, '\\|').replace(/\r?\n/g, ' ');
}

/**
 * Format the manifest or rule target column for one adapter.
 * @param {AdapterEntry} adapter
 * @returns {string}
 */
function formatSurface(adapter) {
    if (adapter.tier === 3 && adapter.rule_target) {
        return `\`${adapter.rule_target.project}\``;
    }
    if (adapter.manifest_paths.length > 0) {
        return adapter.manifest_paths.map((p) => `\`${p}\``).join(', ');
    }
    return 'none';
}

/**
 * Render a deterministic Markdown compatibility table from a validated registry.
 * @param {AdapterRegistry} registry
 * @returns {string}
 */
export function renderCompatibilityTable(registry) {
    const lines = [
        '| Host | Tier | Integration | Manifest / rule target | Bundled hooks | Invocation | Status |',
        '| --- | :---: | --- | --- | :---: | --- | --- |',
    ];

    for (const tier of [1, 2, 3]) {
        const entries = registry.adapters.filter((a) => a.tier === tier);
        for (const adapter of entries) {
            const hooksCell = adapter.bundled_hooks ? `yes (\`${adapter.hooks_manifest}\`)` : 'none';
            const row = [
                escapeCell(adapter.name),
                `Tier ${adapter.tier}`,
                escapeCell(adapter.integration_mode),
                formatSurface(adapter),
                hooksCell,
                `\`${escapeCell(adapter.invocation)}\``,
                `\`${adapter.status}\``,
            ];
            lines.push(`| ${row.join(' | ')} |`);
        }
    }

    return `${lines.join('\n')}\n`;
}

/**
 * Replace marker-delimited table block if present, otherwise return raw table.
 * @param {string} existingContent
 * @param {string} tableMarkdown
 * @returns {string}
 */
export function spliceCompatibilityTable(existingContent, tableMarkdown) {
    const beginIdx = existingContent.indexOf(TABLE_BEGIN_MARKER);
    const endIdx = existingContent.indexOf(TABLE_END_MARKER);
    if (beginIdx === -1 && endIdx === -1) {
        return tableMarkdown;
    }
    if (beginIdx === -1 || endIdx === -1 || endIdx < beginIdx) {
        throw new Error('Malformed compatibility table markers in target file');
    }
    const before = existingContent.slice(0, beginIdx + TABLE_BEGIN_MARKER.length);
    const after = existingContent.slice(endIdx);
    return `${before}\n${tableMarkdown}${after}`;
}

/**
 * CLI entrypoint.
 * @param {string[]} argv
 * @returns {number}
 */
export function main(argv) {
    let root = DEFAULT_ROOT;
    /** @type {string | null} */
    let outFile = null;
    /** @type {string | null} */
    let checkFile = null;

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        if (arg === '--root' && i + 1 < argv.length) {
            root = path.resolve(argv[++i]);
        } else if (arg === '--out' && i + 1 < argv.length) {
            outFile = path.resolve(argv[++i]);
        } else if (arg === '--check' && i + 1 < argv.length) {
            checkFile = path.resolve(argv[++i]);
        } else if (arg === '--help' || arg === '-h') {
            process.stdout.write(
                'Usage: generate-compatibility-table.mjs [--root <dir>] [--out <file>] [--check <file>]\n',
            );
            return 0;
        } else {
            process.stderr.write(`Unknown argument: ${arg}\n`);
            return 2;
        }
    }

    const registry = loadAdapterRegistry(root);
    validateAdapterRegistry(root, registry);
    const table = renderCompatibilityTable(registry);

    if (checkFile) {
        if (!fs.existsSync(checkFile)) {
            process.stderr.write(`Compatibility table file missing: ${checkFile}\n`);
            return 1;
        }
        const current = fs.readFileSync(checkFile, 'utf8');
        const expected = spliceCompatibilityTable(current, table);
        if (current !== expected) {
            process.stderr.write(`Compatibility table out of date: ${checkFile}\n`);
            return 1;
        }
        return 0;
    }

    if (outFile) {
        const existing = fs.existsSync(outFile) ? fs.readFileSync(outFile, 'utf8') : '';
        const nextContent = existing ? spliceCompatibilityTable(existing, table) : table;
        const tmpFile = `${outFile}.tmp.${process.pid}`;
        fs.writeFileSync(tmpFile, nextContent, 'utf8');
        fs.renameSync(tmpFile, outFile);
        return 0;
    }

    process.stdout.write(table);
    return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    try {
        process.exitCode = main(process.argv.slice(2));
    } catch (err) {
        process.stderr.write(`${err instanceof Error ? err.message : String(err)}\n`);
        process.exitCode = 1;
    }
}
