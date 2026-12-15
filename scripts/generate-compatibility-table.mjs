#!/usr/bin/env node
// @ts-check
/**
 * Generate and verify the host adapter compatibility Markdown table from
 * config/adapters.json.
 *
 * Usage:
 *   node scripts/generate-compatibility-table.mjs [--root <dir>] [--out <file>] [--check <file>]
 */

import crypto from 'node:crypto';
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
const USER_HOME_PATH_RE = /^~\/(?:[^/\\\r\n\0]+\/)*[^/\\\r\n\0]+$/;

/**
 * @typedef {Object} RuleTarget
 * @property {string} project
 * @property {string[]} [precedence]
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
 * Check whether target lies strictly inside or equals realRoot.
 * @param {string} realRoot
 * @param {string} target
 * @returns {boolean}
 */
function isWithinRoot(realRoot, target) {
    const rel = path.relative(realRoot, target);
    return rel !== '..' && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel);
}

/**
 * Resolve a repo-relative POSIX path and fail closed if it escapes root,
 * traverses a symlink outside root, or points at a dangling symlink.
 * @param {string} root
 * @param {string} entry
 * @returns {string}
 */
export function resolveRepoRelativePath(root, entry) {
    if (typeof entry !== 'string' || !entry) {
        throw new Error(`Expected non-empty repo-relative path, got: ${JSON.stringify(entry)}`);
    }
    if (path.posix.isAbsolute(entry) || path.win32.isAbsolute(entry) || /[:\\\r\n\0]/.test(entry)) {
        throw new Error(`Path must be repo-relative POSIX: ${entry}`);
    }
    const realRoot = fs.realpathSync(root);
    const resolved = path.resolve(realRoot, entry);
    if (!isWithinRoot(realRoot, resolved)) {
        throw new Error(`Path escapes repository root: ${entry}`);
    }

    // Check every existing prefix up to and including resolved so symlinked
    // parents of planned leaves and dangling symlinks cannot escape realRoot.
    let probe = resolved;
    while (true) {
        const lstat = fs.lstatSync(probe, { throwIfNoEntry: false });
        if (lstat) {
            let realProbe;
            try {
                realProbe = fs.realpathSync(probe);
            } catch {
                throw new Error(`Dangling symlink not allowed: ${entry}`);
            }
            if (!isWithinRoot(realRoot, realProbe)) {
                throw new Error(`Resolved symlink escapes repository root: ${entry}`);
            }
            const suffix = path.relative(probe, resolved);
            return suffix ? path.resolve(realProbe, suffix) : realProbe;
        }
        const parent = path.dirname(probe);
        if (parent === probe) {
            return resolved;
        }
        probe = parent;
    }
}

/**
 * Validate a user-home-relative POSIX path (~/<segments>) without traversal.
 * @param {string} userPath
 * @returns {boolean}
 */
