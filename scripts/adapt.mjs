#!/usr/bin/env node
// @ts-check
/**
 * Claude Octopus multi-host adapter CLI and doctor inspector.
 *
 * Zero external dependencies (Node 20+ built-ins only). Reads config/adapters.json
 * and portable/OCTOPUS.md from the installed Octopus root.
 *
 * Usage:
 *   octopus adapt --list [--json]
 *   octopus adapt <host> [--project|--user] [--dry-run] [--target-dir <dir>] [--json]
 *   octopus adapt --help
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
    MAX_PORTABLE_INSTRUCTIONS_LINES,
    loadAdapterRegistry,
    resolveRepoRelativePath,
    validateAdapterRegistry,
} from './generate-compatibility-table.mjs';

const DEFAULT_ROOT = path.resolve(fileURLToPath(new URL('..', import.meta.url)));

export const ADAPTER_BEGIN_MARKER = '<!-- BEGIN CLAUDE-OCTOPUS ADAPTER -->';
export const ADAPTER_END_MARKER = '<!-- END CLAUDE-OCTOPUS ADAPTER -->';

/** @type {Record<string, string>} */
export const HOST_ALIASES = Object.freeze({
    claude: 'claude-code',
    'claude-code': 'claude-code',
    codex: 'codex',
    'codex-cli': 'codex',
    cursor: 'cursor',
    factory: 'factory',
    'factory-droid': 'factory',
    droid: 'factory',
    opencode: 'opencode',
    kilo: 'opencode',
    'opencode-kilo': 'opencode',
    copilot: 'copilot-cli',
    'copilot-cli': 'copilot-cli',
    'github-copilot': 'copilot-cli',
    'github-copilot-cli': 'copilot-cli',
    gemini: 'gemini-cli',
    'gemini-cli': 'gemini-cli',
    qwen: 'qwen-code',
    'qwen-code': 'qwen-code',
    devin: 'devin',
    pi: 'pi',
    omp: 'pi',
    'pi-omp': 'pi',
    windsurf: 'windsurf',
    cline: 'cline',
    antigravity: 'antigravity',
    agy: 'antigravity',
    goose: 'goose',
    kiro: 'kiro',
    zed: 'zed',
    amp: 'amp',
    junie: 'junie',
    jules: 'jules',
});

/**
 * Normalize a host name or alias to a canonical config/adapters.json id.
 * @param {string} raw
 * @returns {string | null}
 */
export function normalizeHostId(raw) {
    if (typeof raw !== 'string') {
        return null;
    }
    const key = raw.trim().toLowerCase().replace(/_/g, '-');
    if (!key) {
        return null;
    }
    return Object.prototype.hasOwnProperty.call(HOST_ALIASES, key) ? HOST_ALIASES[key] : null;
}

/**
 * Resolve the physical path of dirPath even when its leaf segments do not yet
 * exist (so symlinked ancestors such as /var -> /private/var on macOS match).
 * @param {string} dirPath
 * @returns {string}
 */
function resolveNearestRealPath(dirPath) {
    const resolved = path.resolve(dirPath);
    const tail = [];
    let probe = resolved;
    while (!fs.existsSync(probe)) {
        const parent = path.dirname(probe);
        if (parent === probe) {
            return resolved;
        }
        tail.unshift(path.basename(probe));
        probe = parent;
    }
    return path.join(fs.realpathSync(probe), ...tail);
}

/**
 * Resolve a relative path under baseDir while rejecting traversal, symlink
 * targets, and parent symlinks (including broken multi-hop chains) that escape
 * baseDir.
 * @param {string} baseDir
 * @param {string} relPath
 * @returns {string}
 */
