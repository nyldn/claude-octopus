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
const UTF8_DECODER = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const CAN_USE_PROC_SELF_FD = process.platform === 'linux' && fs.existsSync('/proc/self/fd');
const O_RDONLY = fs.constants.O_RDONLY || 0;
const O_WRONLY = fs.constants.O_WRONLY || 0;
const O_CREAT = fs.constants.O_CREAT || 0;
const O_EXCL = fs.constants.O_EXCL || 0;
const O_NOFOLLOW = fs.constants.O_NOFOLLOW || 0;
const O_DIRECTORY = fs.constants.O_DIRECTORY || 0;
const O_NONBLOCK = fs.constants.O_NONBLOCK || 0;
const LINUX_O_PATH = (() => {
    if (process.platform !== 'linux') {
        return 0;
    }
    const candidate = typeof fs.constants.O_PATH === 'number'
        ? fs.constants.O_PATH
        : (['x64', 'arm64', 'ia32', 'arm', 'riscv64', 'ppc64', 's390x'].includes(process.arch) ? 0x200000 : 0);
    if (!candidate) {
        return 0;
    }
    try {
        const fd = fs.openSync('/', candidate | O_DIRECTORY);
        fs.closeSync(fd);
        return candidate;
    } catch {
        return 0;
    }
})();
const LINUX_DIR_OPEN_FLAGS = (LINUX_O_PATH || O_RDONLY) | O_DIRECTORY | O_NOFOLLOW;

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
    // Use locale-independent ASCII whitespace trimming and ASCII A-Z case folding
    // to match scripts/lib/host-runtime.sh under LC_ALL=C.
    const key = raw
        .replace(/^[ \t\r\n\f\v]+|[ \t\r\n\f\v]+$/g, '')
        .replace(/[A-Z]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 32))
        .replace(/_/g, '-');
    if (!key) {
        return null;
    }
    return Object.prototype.hasOwnProperty.call(HOST_ALIASES, key) ? HOST_ALIASES[key] : null;
}

/**
 * Return true if a `path.relative()` result escapes its base directory (a
 * complete `..` component or an absolute/cross-drive path). Valid names that
 * merely start with two dots (such as `..shared-rules`) return false.
 * @param {string} rel
 * @param {typeof path.posix | typeof path.win32} [pathApi]
 * @returns {boolean}
 */
export function isEscapingRelative(rel, pathApi = path) {
    if (pathApi.sep === '\\') {
        return rel === '..' || rel.startsWith('..\\') || rel.startsWith('../') || pathApi.isAbsolute(rel) || /^[A-Za-z]:/.test(rel);
    }
    return rel === '..' || rel.startsWith('../') || pathApi.isAbsolute(rel);
}

/**
 * Resolve a symlink target relative to the symlink's full path while preserving
 * the containing Windows drive on drive-relative rooted targets (`\dir`).
 * @param {string} linkPath
 * @param {string} rawLink
 * @param {typeof path.posix | typeof path.win32} [pathApi]
 * @returns {string}
 */
export function resolveSymlinkTargetPath(linkPath, rawLink, pathApi = path) {
    if (!pathApi.isAbsolute(rawLink)) {
        return `${pathApi.dirname(linkPath)}${pathApi.sep}${rawLink}`;
    }
    const linkRoot = pathApi.parse(rawLink).root;
    const parentRoot = pathApi.parse(linkPath).root;
    if (linkRoot.length === 1 && parentRoot.length > 1) {
        return `${parentRoot}${rawLink.slice(linkRoot.length)}`;
    }
    return rawLink;
}

/**
 * Join a relative CLI argument onto a base directory without lexically
 * collapsing `..` segments before filesystem symlink resolution.
 * @param {string} base
 * @param {string} val
 * @returns {string}
 */
function joinRawPath(base, val) {
    return path.isAbsolute(val) ? val : `${base}${path.sep}${val}`;
}

/**
 * Resolve the physical path of dirPath using OS-equivalent left-to-right
 * component traversal: symlinks are expanded BEFORE collapsing subsequent `..`
 * segments, existing non-directories cannot be traversed further (ENOTDIR),
 * `..` cannot traverse through non-existent components, absolute cross-drive
 * links update the active root, dangling symlink ancestors are detected via
 * lstatSync, and symlink traversal is bounded to maxHops.
 * @param {string} dirPath
 * @param {number} [maxHops]
 * @param {{ pathApi?: typeof path.posix, fsApi?: Pick<typeof fs, 'lstatSync' | 'readlinkSync'>, cwd?: string }} [env]
 * @returns {string}
 */
export function resolveNearestRealPath(dirPath, maxHops = 16, env = {}) {
    const pathApi = env.pathApi || path;
    const fsApi = env.fsApi || fs;
    const baseCwd = env.cwd || process.cwd();
    const absInput = pathApi.isAbsolute(dirPath) ? dirPath : `${baseCwd}${pathApi.sep}${dirPath}`;
    let currentRoot = pathApi.parse(absInput).root;
    const remainder = absInput.slice(currentRoot.length);
    const sepRe = pathApi.sep === '\\' ? /[\\/]+/ : /\/+/;
    /** @type {string[]} */
    const resolvedParts = [];
    let existingDepth = 0;
    /** @type {string[]} */
    const queue = remainder.split(sepRe).filter((s) => s.length > 0);
    let hops = 0;

    while (queue.length > 0) {
        const seg = /** @type {string} */ (queue.shift());
        if (seg === '') {
            continue;
        }
        if (seg === '.') {
            if (resolvedParts.length > existingDepth) {
                throw new Error(`cannot traverse '.' through non-existent directory: ${dirPath}`);
            }
            if (resolvedParts.length > 0) {
                const curDir = pathApi.join(currentRoot, ...resolvedParts);
                const dotProbe = curDir.endsWith(pathApi.sep) ? `${curDir}.` : `${curDir}${pathApi.sep}.`;
                fsApi.lstatSync(dotProbe);
            }
            continue;
        }
        if (seg === '..') {
            if (resolvedParts.length > existingDepth) {
                throw new Error(`cannot traverse '..' through non-existent directory: ${dirPath}`);
            }
            if (resolvedParts.length > 0) {
                const curDir = pathApi.join(currentRoot, ...resolvedParts);
                const dotProbe = curDir.endsWith(pathApi.sep) ? `${curDir}.` : `${curDir}${pathApi.sep}.`;
                fsApi.lstatSync(dotProbe);
                resolvedParts.pop();
                existingDepth = resolvedParts.length;
            }
            continue;
        }
        if (resolvedParts.length > existingDepth) {
            resolvedParts.push(seg);
            continue;
        }
        const probe = pathApi.join(currentRoot, ...resolvedParts, seg);
        const st = fsApi.lstatSync(probe, { throwIfNoEntry: false });
        if (!st) {
            resolvedParts.push(seg);
            continue;
        }
        if (st.isSymbolicLink()) {
            hops += 1;
            if (hops > maxHops) {
                throw new Error(`symlink loop resolving path: ${dirPath}`);
            }
            const rawLink = fsApi.readlinkSync(probe);
            if (pathApi.isAbsolute(rawLink)) {
                const linkRoot = pathApi.parse(rawLink).root;
                const linkParts = rawLink.slice(linkRoot.length).split(sepRe).filter((s) => s.length > 0);
                if (linkRoot.length > 1 || currentRoot.length <= 1) {
                    currentRoot = linkRoot;
                }
                resolvedParts.length = 0;
                existingDepth = 0;
                queue.unshift(...linkParts);
            } else {
                const linkParts = rawLink.split(sepRe).filter((s) => s.length > 0);
                queue.unshift(...linkParts);
            }
            continue;
        }
        if (!st.isDirectory() && queue.length > 0) {
            throw new Error(`path component is not a directory: ${probe}`);
        }
        resolvedParts.push(seg);
        existingDepth = resolvedParts.length;
    }

    return pathApi.join(currentRoot, ...resolvedParts);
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
    const baseReal = resolveNearestRealPath(baseDir);
    const candidate = path.resolve(baseReal, relPath);
    const rel = path.relative(baseReal, candidate);
    if (!rel || isEscapingRelative(rel)) {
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
            const nextPath = resolveSymlinkTargetPath(current, rawLink);
            const nextReal = resolveNearestRealPath(nextPath);
            const escaped = path.relative(baseReal, nextReal);
            if (isEscapingRelative(escaped)) {
                throw new Error(`target path symlink escapes base directory: ${relPath}`);
            }
            current = nextReal;
        }
    }

    return current;
}