function isSafeUserHomePath(userPath) {
    if (typeof userPath !== 'string' || !USER_HOME_PATH_RE.test(userPath)) {
        return false;
    }
    const segments = userPath.slice(2).split('/');
    return segments.every((seg) => seg !== '' && seg !== '.' && seg !== '..');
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

const OPENCODE_ALLOWED_KEYS = new Set(['$schema', 'instructions', 'skills']);
const OPENCODE_FORBIDDEN_KEYS = new Set(['hooks', 'hooksFile', 'hooksPath', 'plugin', 'plugins']);

/**
 * Recursively reject symlinks anywhere inside a packaged skills tree.
 * @param {string} realRoot
 * @param {string} dirPath
 * @param {string} label
 * @param {string[]} errors
 */
function checkNoNestedSymlinks(realRoot, dirPath, label, errors) {
    const stack = [dirPath];
    while (stack.length > 0) {
        const current = /** @type {string} */ (stack.pop());
        for (const entry of fs.readdirSync(current, { withFileTypes: true })) {
            const full = path.join(current, entry.name);
            const lst = fs.lstatSync(full);
            if (lst.isSymbolicLink()) {
                errors.push(`${label} must not contain symlinks: ${path.relative(realRoot, full).split(path.sep).join('/')}`);
                continue;
            }
            if (lst.isDirectory()) {
                stack.push(full);
            }
        }
    }
}

/**
 * Validate the root OpenCode/Kilo opencode.json: hook/plugin-free, strict
 * schema URL, allowed top-level keys, and contained non-symlink portable
 * instructions/skills paths that never expose Claude-specific skills/.
 * @param {string} root
 * @param {string} label
 * @param {Record<string, any>} parsed
 * @param {string[]} errors
 */
function validateOpencodeManifest(root, label, parsed, errors) {
    for (const key of ['plugin', 'plugins']) {
        if (Object.hasOwn(parsed, key)) {
            errors.push(`${label} must not declare ${key}`);
        }
    }
    const extraKeys = Object.keys(parsed).filter((k) => !OPENCODE_ALLOWED_KEYS.has(k) && !OPENCODE_FORBIDDEN_KEYS.has(k));
    if (extraKeys.length > 0) {
        errors.push(`${label} declares unsupported top-level key(s): ${extraKeys.join(', ')}`);
    }
    if (parsed.$schema !== 'https://opencode.ai/config.json') {
        errors.push(`${label} $schema must be https://opencode.ai/config.json`);
    }
    const realRoot = fs.realpathSync(root);
    for (const [key, required, wantDir] of [['instructions', 'portable/OCTOPUS.md', false], ['skills', 'portable-skills', true]]) {
        const entries = parsed[key];
        if (!Array.isArray(entries) || entries.length === 0 || !entries.every((e) => typeof e === 'string' && e)) {
            errors.push(`${label} ${key} must be a non-empty array of relative paths`);
            continue;
        }
        /** @type {string[]} */
        const resolvedRels = [];
        for (const entry of entries) {
            try {
                const resolved = resolveRepoRelativePath(realRoot, entry);
                const lexical = path.resolve(realRoot, entry);
                if (resolved !== lexical) {
                    errors.push(`${label} ${key} must not traverse symlinks: ${entry}`);
                    continue;
                }
                const relPosix = path.relative(realRoot, resolved).split(path.sep).join('/');
                resolvedRels.push(relPosix);
                const disallowedSkillRoots = ['skills', '.claude/skills', 'codex-skills'];
                const exposesDisallowedSkills =
                    relPosix === '' ||
                    relPosix === '.' ||
                    disallowedSkillRoots.some(
                        (bad) => relPosix === bad || relPosix.startsWith(`${bad}/`) || bad.startsWith(`${relPosix}/`)
                    );
                if (key === 'skills' && exposesDisallowedSkills) {
                    errors.push(`${label} skills must not expose Claude-specific skills: ${entry}`);
                    continue;
                }
                const st = fs.statSync(resolved, { throwIfNoEntry: false });
                if (!st || (wantDir ? !st.isDirectory() : !st.isFile())) {
                    errors.push(`${label} ${key} target missing or wrong type: ${entry}`);
                    continue;
                }
                if (wantDir) {
                    checkNoNestedSymlinks(realRoot, resolved, `${label} ${key}`, errors);
                }
            } catch (err) {
                errors.push(`${label} ${key}: ${err instanceof Error ? err.message : String(err)}`);
            }
        }
        if (!resolvedRels.includes(required)) {
            errors.push(`${label} ${key} must include ${required}`);
        }
    }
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

    // Auto-discovered hook manifests must never exist at repo root
    // (hooks/hooks.json is auto-discovered by Codex; root hooks.json by Copilot/Devin).
    const rootAutoHooks = path.join(root, 'hooks', 'hooks.json');
    if (fs.lstatSync(rootAutoHooks, { throwIfNoEntry: false })) {
        errors.push('Root hooks/hooks.json must not exist');
    }
    const rootDirectHooks = path.join(root, 'hooks.json');
    if (fs.lstatSync(rootDirectHooks, { throwIfNoEntry: false })) {
        errors.push('Root hooks.json must not exist');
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

    // Validate portable_skills_dir path syntax.
    if (typeof registry.portable_skills_dir !== 'string' || !registry.portable_skills_dir) {
        errors.push('portable_skills_dir must be a non-empty repo-relative path');
    } else {
        try {
            resolveRepoRelativePath(root, registry.portable_skills_dir);
        } catch (err) {
            errors.push(`portable_skills_dir: ${err instanceof Error ? err.message : String(err)}`);
        }
    }

    // Validate tiers metadata map.
    if (!registry.tiers || typeof registry.tiers !== 'object' || Array.isArray(registry.tiers)) {
        errors.push('tiers must be a JSON object mapping "1", "2", and "3" to descriptions');
    } else {
        for (const tierKey of ['1', '2', '3']) {
            if (typeof registry.tiers[tierKey] !== 'string' || !registry.tiers[tierKey].trim()) {
                errors.push(`tiers[${JSON.stringify(tierKey)}] must be a non-empty string`);
            }
        }
        for (const [k, v] of Object.entries(registry.tiers)) {
            if (typeof v !== 'string') {
                errors.push(`tiers[${JSON.stringify(k)}] must be a string`);
            }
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
            if (typeof adapter.invocation !== 'string' || !adapter.invocation.trim()) {
                errors.push(`${label}: invocation must be a non-empty string`);
            }
            if (typeof adapter.notes !== 'string') {
                errors.push(`${label}: notes must be a string`);
            }
            if (adapter.verification_basis !== null && typeof adapter.verification_basis !== 'string') {
                errors.push(`${label}: verification_basis must be a string or null`);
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

            // Strict verification honesty: only CLI-tested Tier 1 hosts may claim verified.
            if (adapter.status === 'verified') {
                if (adapter.tier !== 1) {
                    errors.push(`${label}: status=verified is restricted to CLI-verified Tier 1 hosts`);
                }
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

            // Validate manifest_paths. Planned manifests may be absent, but any
            // existing manifest file is still parsed and checked for forbidden hooks.
            if (!Array.isArray(adapter.manifest_paths)) {
                errors.push(`${label}: manifest_paths must be an array`);
            } else {
                const checkedPkgDirs = new Set();
                for (const relPath of adapter.manifest_paths) {
                    try {
                        const resolved = resolveRepoRelativePath(root, relPath);
                        const exists = Boolean(fs.lstatSync(resolved, { throwIfNoEntry: false }));
                        if (adapter.implemented && (!exists || !fs.statSync(resolved).isFile())) {
                            errors.push(`${label}: implemented manifest missing: ${relPath}`);
                        } else if (exists) {
                            if (!fs.statSync(resolved).isFile()) {
                                errors.push(`${label}: manifest path is not a regular file: ${relPath}`);
                            } else if (relPath.endsWith('.json')) {
                                const parsed = JSON.parse(fs.readFileSync(resolved, 'utf8'));
                                if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
                                    errors.push(`${label}: manifest ${relPath} must contain a JSON object`);
                                } else if (adapter.id !== 'claude-code') {
                                    const hookKeys = ['hooks', 'hooksFile', 'hooksPath'];
                                    for (const hookKey of hookKeys) {
                                        if (Object.hasOwn(parsed, hookKey)) {
                                            errors.push(
                                                `${label}: non-Claude manifest ${relPath} must not declare ${hookKey}`,
                                            );
                                        }
                                    }
                                    if (
                                        Object.hasOwn(parsed, 'pi')
                                        && parsed.pi
                                        && typeof parsed.pi === 'object'
                                        && !Array.isArray(parsed.pi)
                                    ) {
                                        for (const hookKey of hookKeys) {
                                            if (Object.hasOwn(parsed.pi, hookKey)) {
                                                errors.push(
                                                    `${label}: non-Claude manifest ${relPath} must not declare pi.${hookKey}`,
                                                );
                                            }
                                        }
                                    }
                                    if (relPath === 'opencode.json') {
                                        validateOpencodeManifest(root, `${label}: ${relPath}`, parsed, errors);
                                    }
                                    if (Array.isArray(parsed.plugins)) {
                                        parsed.plugins.forEach((entry, idx) => {
                                            if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
                                                return;
                                            }
                                            for (const hookKey of hookKeys) {
                                                if (Object.hasOwn(entry, hookKey)) {
                                                    errors.push(
                                                        `${label}: non-Claude manifest ${relPath} must not declare plugins[${idx}].${hookKey}`,
                                                    );
                                                }
                                            }
                                        });
                                    }
                                }
                            }
                        }
                        if (adapter.id !== 'claude-code') {
                            // Derive the isolated host package root (e.g. adapters/devin/.devin-plugin/plugin.json -> adapters/devin,
                            // adapters/gemini/gemini-extension.json -> adapters/gemini) and forbid auto-discovered hook manifests there.
                            const parts = relPath.split('/');
                            let pkgDirRel = '';
                            const dotIdx = parts.findIndex((seg) => seg.startsWith('.') && seg !== '.' && seg !== '..');
                            if (dotIdx > 0) {
                                pkgDirRel = parts.slice(0, dotIdx).join('/');
                            } else if (dotIdx === -1 && parts.length > 1) {
                                pkgDirRel = parts.slice(0, -1).join('/');
                            }
                            if (pkgDirRel && !checkedPkgDirs.has(pkgDirRel)) {
                                checkedPkgDirs.add(pkgDirRel);
                                const pkgDirAbs = resolveRepoRelativePath(root, pkgDirRel);
                                for (const autoHook of ['hooks.json', 'hooks/hooks.json']) {
                                    const hookAbs = path.join(pkgDirAbs, ...autoHook.split('/'));
                                    let hookEntry = null;
                                    try {
                                        hookEntry = fs.lstatSync(hookAbs, { throwIfNoEntry: false });
                                    } catch (statErr) {
                                        if (statErr?.code !== 'ENOTDIR') {
                                            throw statErr;
                                        }
                                    }
                                    if (hookEntry) {
                                        errors.push(
                                            `${label}: auto-discovered hook manifest must not exist under package root: ${pkgDirRel}/${autoHook}`,
                                        );
                                    }
                                }
                            }
                        }
                    } catch (err) {
                        errors.push(`${label}: ${err instanceof Error ? err.message : String(err)}`);
                    }
                }
            }

            // Validate Tier 3 rule_target metadata (and forbid it on Tier 1/2).
            if (adapter.tier === 3) {
                if (
                    !adapter.rule_target
                    || typeof adapter.rule_target !== 'object'
                    || adapter.rule_target.format !== 'marker-block'
                ) {
                    errors.push(`${label}: Tier 3 adapter must declare rule_target with format=marker-block`);
                } else {
                    const resolvedRootAbs = fs.existsSync(root) ? fs.realpathSync(root) : path.resolve(root);
                    let resolvedProjectTarget = null;
                    try {
                        resolvedProjectTarget = resolveRepoRelativePath(root, adapter.rule_target.project);
                        if (resolvedProjectTarget === resolvedRootAbs) {
                            errors.push(
                                `${label}: rule_target.project (${adapter.rule_target.project}) must point to a file inside the project, not the project root`,
                            );
                        }
                    } catch (err) {
                        errors.push(`${label}: rule_target.project: ${err instanceof Error ? err.message : String(err)}`);
                    }
                    if (adapter.rule_target.user !== null && !isSafeUserHomePath(adapter.rule_target.user)) {
                        errors.push(
                            `${label}: rule_target.user must be null or a safe ~/ path, got: ${JSON.stringify(adapter.rule_target.user)}`,
                        );
                    }
                    if (Object.hasOwn(adapter.rule_target, 'precedence')) {
                        const prec = adapter.rule_target.precedence;
                        if (!Array.isArray(prec) || prec.length === 0) {
                            errors.push(`${label}: rule_target.precedence must be a non-empty array of relative paths`);
                        } else {
                            const seenPrec = new Set();
                            const seenPrecResolved = new Set();
                            for (const rel of prec) {
                                if (typeof rel !== 'string' || !rel.trim()) {
                                    errors.push(`${label}: rule_target.precedence entries must be non-empty strings`);
                                    continue;
                                }
                                if (seenPrec.has(rel)) {
                                    errors.push(`${label}: rule_target.precedence contains duplicate entry: ${rel}`);
                                    continue;
                                }
                                seenPrec.add(rel);
                                try {
                                    const resolvedPrec = resolveRepoRelativePath(root, rel);
                                    if (resolvedPrec === resolvedRootAbs) {
                                        errors.push(
                                            `${label}: rule_target.precedence (${rel}) must point to a file inside the project, not the project root`,
                                        );
                                        continue;
                                    }
                                    if (seenPrecResolved.has(resolvedPrec)) {
                                        errors.push(`${label}: rule_target.precedence contains duplicate entry: ${rel}`);
                                        continue;
                                    }
                                    seenPrecResolved.add(resolvedPrec);
                                } catch (err) {
                                    errors.push(
                                        `${label}: rule_target.precedence (${rel}): ${err instanceof Error ? err.message : String(err)}`,
                                    );
                                }
                            }
                            if (
                                !seenPrec.has(adapter.rule_target.project)
                                && (!resolvedProjectTarget || !seenPrecResolved.has(resolvedProjectTarget))
                            ) {
                                errors.push(
                                    `${label}: rule_target.precedence must include rule_target.project (${adapter.rule_target.project})`,
                                );
                            }
                        }
                    }
                }
            } else if (adapter.rule_target !== null) {
                errors.push(`${label}: non-Tier-3 adapter must set rule_target=null`);
            }

            // Validate skills_dir, target_skills_dir, and context_file.
            if (adapter.skills_dir !== null) {
                try {
                    const resolvedSkills = resolveRepoRelativePath(root, adapter.skills_dir);
                    if (adapter.implemented && (!fs.existsSync(resolvedSkills) || !fs.statSync(resolvedSkills).isDirectory())) {
                        errors.push(`${label}: implemented skills_dir missing: ${adapter.skills_dir}`);
                    }
                } catch (err) {
                    errors.push(`${label}: skills_dir: ${err instanceof Error ? err.message : String(err)}`);
                }
            }
            if (adapter.target_skills_dir !== null) {
                try {
                    resolveRepoRelativePath(root, adapter.target_skills_dir);
                } catch (err) {
                    errors.push(`${label}: target_skills_dir: ${err instanceof Error ? err.message : String(err)}`);
                }
            }
            if (adapter.context_file !== null) {
                try {
                    const resolvedContext = resolveRepoRelativePath(root, adapter.context_file);
                    if (adapter.implemented && (!fs.existsSync(resolvedContext) || !fs.statSync(resolvedContext).isFile())) {
                        errors.push(`${label}: implemented context_file missing: ${adapter.context_file}`);
                    }
                } catch (err) {
                    errors.push(`${label}: context_file: ${err instanceof Error ? err.message : String(err)}`);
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
        return `\`${escapeCell(adapter.rule_target.project)}\``;
    }
    if (adapter.manifest_paths.length > 0) {
        return adapter.manifest_paths.map((p) => `\`${escapeCell(p)}\``).join(', ');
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
            const hooksCell = adapter.bundled_hooks && adapter.hooks_manifest
                ? `yes (\`${escapeCell(adapter.hooks_manifest)}\`)`
                : 'none';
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
 * Count non-overlapping occurrences of needle in haystack.
 * @param {string} haystack
 * @param {string} needle
 * @returns {number}
 */
function countOccurrences(haystack, needle) {
    let count = 0;
    let pos = 0;
    while (true) {
        const idx = haystack.indexOf(needle, pos);
        if (idx === -1) return count;
        count += 1;
        pos = idx + needle.length;
    }
}

/**
 * Replace a single marker-delimited table block if present, otherwise return raw table.
 * Rejects malformed or duplicate marker pairs and preserves CRLF line endings.
 * @param {string} existingContent
 * @param {string} tableMarkdown
 * @returns {string}
 */
export function spliceCompatibilityTable(existingContent, tableMarkdown) {
    const eol = existingContent.includes('\r\n') ? '\r\n' : '\n';
    const normalizedTable = eol === '\r\n'
        ? tableMarkdown.replace(/\r?\n/g, '\r\n')
        : tableMarkdown.replace(/\r\n/g, '\n');

    const beginCount = countOccurrences(existingContent, TABLE_BEGIN_MARKER);
    const endCount = countOccurrences(existingContent, TABLE_END_MARKER);
    if (beginCount === 0 && endCount === 0) {
        return normalizedTable;
    }
    const beginIdx = existingContent.indexOf(TABLE_BEGIN_MARKER);
    const endIdx = existingContent.indexOf(TABLE_END_MARKER);
    if (beginCount !== 1 || endCount !== 1 || endIdx < beginIdx) {
        throw new Error('Malformed or duplicate compatibility table markers in target file');
    }
    const before = existingContent.slice(0, beginIdx + TABLE_BEGIN_MARKER.length);
    const after = existingContent.slice(endIdx);
    return `${before}${eol}${normalizedTable}${after}`;
}

/**
 * Reject symlinked or non-regular targets so a generated doc is never written
 * through, or checked against, a link. With requireMarkers, the file must exist
 * with one ordered marker pair so a guide is never replaced by the bare table.
 * @param {string} file
 * @param {boolean} mustExist
 * @param {boolean} requireMarkers
 * @returns {string | null}
 */
function targetFileProblem(file, mustExist, requireMarkers) {
    const st = fs.lstatSync(file, { throwIfNoEntry: false });
    if (!st) {
        return mustExist || requireMarkers ? 'Compatibility table file missing' : null;
    }
    if (st.isSymbolicLink()) {
        return 'Compatibility table file must not be a symlink';
    }
    if (!st.isFile()) {
        return 'Compatibility table file is not a regular file';
    }
    if (!requireMarkers) {
        return null;
    }
    const content = fs.readFileSync(file, 'utf8');
    const beginIdx = content.indexOf(TABLE_BEGIN_MARKER);
    const endIdx = content.indexOf(TABLE_END_MARKER);
    if (
        countOccurrences(content, TABLE_BEGIN_MARKER) !== 1
        || countOccurrences(content, TABLE_END_MARKER) !== 1
        || beginIdx > endIdx
    ) {
        return 'Compatibility table file must contain exactly one ordered BEGIN/END marker pair';
    }
    return null;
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
    let requireMarkers = false;

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        if (arg === '--root' && i + 1 < argv.length) {
            root = path.resolve(argv[++i]);
        } else if (arg === '--out' && i + 1 < argv.length) {
            outFile = path.resolve(argv[++i]);
        } else if (arg === '--check' && i + 1 < argv.length) {
            checkFile = path.resolve(argv[++i]);
        } else if (arg === '--require-markers') {
            requireMarkers = true;
        } else if (arg === '--help' || arg === '-h') {
            process.stdout.write(
                'Usage: generate-compatibility-table.mjs [--root <dir>] [--out <file>] [--check <file>] [--require-markers]\n',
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

    for (const target of [checkFile, outFile]) {
        const problem = target ? targetFileProblem(target, target === checkFile, requireMarkers) : null;
        if (problem) {
            process.stderr.write(`${problem}: ${target}\n`);
            return 1;
        }
    }

    if (checkFile) {
        const current = fs.readFileSync(checkFile, 'utf8');
        const expected = spliceCompatibilityTable(current, table);
        if (current !== expected) {
            process.stderr.write(`Compatibility table out of date: ${checkFile}\n`);
            return 1;
        }
        return 0;
    }

    if (outFile) {
        const hasExisting = fs.existsSync(outFile);
        const existingMode = hasExisting ? (fs.statSync(outFile).mode & 0o777) : undefined;
        const existing = hasExisting ? fs.readFileSync(outFile, 'utf8') : '';
        const nextContent = existing ? spliceCompatibilityTable(existing, table) : table;
        const tmpFile = `${outFile}.tmp.${process.pid}.${crypto.randomBytes(6).toString('hex')}`;
        let created = false;
        let renamed = false;
        let fd = null;
        try {
            // Create exclusively with restrictive mode before writing any bytes so
            // pre-existing temp files or process umask cannot expose private content.
            const createMode = existingMode !== undefined ? existingMode : 0o666;
            fd = fs.openSync(tmpFile, 'wx', createMode);
            created = true;
            if (existingMode !== undefined && process.platform !== 'win32') {
                fs.fchmodSync(fd, existingMode);
            }
            fs.writeFileSync(fd, nextContent, 'utf8');
            fs.closeSync(fd);
            fd = null;
            fs.renameSync(tmpFile, outFile);
            renamed = true;
        } finally {
            if (fd !== null) {
                try {
                    fs.closeSync(fd);
                } catch {
                    // ignore close errors during unwind
                }
            }
            if (created && !renamed) {
                fs.rmSync(tmpFile, { force: true });
            }
        }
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