export function resolveContainedTargetPath(baseDir, relPath) {
    if (typeof relPath !== 'string' || relPath.length === 0) {
        throw new Error('target path must be a non-empty string');
    }
    if (relPath.includes('\0') || path.isAbsolute(relPath) || /^[A-Za-z]:/.test(relPath)) {
        throw new Error(`target path must be relative: ${relPath}`);
    }
    const baseResolved = path.resolve(baseDir);
    const baseReal = resolveNearestRealPath(baseResolved);
    const candidate = path.resolve(baseResolved, relPath);
    const rel = path.relative(baseResolved, candidate);
    if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) {
        throw new Error(`target path escapes base directory: ${relPath}`);
    }

    // Walk segments so neither an existing parent symlink chain nor a target symlink can escape baseReal.
    const segments = rel.split(path.sep);
    let current = baseReal;
    for (let idx = 0; idx < segments.length; idx += 1) {
        const seg = segments[idx];
        const isLast = idx === segments.length - 1;
        current = path.join(current, seg);
        let hops = 0;
        while (true) {
            const lstat = fs.lstatSync(current, { throwIfNoEntry: false });
            if (!lstat) {
                break;
            }
            if (!lstat.isSymbolicLink()) {
                break;
            }
            if (isLast) {
                throw new Error(`refusing to overwrite symlink target: ${relPath}`);
            }
            hops += 1;
            if (hops > 16) {
                throw new Error(`symlink loop in target path: ${relPath}`);
            }
            const rawLink = fs.readlinkSync(current);
            const nextPath = path.resolve(path.dirname(current), rawLink);
            const nextReal = resolveNearestRealPath(nextPath);
            const escaped = path.relative(baseReal, nextReal);
            if (escaped.startsWith('..') || path.isAbsolute(escaped)) {
                throw new Error(`target path symlink escapes base directory: ${relPath}`);
            }
            current = nextReal;
        }
    }

    return current;
}

/**
 * Resolve the destination rule file path for a Tier 3 adapter.
 * @param {import('./generate-compatibility-table.mjs').AdapterEntry} adapter
 * @param {'project' | 'user'} scope
 * @param {string} projectDir
 * @param {string} homeDir
 * @returns {string}
 */
export function resolveTier3TargetPath(adapter, scope, projectDir, homeDir) {
    if (!adapter.rule_target) {
        throw new Error(`Adapter ${adapter.id} does not declare a rule_target`);
    }
    if (scope === 'project') {
        return resolveContainedTargetPath(projectDir, adapter.rule_target.project);
    }
    const userTarget = adapter.rule_target.user;
    if (!userTarget) {
        throw new Error(`${adapter.name} (${adapter.id}) does not support --user scope; use --project (${adapter.rule_target.project})`);
    }
    if (!userTarget.startsWith('~/')) {
        throw new Error(`Unsupported user rule_target format for ${adapter.id}: ${userTarget}`);
    }
    const relHome = userTarget.slice(2);
    return resolveContainedTargetPath(homeDir, relHome);
}

/**
 * Render the marker-delimited portable rule block with <OCTOPUS_ROOT> resolved.
 * @param {string} portableMarkdown
 * @param {string} resolvedRoot
 * @returns {string}
 */
export function renderRuleBlock(portableMarkdown, resolvedRoot) {
    const normalized = portableMarkdown.replace(/\r\n/g, '\n').trimEnd();
    const substituted = normalized.replaceAll('<OCTOPUS_ROOT>', () => resolvedRoot);
    return `${ADAPTER_BEGIN_MARKER}\n${substituted}\n${ADAPTER_END_MARKER}\n`;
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
        if (idx === -1) {
            return count;
        }
        count += 1;
        pos = idx + needle.length;
    }
}

/**
 * Splice a marker-delimited adapter block into existing file content.
 * Preserves surrounding user prose and CRLF line endings; rejects duplicate or
 * malformed markers.
 * @param {string | null} existingContent
 * @param {string} renderedBlock
 * @returns {{ content: string, action: 'create' | 'update' | 'unchanged' }}
 */
export function spliceRuleBlock(existingContent, renderedBlock) {
    const blockLf = renderedBlock.replace(/\r\n/g, '\n');
    if (existingContent === null) {
        return { content: blockLf, action: 'create' };
    }

    const usesCrlf = existingContent.includes('\r\n');
    const normalized = existingContent.replace(/\r\n/g, '\n');
    const beginCount = countOccurrences(normalized, ADAPTER_BEGIN_MARKER);
    const endCount = countOccurrences(normalized, ADAPTER_END_MARKER);

    if (beginCount === 0 && endCount === 0) {
        const trimmed = normalized.replace(/\n+$/, '');
        const combinedLf = trimmed.length > 0 ? `${trimmed}\n\n${blockLf}` : blockLf;
        const output = usesCrlf ? combinedLf.replace(/\n/g, '\r\n') : combinedLf;
        return { content: output, action: 'update' };
    }

    if (beginCount !== 1 || endCount !== 1) {
        throw new Error(
            `Malformed adapter markers: expected one begin/end pair, found ${beginCount} begin and ${endCount} end`,
        );
    }

    const startIdx = normalized.indexOf(ADAPTER_BEGIN_MARKER);
    const endIdx = normalized.indexOf(ADAPTER_END_MARKER);
    if (endIdx < startIdx) {
        throw new Error('Malformed adapter markers: end marker appears before begin marker');
    }

    const afterEndIdx = endIdx + ADAPTER_END_MARKER.length;
    const before = normalized.slice(0, startIdx);
    let after = normalized.slice(afterEndIdx);
    if (after.startsWith('\n')) {
        after = after.slice(1);
    }
    const combinedLf = `${before}${blockLf}${after}`;
    const output = usesCrlf ? combinedLf.replace(/\n/g, '\r\n') : combinedLf;
    return {
        content: output,
        action: output === existingContent ? 'unchanged' : 'update',
    };
}

