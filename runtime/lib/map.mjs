#!/usr/bin/env node
// @ts-check
/**
 * Zero-dependency repository map generator for Claude Octopus (`octo map`).
 * Walks a repository safely, extracts structural symbols with line numbers,
 * ranks files by focus/git-diff proximity and symbol density, packs strictly
 * within a token budget, and wraps text output in prompt-injection delimiters.
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export const REPO_MAP_BEGIN = '<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>';
export const REPO_MAP_END = '<<<END_OCTO_REPO_MAP_UNTRUSTED_DATA>>>';
export const DEFAULT_BUDGET_TOKENS = 1200;
export const MIN_BUDGET_TOKENS = 64;
export const MAX_BUDGET_TOKENS = 500000;
export const CHARS_PER_TOKEN = 4;
const MAX_FILE_BYTES = 512 * 1024;
const MAX_SYMBOL_LEN = 120;
const MAX_LINE_LEN = 1000;
const MAX_SCAN_FILES = 4000;
const MAX_SCAN_ENTRIES = 50000;
const MAX_SCAN_MS = 5000;
const MAX_GIT_OUTPUT_BYTES = 8 * 1024 * 1024;
const MAX_GIT_DIFF_BYTES = 4 * MAX_GIT_OUTPUT_BYTES;
const MAX_GIT_RETRY_BYTES = 16 * MAX_GIT_OUTPUT_BYTES;
const SENSITIVE_NAME = /^(?:id_.+|.*(?:credentials|secret).*|.*\.(?:key|pem|p12|pfx|kdbx)|.*\.tfstate.*)$/i;

const SKIP_DIRS = new Set([
    '.git',
    'node_modules',
    'dist',
    'build',
    'coverage',
    '.next',
    '.nuxt',
    '.venv',
    'venv',
    '__pycache__',
    'target',
    'vendor',
    '.claude-octopus',
    '.cache',
    '.turbo',
    '.idea',
    '.vscode',
]);
// Skip these directories in Git too, so they cannot use up the output limit.
const GIT_SKIP_PATHSPECS = [...SKIP_DIRS].map(name => `:(exclude,glob)**/${name}/**`);

const BINARY_EXTENSIONS = new Set([
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.ico', '.bmp', '.tiff',
    '.pdf', '.zip', '.tar', '.gz', '.bz2', '.xz', '.7z', '.rar',
    '.woff', '.woff2', '.ttf', '.eot', '.otf',
    '.mp3', '.mp4', '.wav', '.ogg', '.webm', '.mov', '.avi',
    '.exe', '.dll', '.so', '.dylib', '.a', '.o', '.class', '.jar', '.pyc', '.wasm',
    '.sqlite', '.db', '.bin', '.dat', '.lockb',
]);

const LANG_BY_EXT = new Map([
    ['.js', 'javascript'],
    ['.mjs', 'javascript'],
    ['.cjs', 'javascript'],
    ['.jsx', 'javascript'],
    ['.ts', 'typescript'],
    ['.mts', 'typescript'],
    ['.cts', 'typescript'],
    ['.tsx', 'typescript'],
    ['.py', 'python'],
    ['.sh', 'bash'],
    ['.bash', 'bash'],
    ['.zsh', 'bash'],
    ['.go', 'go'],
    ['.rs', 'rust'],
    ['.md', 'markdown'],
    ['.mdx', 'markdown'],
]);

const USAGE = `Usage: octopus map [options]

Generate a compact, token-budgeted structural repository map.

Options:
  --root <dir>       Repository root directory (default: current working directory)
  --focus <paths>    Comma-separated or repeatable file/path focus hints
  --diff             Prioritize files changed in git diff / working tree
  --diff-base <sha>  Like --diff, but also include changes since this commit
  --tracked-only     Include only Git-tracked files (requires a Git worktree)
  --budget <tokens>  Maximum output budget in tokens (${MIN_BUDGET_TOKENS}..${MAX_BUDGET_TOKENS}, default: ${DEFAULT_BUDGET_TOKENS})
  --max-ms <ms>      Maximum file scan duration in milliseconds (default: ${MAX_SCAN_MS});
                     listing files with Git has a separate ${MAX_SCAN_MS} ms limit
  --json             Emit structured JSON instead of delimited text
  -h, --help         Show this help
`;

/**
 * Strip prompt-injection delimiter tokens, zero-width obfuscation characters,
 * and control characters from untrusted repository identifiers, paths, or
 * markdown headings.
 * @param {string} raw
 * @param {number} [maxLen]
 * @returns {string}
 */
export function sanitizeUntrustedText(raw, maxLen = MAX_SYMBOL_LEN) {
    const original = String(raw ?? '').replace(/\p{Cf}+/gu, '');
    // Check compatibility characters for delimiters without rewriting safe filenames.
    const normalized = original.normalize('NFKC').replace(/\p{Cf}+/gu, '');
    let text = normalized;
    // Loop until fixed point so nested delimiter tricks cannot re-form tokens.
    let prev = '';
    while (text !== prev) {
        prev = text;
        text = text
            .replace(/<<<\s*END_OCTO_REPO_MAP_UNTRUSTED_DATA\s*>>>/gi, '[filtered]')
            .replace(/<<<\s*OCTO_REPO_MAP_UNTRUSTED_DATA\s*>>>/gi, '[filtered]')
            .replace(/OCTO_REPO_MAP_UNTRUSTED_DATA/gi, '[filtered]')
            .replace(/END_OCTO_REPO_MAP_UNTRUSTED_DATA/gi, '[filtered]');
    }
    if (text === normalized) text = original;
    text = text
        .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();
    if (text.length > maxLen) {
        return `${text.slice(0, Math.max(1, maxLen - 3))}...`;
    }
    return text;
}

/**
 * Normalize a path to POSIX forward slashes without leading `./`.
 * @param {string} relPath
 * @returns {string}
 */