/**
 * Resolve a relative path under baseDir and return validated segments without
 * creating directories.
 * @param {string} baseDir
 * @param {string} relPath
 * @returns {{ baseReal: string, parentSegments: string[], leaf: string, displayPath: string }}
 */
function parseContainedRelativePath(baseDir, relPath) {
    if (typeof relPath !== 'string' || relPath.length === 0) {
        throw new Error('target path must be a non-empty string');
    }
    if (relPath.includes('\0') || path.isAbsolute(relPath) || /^[A-Za-z]:/.test(relPath)) {
        throw new Error(`target path must be relative: ${relPath}`);
    }
    const baseReal = resolveNearestRealPath(baseDir);
    const candidate = path.resolve(baseReal, relPath);
    const rel = path.relative(baseReal, candidate);
    if (!rel || isEscapingRelative(rel)) {
        throw new Error(`target path escapes base directory: ${relPath}`);
    }
    const segments = rel.split(path.sep);
    const leaf = segments[segments.length - 1];
    const parentSegments = segments.slice(0, -1);
    return {
        baseReal,
        parentSegments,
        leaf,
        displayPath: path.join(baseReal, ...segments),
    };
}

/**
 * Anchor operations on a contained target file inside its verified parent
 * directory. On Linux, walks and commits through /proc/self/fd/<dirFd> with
 * O_DIRECTORY | O_NOFOLLOW so parent swaps cannot invalidate containment.
 * On other platforms, walks parent directories without following symlinks and
 * re-verifies parent realpath/inode invariants before commit.
 * @template T
 * @param {string} baseDir
 * @param {string} relPath
 * @param {{ createDirs: boolean }} opts
 * @param {(anchored: {
 *   exists: boolean,
 *   dirPrefix: string | null,
 *   leaf: string,
 *   displayPath: string,
 *   verifyBeforeCommit: () => void,
 * }) => T} fn
 * @returns {T}
 */