/**
 * Atomically write content to targetPath while preserving restrictive modes on
 * existing files and avoiding pre-existing temp-file races.
 * @param {string} targetPath
 * @param {string} content
 */
export function writeFileAtomicallyPreservingMode(targetPath, content) {
    fs.mkdirSync(path.dirname(targetPath), { recursive: true });
    const existingStat = fs.statSync(targetPath, { throwIfNoEntry: false });
    const existingMode = existingStat ? (existingStat.mode & 0o7777) : null;
    const createMode = existingMode !== null ? existingMode : 0o644;
    const tmpFile = path.join(
        path.dirname(targetPath),
        `.${path.basename(targetPath)}.tmp.${process.pid}.${crypto.randomBytes(6).toString('hex')}`,
    );
    let fd = null;
    let created = false;
    try {
        fd = fs.openSync(tmpFile, 'wx', createMode);
        created = true;
        if (existingMode !== null && process.platform !== 'win32') {
            fs.fchmodSync(fd, existingMode);
        }
        const buf = Buffer.from(content, 'utf8');
        let offset = 0;
        while (offset < buf.length) {
            offset += fs.writeSync(fd, buf, offset, buf.length - offset);
        }
        fs.closeSync(fd);
        fd = null;
        fs.renameSync(tmpFile, targetPath);
        created = false;
    } finally {
        if (fd !== null) {
            try {
                fs.closeSync(fd);
            } catch {
                // Best-effort close on error.
            }
        }
        if (created) {
            try {
                fs.rmSync(tmpFile, { force: true });
            } catch {
                // Best-effort temp cleanup.
            }
        }
    }
}

/**
 * Sanitize a field for single-line TSV output consumed by scripts/lib/doctor.sh.
 * @param {string} value
 * @returns {string}
 */
function tsvSafe(value) {
    return String(value).replace(/[\t\r\n]+/g, ' ').trim();
}

/**
 * Build structured Doctor checks for one host adapter.
 * @param {string} root
 * @param {string} rawHost
 * @param {{ projectDir?: string, homeDir?: string }} [opts]
 * @returns {{ host: string, checks: Array<{ name: string, category: string, status: 'pass' | 'warn' | 'fail' | 'info', message: string, detail: string }> }}
 */