function toPosix(relPath) {
    return relPath.split(path.sep).join('/').replace(/^\.\//, '');
}

/**
 * Detect likely binary content by checking for NUL bytes in the leading slice.
 * @param {Buffer} buf
 * @returns {boolean}
 */
function isBinaryBuffer(buf) {
    const sampleLen = Math.min(buf.length, 4096);
    for (let i = 0; i < sampleLen; i += 1) {
        if (buf[i] === 0) return true;
    }
    return false;
}

/**
 * Extract structural symbols with 1-based line numbers for supported languages.
 * @param {string} content
 * @param {string} language
 * @returns {{ line: number, kind: string, name: string }[]}
 */
export function extractSymbols(content, language) {
    const lines = content.split(/\r?\n/);
    /** @type {{ line: number, kind: string, name: string }[]} */
    const symbols = [];
    const seen = new Set();

    /**
     * @param {number} line
     * @param {string} kind
     * @param {string} rawName
     */
    const push = (line, kind, rawName) => {
        const name = sanitizeUntrustedText(rawName, MAX_SYMBOL_LEN);
        if (!name) return;
        const key = `${line}:${kind}:${name}`;
        if (seen.has(key)) return;
        seen.add(key);
        symbols.push({ line, kind, name });
    };

    if (language === 'javascript' || language === 'typescript') {
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const ln = i + 1;
            let m;
            if ((m = line.match(/^\s*export\s+(?:default\s+)?(?:async\s+)?function\s*\*?\s+([A-Za-z_$][A-Za-z0-9_$]*)/))) {
                push(ln, 'export fn', m[1]);
            } else if ((m = line.match(/^\s*export\s+(?:default\s+)?(?:abstract\s+)?class\s+([A-Za-z_$][A-Za-z0-9_$]*)/))) {
                push(ln, 'export class', m[1]);
            } else if ((m = line.match(/^\s*export\s+(interface|type|enum)\s+([A-Za-z_$][A-Za-z0-9_$]*)/))) {
                push(ln, `export ${m[1]}`, m[2]);
            } else if ((m = line.match(/^\s*export\s+(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*(?::[^=]+)?=/))) {
                push(ln, 'export const', m[1]);
            } else if ((m = line.match(/^(?:async\s+)?function\s*\*?\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*\(/))) {
                push(ln, 'fn', m[1]);
            } else if ((m = line.match(/^(?:abstract\s+)?class\s+([A-Za-z_$][A-Za-z0-9_$]*)\b/))) {
                push(ln, 'class', m[1]);
            } else if ((m = line.match(/^(?:interface|type|enum)\s+([A-Za-z_$][A-Za-z0-9_$]*)\b/))) {
                push(ln, 'type', m[1]);
            }
        }
        return symbols;
    }

    if (language === 'python') {
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const ln = i + 1;
            let m;
            if ((m = line.match(/^(\s*)class\s+([A-Za-z_][A-Za-z0-9_]*)\b/))) {
                push(ln, m[1].length ? 'nested class' : 'class', m[2]);
            } else if ((m = line.match(/^(\s*)(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/))) {
                push(ln, m[1].length ? 'method' : 'def', m[2]);
            }
        }
        return symbols;
    }

    if (language === 'bash') {
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const ln = i + 1;
            if (/^\s*#/.test(line)) continue;
            let m;
            if ((m = line.match(/^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_:-]*)\s*\(\)\s*(?:\{|$)/))) {
                push(ln, 'fn', m[1]);
            } else if ((m = line.match(/^\s*function\s+([A-Za-z_][A-Za-z0-9_:-]*)\s*\{/))) {
                push(ln, 'fn', m[1]);
            }
        }
        return symbols;
    }

    if (language === 'go') {
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const ln = i + 1;
            let m;
            if ((m = line.match(/^func\s+(?:\([^)]*\)\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[[^\]]*\])?\s*\(/))) {
                const exported = /^[A-Z]/.test(m[1]);
                push(ln, exported ? 'pub fn' : 'fn', m[1]);
            } else if ((m = line.match(/^type\s+([A-Za-z_][A-Za-z0-9_]*)\s+(struct|interface)\b/))) {
                const exported = /^[A-Z]/.test(m[1]);
                push(ln, exported ? `pub ${m[2]}` : m[2], m[1]);
            }
        }
        return symbols;
    }

    if (language === 'rust') {
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const ln = i + 1;
            let m;
            if ((m = line.match(/^\s*(pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:unsafe\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\b/))) {
                push(ln, m[1] ? 'pub fn' : 'fn', m[2]);
            } else if ((m = line.match(/^\s*(pub(?:\([^)]*\))?\s+)?(struct|enum|trait)\s+([A-Za-z_][A-Za-z0-9_]*)\b/))) {
                push(ln, m[1] ? `pub ${m[2]}` : m[2], m[3]);
            } else if ((m = line.match(/^\s*impl(?:<[^>]*>)?\s+([A-Za-z_][^{]*)\{/))) {
                push(ln, 'impl', m[1].trim());
            }
        }
        return symbols;
    }

    if (language === 'markdown') {
        let inFence = false;
        let fenceChar = '';
        for (let i = 0; i < lines.length; i += 1) {
            const line = lines[i];
            if (line.length > MAX_LINE_LEN) continue;
            const fenceMatch = line.match(/^\s*(`{3,}|~{3,})/);
            if (fenceMatch) {
                const ch = fenceMatch[1][0];
                if (!inFence) {
                    inFence = true;
                    fenceChar = ch;
                } else if (ch === fenceChar) {
                    inFence = false;
                    fenceChar = '';
                }
                continue;
            }
            if (inFence) continue;
            const m = line.match(/^#{1,2}\s+(\S.*)$/);
            if (m) {
                const level = line.startsWith('##') ? 'h2' : 'h1';
                // Strip trailing whitespace and closing ATX '#' in linear time (no nested quantifiers).
                let rawHeading = m[1];
                let end = rawHeading.length;
                while (end > 0 && (rawHeading[end - 1] === ' ' || rawHeading[end - 1] === '\t')) end -= 1;
                while (end > 0 && rawHeading[end - 1] === '#') end -= 1;
                while (end > 0 && (rawHeading[end - 1] === ' ' || rawHeading[end - 1] === '\t')) end -= 1;
                const heading = rawHeading.slice(0, end);
                if (heading) push(i + 1, level, heading);
            }
        }
        return symbols;
    }

    return symbols;
}

/**
 * Discover changed files in git diff / working tree relative to root.
 * Uses `--relative` and NUL-delimited `-z` output so subdirectory `--root`
 * invocations and non-ASCII filenames match scanned relative paths identically.
 * Fails gracefully with an empty set outside a git repository.
 * @param {string} root
 * @param {boolean} includeUntracked
 * @param {number} deadline
 * @param {string} [base]
 * @param {Set<string>} [deleted] receives the paths Git reports as deleted
 * @returns {Set<string>}
 */
function getGitDiffFiles(root, includeUntracked, deadline, base, deleted = new Set()) {
    /** @type {Set<string>} */
    const files = new Set();
    const commands = [
        ['diff', '--relative', '--name-status', '--no-renames', '-z'],
        ['diff', '--cached', '--relative', '--name-status', '--no-renames', '-z'],
    ];
    if (base) commands.push(['diff', '--relative', '--name-status', '--no-renames', '-z', base]);
    if (includeUntracked) commands.push(['ls-files', '--others', '--exclude-standard', '-z']);
    for (const gitArgs of commands) {
        const timeout = deadline - Date.now();
        if (timeout <= 0) break;
        const res = runMapGit(root, [...gitArgs, '--', '.', ...GIT_SKIP_PATHSPECS], timeout, undefined, MAX_GIT_DIFF_BYTES);
        const error = /** @type {NodeJS.ErrnoException | undefined} */ (res.error);
        if ((res.status !== 0 && error?.code !== 'ENOBUFS' && error?.code !== 'ETIMEDOUT') || !res.stdout) {
            if (base && gitArgs.at(-1) === base) throw new Error(`Unable to compare with commit ${base}`);
            continue;
        }
        // Each path in a diff follows its one-letter status.
        let status = '';
        for (const entry of decodeGitPaths(res.stdout, true)) {
            if (gitArgs[0] === 'diff' && !status) {
                status = entry;
                continue;
            }
            const norm = toPosix(entry);
            if (norm) {
                files.add(norm);
                if (status === 'D') deleted.add(norm);
            }
            status = '';
        }
    }
    return files;
}

/** @param {string} root @param {string[]} args @param {number} [timeout] @param {string} [input] @param {number} [maxBuffer] @param {NodeJS.ProcessEnv} [gitEnv] */
function runMapGit(root, args, timeout = MAX_SCAN_MS, input, maxBuffer = MAX_GIT_OUTPUT_BYTES, gitEnv = {}) {
    const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.toUpperCase().startsWith('GIT_')));
    return spawnSync('git', ['--no-optional-locks', '-c', 'core.fsmonitor=false', '-C', root, ...args], {
        env: {...env, ...gitEnv, LC_ALL: 'C'},
        shell: false,
        input,
        timeout,
        maxBuffer,
    });
}

/** @param {string} file */
function isDirectory(file) {
    try {
        return fs.lstatSync(file).isDirectory();
    } catch {
        return false;
    }
}

/** @param {string} file */
function isMissing(file) {
    try {
        fs.lstatSync(file);
        return false;
    } catch {
        return true;
    }
}

/** @param {string} directory */
function hasFiles(directory) {
    try {
        return fs.readdirSync(directory).length > 0;
    } catch {
        return false;
    }
}

/** @param {Buffer} output @param {boolean} [keepInvalid] yield an empty string for each unusable name */
function* decodeGitPaths(output, keepInvalid = false) {
    let start = 0;
    for (let end = output.indexOf(0); end !== -1; end = output.indexOf(0, start)) {
        const bytes = output.subarray(start, end);
        start = end + 1;
        const name = bytes.toString('utf8');
        // A lossy decoding can name a different file from the Git entry.
        if (name && Buffer.from(name, 'utf8').equals(bytes)) yield name;
        else if (keepInvalid) yield '';
    }
}

/** @param {string} root @param {boolean} trackedOnly @param {string[]} focusList @param {() => Iterable<string>} findChangedFiles @param {number} deadline @param {() => string | null} emptyGitDir */
function getGitFiles(root, trackedOnly, focusList, findChangedFiles, deadline, emptyGitDir) {
    if (trackedOnly) {
        const worktree = runMapGit(root, ['rev-parse', '--is-inside-work-tree'], deadline - Date.now());
        if (worktree.status !== 0 || worktree.stdout.toString('utf8').trim() !== 'true') {
            throw new Error('A Git worktree is required for --tracked-only');
        }
    }

    /** @type {Set<string>} */
    const paths = new Set();
    /** @type {Set<string>} */
    const childUntracked = new Set();
    // Files in untracked nested repositories, grouped by the enclosing
    // repository whose ignore rules apply to them.
    /** @type {Map<string, {directory: string, files: Set<string>, gitEnv?: NodeJS.ProcessEnv}>} */
    const embeddedFiles = new Map();

    // Set when the root lies inside a submodule that has no Git data.
    /** @type {NodeJS.ProcessEnv | undefined} */
    let rootEnv;
    let rootTracked = false;
    let gitMissing = false;

    /**
     * List source without its own Git data through an empty repository, so its
     * ignore rules apply and those of the parent do not.
     * @param {string} worktree
     */
    function exportedEnv(worktree) {
        const gitDir = emptyGitDir();
        return gitDir ? {GIT_DIR: gitDir, GIT_WORK_TREE: worktree} : undefined;
    }

    /** Whether the index records a submodule at this path from the top of the repository. @param {string} name */
    function isSubmodule(name) {
        const listed = runMapGit(root, ['ls-files', '-z', '--stage', '--full-name', '--', `:(top,literal)${name}`],
            Math.max(1, deadline - Date.now()), undefined, 64 * 1024);
        // During a merge conflict, one path can have several entries.
        for (const entry of decodeGitPaths(listed.stdout)) {
            if (entry.startsWith('160000 ') && entry.slice(entry.indexOf('\t') + 1).replace(/\/$/, '') === name) return true;
        }
        return false;
    }

    /** The root's path from the top of its repository, or null outside one. */
    function rootPrefix() {
        const prefix = runMapGit(root, ['rev-parse', '--show-prefix'], Math.max(1, deadline - Date.now()));
        return prefix.status === 0 ? prefix.stdout.toString('utf8').replace(/\n$/, '') : null;
    }

    /** Find the submodule without Git data that contains the root. */
    function findExportedRoot() {
        let name = rootPrefix()?.replace(/\/$/, '');
        for (let directory = root; name && name !== '.'; name = path.posix.dirname(name)) {
            if (isSubmodule(name)) return directory;
            directory = path.dirname(directory);
        }
        return null;
    }

    /** @type {Set<string>} */
    const untrackedPaths = new Set();
    /** @type {Map<string, boolean>} */
    const directories = new Map();
    /** @param {string} file */
    function isPresent(file) {
        const directory = path.posix.dirname(file);
        let present = directories.get(directory);
        if (present === undefined) {
            present = fs.existsSync(path.join(root, directory));
            directories.set(directory, present);
        }
        return present && fs.existsSync(path.join(root, file));
    }
    const isUntracked = (/** @type {string} */ entry) => entry.startsWith('? ');

    // Submodules without Git data that contain a focused path.
    /** @type {Set<string>} */
    const exportedFocus = new Set();

    /** @param {string[]} focus */
    function listFiles(focus) {
        let remainingBytes = MAX_GIT_OUTPUT_BYTES;
        /** @type {{directory: string, prefix: string, focus: string[], owner: {directory: string, prefix: string, gitEnv?: NodeJS.ProcessEnv}, gitEnv?: NodeJS.ProcessEnv, entries?: string[]}[]} */
        const pending = [{directory: root, prefix: '', focus, owner: {directory: root, prefix: '', gitEnv: rootEnv}, gitEnv: rootEnv}];
        /** @type {typeof pending} */
        const later = [];
        let truncated = false;

        /** @param {typeof pending[number]} repository */
        function readEntries(repository) {
            const {directory, prefix, focus: localFocus, gitEnv} = repository;
            const timeout = Math.max(1, deadline - Date.now());
            const args = ['ls-files', '-z', '-t', '--cached'];
            if (!trackedOnly) args.push('--stage', '--abbrev=4', '--others', '--exclude-standard');
            if (localFocus.length) {
                // A pathspec inside a gitlink does not select the link itself.
                // Untracked repositories need the trailing slash, even when
                // the repository directory is the focus.
                const pathspecs = new Set(localFocus);
                if (!trackedOnly) {
                    for (const file of localFocus) {
                        for (let parent = file; parent !== '.'; parent = path.posix.dirname(parent)) {
                            const candidate = resolveSafePriorityFile(directory, parent);
                            if (candidate && (exportedFocus.has(parent) || fs.existsSync(path.join(candidate, '.git')))) pathspecs.add(`${parent}/`);
                        }
                    }
                }
                // Git cuts the directory shared by the wanted paths off the exclusions too, which
                // breaks them. `.git` never matches a file, and it keeps that shared part empty.
                pathspecs.add('.git');
                args.push('--', ...[...pathspecs].map(name => `:(literal)${name}`), ...GIT_SKIP_PATHSPECS);
            } else {
                args.push('--', '.', ...GIT_SKIP_PATHSPECS);
            }
            let res = runMapGit(directory, args, timeout, undefined, undefined, gitEnv);
            let error = /** @type {NodeJS.ErrnoException | undefined} */ (res.error);
            const large = error?.code === 'ENOBUFS';
            if (large) {
                // Files missing from the worktree and untracked files can crowd out the rest, so
                // read further. The files kept below still count against the smaller limit.
                res = runMapGit(directory, args, Math.max(1, deadline - Date.now()), undefined, MAX_GIT_RETRY_BYTES, gitEnv);
                error = /** @type {NodeJS.ErrnoException | undefined} */ (res.error);
            }
            const unavailable = error?.code === 'ENOENT' ||
                (res.status === 128 && /not a git repository|must be run in a work tree/.test(res.stderr?.toString('utf8') ?? ''));
            if (unavailable && !trackedOnly && !prefix && !gitEnv && !focus.length) {
                gitMissing = error?.code === 'ENOENT';
                return null;
            }
            if ((prefix || gitEnv) && res.status === 128) {
                // A moved or incomplete submodule can leave a stale .git pointer.
                // Git words this error differently across platforms.
                truncated = true;
                return [];
            }
            const outputTruncated = error?.code === 'ETIMEDOUT' ||
                (error?.code === 'ENOBUFS' && res.stdout.length >= MAX_GIT_OUTPUT_BYTES);
            if (res.status !== 0 && !outputTruncated) {
                const reason = error?.code ?? res.signal ?? res.status;
                throw new Error('Unable to enumerate repository files with Git (ls-files: ' + reason + ')');
            }
            truncated ||= outputTruncated;
            const tracked = [];
            const untracked = [];
            for (const entry of decodeGitPaths(res.stdout)) {
                if (isUntracked(entry)) {
                    untracked.push(entry);
                    continue;
                }
                // Checking every file is slow, so only do it when a listing exceeds the limit.
                if (large || entry.startsWith('S ')) {
                    if (Date.now() >= deadline) {
                        truncated = true;
                        break;
                    }
                    const file = prefix + entry.slice(trackedOnly ? 2 : entry.indexOf('\t') + 1);
                    if (!isPresent(file)) {
                        if (!prefix) rootTracked = true;
                        continue;
                    }
                }
                tracked.push(entry);
            }
            // Take tracked files first, including those in submodules, so that
            // generated files cannot crowd them out.
            if (untracked.length) later.push({...repository, entries: untracked});
            return tracked;
        }

        for (let next = 0; next < pending.length || later.length;) {
            const repository = next < pending.length ? pending[next++] : /** @type {typeof pending[number]} */ (later.shift());
            if (deadline <= Date.now() || remainingBytes <= 0) return true;
            const {prefix, owner} = repository;
            const entries = repository.entries ?? readEntries(repository);
            if (entries === null) return null;
            const seenChildren = new Set();
            for (const entry of entries) {
                const listedFile = prefix + entry.slice(trackedOnly || isUntracked(entry) ? 2 : entry.indexOf('\t') + 1);
                remainingBytes -= Buffer.byteLength(entry) + 1;
                if (remainingBytes < 0) {
                    truncated = true;
                    break;
                }
                if (trackedOnly) {
                    paths.add(listedFile);
                    continue;
                }
                const untracked = isUntracked(entry);
                const tab = entry.indexOf('\t');
                if (!untracked && tab < 0) continue;
                const file = listedFile;
                const childRepository = untracked ? file.endsWith('/') : entry.slice(2, 9) === '160000 ';
                if (!prefix && !untracked && file !== './') rootTracked = true;
                if (!childRepository) {
                    // A listed file is already checked or queued, so a retry must not queue it again.
                    const listed = paths.has(file);
                    paths.add(file);
                    if (untracked) untrackedPaths.add(file);
                    if (prefix && untracked && !owner.gitEnv) childUntracked.add(file);
                    if (owner.prefix !== prefix && !listed) {
                        const group = embeddedFiles.get(owner.prefix) ?? {directory: owner.directory, files: new Set(), gitEnv: owner.gitEnv};
                        group.files.add(file.slice(owner.prefix.length));
                        embeddedFiles.set(owner.prefix, group);
                    }
                    continue;
                }
                const childPath = file.replace(/\/$/, '');
                if (seenChildren.has(childPath)) continue;
                seenChildren.add(childPath);
                const child = resolveSafePriorityFile(root, childPath);
                if (!child) continue;
                const exported = !fs.existsSync(path.join(child, '.git'));
                if (exported && (untracked || !hasFiles(child))) continue;
                const childPrefix = `${childPath}/`;
                // Focus on this repository or a parent directory selects all of it.
                const wholeChild = focus.some(name => childPrefix.startsWith(`${name}/`));
                const childFocus = wholeChild ? [] : focus.filter(name => name.startsWith(childPrefix))
                    .map(name => name.slice(childPrefix.length));
                if (focus.length && !wholeChild && !childFocus.length) continue;
                const childEnv = exported ? exportedEnv(child) : undefined;
                if (exported && !childEnv) {
                    truncated = true;
                    continue;
                }
                pending.push({
                    directory: child, prefix: childPrefix, focus: childFocus, gitEnv: childEnv,
                    // A submodule has its own rules; an untracked repository also follows its owner's.
                    owner: untracked ? owner : {directory: child, prefix: childPrefix, gitEnv: childEnv},
                });
            }
        }
        return truncated;
    }
    /** Drop files that an enclosing repository ignores. */
    function removeIgnored() {
        // The owner's index never lists these files; matching against it is quadratic.
        for (const [ownerPrefix, {directory, files, gitEnv}] of embeddedFiles) {
            const timeout = deadline - Date.now();
            const ignored = timeout > 0
                ? runMapGit(directory, ['check-ignore', '--no-index', '-z', '--stdin'], timeout, [...files].map(file => `./${file}\0`).join(''), undefined, gitEnv)
                : null;
            const error = /** @type {NodeJS.ErrnoException | undefined} */ (ignored?.error);
            if (!ignored || error?.code === 'ETIMEDOUT') {
                // Out of time: leave out files whose ignore rules were not checked.
                truncated = true;
                for (const file of files) {
                    paths.delete(ownerPrefix + file);
                    childUntracked.delete(ownerPrefix + file);
                }
                continue;
            }
            if (ignored.status !== 0) continue;
            // Git repeats each name as given. The `./` stops it from reading a leading `:` as pathspec syntax.
            for (const name of decodeGitPaths(ignored.stdout)) {
                const file = name.slice(2);
                paths.delete(ownerPrefix + file);
                childUntracked.delete(ownerPrefix + file);
            }
        }
        embeddedFiles.clear();
    }
    let truncated = listFiles([]);
    if (gitMissing) return null;
    // Without a repository, the root's own ignore rules still apply.
    const exportedRoot = truncated === null ? root : trackedOnly || rootTracked ? null : findExportedRoot();
    if (exportedRoot) {
        // The first listing applied the parent's rules, so replace it.
        paths.clear();
        childUntracked.clear();
        embeddedFiles.clear();
        rootEnv = exportedEnv(exportedRoot);
        truncated = rootEnv ? listFiles([]) ?? true : true;
        if (!rootEnv) return { paths, truncated, focusPaths: focusList, childUntracked };
    }
    truncated ??= true;
    /** @type {Set<string>} */
    const missingFiles = new Set();
    /** @type {Set<string>} */
    const missingDirectories = new Set();
    const focusSpellings = focusList.map(focus => {
        if (paths.has(focus)) return [focus];
        const resolved = resolveSafePriorityFile(root, focus, true);
        if (!resolved) return [focus];
        const relative = toPosix(path.relative(root, resolved));
        if (paths.has(relative)) return [relative];
        const spellings = [relative];
        const composed = relative.normalize('NFC');
        // Git can precompose a pathname that the filesystem lists decomposed.
        // Accept the alias only if it resolves to the same directory entry.
        if (composed !== relative && resolveSafePriorityFile(root, composed, true) === resolved) {
            spellings.push(composed);
        }
        if (truncated) {
            const missing = isDirectory(resolved) ? missingDirectories : missingFiles;
            for (const spelling of spellings) missing.add(spelling);
        }
        return spellings;
    });
    // Confirm explicit focus paths independently when their index entries may lie
    // beyond the retained prefix. Query files apart from directories, so a large
    // directory cannot exhaust the output limit before an exact file is found.
    if (!trackedOnly && !rootEnv && missingFiles.size + missingDirectories.size) {
        const prefix = rootPrefix() ?? '';
        const checked = new Set(['.']);
        for (const focus of [...missingFiles, ...missingDirectories]) {
            for (let parent = focus; !checked.has(parent); parent = path.posix.dirname(parent)) {
                checked.add(parent);
                if (isSubmodule(prefix + parent)) exportedFocus.add(parent);
            }
        }
    }
    for (const missing of [missingFiles, missingDirectories]) {
        if (missing.size) listFiles([...missing]);
    }
    // Finish the listing first, so slow change discovery cannot use up its time.
    removeIgnored();
    // No repository records changes to such a root.
    const changedFiles = exportedRoot ? [] : findChangedFiles();
    if (truncated) {
        // Changed files may also lie beyond the retained prefix. Query them in
        // batches that fit the Windows command-line limit.
        /** @type {string[]} */
        let batch = [];
        let batchBytes = 0;
        for (const changed of changedFiles) {
            if (Date.now() >= deadline) break;
            if (paths.has(changed) || !fs.existsSync(path.join(root, changed))) continue;
            const size = Buffer.byteLength(changed) + 1;
            if (batch.length && batchBytes + size > 16000) {
                listFiles(batch);
                batch = [];
                batchBytes = 0;
            }
            batch.push(changed.replace(/\/$/, ''));
            batchBytes += size;
        }
        if (batch.length) listFiles(batch);
    }
    removeIgnored();
    const focusPaths = focusSpellings.map(spellings => spellings.find(name => paths.has(name)) ?? spellings[0]);
    // Keep tracked files first across submodules too.
    for (const file of untrackedPaths) {
        if (paths.delete(file)) paths.add(file);
    }
    return { paths, truncated, focusPaths, childUntracked };
}

/** @param {string} name */
function skipPathName(name) {
    return SKIP_DIRS.has(name) || SENSITIVE_NAME.test(name) || (name.startsWith('.') && name !== '.github');
}

/**
 * Inspect and extract symbols from a single candidate file strictly inside
 * `canonicalRoot`, refusing symlinks in any path segment, ignored dirs,
 * binary content, or oversized files.
 * @param {string} canonicalRoot
 * @param {string} fullPath
 * @returns {{ path: string, language: string, mtimeMs: number, symbols: { line: number, kind: string, name: string }[] } | null}
 */
function inspectCandidateFile(canonicalRoot, fullPath) {
    let stat;
    try {
        stat = fs.lstatSync(fullPath);
    } catch {
        return null;
    }
    if (stat.isSymbolicLink() || !stat.isFile()) return null;
    if (stat.size === 0 || stat.size > MAX_FILE_BYTES) return null;

    const ext = path.extname(fullPath).toLowerCase();
    if (BINARY_EXTENSIONS.has(ext)) return null;
    const language = LANG_BY_EXT.get(ext);
    if (!language) return null;

    // Ensure canonical path stays strictly under canonicalRoot.
    let realFile;
    try {
        realFile = fs.realpathSync(fullPath);
    } catch {
        return null;
    }
    if (realFile !== canonicalRoot && !realFile.startsWith(`${canonicalRoot}${path.sep}`)) {
        return null;
    }

    let buf;
    /** @type {number | undefined} */
    let fd;
    try {
        // Read only the file checked above, not one swapped in since.
        const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0) | (fs.constants.O_NOFOLLOW ?? 0);
        fd = fs.openSync(fullPath, flags);
        const opened = fs.fstatSync(fd);
        if (!opened.isFile() || opened.dev !== stat.dev || opened.ino !== stat.ino || opened.size > MAX_FILE_BYTES) return null;
        buf = fs.readFileSync(fd);
    } catch {
        return null;
    } finally {
        if (fd !== undefined) fs.closeSync(fd);
    }
    if (isBinaryBuffer(buf)) return null;

    const relPath = toPosix(path.relative(canonicalRoot, fullPath));
    if (!relPath) return null;

    const symbols = extractSymbols(buf.toString('utf8'), language);
    return {
        path: relPath,
        language,
        mtimeMs: stat.mtimeMs,
        symbols,
    };
}

/**
 * Verify that every path segment from `canonicalRoot` down to `relPath` is a
 * real (non-symlink) directory/file and does not enter skipped directories.
 * @param {string} canonicalRoot
 * @param {string} relPath
 * @param {boolean} [matchSpelling]
 * @returns {string | null}
 */
function resolveSafePriorityFile(canonicalRoot, relPath, matchSpelling = false) {
    const clean = toPosix(relPath).replace(/^\/+/, '').replace(/\/+$/, '');
    if (!clean) return null;
    const parts = clean.split('/');
    let cur = canonicalRoot;
    for (let i = 0; i < parts.length; i += 1) {
        const part = parts[i];
        if (!part || skipPathName(part)) return null;
        let next = path.join(cur, part);
        let st;
        try {
            st = fs.lstatSync(next);
            if (matchSpelling) {
                // Only correct spelling for paths the filesystem resolved.
                // Prefer an exact or case-preserving match.
                const names = fs.readdirSync(cur);
                if (!names.includes(part)) {
                    const normalized = part.normalize('NFC');
                    const folded = normalized.toLowerCase();
                    const actual = names.find(name => name.normalize('NFC') === normalized)
                        ?? names.find(name => name.normalize('NFC').toLowerCase() === folded);
                    if (!actual || skipPathName(actual)) return null;
                    next = path.join(cur, actual);
                    const actualStat = fs.lstatSync(next);
                    if (st.dev !== actualStat.dev || st.ino !== actualStat.ino) return null;
                    st = actualStat;
                }
            }
        } catch {
            return null;
        }
        if (st.isSymbolicLink()) return null;
        if (i < parts.length - 1 && !st.isDirectory()) return null;
        cur = next;
    }
    return cur;
}

/**
 * Safely walk a repository root, reserving priority slots for explicit focus
 * and diff files before filling remaining capacity under strict file, entry,
 * and wall-clock bounds.
 * @param {string} canonicalRoot
 * @param {{
 *   maxFiles: number,
 *   maxEntries: number,
 *   maxMs: number,
 *   priorityPaths?: string[],
 *   focusPaths?: string[],
 *   gitFiles?: Set<string> | null,
 * }} limits
 * @returns {{ files: { path: string, language: string, mtimeMs: number, symbols: { line: number, kind: string, name: string }[] }[], scanTruncated: boolean }}
 */
function scanRepository(canonicalRoot, limits) {
    const { maxFiles, maxEntries, maxMs, priorityPaths = [], focusPaths = [], gitFiles = null } = limits;
    /** @type {{ path: string, language: string, mtimeMs: number, symbols: { line: number, kind: string, name: string }[] }[]} */
    const results = [];
    /** @type {Set<string>} */
    const seenPaths = new Set();
    let visitedEntries = 0;
    let scanTruncated = false;
    const deadline = Date.now() + maxMs;

    // Reserve priority slots for explicit --focus / --diff files first so huge
    // repositories hitting walk bounds never drop requested target files, while
    // still charging eligible candidates against maxEntries and maxMs bounds.
    const paths = gitFiles
        ? new Set([
            ...focusPaths.filter(rel => gitFiles.has(rel)),
            ...[...gitFiles].filter(rel => focusPaths.some(focus => rel.startsWith(`${focus}/`))),
            ...priorityPaths.filter(rel => gitFiles.has(rel)),
            ...gitFiles,
        ])
        : priorityPaths;
    for (const rel of paths) {
        if (Date.now() >= deadline) {
            scanTruncated = true;
            break;
        }
        if (gitFiles && rel.split('/').some(skipPathName)) continue;
        if (results.length >= maxFiles || visitedEntries >= maxEntries) {
            scanTruncated = true;
            break;
        }
        const safePath = resolveSafePriorityFile(canonicalRoot, rel);
        if (!safePath) continue;
        // Git also lists files missing from the worktree. They do not use up the limit.
        visitedEntries += 1;
        const inspected = inspectCandidateFile(canonicalRoot, safePath);
        if (!inspected || seenPaths.has(inspected.path)) continue;
        seenPaths.add(inspected.path);
        results.push(inspected);
    }
    if (gitFiles || scanTruncated) return { files: results, scanTruncated };

    const stack = [canonicalRoot];

    while (stack.length > 0) {
        if (results.length >= maxFiles || visitedEntries >= maxEntries || Date.now() >= deadline) {
            scanTruncated = true;
            break;
        }
        const currentDir = /** @type {string} */ (stack.pop());
        /** @type {fs.Dirent[]} */
        let entries;
        try {
            entries = fs.readdirSync(currentDir, { withFileTypes: true });
        } catch {
            continue;
        }
        entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));

        /** @type {string[]} */
        const subdirs = [];
        for (const entry of entries) {
            if (results.length >= maxFiles || visitedEntries >= maxEntries || Date.now() >= deadline) {
                scanTruncated = true;
                break;
            }
            visitedEntries += 1;
            if (skipPathName(entry.name)) continue;
            const fullPath = path.join(currentDir, entry.name);
            let stat;
            try {
                stat = fs.lstatSync(fullPath);
            } catch {
                continue;
            }
            // Never follow symlinks (prevents escaping canonicalRoot or cycles).
            if (stat.isSymbolicLink()) continue;

            if (stat.isDirectory()) {
                subdirs.push(fullPath);
                continue;
            }
            if (!stat.isFile()) continue;

            const candidateRel = toPosix(path.relative(canonicalRoot, fullPath));
            if (!candidateRel || seenPaths.has(candidateRel)) continue;

            const inspected = inspectCandidateFile(canonicalRoot, fullPath);
            if (!inspected) continue;
            seenPaths.add(inspected.path);
            results.push(inspected);
        }

        if (scanTruncated) break;

        // Push subdirectories in reverse order so lexicographically earlier dirs pop first.
        for (let i = subdirs.length - 1; i >= 0; i -= 1) {
            stack.push(subdirs[i]);
        }
    }

    return { files: results, scanTruncated };
}

/**
 * Normalize focus patterns from string or string array (supporting CSV).
 * @param {string | string[] | undefined} rawFocus
 * @returns {string[]}
 */
function normalizeFocusList(rawFocus) {
    if (!rawFocus) return [];
    const list = Array.isArray(rawFocus) ? rawFocus : [rawFocus];
    /** @type {string[]} */
    const out = [];
    for (const item of list) {
        for (const piece of String(item).split(',')) {
            const norm = toPosix(piece.trim()).replace(/^\/+/, '').replace(/\/+$/, '');
            if (norm) out.push(norm);
        }
    }
    return [...new Set(out)];
}

/**
 * Generate a ranked, token-budgeted structural repository map.
 * @param {{
 *   root?: string,
 *   focus?: string | string[],
 *   diff?: boolean,
 *   diffBase?: string,
 *   trackedOnly?: boolean,
 *   budget?: number,
 *   maxFiles?: number,
 *   maxEntries?: number,
 *   maxMs?: number,
 * }} [options]
 */
export function generateRepoMap(options = {}) {
    const rawRoot = options.root ? path.resolve(options.root) : process.cwd();
    const canonicalRoot = fs.realpathSync(rawRoot);
    const stat = fs.statSync(canonicalRoot);
    if (!stat.isDirectory()) {
        throw new Error(`Repo map root is not a directory: ${rawRoot}`);
    }

    let budget = DEFAULT_BUDGET_TOKENS;
    if (options.budget !== undefined) {
        if (!Number.isSafeInteger(options.budget) || options.budget < MIN_BUDGET_TOKENS || options.budget > MAX_BUDGET_TOKENS) {
            throw new RangeError(`--budget must be an integer between ${MIN_BUDGET_TOKENS} and ${MAX_BUDGET_TOKENS} (got: ${options.budget})`);
        }
        budget = options.budget;
    }
    const maxFiles = Number.isInteger(options.maxFiles) && /** @type {number} */ (options.maxFiles) > 0
        ? /** @type {number} */ (options.maxFiles)
        : MAX_SCAN_FILES;
    const maxEntries = Number.isInteger(options.maxEntries) && /** @type {number} */ (options.maxEntries) > 0
        ? /** @type {number} */ (options.maxEntries)
        : MAX_SCAN_ENTRIES;
    const maxMs = Number.isInteger(options.maxMs) && /** @type {number} */ (options.maxMs) > 0
        ? /** @type {number} */ (options.maxMs)
        : MAX_SCAN_MS;
    const focusList = normalizeFocusList(options.focus);
    const gitDeadline = Date.now() + MAX_SCAN_MS;
    /** @type {Set<string>} */
    let diffSet = new Set();
    /** @type {Set<string>} */
    const deletedFiles = new Set();
    let diffTruncated = false;
    let emptyGit = '';
    let gitInventory;
    try {
        gitInventory = getGitFiles(canonicalRoot, options.trackedOnly ?? false, focusList, () => {
            if (options.diff) diffSet = getGitDiffFiles(canonicalRoot, !options.trackedOnly, gitDeadline, options.diffBase, deletedFiles);
            diffTruncated = options.diff === true && Date.now() >= gitDeadline;
            return diffSet;
        }, gitDeadline, () => {
            if (emptyGit) return emptyGit;
            // Git recorded whether this filesystem ignores case when it created the repository.
            const setting = runMapGit(canonicalRoot, ['config', '--type=bool', 'core.ignorecase'], Math.max(1, gitDeadline - Date.now()));
            const ignoreCase = setting.stdout?.toString('utf8').trim() === 'true';
            try {
                // Written directly, because user settings can make `git init` fail.
                emptyGit = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-map-git-'));
                for (const name of ['objects', 'refs']) fs.mkdirSync(path.join(emptyGit, name));
                fs.writeFileSync(path.join(emptyGit, 'config'), `[core]\n\tignorecase = ${ignoreCase}\n`);
                fs.writeFileSync(path.join(emptyGit, 'HEAD'), 'ref: refs/heads/main\n');
            } catch {
                return null;
            }
            return emptyGit;
        });
    } finally {
        if (emptyGit) fs.rmSync(emptyGit, { recursive: true, force: true });
    }
    const gitFiles = gitInventory?.paths ?? null;
    const focusPaths = gitInventory?.focusPaths ?? focusList;
    if (options.diff && gitInventory) {
        for (const file of gitInventory.childUntracked) diffSet.add(file);
    }
    for (const file of diffSet) {
        // A tracked-only map keeps deletions, but not files that Git stopped tracking.
        const excluded = file.split('/').some(skipPathName);
        if (excluded || (options.trackedOnly && gitFiles && !gitFiles.has(file) && fs.existsSync(path.join(canonicalRoot, file)))) diffSet.delete(file);
    }

    const { files: scanned, scanTruncated: walkTruncated } = scanRepository(canonicalRoot, {
        maxFiles,
        maxEntries,
        maxMs,
        priorityPaths: [...new Set([...focusPaths, ...diffSet])],
        focusPaths,
        gitFiles,
    });
    const scanTruncated = walkTruncated || diffTruncated || (gitInventory?.truncated ?? false);

    // Collect priority directories from focus + diff for proximity scoring.
    /** @type {Set<string>} */
    const priorityDirs = new Set();
    /** @type {Set<string>} */
    const priorityTopDirs = new Set();
    for (const p of [...focusPaths, ...diffSet]) {
        const dir = path.posix.dirname(p);
        if (dir && dir !== '.') priorityDirs.add(dir);
        const top = p.split('/')[0];
        if (top && p.includes('/')) priorityTopDirs.add(top);
    }

    let minMtime = Infinity;
    let maxMtime = -Infinity;
    for (const f of scanned) {
        if (f.mtimeMs < minMtime) minMtime = f.mtimeMs;
        if (f.mtimeMs > maxMtime) maxMtime = f.mtimeMs;
    }
    const mtimeSpan = maxMtime > minMtime ? maxMtime - minMtime : 0;

    const ranked = scanned.map((file) => {
        let score = 0;
        /** @type {string[]} */
        const reasons = [];

        const exactFocus = focusPaths.some((f) => file.path === f);
        const partialFocus = !exactFocus && focusPaths.some((f) =>
            file.path.startsWith(`${f}/`)
            || file.path.endsWith(`/${f}`)
            || path.posix.basename(file.path) === f
            || file.path.includes(f));
        if (exactFocus) {
            score += 1000;
            reasons.push('focus');
        } else if (partialFocus) {
            score += 500;
            reasons.push('focus-match');
        }

        if (diffSet.has(file.path)) {
            score += 700;
            reasons.push('diff');
        }

        const dir = path.posix.dirname(file.path);
        const topDir = file.path.split('/')[0];
        if (priorityDirs.has(dir)) {
            score += 200;
            if (!reasons.length) reasons.push('nearby');
        } else if (file.path.includes('/') && priorityTopDirs.has(topDir)) {
            score += 80;
        }

        score += Math.min(120, file.symbols.length * 10);
        if (mtimeSpan > 0) {
            score += Math.round(((file.mtimeMs - minMtime) / mtimeSpan) * 20);
        }

        return {
            path: file.path,
            language: file.language,
            score,
            reasons,
            symbols: file.symbols,
        };
    });

    ranked.sort((a, b) => (b.score - a.score) || (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));

    const maxBytes = budget * CHARS_PER_TOKEN;
    const scanLabel = scanTruncated ? ', scan truncated' : '';
    const headerBase = `# Repo Map (budget: ${budget} tokens, scanned: ${scanned.length} files${scanLabel})`;
    const prefix = REPO_MAP_BEGIN + '\n' + headerBase + '\n';
    const bodyByteLimit = maxBytes - Buffer.byteLength(prefix + REPO_MAP_END + '\n');

    /** @type {string[]} */
    const bodyLines = [];
    let bodyBytes = 0;
    let truncated = false;
    let symbolsIncluded = 0;
    /** @type {{ path: string, language: string, score: number, reasons: string[], symbols: { line: number, kind: string, name: string }[] }[]} */
    const includedEntries = [];
    /** @type {Set<string>} */
    const includedPaths = new Set();

    /** @type {{ entry: typeof ranked[number] | null, fileLine: string, fileLineCost: number }[]} */
    const fileHeaders = ranked.flatMap(entry => {
        const displayPath = sanitizeUntrustedText(entry.path, 260);
        if (!displayPath) return [];
        const tag = entry.reasons.length ? ` [${entry.reasons.join(',')}]` : '';
        const fileLine = `${displayPath}${tag}`;
        return [{ entry, fileLine, fileLineCost: Buffer.byteLength(fileLine) + 1 }];
    });

    // Name deleted files after the other changed files. They have no source to scan.
    const firstUnchanged = fileHeaders.findIndex(({ entry }) => entry !== null && entry.score < 700);
    const unchangedHeaders = fileHeaders.splice(firstUnchanged < 0 ? fileHeaders.length : firstUnchanged);
    for (const file of [...deletedFiles].sort()) {
        if (!diffSet.has(file) || !isMissing(path.join(canonicalRoot, file))) continue;
        const displayPath = sanitizeUntrustedText(file, 260);
        if (!displayPath) continue;
        const fileLine = `${displayPath} [deleted]`;
        fileHeaders.push({ entry: null, fileLine, fileLineCost: Buffer.byteLength(fileLine) + 1 });
    }
    for (const header of unchangedHeaders) fileHeaders.push(header);

    // Reserve headers for explicitly focused files. Broad focus hints affect
    // ranking without reserving space for every match.
    const focusHeaders = new Set();
    let reservedBytes = 0;
    for (const header of fileHeaders) {
        const { entry, fileLineCost } = header;
        if (entry?.reasons.includes('focus')) {
            if (reservedBytes + fileLineCost > bodyByteLimit) continue;
            focusHeaders.add(header);
            reservedBytes += fileLineCost;
        }
    }

    for (const header of fileHeaders) {
        const { entry, fileLine, fileLineCost } = header;
        if (focusHeaders.has(header)) reservedBytes -= fileLineCost;
        if (bodyBytes + fileLineCost + reservedBytes > bodyByteLimit) {
            truncated = true;
            continue;
        }

        bodyLines.push(fileLine);
        bodyBytes += fileLineCost;
        if (!entry) continue;

        /** @type {{ line: number, kind: string, name: string }[]} */
        const packedSymbols = [];
        for (const sym of entry.symbols) {
            const symLine = `  L${sym.line}: ${sym.kind} ${sym.name}`;
            const symCost = Buffer.byteLength(symLine) + 1;
            if (bodyBytes + symCost + reservedBytes > bodyByteLimit) {
                truncated = true;
                break;
            }
            bodyLines.push(symLine);
            bodyBytes += symCost;
            packedSymbols.push(sym);
            symbolsIncluded += 1;
        }

        includedPaths.add(entry.path);
        includedEntries.push({
            path: entry.path,
            language: entry.language,
            score: entry.score,
            reasons: entry.reasons,
            symbols: packedSymbols,
        });
    }

    if (includedEntries.length < ranked.length) {
        truncated = true;
    }

    const bodyText = bodyLines.length > 0 ? bodyLines.join('\n') + '\n' : '';
    const text = prefix + bodyText + REPO_MAP_END;

    return {
        root: canonicalRoot,
        budget_tokens: budget,
        estimated_tokens: Math.ceil(Buffer.byteLength(text) / CHARS_PER_TOKEN),
        char_count: text.length,
        files_scanned: scanned.length,
        files_included: includedEntries.length,
        symbols_included: symbolsIncluded,
        truncated,
        scan_truncated: scanTruncated,
        focus: focusList,
        // Nested repositories can add many files, so list only those in the map.
        diff_files: [...diffSet].filter(file => !gitInventory?.childUntracked.has(file) || includedPaths.has(file)).sort(),
        entries: includedEntries,
        text,
    };
}

/**
 * Parse CLI arguments for `octo map`.
 * @param {string[]} argv
 */
export function parseMapArgs(argv) {
    /** @type {{ root: string | null, focus: string[], diff: boolean, diffBase: string | undefined, trackedOnly: boolean, budget: number, maxMs: number, json: boolean, help: boolean }} */
    const opts = {
        root: null,
        focus: [],
        diff: false,
        diffBase: undefined,
        trackedOnly: false,
        budget: DEFAULT_BUDGET_TOKENS,
        maxMs: MAX_SCAN_MS,
        json: false,
        help: false,
    };

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        const eq = arg.startsWith('--') ? arg.indexOf('=') : -1;
        const name = eq > 0 ? arg.slice(0, eq) : arg;

        if (arg === '-h' || arg === '--help') {
            opts.help = true;
        } else if (arg === '--diff') {
            opts.diff = true;
        } else if (arg === '--tracked-only') {
            opts.trackedOnly = true;
        } else if (arg === '--json') {
            opts.json = true;
        } else if (name === '--root' || name === '--focus' || name === '--diff-base' || name === '--budget' || name === '--max-ms') {
            const inline = eq > 0;
            const value = inline ? arg.slice(eq + 1) : argv[i + 1];
            if (value === undefined || value === '' || (!inline && value.startsWith('-'))) {
                return { ok: false, error: `${name} requires a value` };
            }
            if (!inline) i += 1;
            if (name === '--root') {
                opts.root = value;
            } else if (name === '--focus') {
                opts.focus.push(value);
            } else if (name === '--diff-base') {
                if (!/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/.test(value)) {
                    return { ok: false, error: `--diff-base must be a full commit ID (got: ${value})` };
                }
                opts.diff = true;
                opts.diffBase = value;
            } else if (name === '--budget') {
                if (!/^[1-9][0-9]*$/.test(value)) {
                    return { ok: false, error: `--budget must be an integer between ${MIN_BUDGET_TOKENS} and ${MAX_BUDGET_TOKENS} (got: ${value})` };
                }
                const parsedBudget = Number(value);
                if (!Number.isSafeInteger(parsedBudget) || parsedBudget < MIN_BUDGET_TOKENS || parsedBudget > MAX_BUDGET_TOKENS) {
                    return { ok: false, error: `--budget must be between ${MIN_BUDGET_TOKENS} and ${MAX_BUDGET_TOKENS} (got: ${value})` };
                }
                opts.budget = parsedBudget;
            } else if (name === '--max-ms') {
                if (!/^[1-9][0-9]*$/.test(value)) {
                    return { ok: false, error: `--max-ms must be a positive integer (got: ${value})` };
                }
                const parsedMs = Number(value);
                if (!Number.isSafeInteger(parsedMs) || parsedMs < 1 || parsedMs > 60000) {
                    return { ok: false, error: `--max-ms must be between 1 and 60000 (got: ${value})` };
                }
                opts.maxMs = parsedMs;
            }
        } else {
            return { ok: false, error: `unknown option: ${arg}` };
        }
    }

    return { ok: true, options: opts };
}

/**
 * CLI runner for `octo map`.
 * @param {string[]} argv
 * @param {NodeJS.ProcessEnv} [env]
 * @param {{ stdout?: (s: string) => void, stderr?: (s: string) => void }} [io]
 * @returns {number}
 */
export function runMapCli(argv, env = process.env, io = {}) {
    const out = io.stdout ?? ((s) => { process.stdout.write(s); });
    const err = io.stderr ?? ((s) => { process.stderr.write(s); });

    const parsed = parseMapArgs(argv);
    if (!parsed.ok) {
        err(`octopus map: ${parsed.error}\n${USAGE}`);
        return 2;
    }
    if (parsed.options.help) {
        out(USAGE);
        return 0;
    }

    try {
        const defaultRoot = env.OCTOPUS_MAP_ROOT || process.cwd();
        const result = generateRepoMap({
            root: parsed.options.root ?? defaultRoot,
            focus: parsed.options.focus,
            diff: parsed.options.diff,
            diffBase: parsed.options.diffBase,
            trackedOnly: parsed.options.trackedOnly,
            budget: parsed.options.budget,
            maxMs: parsed.options.maxMs,
        });
        if (parsed.options.json) {
            out(`${JSON.stringify(result, null, 2)}\n`);
        } else {
            out(`${result.text}\n`);
        }
        return 0;
    } catch (error) {
        err(`octopus map: ${error instanceof Error ? error.message : String(error)}\n`);
        return 1;
    }
}

function isDirectEntrypoint() {
    if (!process.argv[1]) return false;
    try {
        return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url));
    } catch {
        return path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
    }
}

if (isDirectEntrypoint()) {
    process.exitCode = runMapCli(process.argv.slice(2), process.env);
}