function withAnchoredTarget(baseDir, relPath, opts, fn) {
    const parsed = parseContainedRelativePath(baseDir, relPath);
    const { baseReal, parentSegments, leaf, displayPath } = parsed;

    if (CAN_USE_PROC_SELF_FD) {
        if (!fs.existsSync(baseReal)) {
            if (!opts.createDirs) {
                return fn({ exists: false, dirPrefix: null, leaf, displayPath, verifyBeforeCommit: () => {} });
            }
            fs.mkdirSync(baseReal, { recursive: true });
        }
        const openBaseFd = () => {
            const fd = fs.openSync(baseReal, LINUX_DIR_OPEN_FLAGS);
            try {
                const anchoredBaseReal = fs.realpathSync(`/proc/self/fd/${fd}`);
                if (anchoredBaseReal !== baseReal) {
                    throw new Error(`base directory changed during containment anchoring: ${baseDir}`);
                }
                return fd;
            } catch (err) {
                fs.closeSync(fd);
                throw err;
            }
        };
        let curFd = openBaseFd();
        let curPath = baseReal;
        const pending = [...parentSegments];
        let hops = 0;
        const maxHops = 16;
        try {
            while (pending.length > 0) {
                const seg = /** @type {string} */ (pending.shift());
                if (seg === '' || seg === '.') {
                    continue;
                }
                if (seg === '..') {
                    const parentOfCur = path.dirname(curPath);
                    const relParent = path.relative(baseReal, parentOfCur);
                    if (isEscapingRelative(relParent)) {
                        throw new Error(`target path symlink escapes base directory: ${relPath}`);
                    }
                    const resetFd = openBaseFd();
                    fs.closeSync(curFd);
                    curFd = resetFd;
                    curPath = baseReal;
                    if (relParent) {
                        pending.unshift(...relParent.split(path.sep));
                    }
                    continue;
                }

                const segPath = `/proc/self/fd/${curFd}/${seg}`;
                let nextFd;
                try {
                    nextFd = fs.openSync(segPath, LINUX_DIR_OPEN_FLAGS);
                } catch (e) {
                    const code = /** @type {NodeJS.ErrnoException} */ (e).code;
                    if (code === 'ENOENT') {
                        if (!opts.createDirs) {
                            return fn({
                                exists: false,
                                dirPrefix: null,
                                leaf,
                                displayPath: path.join(curPath, seg, ...pending, leaf),
                                verifyBeforeCommit: () => {},
                            });
                        }
                        try {
                            fs.mkdirSync(segPath);
                        } catch (mkdirErr) {
                            if (/** @type {NodeJS.ErrnoException} */ (mkdirErr).code !== 'EEXIST') {
                                throw mkdirErr;
                            }
                        }
                        try {
                            nextFd = fs.openSync(segPath, LINUX_DIR_OPEN_FLAGS);
                        } catch (reopenErr) {
                            const rcode = /** @type {NodeJS.ErrnoException} */ (reopenErr).code;
                            if (rcode === 'ELOOP' || rcode === 'ENOTDIR') {
                                const rst = fs.lstatSync(segPath, { throwIfNoEntry: false });
                                if (rst && rst.isSymbolicLink()) {
                                    pending.unshift(seg);
                                    continue;
                                }
                                throw new Error(`target path parent is not a directory: ${relPath}`);
                            }
                            throw reopenErr;
                        }
                    } else if (code === 'ELOOP' || code === 'ENOTDIR') {
                        const lst = fs.lstatSync(segPath, { throwIfNoEntry: false });
                        if (!lst || !lst.isSymbolicLink()) {
                            throw new Error(`target path parent is not a directory: ${relPath}`);
                        }
                        hops += 1;
                        if (hops > maxHops) {
                            throw new Error(`symlink loop in target path: ${relPath}`);
                        }
                        const rawLink = fs.readlinkSync(segPath);
                        const linkCandidate = resolveSymlinkTargetPath(path.join(curPath, seg), rawLink);
                        const linkTargetReal = resolveNearestRealPath(linkCandidate, maxHops);
                        const relToBase = path.relative(baseReal, linkTargetReal);
                        if (isEscapingRelative(relToBase)) {
                            throw new Error(`target path symlink escapes base directory: ${relPath}`);
                        }
                        const resetFd = openBaseFd();
                        fs.closeSync(curFd);
                        curFd = resetFd;
                        curPath = baseReal;
                        if (relToBase) {
                            pending.unshift(...relToBase.split(path.sep));
                        }
                        continue;
                    } else {
                        throw e;
                    }
                }
                let nextReal;
                try {
                    nextReal = fs.realpathSync(`/proc/self/fd/${nextFd}`);
                    const relNext = path.relative(baseReal, nextReal);
                    if (isEscapingRelative(relNext)) {
                        throw new Error(`target path symlink escapes base directory: ${relPath}`);
                    }
                } catch (valErr) {
                    try {
                        fs.closeSync(nextFd);
                    } catch {
                        // Best-effort close on validation failure.
                    }
                    throw valErr;
                }
                fs.closeSync(curFd);
                curFd = nextFd;
                curPath = nextReal;
            }
            const dirPrefix = `/proc/self/fd/${curFd}`;
            const finalDisplayPath = path.join(curPath, leaf);
            return fn({
                exists: true,
                dirPrefix,
                leaf,
                displayPath: finalDisplayPath,
                verifyBeforeCommit: () => {
                    const anchoredParentReal = fs.realpathSync(dirPrefix);
                    const relAnchored = path.relative(baseReal, anchoredParentReal);
                    if (isEscapingRelative(relAnchored)) {
                        throw new Error(`parent directory escaped containment during write: ${relPath}`);
                    }
                    const leafStat = fs.lstatSync(`${dirPrefix}/${leaf}`, { throwIfNoEntry: false });
                    if (leafStat && leafStat.isSymbolicLink()) {
                        throw new Error(`refusing to overwrite symlink target: ${finalDisplayPath}`);
                    }
                    if (leafStat && !leafStat.isFile()) {
                        throw new Error(`target path is not a regular file: ${finalDisplayPath}`);
                    }
                },
            });
        } finally {
            fs.closeSync(curFd);
        }
    }

    // Non-Linux fallback (macOS / Windows): step through each parent component,
    // follow contained parent symlinks hop-by-hop (rejecting escapes/loops), and
    // re-verify realpath + parent inode on commit.
    let current = baseReal;
    if (!fs.existsSync(current)) {
        if (!opts.createDirs) {
            return fn({ exists: false, dirPrefix: null, leaf, displayPath, verifyBeforeCommit: () => {} });
        }
        fs.mkdirSync(current, { recursive: true });
    }
    const baseVerifiedReal = fs.realpathSync(current);
    current = baseVerifiedReal;
    const pendingFallback = [...parentSegments];
    let fallbackHops = 0;
    const maxFallbackHops = 16;
    while (pendingFallback.length > 0) {
        const seg = /** @type {string} */ (pendingFallback.shift());
        if (seg === '' || seg === '.') {
            continue;
        }
        if (seg === '..') {
            const parentOfCur = path.dirname(current);
            const relParent = path.relative(baseVerifiedReal, parentOfCur);
            if (isEscapingRelative(relParent)) {
                throw new Error(`target path symlink escapes base directory: ${relPath}`);
            }
            current = parentOfCur;
            continue;
        }
        const nextPath = path.join(current, seg);
        let st = fs.lstatSync(nextPath, { throwIfNoEntry: false });
        if (!st) {
            if (!opts.createDirs) {
                return fn({
                    exists: false,
                    dirPrefix: null,
                    leaf,
                    displayPath: path.join(current, seg, ...pendingFallback, leaf),
                    verifyBeforeCommit: () => {},
                });
            }
            try {
                fs.mkdirSync(nextPath);
            } catch (mkdirErr) {
                if (/** @type {NodeJS.ErrnoException} */ (mkdirErr).code !== 'EEXIST') {
                    throw mkdirErr;
                }
            }
            st = fs.lstatSync(nextPath, { throwIfNoEntry: false });
        }
        if (!st) {
            throw new Error(`unable to create parent directory for ${relPath}`);
        }
        if (st.isSymbolicLink()) {
            fallbackHops += 1;
            if (fallbackHops > maxFallbackHops) {
                throw new Error(`symlink loop in target path: ${relPath}`);
            }
            const rawLink = fs.readlinkSync(nextPath);
            const linkCandidate = resolveSymlinkTargetPath(nextPath, rawLink);
            const linkTargetReal = resolveNearestRealPath(linkCandidate, maxFallbackHops);
            const relToBase = path.relative(baseVerifiedReal, linkTargetReal);
            if (isEscapingRelative(relToBase)) {
                throw new Error(`target path symlink escapes base directory: ${relPath}`);
            }
            current = baseVerifiedReal;
            if (relToBase) {
                pendingFallback.unshift(...relToBase.split(path.sep));
            }
            continue;
        }
        if (!st.isDirectory()) {
            throw new Error(`target path parent is not a directory: ${relPath}`);
        }
        const curReal = fs.realpathSync(nextPath);
        const relCheck = path.relative(baseVerifiedReal, curReal);
        if (isEscapingRelative(relCheck)) {
            throw new Error(`target path symlink escapes base directory: ${relPath}`);
        }
        current = curReal;
    }
    const parentStat = fs.lstatSync(current);
    const parentReal = fs.realpathSync(current);
    return fn({
        exists: true,
        dirPrefix: parentReal,
        leaf,
        displayPath: path.join(parentReal, leaf),
        verifyBeforeCommit: () => {
            const recheckStat = fs.lstatSync(parentReal);
            const recheckReal = fs.realpathSync(parentReal);
            const relCheck = path.relative(baseVerifiedReal, recheckReal);
            if (
                recheckStat.isSymbolicLink()
                || !recheckStat.isDirectory()
                || recheckReal !== parentReal
                || (process.platform !== 'win32' && (recheckStat.dev !== parentStat.dev || recheckStat.ino !== parentStat.ino))
                || isEscapingRelative(relCheck)
            ) {
                throw new Error(`parent directory changed during write: ${relPath}`);
            }
            const leafStat = fs.lstatSync(path.join(parentReal, leaf), { throwIfNoEntry: false });
            if (leafStat && leafStat.isSymbolicLink()) {
                throw new Error(`refusing to overwrite symlink target: ${displayPath}`);
            }
            if (leafStat && !leafStat.isFile()) {
                throw new Error(`target path is not a regular file: ${displayPath}`);
            }
        },
    });
}

/**
 * Decode a rule file buffer as strict UTF-8, rejecting UTF-16/UTF-32 BOMs,
 * NUL bytes, and invalid UTF-8 sequences so non-UTF-8 files are never corrupted.
 * @param {Buffer} buf
 * @returns {string}
 */
export function decodeUtf8TextBuffer(buf) {
    if (
        (buf.length >= 2 && ((buf[0] === 0xff && buf[1] === 0xfe) || (buf[0] === 0xfe && buf[1] === 0xff)))
        || (buf.length >= 4 && ((buf[0] === 0x00 && buf[1] === 0x00 && buf[2] === 0xfe && buf[3] === 0xff)
            || (buf[0] === 0xff && buf[1] === 0xfe && buf[2] === 0x00 && buf[3] === 0x00)))
    ) {
        throw new Error('Unsupported rule file encoding (UTF-16/UTF-32 BOM detected; expected UTF-8)');
    }
    if (buf.includes(0x00)) {
        throw new Error('Unsupported rule file encoding (NUL byte detected; expected UTF-8 text)');
    }
    try {
        return UTF8_DECODER.decode(buf);
    } catch {
        throw new Error('Unsupported rule file encoding (invalid UTF-8 byte sequence)');
    }
}

/**
 * Safely open and read an existing regular UTF-8 rule file from an anchored
 * directory without following symlinks or blocking on FIFOs.
 * @param {{ exists: boolean, dirPrefix: string | null, leaf: string, displayPath: string }} anchored
 * @returns {{ exists: boolean, content: string | null, mode: number | null }}
 */