export function inspectHostAdapter(root, rawHost, opts = {}) {
    const resolvedRoot = path.resolve(root);
    const projectDir = path.resolve(opts.projectDir || process.cwd());
    const homeDir = path.resolve(opts.homeDir || process.env.HOME || os.homedir());
    const canonical = normalizeHostId(rawHost);
    if (!canonical) {
        throw new Error(`Unknown host: ${rawHost}`);
    }

    const registry = loadAdapterRegistry(resolvedRoot);
    validateAdapterRegistry(resolvedRoot, registry);
    const adapter = registry.adapters.find((a) => a.id === canonical);
    if (!adapter) {
        throw new Error(`Host ${canonical} is not registered in config/adapters.json`);
    }

    /** @type {Array<{ name: string, category: string, status: 'pass' | 'warn' | 'fail' | 'info', message: string, detail: string }>} */
    const checks = [];

    checks.push({
        name: 'host-adapter-registry',
        category: 'installation',
        status: 'pass',
        message: `${adapter.name} (${adapter.id}) registered as Tier ${adapter.tier} (${adapter.integration_mode}, ${adapter.status})`,
        detail: `Invocation: ${adapter.invocation}`,
    });

    if (adapter.id === 'claude-code') {
        const hooksPath = adapter.hooks_manifest ? resolveRepoRelativePath(resolvedRoot, adapter.hooks_manifest) : null;
        if (hooksPath && fs.existsSync(hooksPath)) {
            checks.push({
                name: 'host-adapter-hooks',
                category: 'installation',
                status: 'pass',
                message: `Claude Code hook manifest present (${adapter.hooks_manifest})`,
                detail: hooksPath,
            });
        } else {
            checks.push({
                name: 'host-adapter-hooks',
                category: 'installation',
                status: 'fail',
                message: 'Claude Code hook manifest missing',
                detail: `Expected ${adapter.hooks_manifest || 'hooks/claude-hooks.json'}`,
            });
        }
    } else if (!adapter.bundled_hooks && adapter.hooks_manifest === null) {
        checks.push({
            name: 'host-adapter-hooks',
            category: 'installation',
            status: 'pass',
            message: `${adapter.name} stays hook-free (zero bundled hooks outside Claude Code)`,
            detail: 'Non-Claude hosts rely on CLI checks and explicit user approval.',
        });
    } else {
        checks.push({
            name: 'host-adapter-hooks',
            category: 'installation',
            status: 'fail',
            message: `${adapter.name} unexpectedly declares bundled hooks`,
            detail: 'Only Claude Code may bundle hook manifests.',
        });
    }

    if (adapter.manifest_paths.length > 0) {
        const missing = [];
        for (const rel of adapter.manifest_paths) {
            const abs = resolveRepoRelativePath(resolvedRoot, rel);
            if (!fs.existsSync(abs)) {
                missing.push(rel);
            }
        }
        if (missing.length === 0) {
            checks.push({
                name: 'host-adapter-manifests',
                category: 'installation',
                status: 'pass',
                message: `All ${adapter.manifest_paths.length} manifest file(s) present for ${adapter.name}`,
                detail: adapter.manifest_paths.join(', '),
            });
        } else if (!adapter.implemented) {
            checks.push({
                name: 'host-adapter-manifests',
                category: 'installation',
                status: 'info',
                message: `${adapter.name} manifest is planned (${missing.join(', ')})`,
                detail: adapter.notes,
            });
        } else {
            checks.push({
                name: 'host-adapter-manifests',
                category: 'installation',
                status: 'fail',
                message: `Missing manifest file(s) for ${adapter.name}: ${missing.join(', ')}`,
                detail: `Root: ${resolvedRoot}`,
            });
        }
    }

    if (adapter.context_file) {
        const ctxAbs = resolveRepoRelativePath(resolvedRoot, adapter.context_file);
        if (fs.existsSync(ctxAbs)) {
            const raw = fs.readFileSync(ctxAbs, 'utf8').replace(/\r\n/g, '\n');
            const lineCount = raw.endsWith('\n') ? raw.slice(0, -1).split('\n').length : raw.split('\n').length;
            const withinBudget = lineCount <= MAX_PORTABLE_INSTRUCTIONS_LINES;
            checks.push({
                name: 'host-adapter-context',
                category: 'installation',
                status: withinBudget ? 'pass' : 'fail',
                message: `Portable instructions ${adapter.context_file} (${lineCount}/${MAX_PORTABLE_INSTRUCTIONS_LINES} lines)`,
                detail: ctxAbs,
            });
        } else {
            checks.push({
                name: 'host-adapter-context',
                category: 'installation',
                status: 'fail',
                message: `Portable instructions missing: ${adapter.context_file}`,
                detail: ctxAbs,
            });
        }
    }

    if (adapter.tier === 3 && adapter.rule_target) {
        let projectTarget = null;
        let userTarget = null;
        let pathError = null;
        try {
            projectTarget = resolveTier3TargetPath(adapter, 'project', projectDir, homeDir);
        } catch (e) {
            pathError = e instanceof Error ? e.message : String(e);
        }
        if (adapter.rule_target.user) {
            try {
                userTarget = resolveTier3TargetPath(adapter, 'user', projectDir, homeDir);
            } catch (e) {
                if (!pathError) {
                    pathError = e instanceof Error ? e.message : String(e);
                }
            }
        }
        /** @param {string | null} filePath @returns {'valid' | 'malformed' | 'absent'} */
        const inspectMarkerState = (filePath) => {
            if (!filePath) {
                return 'absent';
            }
            const st = fs.lstatSync(filePath, { throwIfNoEntry: false });
            if (!st || !st.isFile()) {
                return 'absent';
            }
            try {
                const txt = fs.readFileSync(filePath, 'utf8').replace(/\r\n/g, '\n');
                const beginCount = countOccurrences(txt, ADAPTER_BEGIN_MARKER);
                const endCount = countOccurrences(txt, ADAPTER_END_MARKER);
                if (beginCount === 0 && endCount === 0) {
                    return 'absent';
                }
                if (beginCount === 1 && endCount === 1 && txt.indexOf(ADAPTER_BEGIN_MARKER) < txt.indexOf(ADAPTER_END_MARKER)) {
                    return 'valid';
                }
                return 'malformed';
            } catch {
                return 'absent';
            }
        };
        const projectState = inspectMarkerState(projectTarget);
        const userState = inspectMarkerState(userTarget);
        if (pathError) {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} rule target path is unsafe`,
                detail: pathError,
            });
        } else if (projectState === 'malformed') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} project rule file has malformed adapter markers`,
                detail: projectTarget || adapter.rule_target.project,
            });
        } else if (userState === 'malformed') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} user rule file has malformed adapter markers`,
                detail: userTarget || adapter.rule_target.user || '',
            });
        } else if (projectState === 'valid') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'pass',
                message: `${adapter.name} project rule file is adapted`,
                detail: projectTarget || adapter.rule_target.project,
            });
        } else if (userState === 'valid') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'pass',
                message: `${adapter.name} user rule file is adapted`,
                detail: userTarget || adapter.rule_target.user || '',
            });
        } else {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'info',
                message: `${adapter.name} rule file not yet installed`,
                detail: `Run: octopus adapt ${adapter.id} --project (target: ${adapter.rule_target.project})`,
            });
        }
    }

    return { host: canonical, checks };
}

/**
 * Format usage text for octopus adapt.
 * @returns {string}
 */
export function adaptUsage() {
    return [
        'Usage: octopus adapt <host> [--project|--user] [--dry-run] [--target-dir <dir>] [--json]',
        '       octopus adapt --list [--json]',
        '',
        'Options:',
        '  --project           Target project-scoped rule file for Tier 3 hosts (default)',
        '  --user              Target user-scoped rule file for Tier 3 hosts (when supported)',
        '  --dry-run           Preview planned adapter actions without writing files',
        '  --target-dir <dir>  Project directory for --project rule targets (default: cwd)',
        '  --list              List all supported hosts by tier',
        '  --json              Emit machine-readable JSON output',
        '  -h, --help          Show this help',
    ].join('\n');
}

/**
 * Execute the adapt CLI with explicit argv.
 * @param {string[]} argv
 * @param {{ cwd?: string, homeDir?: string, stdout?: (s: string) => void, stderr?: (s: string) => void }} [io]
 * @returns {number}
 */
export function main(argv, io = {}) {
    const out = io.stdout || ((s) => process.stdout.write(s));
    const err = io.stderr || ((s) => process.stderr.write(s));
    const cwd = path.resolve(io.cwd || process.cwd());
    const homeDir = path.resolve(io.homeDir || process.env.HOME || os.homedir());

    let root = DEFAULT_ROOT;
    let projectDir = cwd;
    let scope = /** @type {'project' | 'user' | null} */ (null);
    let dryRun = false;
    let listMode = false;
    let jsonMode = false;
    let tsvMode = false;
    let doctorHost = /** @type {string | null} */ (null);
    /** @type {string[]} */
    const positional = [];

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        if (arg === '--help' || arg === '-h') {
            out(`${adaptUsage()}\n`);
            return 0;
        }
        if (arg === '--list') {
            listMode = true;
        } else if (arg === '--project') {
            if (scope === 'user') {
                err('Error: --project and --user are mutually exclusive\n');
                return 2;
            }
            scope = 'project';
        } else if (arg === '--user') {
            if (scope === 'project') {
                err('Error: --project and --user are mutually exclusive\n');
                return 2;
            }
            scope = 'user';
        } else if (arg === '--dry-run') {
            dryRun = true;
        } else if (arg === '--json') {
            jsonMode = true;
        } else if (arg === '--tsv') {
            tsvMode = true;
        } else if (arg === '--root') {
            const val = argv[i + 1];
            if (!val || val.startsWith('-')) {
                err('Error: --root requires a directory path\n');
                return 2;
            }
            root = path.resolve(val);
            i += 1;
        } else if (arg.startsWith('--root=')) {
            const val = arg.slice('--root='.length);
            if (!val) {
                err('Error: --root requires a directory path\n');
                return 2;
            }
            root = path.resolve(val);
        } else if (arg === '--target-dir' || arg === '--project-dir') {
            const val = argv[i + 1];
            if (!val || val.startsWith('-')) {
                err(`Error: ${arg} requires a directory path\n`);
                return 2;
            }
            projectDir = path.resolve(val);
            i += 1;
        } else if (arg.startsWith('--target-dir=') || arg.startsWith('--project-dir=')) {
            const val = arg.slice(arg.indexOf('=') + 1);
            if (!val) {
                err(`Error: ${arg.slice(0, arg.indexOf('='))} requires a directory path\n`);
                return 2;
            }
            projectDir = path.resolve(val);
        } else if (arg === '--doctor-host') {
            const val = argv[i + 1];
            if (!val || val.startsWith('-')) {
                err('Error: --doctor-host requires a host name\n');
                return 2;
            }
            doctorHost = val;
            i += 1;
        } else if (arg.startsWith('--doctor-host=')) {
            const val = arg.slice('--doctor-host='.length);
            if (!val) {
                err('Error: --doctor-host requires a host name\n');
                return 2;
            }
            doctorHost = val;
        } else if (arg.startsWith('-')) {
            err(`Unknown adapt option: ${arg}\n${adaptUsage()}\n`);
            return 2;
        } else {
            positional.push(arg);
        }
    }

    const physicalRoot = fs.existsSync(root) ? fs.realpathSync(root) : root;

    if (doctorHost !== null) {
        try {
            const report = inspectHostAdapter(physicalRoot, doctorHost, { projectDir, homeDir });
            if (jsonMode) {
                out(`${JSON.stringify(report, null, 2)}\n`);
            } else if (tsvMode) {
                for (const c of report.checks) {
                    out(`${tsvSafe(c.name)}\t${tsvSafe(c.category)}\t${tsvSafe(c.status)}\t${tsvSafe(c.message)}\t${tsvSafe(c.detail)}\n`);
                }
            } else {
                for (const c of report.checks) {
                    out(`[${c.status}] ${c.name}: ${c.message}\n`);
                }
            }
            return 0;
        } catch (e) {
            err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
            return 2;
        }
    }

    let registry;
    try {
        registry = loadAdapterRegistry(physicalRoot);
        validateAdapterRegistry(physicalRoot, registry);
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
    }

    if (listMode) {
        if (positional.length > 0 || scope !== null) {
            err(`Error: --list cannot be combined with a host or scope flag\n${adaptUsage()}\n`);
            return 2;
        }
        if (jsonMode) {
            out(`${JSON.stringify({ root: physicalRoot, adapters: registry.adapters }, null, 2)}\n`);
            return 0;
        }
        out(`Octopus root: ${physicalRoot}\n`);
        for (const tier of [1, 2, 3]) {
            out(`\nTier ${tier}: ${registry.tiers[String(tier)]}\n`);
            for (const a of registry.adapters.filter((x) => x.tier === tier)) {
                const target = a.tier === 3 && a.rule_target
                    ? a.rule_target.project
                    : (a.manifest_paths.join(', ') || 'none');
                out(`  - ${a.id.padEnd(13)} ${a.name.padEnd(20)} [${a.status}] (${target})\n`);
            }
        }
        return 0;
    }

    if (positional.length === 0) {
        err(`Error: missing <host> argument\n${adaptUsage()}\n`);
        return 2;
    }
    if (positional.length > 1) {
        err(`Error: expected a single <host> argument, got: ${positional.join(', ')}\n${adaptUsage()}\n`);
        return 2;
    }

    const requestedHost = positional[0];
    const canonical = normalizeHostId(requestedHost);
    if (!canonical) {
        err(`Unknown host: ${requestedHost}\nRun "octopus adapt --list" to see supported hosts.\n`);
        return 2;
    }

    const adapter = registry.adapters.find((a) => a.id === canonical);
    if (!adapter) {
        err(`Host ${canonical} is not present in config/adapters.json\n`);
        return 1;
    }

    const effectiveScope = scope || 'project';

    if (adapter.tier === 1 || adapter.tier === 2) {
        const manifests = adapter.manifest_paths.map((rel) => {
            const abs = resolveRepoRelativePath(physicalRoot, rel);
            return { path: rel, absolute_path: abs, exists: fs.existsSync(abs) };
        });
        const result = {
            host: adapter.id,
            name: adapter.name,
            tier: adapter.tier,
            integration_mode: adapter.integration_mode,
            status: adapter.status,
            bundled_hooks: adapter.bundled_hooks,
            scope: effectiveScope,
            dry_run: dryRun,
            written: false,
            action: 'inspect',
            root: physicalRoot,
            invocation: adapter.invocation,
            portable_instructions: adapter.context_file ? resolveRepoRelativePath(physicalRoot, adapter.context_file) : null,
            manifests,
            notes: adapter.notes,
        };
        if (jsonMode) {
            out(`${JSON.stringify(result, null, 2)}\n`);
            return 0;
        }
        out(`Host: ${adapter.name} (${adapter.id}) - Tier ${adapter.tier} (${adapter.integration_mode}, ${adapter.status})\n`);
        out(`Octopus root: ${physicalRoot}\n`);
        out(`Bundled hooks: ${adapter.bundled_hooks ? adapter.hooks_manifest : 'none'}\n`);
        out(`Invocation: ${adapter.invocation}\n`);
        if (manifests.length > 0) {
            out('Manifests:\n');
            for (const m of manifests) {
                out(`  - ${m.path} (${m.exists ? 'present' : 'planned'})\n`);
            }
        }
        if (result.portable_instructions) {
            out(`Portable instructions: ${result.portable_instructions}\n`);
        }
        out(`Notes: ${adapter.notes}\n`);
        return 0;
    }

    // Tier 3: marker-delimited rule file (project or user scope).
    let targetPath;
    try {
        targetPath = resolveTier3TargetPath(adapter, effectiveScope, projectDir, homeDir);
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
    }

    const portableAbs = resolveRepoRelativePath(physicalRoot, adapter.context_file || registry.portable_instructions);
    const portableMd = fs.readFileSync(portableAbs, 'utf8');
    const block = renderRuleBlock(portableMd, physicalRoot);

    const targetStat = fs.lstatSync(targetPath, { throwIfNoEntry: false });
    if (targetStat) {
        if (targetStat.isSymbolicLink()) {
            err(`Error: refusing to overwrite symlink target: ${targetPath}\n`);
            return 1;
        }
        if (!targetStat.isFile()) {
            err(`Error: target path is not a regular file: ${targetPath}\n`);
            return 1;
        }
    }
    const existingContent = targetStat ? fs.readFileSync(targetPath, 'utf8') : null;
    let spliced;
    try {
        spliced = spliceRuleBlock(existingContent, block);
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
    }

    let written = false;
    if (!dryRun && spliced.action !== 'unchanged') {
        try {
            writeFileAtomicallyPreservingMode(targetPath, spliced.content);
            written = true;
        } catch (e) {
            err(`Error writing ${targetPath}: ${e instanceof Error ? e.message : String(e)}\n`);
            return 1;
        }
    }

    const result = {
        host: adapter.id,
        name: adapter.name,
        tier: adapter.tier,
        integration_mode: adapter.integration_mode,
        status: adapter.status,
        bundled_hooks: false,
        scope: effectiveScope,
        dry_run: dryRun,
        written,
        action: spliced.action,
        root: physicalRoot,
        target_path: targetPath,
        invocation: adapter.invocation,
    };

    if (jsonMode) {
        out(`${JSON.stringify(result, null, 2)}\n`);
        return 0;
    }

    if (dryRun) {
        out(`[dry-run] ${adapter.name} (${adapter.id}, ${effectiveScope}): would ${spliced.action} ${targetPath}\n`);
        out(`Octopus root: ${physicalRoot}\n`);
        out(`Bundled hooks: none\n`);
    } else if (spliced.action === 'unchanged') {
        out(`${adapter.name} (${adapter.id}, ${effectiveScope}): already up to date at ${targetPath}\n`);
    } else {
        out(`${adapter.name} (${adapter.id}, ${effectiveScope}): ${spliced.action}d ${targetPath}\n`);
    }
    return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    const code = main(process.argv.slice(2));
    process.exit(code);
}