function readExistingRegularFileUtf8(anchored) {
    if (!anchored.exists || !anchored.dirPrefix) {
        return { exists: false, content: null, mode: null };
    }
    const accessPath = path.join(anchored.dirPrefix, anchored.leaf);
    let fd = null;
    try {
        fd = fs.openSync(accessPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    } catch (e) {
        const code = /** @type {NodeJS.ErrnoException} */ (e).code;
        if (code === 'ENOENT') {
            return { exists: false, content: null, mode: null };
        }
        if (code === 'ELOOP') {
            throw new Error(`refusing to read symlink target: ${anchored.displayPath}`);
        }
        if (code === 'EISDIR') {
            throw new Error(`target path is not a regular file: ${anchored.displayPath}`);
        }
        throw new Error(`cannot read target file ${anchored.displayPath}: ${e instanceof Error ? e.message : String(e)}`);
    }
    try {
        const st = fs.fstatSync(fd);
        if (!st.isFile()) {
            throw new Error(`target path is not a regular file: ${anchored.displayPath}`);
        }
        const buf = fs.readFileSync(fd);
        const content = decodeUtf8TextBuffer(buf);
        return { exists: true, content, mode: st.mode & 0o7777 };
    } finally {
        fs.closeSync(fd);
    }
}

/**
 * Quote a string as a POSIX single-quoted shell literal so Bash will not expand
 * $, backticks, escapes, or spaces inside an installation path.
 * @param {string} value
 * @returns {string}
 */
export function shellSingleQuote(value) {
    return `'${value.replace(/'/g, "'\\''")}'`;
}

/**
 * Select the active project rule relative path for a Tier 3 host.
 * Hosts with first-match-wins discovery (such as Zed and Junie) declare
 * rule_target.precedence in exact host search order; pick the first existing
 * entry so adapting never shadows existing team instructions and never writes
 * to a lower-precedence file that the host ignores.
 * @param {import('./generate-compatibility-table.mjs').AdapterEntry} adapter
 * @param {string} projectDir
 * @returns {string}
 */
function resolveTier3ProjectRelPath(adapter, projectDir) {
    const ruleTarget = adapter.rule_target;
    if (!ruleTarget) {
        throw new Error(`Adapter ${adapter.id} does not declare a rule_target`);
    }
    const fallback = ruleTarget.project;
    const precedence = Array.isArray(ruleTarget.precedence) ? ruleTarget.precedence : null;
    if (!precedence || precedence.length === 0) {
        return fallback;
    }
    for (const candidate of precedence) {
        let matched = false;
        try {
            matched = withAnchoredTarget(projectDir, candidate, { createDirs: false }, (anchored) => {
                if (!anchored.exists || !anchored.dirPrefix) {
                    return false;
                }
                const st = fs.lstatSync(path.join(anchored.dirPrefix, anchored.leaf), { throwIfNoEntry: false });
                if (!st) {
                    return false;
                }
                // A directory at a non-default candidate (such as Cline's .clinerules/ folder)
                // is not a rule file for Zed; keep scanning lower-precedence entries.
                // A directory at the default fallback still selects fallback so callers fail closed.
                if (st.isDirectory() && candidate !== fallback) {
                    return false;
                }
                return true;
            });
        } catch (e) {
            const msg = e instanceof Error ? e.message : String(e);
            if (candidate !== fallback && msg.includes('parent is not a directory')) {
                continue;
            }
            return candidate;
        }
        if (matched) {
            return candidate;
        }
    }
    return fallback;
}

/**
 * Resolve the Tier 3 base directory and relative target path without modifying disk.
 * Honors an absolute XDG_CONFIG_HOME override for user targets under ~/.config/
 * and host-specific project discovery precedence when declared.
 * @param {import('./generate-compatibility-table.mjs').AdapterEntry} adapter
 * @param {'project' | 'user'} scope
 * @param {string} projectDir
 * @param {string} homeDir
 * @param {NodeJS.ProcessEnv} [env]
 * @returns {{ baseDir: string, relPath: string }}
 */
function resolveTier3TargetParts(adapter, scope, projectDir, homeDir, env = process.env) {
    if (!adapter.rule_target) {
        throw new Error(`Adapter ${adapter.id} does not declare a rule_target`);
    }
    if (scope === 'project') {
        return { baseDir: projectDir, relPath: resolveTier3ProjectRelPath(adapter, projectDir) };
    }
    const userTarget = adapter.rule_target.user;
    if (!userTarget) {
        throw new Error(`${adapter.name} (${adapter.id}) does not support --user scope; use --project (${adapter.rule_target.project})`);
    }
    if (!userTarget.startsWith('~/')) {
        throw new Error(`Unsupported user rule_target format for ${adapter.id}: ${userTarget}`);
    }
    if (userTarget.startsWith('~/.config/')) {
        const rawXdg = typeof env.XDG_CONFIG_HOME === 'string' ? env.XDG_CONFIG_HOME : '';
        if (rawXdg && path.isAbsolute(rawXdg)) {
            return { baseDir: rawXdg, relPath: userTarget.slice('~/.config/'.length) };
        }
    }
    return { baseDir: homeDir, relPath: userTarget.slice(2) };
}

/**
 * Resolve the destination rule file path for a Tier 3 adapter.
 * @param {import('./generate-compatibility-table.mjs').AdapterEntry} adapter
 * @param {'project' | 'user'} scope
 * @param {string} projectDir
 * @param {string} homeDir
 * @param {NodeJS.ProcessEnv} [env]
 * @returns {string}
 */
export function resolveTier3TargetPath(adapter, scope, projectDir, homeDir, env = process.env) {
    const parts = resolveTier3TargetParts(adapter, scope, projectDir, homeDir, env);
    return resolveContainedTargetPath(parts.baseDir, parts.relPath);
}

/**
 * Render the marker-delimited portable rule block with <OCTOPUS_ROOT> resolved
 * and double-quoted shell command paths converted to single-quoted shell literals.
 * @param {string} portableMarkdown
 * @param {string} resolvedRoot
 * @returns {string}
 */
export function renderRuleBlock(portableMarkdown, resolvedRoot) {
    if (/\r(?!\n)/.test(resolvedRoot)) {
        throw new Error('Unsupported bare carriage-return (CR) in installation root path');
    }
    if (/\r(?!\n)/.test(portableMarkdown)) {
        throw new Error('Unsupported bare carriage-return (CR) line ending in portable instructions');
    }
    const normalized = portableMarkdown.replace(/\r\n/g, '\n').trimEnd();
    const substituted = normalized.replace(
        /"<OCTOPUS_ROOT>([^"\r\n]*)"|<OCTOPUS_ROOT>/g,
        (match, suffix) => (
            match.startsWith('"')
                ? shellSingleQuote(`${resolvedRoot}${suffix}`)
                : resolvedRoot
        ),
    );
    const rendered = `${ADAPTER_BEGIN_MARKER}\n${substituted}\n${ADAPTER_END_MARKER}\n`;
    const check = parseAdapterMarkers(rendered);
    if (check.state !== 'valid') {
        throw new Error(check.reason || 'Rendered rule block failed marker validation');
    }
    return rendered;
}

/**
 * Parse standalone adapter block delimiters while preserving exact character
 * offsets and line endings. Rejects bare CR line endings and inline, indented,
 * duplicate, unpaired, or reversed markers so user prose is never silently
 * replaced. Recognizes a leading UTF-8 BOM immediately before a first-line
 * begin marker while preserving the BOM in the prefix.
 * @param {string} text
 * @returns {{
 *   state: 'absent' | 'valid' | 'malformed',
 *   reason?: string,
 *   startOffset?: number,
 *   endOffset?: number,
 *   blockEol?: '\r\n' | '\n',
 * }}
 */
export function parseAdapterMarkers(text) {
    if (/\r(?!\n)/.test(text)) {
        return {
            state: 'malformed',
            reason: 'Unsupported bare carriage-return (CR) line ending in rule file; expected LF or CRLF',
        };
    }

    /** @type {Array<{ line: number, start: number, end: number, eol: string }>} */
    const begins = [];
    /** @type {Array<{ line: number, start: number, end: number, eol: string }>} */
    const ends = [];
    const lineRe = /([^\r\n]*)(\r\n|\n|\r|$)/g;
    let lineNum = 0;
    let match;
    while ((match = lineRe.exec(text)) !== null) {
        if (match[0].length === 0 && match.index === text.length) {
            break;
        }
        lineNum += 1;
        let body = match[1];
        const eol = match[2];
        let start = match.index;
        const end = match.index + match[0].length;
        if (lineNum === 1 && body.startsWith('\uFEFF')) {
            body = body.slice(1);
            start += 1;
        }
        if (body === ADAPTER_BEGIN_MARKER) {
            begins.push({ line: lineNum, start, end, eol });
        } else if (body === ADAPTER_END_MARKER) {
            ends.push({ line: lineNum, start, end, eol });
        } else if (body.includes(ADAPTER_BEGIN_MARKER) || body.includes(ADAPTER_END_MARKER)) {
            return {
                state: 'malformed',
                reason: `Ambiguous inline or indented adapter marker on line ${lineNum}; delimiters must appear alone on their own line`,
            };
        }
        if (match.index + match[0].length >= text.length) {
            break;
        }
    }

    if (begins.length === 0 && ends.length === 0) {
        return { state: 'absent' };
    }
    if (begins.length !== 1 || ends.length !== 1) {
        return {
            state: 'malformed',
            reason: `Malformed adapter markers: expected one standalone begin/end pair, found ${begins.length} begin and ${ends.length} end`,
        };
    }
    if (ends[0].start < begins[0].start) {
        return {
            state: 'malformed',
            reason: 'Malformed adapter markers: end marker appears before begin marker',
        };
    }
    return {
        state: 'valid',
        startOffset: begins[0].start,
        endOffset: ends[0].end,
        blockEol: begins[0].eol === '\r\n' || ends[0].eol === '\r\n' ? '\r\n' : '\n',
    };
}

/**
 * Splice a marker-delimited adapter block into existing file content.
 * Preserves exact bytes and line endings of surrounding user prose (including
 * trailing line endings and UTF-8 BOMs); rejects bare CR, inline, duplicate,
 * unpaired, or reversed markers.
 * @param {string | null} existingContent
 * @param {string} renderedBlock
 * @returns {{ content: string, action: 'create' | 'update' | 'unchanged' }}
 */
export function spliceRuleBlock(existingContent, renderedBlock) {
    const renderedCheck = parseAdapterMarkers(renderedBlock);
    if (renderedCheck.state !== 'valid') {
        throw new Error(renderedCheck.reason || 'Rendered rule block failed marker validation');
    }
    const blockLf = renderedBlock.replace(/\r\n/g, '\n');
    if (existingContent === null) {
        return { content: blockLf, action: 'create' };
    }

    const parsed = parseAdapterMarkers(existingContent);
    if (parsed.state === 'malformed') {
        throw new Error(parsed.reason || 'Malformed adapter markers');
    }

    if (parsed.state === 'absent') {
        const hasCrlf = existingContent.includes('\r\n');
        const hasBareLf = /(?:^|[^\r])\n/.test(existingContent);
        const eol = hasCrlf && !hasBareLf ? '\r\n' : '\n';
        const blockOut = eol === '\r\n' ? blockLf.replace(/\n/g, '\r\n') : blockLf;

        if (existingContent.length === 0) {
            return { content: blockOut, action: 'update' };
        }
        if (existingContent === '\uFEFF') {
            return { content: `\uFEFF${blockOut}`, action: 'update' };
        }
        // Preserve every existing byte verbatim (including trailing blank lines
        // and mixed LF/CRLF endings), appending only the minimal blank-line
        // separation needed before the managed block.
        if (/(?:\r\n|\n){2}$/.test(existingContent)) {
            return { content: `${existingContent}${blockOut}`, action: 'update' };
        }
        if (/(?:\r\n|\n)$/.test(existingContent)) {
            return { content: `${existingContent}${eol}${blockOut}`, action: 'update' };
        }
        return { content: `${existingContent}${eol}${eol}${blockOut}`, action: 'update' };
    }

    const before = existingContent.slice(0, parsed.startOffset);
    const after = existingContent.slice(parsed.endOffset);
    const eol = parsed.blockEol || '\n';
    const blockOut = eol === '\r\n' ? blockLf.replace(/\n/g, '\r\n') : blockLf;
    const output = `${before}${blockOut}${after}`;
    return {
        content: output,
        action: output === existingContent ? 'unchanged' : 'update',
    };
}

/**
 * Atomically commit content inside an anchored directory handle while preserving
 * restrictive modes on existing files and avoiding pre-existing temp-file races.
 * @param {{ dirPrefix: string, leaf: string, verifyBeforeCommit: () => void }} anchored
 * @param {string} content
 * @param {number | null} existingMode
 */
function commitAnchoredFilePreservingMode(anchored, content, existingMode) {
    const createMode = existingMode !== null ? existingMode : 0o644;
    const tmpName = `.${anchored.leaf}.tmp.${process.pid}.${crypto.randomBytes(6).toString('hex')}`;
    const tmpPath = path.join(anchored.dirPrefix, tmpName);
    const dstPath = path.join(anchored.dirPrefix, anchored.leaf);
    let fd = null;
    let created = false;
    try {
        fd = fs.openSync(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, createMode);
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
        anchored.verifyBeforeCommit();
        fs.renameSync(tmpPath, dstPath);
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
                fs.rmSync(tmpPath, { force: true });
            } catch {
                // Best-effort temp cleanup.
            }
        }
    }
}

/**
 * Atomically write content to targetPath while preserving restrictive modes on
 * existing files and avoiding pre-existing temp-file races.
 * @param {string} targetPath
 * @param {string} content
 */
export function writeFileAtomicallyPreservingMode(targetPath, content) {
    const rawTarget = joinRawPath(process.cwd(), targetPath);
    const parentDir = path.dirname(rawTarget);
    const leaf = path.basename(rawTarget);
    withAnchoredTarget(parentDir, leaf, { createDirs: true }, (anchored) => {
        if (!anchored.dirPrefix) {
            throw new Error(`unable to anchor parent directory for ${targetPath}`);
        }
        const existing = fs.lstatSync(path.join(anchored.dirPrefix, anchored.leaf), { throwIfNoEntry: false });
        if (existing && existing.isSymbolicLink()) {
            throw new Error(`refusing to overwrite symlink target: ${targetPath}`);
        }
        if (existing && !existing.isFile()) {
            throw new Error(`target path is not a regular file: ${targetPath}`);
        }
        const existingMode = existing ? (existing.mode & 0o7777) : null;
        commitAnchoredFilePreservingMode(
            { dirPrefix: anchored.dirPrefix, leaf: anchored.leaf, verifyBeforeCommit: anchored.verifyBeforeCommit },
            content,
            existingMode,
        );
    });
}

/**
 * Sanitize a field for single-line TSV output consumed by scripts/lib/doctor.sh.
 * @param {string} value
 * @returns {string}
 */
function tsvSafe(value) {
    return String(value).replace(/[\t\r\n]+/g, ' ').trim();
}

export const OPENCODE_SCHEMA_URL = 'https://opencode.ai/config.json';
const OPENCODE_LEGACY_SKILLS_KEYS = new Set(['paths', 'urls']);

/**
 * Return true when the user explicitly requested the Kilo host variant
 * (which uses ~/.config/kilo/ rather than ~/.config/opencode/ at user scope
 * and blocks project-scoped skill paths outside the project root).
 * @param {string} rawHost
 * @returns {boolean}
 */
function isKiloHostVariant(rawHost) {
    if (typeof rawHost !== 'string') {
        return false;
    }
    const key = rawHost
        .replace(/^[ \t\r\n\f\v]+|[ \t\r\n\f\v]+$/g, '')
        .replace(/[A-Z]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 32))
        .replace(/_/g, '-');
    return key === 'kilo' || key === 'opencode-kilo';
}

/**
 * Return true if candidateAbs resolves inside (or equal to) baseDir.
 * @param {string} baseDir
 * @param {string} candidateAbs
 * @returns {boolean}
 */
function isContainedWithinDir(baseDir, candidateAbs) {
    const baseReal = resolveNearestRealPath(baseDir);
    const candReal = resolveNearestRealPath(candidateAbs);
    const rel = path.relative(baseReal, candReal);
    return !isEscapingRelative(rel);
}

/**
 * Resolve the OpenCode/Kilo opencode.json base directory and relative path.
 * Honors an absolute XDG_CONFIG_HOME override for --user scope, falling back
 * to <homeDir>/.config per the XDG Base Directory Specification.
 * @param {'project' | 'user'} scope
 * @param {string} projectDir
 * @param {string} homeDir
 * @param {string} [rawHost]
 * @param {NodeJS.ProcessEnv} [env]
 * @returns {{ baseDir: string, relPath: string }}
 */
function resolveOpencodeTargetParts(scope, projectDir, homeDir, rawHost = 'opencode', env = process.env) {
    if (scope === 'user') {
        const configDirName = isKiloHostVariant(rawHost) ? 'kilo' : 'opencode';
        const rawXdg = typeof env?.XDG_CONFIG_HOME === 'string' ? env.XDG_CONFIG_HOME : '';
        if (rawXdg && path.isAbsolute(rawXdg)) {
            return { baseDir: rawXdg, relPath: path.join(configDirName, 'opencode.json') };
        }
        return { baseDir: homeDir, relPath: path.join('.config', configDirName, 'opencode.json') };
    }
    return { baseDir: projectDir, relPath: 'opencode.json' };
}

/**
 * @param {unknown} value
 * @returns {value is string[]}
 */
function isStringArray(value) {
    return Array.isArray(value) && value.every((v) => typeof v === 'string');
}

/**
 * Strictly parse an existing opencode.json, failing closed on JSONC, trailing
 * commas, non-object roots, and unsupported instructions/skills shapes.
 * @param {string} content
 * @param {string} displayPath
 * @returns {Record<string, any>}
 */
export function parseOpencodeConfig(content, displayPath) {
    let data;
    try {
        data = JSON.parse(content);
    } catch (e) {
        throw new Error(
            `malformed JSON in ${displayPath} (JSONC comments and trailing commas are not supported; fix or convert it first): ${e instanceof Error ? e.message : String(e)}`,
        );
    }
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
        throw new Error(`${displayPath} must contain a JSON object`);
    }
    if (Object.hasOwn(data, 'instructions') && !isStringArray(data.instructions)) {
        throw new Error(`${displayPath}: instructions must be an array of strings`);
    }
    if (Object.hasOwn(data, 'skills')) {
        const skills = data.skills;
        if (skills && typeof skills === 'object' && !Array.isArray(skills)) {
            const unknownKeys = Object.keys(skills).filter((k) => !OPENCODE_LEGACY_SKILLS_KEYS.has(k));
            if (unknownKeys.length > 0) {
                throw new Error(`${displayPath}: unsupported key(s) in skills object: ${unknownKeys.join(', ')} (only paths and urls are allowed)`);
            }
            if (Object.hasOwn(skills, 'paths') && !isStringArray(skills.paths)) {
                throw new Error(`${displayPath}: skills.paths must be an array of strings`);
            }
            if (Object.hasOwn(skills, 'urls') && !isStringArray(skills.urls)) {
                throw new Error(`${displayPath}: skills.urls must be an array of strings`);
            }
        } else if (!isStringArray(skills)) {
            throw new Error(`${displayPath}: skills must be an array of strings or an object with paths/urls`);
        }
    }
    return data;
}

/**
 * True if list contains absPath. At project scope (allowRelative=true), a
 * relative entry resolving from configDir to absPath also counts. At user scope
 * (allowRelative=false), hosts resolve relative entries from the active working
 * directory, so only absolute entries resolving to absPath count.
 * @param {string[] | undefined} list
 * @param {string} absPath
 * @param {string} configDir
 * @param {boolean} [allowRelative]
 * @returns {boolean}
 */
function opencodeListHasPath(list, absPath, configDir, allowRelative = true) {
    return Array.isArray(list) && list.some((e) => {
        if (e === absPath) {
            return true;
        }
        if (path.isAbsolute(e)) {
            return path.resolve(e) === absPath;
        }
        return allowRelative && !e.startsWith('~') && path.resolve(configDir, e) === absPath;
    });
}

/**
 * Return the skills path list from an already-validated opencode config.
 * @param {Record<string, any>} data
 * @returns {string[] | undefined}
 */
function opencodeSkillPaths(data) {
    return Array.isArray(data.skills) ? data.skills : data.skills?.paths;
}

/**
 * Non-destructively merge Octopus instructions and skills into opencode.json
 * content. Unrelated keys are preserved; hook/plugin keys are never emitted.
 * @param {string | null} existingContent
 * @param {{ instructionsPath: string, skillsPath: string, configDir: string, displayPath: string, allowRelative?: boolean }} opts
 * @returns {{ content: string, action: 'create' | 'update' | 'unchanged' }}
 */
export function mergeOpencodeConfig(existingContent, opts) {
    const { instructionsPath, skillsPath, configDir, displayPath, allowRelative = true } = opts;
    if (existingContent === null) {
        const fresh = { $schema: OPENCODE_SCHEMA_URL, instructions: [instructionsPath], skills: [skillsPath] };
        return { content: `${JSON.stringify(fresh, null, 2)}\n`, action: 'create' };
    }
    let data = parseOpencodeConfig(existingContent, displayPath);
    let changed = false;
    if (!Object.hasOwn(data, '$schema')) {
        data = { $schema: OPENCODE_SCHEMA_URL, ...data };
        changed = true;
    }
    if (!Object.hasOwn(data, 'instructions')) {
        data.instructions = [instructionsPath];
        changed = true;
    } else if (!opencodeListHasPath(data.instructions, instructionsPath, configDir, allowRelative)) {
        data.instructions.push(instructionsPath);
        changed = true;
    }
    if (!Object.hasOwn(data, 'skills')) {
        data.skills = [skillsPath];
        changed = true;
    } else if (Array.isArray(data.skills)) {
        if (!opencodeListHasPath(data.skills, skillsPath, configDir, allowRelative)) {
            data.skills.push(skillsPath);
            changed = true;
        }
    } else if (!Object.hasOwn(data.skills, 'paths')) {
        data.skills.paths = [skillsPath];
        changed = true;
    } else if (!opencodeListHasPath(data.skills.paths, skillsPath, configDir, allowRelative)) {
        data.skills.paths.push(skillsPath);
        changed = true;
    }
    if (!changed) {
        return { content: existingContent, action: 'unchanged' };
    }
    return { content: `${JSON.stringify(data, null, 2)}\n`, action: 'update' };
}

/**
 * Resolve the absolute portable instructions and skills paths under the Octopus root.
 * @param {string} physicalRoot
 * @param {import('./generate-compatibility-table.mjs').AdapterEntry} adapter
 * @returns {{ instructionsPath: string, skillsPath: string }}
 */
function resolveOpencodeSources(physicalRoot, adapter) {
    const instructionsPath = resolveRepoRelativePath(physicalRoot, adapter.context_file || 'portable/OCTOPUS.md');
    const skillsPath = resolveRepoRelativePath(physicalRoot, adapter.target_skills_dir || 'portable-skills');
    if (!fs.statSync(instructionsPath, { throwIfNoEntry: false })?.isFile()) {
        throw new Error(`portable instructions missing under Octopus root: ${instructionsPath}`);
    }
    if (!fs.statSync(skillsPath, { throwIfNoEntry: false })?.isDirectory()) {
        throw new Error(`portable skills directory missing under Octopus root: ${skillsPath}`);
    }
    return { instructionsPath, skillsPath };
}

/**
 * Safely quote an argument for POSIX shells when needed.
 * @param {string} value
 * @returns {string}
 */
function shellQuoteArg(value) {
    if (/^[A-Za-z0-9_./:@%+=,-]+$/.test(value)) {
        return value;
    }
    return `'${value.replace(/'/g, "'\\''")}'`;
}

/**
 * Build structured Doctor checks for one host adapter.
 * @param {string} root
 * @param {string} rawHost
 * @param {{ projectDir?: string, homeDir?: string, env?: NodeJS.ProcessEnv, cwd?: string }} [opts]
 * @returns {{ host: string, checks: Array<{ name: string, category: string, status: 'pass' | 'warn' | 'fail' | 'info', message: string, detail: string }> }}
 */
export function inspectHostAdapter(root, rawHost, opts = {}) {
    const resolvedRoot = resolveNearestRealPath(root);
    const rawCwd = opts.cwd || process.cwd();
    const absCwd = path.isAbsolute(rawCwd) ? rawCwd : joinRawPath(process.cwd(), rawCwd);
    const rawProjectDir = opts.projectDir ? joinRawPath(absCwd, opts.projectDir) : absCwd;
    let projectDir = rawProjectDir;
    let projectDirArg = '';
    try {
        const physicalProjectDir = resolveNearestRealPath(rawProjectDir, 16, { cwd: absCwd });
        projectDir = physicalProjectDir;
        const physicalCwd = resolveNearestRealPath(absCwd);
        if (physicalProjectDir !== physicalCwd) {
            projectDirArg = ` --project-dir ${shellQuoteArg(physicalProjectDir)}`;
        }
    } catch {
        if (rawProjectDir !== absCwd) {
            projectDirArg = ` --project-dir ${shellQuoteArg(rawProjectDir)}`;
        }
    }
    const env = opts.env || process.env;
    const homeDir = opts.homeDir || env.HOME || os.homedir();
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
        let expectedBlock = null;
        try {
            const portableAbs = resolveRepoRelativePath(resolvedRoot, adapter.context_file || registry.portable_instructions);
            expectedBlock = renderRuleBlock(fs.readFileSync(portableAbs, 'utf8'), resolvedRoot);
        } catch (e) {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} portable instruction source is unreadable`,
                detail: e instanceof Error ? e.message : String(e),
            });
            return { host: adapter.id, checks };
        }

        /**
         * Inspect one Tier 3 scope target using the same anchored containment,
         * non-blocking UTF-8 reader, and standalone-line marker parser as adapt.
         * @param {'project' | 'user'} targetScope
         * @returns {{ state: 'absent' | 'valid' | 'stale' | 'malformed' | 'unusable', targetPath: string, reason?: string }}
         */
        const inspectScopeTarget = (targetScope) => {
            let parts;
            try {
                parts = resolveTier3TargetParts(adapter, targetScope, projectDir, homeDir, env);
            } catch (e) {
                return { state: 'unusable', targetPath: '', reason: e instanceof Error ? e.message : String(e) };
            }
            try {
                return withAnchoredTarget(parts.baseDir, parts.relPath, { createDirs: false }, (anchored) => {
                    const file = readExistingRegularFileUtf8(anchored);
                    if (!file.exists || file.content === null) {
                        return { state: 'absent', targetPath: anchored.displayPath };
                    }
                    const parsed = parseAdapterMarkers(file.content);
                    if (parsed.state === 'valid') {
                        const spliced = spliceRuleBlock(file.content, expectedBlock);
                        return {
                            state: spliced.action === 'unchanged' ? 'valid' : 'stale',
                            targetPath: anchored.displayPath,
                        };
                    }
                    if (parsed.state === 'malformed') {
                        return { state: 'malformed', targetPath: anchored.displayPath, reason: parsed.reason };
                    }
                    return { state: 'absent', targetPath: anchored.displayPath };
                });
            } catch (e) {
                return {
                    state: 'unusable',
                    targetPath: path.join(parts.baseDir, parts.relPath),
                    reason: e instanceof Error ? e.message : String(e),
                };
            }
        };

        const projectState = inspectScopeTarget('project');
        const userState = adapter.rule_target.user ? inspectScopeTarget('user') : { state: 'absent', targetPath: '' };

        if (projectState.state === 'unusable') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} project rule target is unusable`,
                detail: projectState.reason || projectState.targetPath || adapter.rule_target.project,
            });
        } else if (userState.state === 'unusable') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} user rule target is unusable`,
                detail: userState.reason || userState.targetPath || adapter.rule_target.user || '',
            });
        } else if (projectState.state === 'malformed') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} project rule file has malformed adapter markers`,
                detail: projectState.reason || projectState.targetPath || adapter.rule_target.project,
            });
        } else if (userState.state === 'malformed') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} user rule file has malformed adapter markers`,
                detail: userState.reason || userState.targetPath || adapter.rule_target.user || '',
            });
        } else if (projectState.state === 'stale') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'warn',
                message: `${adapter.name} project rule file is out of date`,
                detail: `Run: octopus adapt ${adapter.id} --project${projectDirArg} (target: ${projectState.targetPath || adapter.rule_target.project})`,
            });
        } else if (userState.state === 'stale') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'warn',
                message: `${adapter.name} user rule file is out of date`,
                detail: `Run: octopus adapt ${adapter.id} --user (target: ${userState.targetPath || adapter.rule_target.user || ''})`,
            });
        } else if (projectState.state === 'valid') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'pass',
                message: `${adapter.name} project rule file is adapted`,
                detail: projectState.targetPath || adapter.rule_target.project,
            });
        } else if (userState.state === 'valid') {
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'pass',
                message: `${adapter.name} user rule file is adapted`,
                detail: userState.targetPath || adapter.rule_target.user || '',
            });
        } else {
            const activeProjectTarget = projectState.targetPath || adapter.rule_target.project;
            const userHint = adapter.rule_target.user
                ? ` or --user (${adapter.rule_target.user})`
                : '';
            checks.push({
                name: 'host-adapter-rule',
                category: 'installation',
                status: 'info',
                message: `${adapter.name} rule file not yet installed`,
                detail: `Run: octopus adapt ${adapter.id} --project${projectDirArg} (target: ${activeProjectTarget})${userHint}`,
            });
        }
    }

    if (adapter.id === 'opencode') {
        const kiloRequested = isKiloHostVariant(rawHost);
        /**
         * @param {'project' | 'user'} targetScope
         * @returns {{ state: 'absent' | 'adapted' | 'unusable', targetPath: string, reason?: string }}
         */
        const inspectOpencodeScope = (targetScope) => {
            const parts = resolveOpencodeTargetParts(targetScope, projectDir, homeDir, rawHost, env);
            try {
                const { instructionsPath, skillsPath } = resolveOpencodeSources(resolvedRoot, adapter);
                return withAnchoredTarget(parts.baseDir, parts.relPath, { createDirs: false }, (anchored) => {
                    const file = readExistingRegularFileUtf8(anchored);
                    if (!file.exists || file.content === null) {
                        return { state: 'absent', targetPath: anchored.displayPath };
                    }
                    const data = parseOpencodeConfig(file.content, anchored.displayPath);
                    const configDir = path.dirname(anchored.displayPath);
                    const allowRelative = targetScope === 'project';
                    const hasInstr = opencodeListHasPath(data.instructions, instructionsPath, configDir, allowRelative);
                    const hasSkills = opencodeListHasPath(opencodeSkillPaths(data), skillsPath, configDir, allowRelative);
                    if (kiloRequested && targetScope === 'project' && hasSkills && !isContainedWithinDir(projectDir, skillsPath)) {
                        return {
                            state: 'unusable',
                            targetPath: anchored.displayPath,
                            reason: 'Kilo blocks project-scoped skill paths outside the project root; remove the external project skill path and run "octopus adapt kilo --user" (~/.config/kilo/opencode.json) instead.',
                        };
                    }
                    return { state: (hasInstr && hasSkills) ? 'adapted' : 'absent', targetPath: anchored.displayPath };
                });
            } catch (e) {
                return {
                    state: 'unusable',
                    targetPath: path.join(parts.baseDir, parts.relPath),
                    reason: e instanceof Error ? e.message : String(e),
                };
            }
        };
        const projectState = inspectOpencodeScope('project');
        const userState = inspectOpencodeScope('user');
        const bad = [['project', projectState], ['user', userState]].find(([, s]) => s.state === 'unusable');
        const good = [['project', projectState], ['user', userState]].find(([, s]) => s.state === 'adapted');
        if (bad) {
            checks.push({
                name: 'host-adapter-config',
                category: 'installation',
                status: 'fail',
                message: `${adapter.name} ${bad[0]} opencode.json is unusable`,
                detail: bad[1].reason || bad[1].targetPath,
            });
        } else if (good) {
            checks.push({
                name: 'host-adapter-config',
                category: 'installation',
                status: 'pass',
                message: `${adapter.name} ${good[0]} opencode.json is adapted`,
                detail: good[1].targetPath,
            });
        } else {
            checks.push({
                name: 'host-adapter-config',
                category: 'installation',
                status: 'info',
                message: `${adapter.name} opencode.json does not load Octopus yet`,
                detail: kiloRequested
                    ? 'Run: octopus adapt kilo --user (target: ~/.config/kilo/opencode.json)'
                    : `Run: octopus adapt opencode --project${projectDirArg} (target: opencode.json)`,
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
        '  --project           Target the project-scoped file (default): Tier 3 rule file, or',
        '                      <project>/opencode.json for OpenCode/Kilo',
        '  --user              Target the user-scoped file: Tier 3 rule file (when supported),',
        '                      ~/.config/opencode/opencode.json for OpenCode, or',
        '                      ~/.config/kilo/opencode.json for Kilo',
        '  --dry-run           Preview planned adapter actions without writing files',
        '  --target-dir <dir>  Project directory for --project targets, including opencode.json (default: cwd)',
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
    const cwd = io.cwd ? joinRawPath(process.cwd(), io.cwd) : process.cwd();
    const env = io.env || process.env;
    const homeDir = io.homeDir || env.HOME || os.homedir();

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
            root = joinRawPath(cwd, val);
            i += 1;
        } else if (arg.startsWith('--root=')) {
            const val = arg.slice('--root='.length);
            if (!val) {
                err('Error: --root requires a directory path\n');
                return 2;
            }
            root = joinRawPath(cwd, val);
        } else if (arg === '--target-dir' || arg === '--project-dir') {
            const val = argv[i + 1];
            if (!val || val.startsWith('-')) {
                err(`Error: ${arg} requires a directory path\n`);
                return 2;
            }
            projectDir = joinRawPath(cwd, val);
            i += 1;
        } else if (arg.startsWith('--target-dir=') || arg.startsWith('--project-dir=')) {
            const val = arg.slice(arg.indexOf('=') + 1);
            if (!val) {
                err(`Error: ${arg.slice(0, arg.indexOf('='))} requires a directory path\n`);
                return 2;
            }
            projectDir = joinRawPath(cwd, val);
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

    let physicalRoot;
    try {
        physicalRoot = resolveNearestRealPath(root);
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
    }

    if (doctorHost !== null) {
        try {
            const report = inspectHostAdapter(physicalRoot, doctorHost, { projectDir, homeDir, env, cwd });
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

    const manifestStatus = () => {
        return adapter.manifest_paths.map((rel) => {
            const abs = resolveRepoRelativePath(physicalRoot, rel);
            return { path: rel, absolute_path: abs, exists: fs.existsSync(abs) };
        });
    };

    if (adapter.id === 'opencode') {
        const kiloRequested = isKiloHostVariant(requestedHost);
        let outcome;
        let sources;
        try {
            sources = resolveOpencodeSources(physicalRoot, adapter);
            if (kiloRequested && effectiveScope === 'project' && !isContainedWithinDir(projectDir, sources.skillsPath)) {
                throw new Error(
                    `Kilo blocks project-scoped skill paths outside the project root (${sources.skillsPath} is outside ${resolveNearestRealPath(projectDir)}); run "octopus adapt kilo --user" instead to configure ~/.config/kilo/opencode.json`,
                );
            }
            const parts = resolveOpencodeTargetParts(effectiveScope, projectDir, homeDir, requestedHost, env);
            outcome = withAnchoredTarget(parts.baseDir, parts.relPath, { createDirs: !dryRun }, (anchored) => {
                const existing = readExistingRegularFileUtf8(anchored);
                const next = mergeOpencodeConfig(existing.content, {
                    ...sources,
                    configDir: path.dirname(anchored.displayPath),
                    displayPath: anchored.displayPath,
                    allowRelative: effectiveScope === 'project',
                });
                let didWrite = false;
                if (!dryRun && next.action !== 'unchanged') {
                    if (!anchored.dirPrefix) {
                        throw new Error(`unable to anchor parent directory for ${anchored.displayPath}`);
                    }
                    commitAnchoredFilePreservingMode(
                        { dirPrefix: anchored.dirPrefix, leaf: anchored.leaf, verifyBeforeCommit: anchored.verifyBeforeCommit },
                        next.content,
                        existing.mode,
                    );
                    didWrite = true;
                }
                return { targetPath: anchored.displayPath, action: next.action, written: didWrite };
            });
        } catch (e) {
            err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
            return 1;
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
            written: outcome.written,
            action: outcome.action,
            root: physicalRoot,
            target_path: outcome.targetPath,
            invocation: adapter.invocation,
            instructions_path: sources.instructionsPath,
            skills_path: sources.skillsPath,
            manifests: manifestStatus(),
            notes: adapter.notes,
        };
        if (jsonMode) {
            out(`${JSON.stringify(result, null, 2)}\n`);
        } else if (dryRun) {
            out(`[dry-run] ${adapter.name} (${adapter.id}, ${effectiveScope}): would ${outcome.action} ${outcome.targetPath}\n`);
            out('Bundled hooks: none\n');
        } else if (outcome.action === 'unchanged') {
            out(`${adapter.name} (${adapter.id}, ${effectiveScope}): already up to date at ${outcome.targetPath}\n`);
        } else {
            out(`${adapter.name} (${adapter.id}, ${effectiveScope}): ${outcome.action}d ${outcome.targetPath}\n`);
        }
        return 0;
    }

    if (adapter.tier === 1 || adapter.tier === 2) {
        const manifests = manifestStatus();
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
    let targetParts;
    try {
        targetParts = resolveTier3TargetParts(adapter, effectiveScope, projectDir, homeDir, env);
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
    }

    let targetPath;
    let spliced;
    let written = false;
    try {
        const portableAbs = resolveRepoRelativePath(physicalRoot, adapter.context_file || registry.portable_instructions);
        const portableMd = fs.readFileSync(portableAbs, 'utf8');
        const block = renderRuleBlock(portableMd, physicalRoot);
        const outcome = withAnchoredTarget(targetParts.baseDir, targetParts.relPath, { createDirs: !dryRun }, (anchored) => {
            const existing = readExistingRegularFileUtf8(anchored);
            const next = spliceRuleBlock(existing.content, block);
            let didWrite = false;
            if (!dryRun && next.action !== 'unchanged') {
                if (!anchored.dirPrefix) {
                    throw new Error(`unable to anchor parent directory for ${anchored.displayPath}`);
                }
                commitAnchoredFilePreservingMode(
                    { dirPrefix: anchored.dirPrefix, leaf: anchored.leaf, verifyBeforeCommit: anchored.verifyBeforeCommit },
                    next.content,
                    existing.mode,
                );
                didWrite = true;
            }
            return { targetPath: anchored.displayPath, spliced: next, written: didWrite };
        });
        targetPath = outcome.targetPath;
        spliced = outcome.spliced;
        written = outcome.written;
    } catch (e) {
        err(`Error: ${e instanceof Error ? e.message : String(e)}\n`);
        return 1;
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

function isDirectEntrypoint() {
    if (!process.argv[1]) {
        return false;
    }
    try {
        return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url));
    } catch {
        return path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
    }
}

if (isDirectEntrypoint()) {
    process.exitCode = main(process.argv.slice(2));
}
