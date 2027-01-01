// @ts-check
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createHash} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {canonicalRealpath, detectHostRuntime} from '../host-runtime.mjs';
import {childPath, homeDir, isWindows} from '../platform.mjs';

const DEFAULT_READ_TIMEOUT_MS = 7000;
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

const DEFAULT_SCHEDULER_TOOLS = new Set([
  'Read', 'Write', 'Edit', 'apply_patch', 'Bash', 'Grep', 'Glob', 'NotebookEdit',
]);

const SAFE_RM_DIRS = new Set([
  'node_modules', 'dist', '.next', '__pycache__', 'build', 'coverage', '.turbo',
]);

const SHELL_READERS = new Set([
  'bash', 'sh', 'zsh', 'eval', 'dash', 'ksh', 'mksh', 'lksh', 'ash',
  'fish', 'csh', 'tcsh', 'source', '.', 'xargs', 'parallel',
]);

const CODEX_ALLOWED_SUBCOMMANDS = new Set([
  'exec', 'e', 'review', '--version', '-V', '--help', '-h', 'help',
  'login', 'logout', 'auth', 'completion', 'mcp', 'plugin', 'doctor',
  'features', 'apply', 'a', 'sandbox', 'debug', 'archive', 'unarchive',
  'queue', 'migrate-rollouts',
]);

// Keep root option arity in sync with hooks/codex-exec-guard.sh.
const CODEX_ROOT_VALUE_OPTIONS = new Set([
  '-c', '--config', '--enable', '--disable', '-m', '--model', '-p', '--profile',
  '-s', '--sandbox', '-C', '--cd', '--add-dir', '--local-provider',
]);
const CODEX_ROOT_FLAGS = new Set(['--oss', '--strict-config', '--search']);
const CODEX_ROOT_SHELL_EXPANSION = /[$*?\[]/;

const SAFE_INSPECT_ARGS = new Set(['--version', '--help', '-h', '-v', 'version', 'help']);

/**
 * @typedef {{ exitCode: number, stdout: string, stderr: string }} GuardResult
 */

/** @param {'allow' | 'ask' | 'deny'} kind @param {string} reason @returns {string} */
function formatDecision(kind, reason) {
  return JSON.stringify({
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: kind,
      permissionDecisionReason: reason,
    },
  });
}

/** @param {'ask' | 'deny'} kind @param {string} reason @returns {GuardResult} */
function decisionResult(kind, reason) {
  return {exitCode: 0, stdout: formatDecision(kind, reason) + '\n', stderr: ''};
}

/** @param {string} message @returns {GuardResult} */
function failClosed(message) {
  return {exitCode: 2, stdout: '', stderr: `[hook:guard.mjs] ${message}\n`};
}

/** @param {NodeJS.ProcessEnv} env @param {Record<string, any>} data */
function resolveSessionId(env, data) {
  let host = env.OCTOPUS_HOST || '';
  if (!host) {
    host = 'claude';
    if (!(env.CLAUDE_CODE_SESSION_ID || env.CLAUDE_SESSION_ID || env.CLAUDE_CODE_SESSION) &&
        (env.CODEX_SESSION_ID || env.CODEX_TASK_ID)) {
      host = 'codex';
    }
  }
  let sid = host === 'codex'
    ? (env.CODEX_SESSION_ID || env.CODEX_TASK_ID || '')
    : (env.CLAUDE_CODE_SESSION_ID || env.CLAUDE_SESSION_ID || env.CLAUDE_CODE_SESSION || '');
  if (!sid && typeof data.session_id === 'string' && data.session_id.length > 0) {
    sid = data.session_id;
  }
  return sid || String(process.pid);
}

/**
 * Locate a guard state marker file and distinguish confirmed missing markers
 * (`ENOENT`/`ENOTDIR`) from inaccessible or unreadable state lookups (`EACCES`,
 * `EPERM`, `ELOOP`, etc.).
 *
 * @param {string} kind
 * @param {string} sid
 * @param {NodeJS.ProcessEnv} env
 * @param {string} platform
 * @returns {{ file: string, error: string }}
 */
function findStateFile(kind, sid, env, platform) {
  const filename = `octopus-${kind}-${sid}.txt`;
  /** @type {string[]} */
  const candidates = [];
  /** @param {string | undefined} dir */
  const pushDir = dir => {
    if (!dir) return;
    const full = path.join(dir, filename);
    if (!candidates.includes(full)) candidates.push(full);
  };

  // Explicit override is authoritative and shared with scripts/helpers/guard-state.sh.
  if (env.OCTOPUS_GUARD_STATE_DIR) {
    pushDir(env.OCTOPUS_GUARD_STATE_DIR);
  } else if (isWindows(platform)) {
    // Match scripts/lib/session-id.sh octo_guard_state_dir() precedence:
    // use the single authoritative temp directory so activation, deactivation
    // (freeze-off/careful-off), and marker lookup always agree.
    pushDir(env.TEMP || env.TMP || env.TMPDIR || os.tmpdir());
  } else {
    pushDir(env.TMPDIR);
    pushDir(env.TEMP);
    pushDir(env.TMP);
    pushDir(os.tmpdir());
    pushDir('/tmp');
  }

  let firstError = '';
  for (const file of candidates) {
    try {
      if (fs.statSync(file).isFile()) return {file, error: ''};
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error)?.code;
      if (code === 'ENOENT' || code === 'ENOTDIR') continue;
      if (!firstError) {
        const msg = error instanceof Error ? error.message : String(error);
        firstError = `cannot inspect ${kind} state (${file}): ${msg}`;
      }
    }
  }
  return {file: '', error: firstError};
}

/**
 * Resolve a path against baseDir, following existing symlinks even when
 * the leaf file or trailing parent directories do not exist yet.
 * Rejects empty paths, NUL bytes, control characters, and symlink loops.
 *
 * @param {string} targetPath
 * @param {string} [baseDir]
 * @param {string} [platform]
 * @returns {string}
 */
export function canonicalizeForContainment(targetPath, baseDir = '', platform = process.platform) {
  if (typeof targetPath !== 'string' || !targetPath.trim() || /[\x00-\x1f\x7f]/.test(targetPath)) {
    throw Error('empty path or control character in path');
  }
  const abs = path.isAbsolute(targetPath)
    ? path.resolve(targetPath)
    : baseDir
      ? path.resolve(baseDir, targetPath)
      : path.resolve(targetPath);

  // Walk ancestors until we find an existing path to realpath, preserving tail components.
  /** @type {string[]} */
  const tail = [];
  let cursor = abs;
  while (true) {
    try {
      fs.statSync(cursor);
      const realBase = fs.realpathSync.native(cursor);
      return tail.length ? path.join(realBase, ...tail.reverse()) : realBase;
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error).code;
      if (code !== 'ENOENT' && code !== 'ENOTDIR') {
        throw error;
      }
      const parent = path.dirname(cursor);
      if (parent === cursor) {
        return abs;
      }
      tail.push(path.basename(cursor));
      cursor = parent;
    }
  }
}

/**
 * True when `target` equals `boundary` or is strictly inside `boundary`.
 * @param {string} target
 * @param {string} boundary
 * @param {string} [platform]
 */
function isPathInside(target, boundary, platform = process.platform) {
  const normTarget = path.resolve(target);
  const normBoundary = path.resolve(boundary);
  const t = isWindows(platform) ? normTarget.toLowerCase() : normTarget;
  const b = isWindows(platform) ? normBoundary.toLowerCase() : normBoundary;
  if (t === b) return true;
  const prefix = b.endsWith(path.sep) ? b : b + path.sep;
  return t.startsWith(prefix);
}

// ── Gate 1: Scheduler security gate ─────────────────────────────────────────

/** @param {string} cmd */
function normalizeSchedulerCmd(cmd) {
  return cmd.replace(/['"\\]/g, '');
}

/**
 * Convert Windows backslashes to forward slashes BEFORE stripping quotes so
 * backslash-delimited paths (e.g. 'C:\Users\me\.claude-octopus\scheduler\...')
 * preserve their path separators for scheduler and destructive-rm checks.
 * @param {string} cmd
 */
function normalizeSchedulerCmdPreserveSlashes(cmd) {
  return cmd.replace(/\\/g, '/').replace(/['"]/g, '');
}

/** @param {string} normCmd */
function isDestructiveSchedulerRm(normCmd) {
  const rf = '(?:-[A-Za-z]*[rR][A-Za-z]*f[A-Za-z]*|-[A-Za-z]*f[A-Za-z]*[rR][A-Za-z]*|(?:-[A-Za-z]*[rR][A-Za-z]*|--recursive)\\s+(?:[^;&|]*\\s)?(?:-[A-Za-z]*f[A-Za-z]*|--force)|(?:-[A-Za-z]*f[A-Za-z]*|--force)\\s+(?:[^;&|]*\\s)?(?:-[A-Za-z]*[rR][A-Za-z]*|--recursive))';
  const rmTargetRe = new RegExp(`(?:^|[\\s;&|(\`/])rm\\s+(?:[^;&|]*\\s)?${rf}\\s+[^;&|]*(?:/|~|\\$HOME|\\$\\{HOME\\}|[A-Za-z]:[/\\\\])`);
  if (rmTargetRe.test(normCmd)) return true;
  const xargsRmRe = new RegExp(`(?:^|[\\s;&|(\`/])xargs(?:\\s+[^;&|]*)?[\\s/]rm\\s+(?:[^;&|]*\\s)?${rf}(?:[\\s;&|)\`]|$)`);
  return xargsRmRe.test(normCmd);
}

/**
 * Parse apply_patch targets for scheduler gate (permissive line scan, fail-closed if 0 targets or empty target).
 * @param {string} patchBody
 * @returns {string[]}
 */
function parseSchedulerPatchTargets(patchBody) {
  /** @type {string[]} */
  const targets = [];
  for (const rawLine of patchBody.split('\n')) {
    const line = rawLine.replace(/\r$/, '');
    let target = null;
    if (line.startsWith('*** Add File:')) target = line.slice('*** Add File:'.length);
    else if (line.startsWith('*** Update File:')) target = line.slice('*** Update File:'.length);
    else if (line.startsWith('*** Delete File:')) target = line.slice('*** Delete File:'.length);
    else if (line.startsWith('*** Move to:')) target = line.slice('*** Move to:'.length);
    if (target === null) continue;
    const trimmed = target.replace(/^[ \t]+/, '');
    if (!trimmed) throw Error('apply_patch contains empty target path');
    targets.push(trimmed);
  }
  if (!targets.length) throw Error('apply_patch contained no parseable file targets');
  return targets;
}

/**
 * @param {Record<string, any>} data
 * @param {NodeJS.ProcessEnv} env
 * @param {string} platform
 * @returns {GuardResult | null}
 */
function checkSchedulerGate(data, env, platform) {
  const jobId = env.OCTOPUS_JOB_ID || '';
  if (!jobId) return null;

  /** @param {string} msg */
  const deny = msg => decisionResult('deny', `Scheduler security gate: ${msg}`);

  if (!/^[A-Za-z0-9._-]+$/.test(jobId) || jobId === '.' || jobId === '..' || jobId.includes('..')) {
    return deny(`invalid job ID: ${jobId}`);
  }

  const home = homeDir(env, platform);
  const schedulerDir = childPath(home, '.claude-octopus/scheduler', platform);
  const jobFile = path.join(schedulerDir, 'jobs', `${jobId}.json`);

  let jobBytes;
  try {
    if (!fs.statSync(jobFile).isFile()) return deny(`job file not found for ${jobId}`);
    jobBytes = fs.readFileSync(jobFile);
  } catch {
    return deny(`job file not found for ${jobId}`);
  }

  const expectedSha = env.OCTOPUS_JOB_FILE_SHA256 || '';
  if (expectedSha) {
    if (!/^[0-9a-fA-F]{64}$/.test(expectedSha)) {
      return deny('invalid OCTOPUS_JOB_FILE_SHA256 format');
    }
    const actualSha = createHash('sha256').update(jobBytes).digest('hex');
    if (actualSha.toLowerCase() !== expectedSha.toLowerCase()) {
      return deny('job definition file integrity check failed (SHA-256 mismatch)');
    }
  }

  let job;
  try {
    job = JSON.parse(UTF8_DECODER.decode(jobBytes));
  } catch {
    return deny(`invalid job definition for ${jobId}`);
  }
  if (!job || typeof job !== 'object' || Array.isArray(job)) {
    return deny(`invalid job definition for ${jobId}`);
  }

  const workspace = typeof job.execution?.workspace === 'string' ? job.execution.workspace : '';
  const toolName = typeof data.tool_name === 'string' ? data.tool_name : '';
  const inputCwd = typeof data.cwd === 'string' ? data.cwd : '';
  const toolInput = data.tool_input && typeof data.tool_input === 'object' && !Array.isArray(data.tool_input)
    ? data.tool_input
    : {};

  const allowedTools = Array.isArray(job.security?.allowed_tools) ? job.security.allowed_tools : [];
  if (allowedTools.length > 0) {
    if (!toolName || !allowedTools.includes(toolName)) {
      return deny(`tool '${toolName || 'unknown'}' is not in job allowed_tools`);
    }
  } else if (!DEFAULT_SCHEDULER_TOOLS.has(toolName)) {
    return deny(`tool '${toolName || 'unknown'}' is not in default allowed_tools`);
  }

  if (toolName === 'Bash') {
    const command = typeof toolInput.command === 'string' ? toolInput.command : '';
    const norm = normalizeSchedulerCmd(command);
    const slashNorm = normalizeSchedulerCmdPreserveSlashes(command);
    if (/dangerously[\s._-]*skip[\s._-]*permissions/i.test(norm)) {
      return deny('--dangerously-skip-permissions is prohibited in scheduled jobs');
    }
    if (/permission[\s._-]*mode[\s=]+bypass[\s._-]*permissions/i.test(norm)) {
      return deny('--permission-mode bypassPermissions is prohibited in scheduled jobs');
    }
    if (/\.claude-octopus\/+scheduler/i.test(norm) || /\.claude-octopus\/+scheduler/i.test(slashNorm)) {
      return deny('Bash access to .claude-octopus/scheduler is prohibited in scheduled jobs');
    }
    if (isDestructiveSchedulerRm(norm) || isDestructiveSchedulerRm(slashNorm)) {
      return deny('destructive rm -rf on sensitive path blocked');
    }
  }

  if (toolName === 'apply_patch') {
    if (!workspace) return deny('apply_patch requires a configured job workspace');
    let resolvedWorkspace;
    try {
      resolvedWorkspace = canonicalizeForContainment(workspace, '', platform);
    } catch {
      return deny('cannot resolve job workspace');
    }
    const patchBody = [toolInput.command, toolInput.patch, toolInput.input]
      .find(v => typeof v === 'string' && v.length > 0) || '';
    let targets;
    try {
      targets = parseSchedulerPatchTargets(patchBody);
    } catch (error) {
      return deny(error instanceof Error ? error.message : 'invalid apply_patch');
    }
    for (const rawTarget of targets) {
      let resolvedTarget;
      try {
        resolvedTarget = canonicalizeForContainment(rawTarget, resolvedWorkspace, platform);
      } catch {
        return deny(`cannot resolve apply_patch target path: ${rawTarget}`);
      }
      if (!isPathInside(resolvedTarget, resolvedWorkspace, platform)) {
        return deny(`apply_patch target outside workspace blocked: ${rawTarget}`);
      }
    }
  }

  if (['Read', 'Write', 'Edit', 'NotebookEdit', 'Grep', 'Glob'].includes(toolName) && workspace) {
    let filePath = '';
    if (toolName === 'NotebookEdit') {
      filePath = String(toolInput.notebook_path || toolInput.file_path || toolInput.path || '');
    } else if (toolName === 'Grep' || toolName === 'Glob') {
      filePath = String(toolInput.path || '');
    } else {
      filePath = String(toolInput.file_path || toolInput.path || '');
    }

    if (!filePath && ['Write', 'Edit', 'NotebookEdit'].includes(toolName)) {
      return deny(`${toolName} missing target file path`);
    }
    if (!filePath && (toolName === 'Grep' || toolName === 'Glob') && inputCwd) {
      filePath = inputCwd;
    }

    if (filePath) {
      let resolvedWorkspace;
      try {
        resolvedWorkspace = canonicalizeForContainment(workspace, '', platform);
      } catch {
        return deny('cannot resolve job workspace');
      }
      let resolvedPath;
      try {
        resolvedPath = canonicalizeForContainment(filePath, inputCwd || resolvedWorkspace, platform);
      } catch {
        return deny('cannot resolve file path');
      }
      if (toolName === 'Read') {
        const octoDir = childPath(home, '.claude-octopus', platform);
        let resolvedOcto = octoDir;
        try { resolvedOcto = canonicalizeForContainment(octoDir, '', platform); } catch {}
        if (!isPathInside(resolvedPath, resolvedWorkspace, platform) &&
            !isPathInside(resolvedPath, resolvedOcto, platform)) {
          return deny(`file access outside workspace blocked: ${filePath}`);
        }
      } else if (!isPathInside(resolvedPath, resolvedWorkspace, platform)) {
        return deny(`file access outside workspace blocked: ${filePath}`);
      }
    }
  }

  return null;
}

// ── Gate 2: Direct provider CLI guard (codex, qwen, gemini) ─────────────────

const SCAN_SEPS = new Set([' ', '\t', ';', '&', '|', '(', ')', '{', '}', '\n']);
const SCAN_PLAIN_SEPS = new Set([';', '&', '|', '(', ')', '{', '}', '\n']);
const SCAN_HD_DELIM_SEPS = new Set([' ', '\t', ';', '&', '|', '<', '>', '(', ')']);

/** @param {string} line @returns {[string, boolean, boolean] | null} */
function heredocSpec(line) {
  let state = 'plain';
  let escaped = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (escaped) { escaped = false; continue; }
    if (state === 'single') { if (ch === "'") state = 'plain'; }
    else if (state === 'double') { if (ch === '"') state = 'plain'; else if (ch === '\\') escaped = true; }
    else {
      if (ch === "'") state = 'single';
      else if (ch === '"') state = 'double';
      else if (ch === '\\') escaped = true;
      else if (ch === '#') { if (i === 0 || line[i - 1] === ' ' || line[i - 1] === '\t') return null; }
      else if (ch === '<' && line[i + 1] === '<') {
        let j = i + 2;
        let stripTabs = false;
        let quoted = false;
        let delim = '';
        if (line[j] === '-') { stripTabs = true; j++; }
        while (line[j] === ' ' || line[j] === '\t') j++;
        if (j >= line.length) return null;
        const q = line[j];
        if (q === "'" || q === '"') {
          quoted = true;
          j++;
          while (j < line.length && line[j] !== q) { delim += line[j]; j++; }
          if (j >= line.length) return null;
        } else {
          while (j < line.length && !SCAN_HD_DELIM_SEPS.has(line[j])) { delim += line[j]; j++; }
        }
        if (!delim) return null;
        return [delim, stripTabs, quoted];
      }
    }
  }
  return null;
}

/** @param {string} src */
function stripQuotedHeredocs(src) {
  const lines = src.split('\n');
  if (lines.length && lines[lines.length - 1] === '') lines.pop();
  const out = [];
  let delim = '';
  let stripTabs = false;
  let quoted = false;
  for (const line of lines) {
    if (delim) {
      const cand = stripTabs ? line.replace(/^\t+/, '') : line;
      if (cand === delim) { delim = ''; stripTabs = false; quoted = false; }
      out.push(quoted ? '' : line);
      continue;
    }
    out.push(line);
    const spec = heredocSpec(line);
    if (spec) [delim, stripTabs, quoted] = spec;
  }
  return out.join('\n');
}

/** @param {string} src @param {number} start */
function cmdSubEnd(src, start) {
  let state = 'plain';
  let escaped = false;
  let depth = 1;
  for (let i = start; i < src.length; i++) {
    const ch = src[i];
    if (escaped) { escaped = false; continue; }
    if (state === 'single') { if (ch === "'") state = 'plain'; }
    else if (state === 'double') {
      if (ch === '"') state = 'plain';
      else if (ch === '\\') escaped = true;
      else if (ch === '$' && src[i + 1] === '(') { depth++; i++; }
    } else if (state === 'backtick') {
      if (ch === '`') state = 'plain';
      else if (ch === '\\') escaped = true;
    } else {
      if (ch === "'") state = 'single';
      else if (ch === '"') state = 'double';
      else if (ch === '`') state = 'backtick';
      else if (ch === '\\') escaped = true;
      else if (ch === '(') depth++;
      else if (ch === ')') { depth--; if (depth === 0) return i; }
    }
  }
  return -1;
}

/** @param {string} src @param {number} start */
function backtickEnd(src, start) {
  let escaped = false;
  for (let i = start; i < src.length; i++) {
    const ch = src[i];
    if (escaped) escaped = false;
    else if (ch === '\\') escaped = true;
    else if (ch === '`') return i;
  }
  return -1;
}

const DIRECT_PROVIDER_WRAPPERS = new Set([
  'sudo', 'nice', 'doas', 'xargs', 'setsid', 'stdbuf', 'timeout',
]);

/** Wrapper flags that consume the following separate token as an option argument. */
/** @type {Readonly<Record<string, ReadonlySet<string>>>} */
const WRAPPER_ARG_FLAGS = Object.freeze({
  sudo: new Set(['-u', '--user', '-g', '--group', '-h', '--host', '-p', '--prompt', '-r', '--role', '-t', '--type', '-T', '-U', '-C', '--close-from', '-D', '-R']),
  nice: new Set(['-n', '--adjustment']),
  doas: new Set(['-u', '-C']),
  xargs: new Set(['-I', '-L', '-n', '-P', '-s', '-E', '-d', '-a', '-R', '-J', '--max-args', '--max-procs', '--replace', '--delimiter', '--eof', '--arg-file']),
  stdbuf: new Set(['-i', '-o', '-e', '--input', '--output', '--error']),
  env: new Set(['-u', '-C', '--unset', '--chdir']),
  exec: new Set(['-a']),
  timeout: new Set(['-k', '--kill-after', '-s', '--signal']),
});

const SHELL_C_RUNNERS = new Set(['bash', 'sh', 'zsh', 'dash', 'ksh', 'ash']);

/**
 * Decode a single ANSI-C escape sequence starting after the backslash.
 * Supports octal (`\NNN`), hex (`\xHH`), Unicode (`\uXXXX`, `\UXXXXXXXX`),
 * control (`\cX`), and standard single-character escapes (`\a`, `\b`, `\e`/`\E`,
 * `\f`, `\n`, `\r`, `\t`, `\v`).
 * @param {string} src
 * @param {number} idx
 * @returns {{ char: string, nextIdx: number }}
 */
function decodeAnsiCEscape(src, idx) {
  const ch = src[idx];
  if (ch === undefined) return {char: '', nextIdx: idx};
  if (ch >= '0' && ch <= '7') {
    const match = /^[0-7]{1,3}/.exec(src.slice(idx, idx + 3));
    if (match) {
      const code = Number.parseInt(match[0], 8) & 0xff;
      return {char: String.fromCharCode(code), nextIdx: idx + match[0].length - 1};
    }
  }
  if (ch === 'x') {
    const match = /^[0-9a-fA-F]{1,2}/.exec(src.slice(idx + 1, idx + 3));
    if (match) {
      const code = Number.parseInt(match[0], 16);
      return {char: String.fromCharCode(code), nextIdx: idx + match[0].length};
    }
  }
  if (ch === 'u') {
    const match = /^[0-9a-fA-F]{1,4}/.exec(src.slice(idx + 1, idx + 5));
    if (match) {
      const cp = Number.parseInt(match[0], 16);
      return {char: String.fromCodePoint(cp), nextIdx: idx + match[0].length};
    }
  }
  if (ch === 'U') {
    const match = /^[0-9a-fA-F]{1,8}/.exec(src.slice(idx + 1, idx + 9));
    if (match) {
      const cp = Number.parseInt(match[0], 16);
      const decoded = cp <= 0x10ffff ? String.fromCodePoint(cp) : '';
      return {char: decoded, nextIdx: idx + match[0].length};
    }
  }
  if (ch === 'c' && idx + 1 < src.length) {
    const ctrl = src[idx + 1];
    const code = ctrl === '?' ? 0x7f : (ctrl.toUpperCase().charCodeAt(0) ^ 0x40) & 0x7f;
    return {char: String.fromCharCode(code), nextIdx: idx + 1};
  }
  if (ch === 'a') return {char: '\x07', nextIdx: idx};
  if (ch === 'b') return {char: '\b', nextIdx: idx};
  if (ch === 'e' || ch === 'E') return {char: '\x1b', nextIdx: idx};
  if (ch === 'f') return {char: '\f', nextIdx: idx};
  if (ch === 'n') return {char: '\n', nextIdx: idx};
  if (ch === 'r') return {char: '\r', nextIdx: idx};
  if (ch === 't') return {char: '\t', nextIdx: idx};
  if (ch === 'v') return {char: '\v', nextIdx: idx};
  return {char: ch, nextIdx: idx};
}

/**
 * Advance past shell keywords, env assignments, and transparent command wrappers.
 * Returns the index of the effective command token, or -1 for harmless
 * inspection (e.g. `command -v ...`) or when no command token is found.
 *
 * @param {string[]} tokens
 * @returns {number}
 */
function findEffectiveCommandIndex(tokens) {
  let sawEnv = false;
  let sawCommand = false;
  let sawExec = false;
  let activeWrapper = '';
  let needTimeoutDuration = false;
  let i = 0;

  while (i < tokens.length) {
    const token = tokens[i];
    if (needTimeoutDuration && (!activeWrapper || !token.startsWith('-'))) {
      needTimeoutDuration = false;
      activeWrapper = '';
      i++;
      continue;
    }
    if (['nohup', 'time'].includes(token)) {
      activeWrapper = '';
      i++;
      continue;
    }
    if (!activeWrapper && !sawEnv && !sawCommand && !sawExec &&
        ['if', 'then', 'elif', 'else', 'while', 'until', 'do', '!'].includes(token)) {
      i++;
      continue;
    }
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(token)) {
      i++;
      continue;
    }

    const base = (token.split(/[/\\]/).pop() || '').replace(/\.(?:exe|cmd|bat|com)$/i, '').toLowerCase();
    if (token === 'env' || base === 'env') {
      sawEnv = true;
      activeWrapper = 'env';
      i++;
      continue;
    }
    if (token === 'command') {
      sawCommand = true;
      activeWrapper = '';
      i++;
      continue;
    }
    if (token === 'exec') {
      sawExec = true;
      activeWrapper = '';
      i++;
      continue;
    }
    if (!token.startsWith('-') && DIRECT_PROVIDER_WRAPPERS.has(base)) {
      activeWrapper = base;
      if (base === 'timeout') needTimeoutDuration = true;
      i++;
      continue;
    }
    if (token === '-v' || token === '-V') {
      if (sawCommand) return -1;
      if (sawEnv || activeWrapper) { i++; continue; }
      return -1;
    }
    if (token === '--') {
      if (sawCommand || sawEnv || sawExec || activeWrapper) {
        activeWrapper = '';
        i++;
        continue;
      }
      return -1;
    }
    if (token === '-p') {
      if (sawCommand || sawEnv || sawExec) { i++; continue; }
      if (activeWrapper) {
        const argFlags = WRAPPER_ARG_FLAGS[activeWrapper];
        i++;
        if (argFlags?.has(token) && i < tokens.length) i++;
        continue;
      }
      return -1;
    }
    if (token === '-a' && sawExec) {
      i += 2;
      continue;
    }
    if ((token === '-c' || token === '-l') && sawExec) {
      i++;
      continue;
    }
    if (token.startsWith('-')) {
      if (activeWrapper || sawEnv) {
        const argFlags = WRAPPER_ARG_FLAGS[activeWrapper || 'env'];
        i++;
        if (argFlags?.has(token) && i < tokens.length) i++;
        continue;
      }
      return -1;
    }
    return i;
  }
  return -1;
}

/** @param {string} value */
function quotePosixArg(value) {
  return "'" + value.replace(/'/g, "'\\''") + "'";
}

/**
 * Extract `env -S` / `env --split-string` payloads from a tokenized command
 * (even when preceded by outer wrappers such as `sudo` or `timeout`).
 * @param {string[]} tokens
 * @returns {string[]}
 */
function extractEnvSplitPayloads(tokens) {
  /** @type {string[]} */
  const payloads = [];
  let activeWrapper = '';
  let needTimeoutDuration = false;
  let i = 0;

  while (i < tokens.length) {
    const token = tokens[i];
    if (needTimeoutDuration && (!activeWrapper || !token.startsWith('-'))) {
      needTimeoutDuration = false;
      activeWrapper = '';
      i++;
      continue;
    }
    if (['nohup', 'time', 'command', 'exec', 'if', 'then', 'elif', 'else', 'while', 'until', 'do', '!'].includes(token)) {
      activeWrapper = token === 'exec' ? 'exec' : '';
      i++;
      continue;
    }
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(token)) {
      i++;
      continue;
    }
    const base = (token.split(/[/\\]/).pop() || '').replace(/\.(?:exe|cmd|bat|com)$/i, '').toLowerCase();
    if (base === 'env') {
      i++;
      while (i < tokens.length && tokens[i].startsWith('-')) {
        const opt = tokens[i];
        if (opt === '--') break;
        if (opt === '-S' || opt === '--split-string' || /^-[A-Za-z]*S$/.test(opt)) {
          const splitVal = tokens[i + 1];
          if (splitVal !== undefined) {
            const trailing = tokens.slice(i + 2).map(quotePosixArg).join(' ');
            payloads.push(trailing ? `env ${splitVal} ${trailing}` : `env ${splitVal}`);
          }
          return payloads;
        }
        if (opt.startsWith('--split-string=')) {
          const splitVal = opt.slice('--split-string='.length);
          const trailing = tokens.slice(i + 1).map(quotePosixArg).join(' ');
          payloads.push(trailing ? `env ${splitVal} ${trailing}` : `env ${splitVal}`);
          return payloads;
        }
        const attached = /^-[A-Za-z]*S(.+)$/.exec(opt);
        if (attached) {
          const splitVal = attached[1];
          const trailing = tokens.slice(i + 1).map(quotePosixArg).join(' ');
          payloads.push(trailing ? `env ${splitVal} ${trailing}` : `env ${splitVal}`);
          return payloads;
        }
        i++;
        if (WRAPPER_ARG_FLAGS.env.has(opt) && i < tokens.length) i++;
      }
      return payloads;
    }
    if (!token.startsWith('-') && DIRECT_PROVIDER_WRAPPERS.has(base)) {
      activeWrapper = base;
      if (base === 'timeout') needTimeoutDuration = true;
      i++;
      continue;
    }
    if (token === '--') {
      if (activeWrapper) { activeWrapper = ''; i++; continue; }
      break;
    }
    if (token.startsWith('-')) {
      if (activeWrapper) {
        const argFlags = WRAPPER_ARG_FLAGS[activeWrapper];
        i++;
        if (argFlags?.has(token) && i < tokens.length) i++;
        continue;
      }
      break;
    }
    break;
  }
  return payloads;
}

/**
 * Extract `bash|sh -c <payload>` and `env -S/--split-string <payload>` command
 * strings from a stripped shell source (preserving whitespace inside quoted
 * payloads so recursive scanning sees real tokens).
 * @param {string} stripped
 * @returns {string[]}
 */
function extractShellCPayloads(stripped) {
  const lower = stripped.toLowerCase();
  const hasCandidateSubshell = /\b(?:env|bash|sh|zsh|dash|ksh|ash)\b/i.test(stripped);
  if (!hasCandidateSubshell) return [];
  if (!lower.includes('codex') && !lower.includes('qwen') && !lower.includes('gemini') &&
      !stripped.includes("$'") && !stripped.includes('\\')) {
    return [];
  }

  /** @type {string[][]} */
  const commands = [];
  /** @type {string[]} */
  let current = [];
  let token = '';
  let hasToken = false;
  let state = 'plain';
  let escaped = false;

  const flushToken = () => {
    if (hasToken) {
      current.push(token);
      token = '';
      hasToken = false;
    }
  };
  const flushCommand = () => {
    flushToken();
    if (current.length) {
      commands.push(current);
      current = [];
    }
  };

  for (let i = 0; i < stripped.length; i++) {
    const ch = stripped[i];
    if (state === 'ansi') {
      if (escaped) {
        const decoded = decodeAnsiCEscape(stripped, i);
        token += decoded.char;
        hasToken = true;
        i = decoded.nextIdx;
        escaped = false;
        continue;
      }
      if (ch === "'") { state = 'plain'; continue; }
      if (ch === '\\') { escaped = true; continue; }
      token += ch;
      hasToken = true;
      continue;
    }
    if (escaped) {
      if (ch !== '\n') { token += ch; hasToken = true; }
      escaped = false;
      continue;
    }
    if (state === 'single') {
      if (ch === "'") state = 'plain';
      else { token += ch; hasToken = true; }
      continue;
    }
    if (state === 'double') {
      if (ch === '"') state = 'plain';
      else if (ch === '\\') escaped = true;
      else { token += ch; hasToken = true; }
      continue;
    }
    if (ch === '$' && stripped[i + 1] === "'") {
      state = 'ansi';
      hasToken = true;
      i++;
      continue;
    }
    if (ch === '$' && stripped[i + 1] === '"') {
      state = 'double';
      hasToken = true;
      i++;
      continue;
    }
    if (ch === "'") { state = 'single'; hasToken = true; continue; }
    if (ch === '"') { state = 'double'; hasToken = true; continue; }
    if (ch === '\\') { escaped = true; hasToken = true; continue; }
    if (ch === ' ' || ch === '\t' || ch === '\r') { flushToken(); continue; }
    if (SCAN_PLAIN_SEPS.has(ch)) { flushCommand(); continue; }
    token += ch;
    hasToken = true;
  }
  flushCommand();

  /** @type {string[]} */
  const payloads = [];
  for (const tokens of commands) {
    for (const envPayload of extractEnvSplitPayloads(tokens)) {
      payloads.push(envPayload);
    }
    const idx = findEffectiveCommandIndex(tokens);
    if (idx < 0) continue;
    const execBase = (tokens[idx].split(/[/\\]/).pop() || '').replace(/\.(?:exe|cmd|bat|com)$/i, '').toLowerCase();
    if (!SHELL_C_RUNNERS.has(execBase)) continue;

    let sawC = false;
    let endOfOpts = false;
    const args = tokens.slice(idx + 1);
    for (let j = 0; j < args.length; j++) {
      const arg = args[j];
      if (!endOfOpts && arg === '--') {
        endOfOpts = true;
        continue;
      }
      if (!endOfOpts && (arg === '-o' || arg === '+o')) {
        j++;
        continue;
      }
      if (!endOfOpts && /^-[A-Za-z]+$/.test(arg)) {
        if (arg.includes('c')) sawC = true;
        continue;
      }
      if (!endOfOpts && arg.startsWith('--')) {
        continue;
      }
      if (sawC && arg) payloads.push(arg);
      break;
    }
  }
  return payloads;
}

/** @param {string} command @returns {string[]} */
function extractProviderSegments(command) {
  /** @type {string[]} */
  const segments = [];
  /** @param {string} seg */
  const emit = seg => {
    const lower = seg.toLowerCase();
    if (seg && (lower.includes('codex') || lower.includes('qwen') || lower.includes('gemini'))) {
      segments.push(seg);
    }
  };
  /** @param {string} src @param {number} depth */
  const scan = (src, depth) => {
    if (depth > 32) throw Error('nesting limit exceeded');
    const stripped = stripQuotedHeredocs(src);
    for (const payload of extractShellCPayloads(stripped)) {
      scan(payload, depth + 1);
    }
    let seg = '';
    let state = 'plain';
    let escaped = false;
    for (let i = 0; i < stripped.length; i++) {
      const ch = stripped[i];
      if (state === 'ansi') {
        if (escaped) {
          const decoded = decodeAnsiCEscape(stripped, i);
          seg += SCAN_SEPS.has(decoded.char) ? '_' : decoded.char;
          i = decoded.nextIdx;
          escaped = false;
          continue;
        }
        if (ch === "'") state = 'plain';
        else if (ch === '\\') escaped = true;
        else seg += SCAN_SEPS.has(ch) ? '_' : ch;
        continue;
      }
      if (escaped) {
        if (ch === '\n') { /* line continuation */ }
        else if (SCAN_SEPS.has(ch)) seg += '_';
        else seg += ch;
        escaped = false;
        continue;
      }
      if (state !== 'single' && ch === '$' && stripped[i + 1] === '(') {
        const end = cmdSubEnd(stripped, i + 2);
        if (end >= 0) {
          emit(seg);
          scan(stripped.slice(i + 2, end), depth + 1);
          seg += '_';
          i = end;
          continue;
        }
      }
      if (state !== 'single' && ch === '`') {
        const end = backtickEnd(stripped, i + 1);
        if (end >= 0) {
          emit(seg);
          scan(stripped.slice(i + 1, end), depth + 1);
          seg += '_';
          i = end;
          continue;
        }
      }
      if (state === 'single') {
        if (ch === "'") state = 'plain';
        else seg += SCAN_SEPS.has(ch) ? '_' : ch;
      } else if (state === 'double') {
        if (ch === '"') state = 'plain';
        else if (ch === '\\') escaped = true;
        else seg += SCAN_SEPS.has(ch) ? '_' : ch;
      } else {
        if (ch === '$' && stripped[i + 1] === "'") { state = 'ansi'; i++; }
        else if (ch === '$' && stripped[i + 1] === '"') { state = 'double'; i++; }
        else if (ch === "'") state = 'single';
        else if (ch === '"') state = 'double';
        else if (ch === '\\') escaped = true;
        else if (SCAN_PLAIN_SEPS.has(ch)) { emit(seg); seg = ''; }
        else seg += ch;
      }
    }
    emit(seg);
  };
  scan(command, 0);
  return segments;
}

/** @param {string} segment @returns {'' | 'codex' | 'qwen' | 'gemini'} */
function detectDirectProviderInSegment(segment) {
  const tokens = segment.trim().split(/[ \t]+/).filter(Boolean);
  const idx = findEffectiveCommandIndex(tokens);
  if (idx < 0) return '';

  // Extract executable basename across POSIX '/' and Windows '\' and strip .exe/.cmd/.bat/.com
  const base = tokens[idx].split(/[/\\]/).pop() || '';
  const provider = base.replace(/\.(?:exe|cmd|bat|com)$/i, '').toLowerCase();
  const rest = tokens.slice(idx + 1);
  const firstArg = rest[0] || '';

  if (provider === 'qwen' || provider === 'gemini') {
    if (SAFE_INSPECT_ARGS.has(firstArg)) return '';
    return provider;
  }

  if (provider === 'codex') {
    let k = 0;
    while (k < rest.length) {
      const arg = rest[k];
      // Quoting is lost during segmentation. Expansions can change arity.
      if (CODEX_ROOT_SHELL_EXPANSION.test(arg)) break;
      const [option] = arg.split('=', 1);
      if (option === '-i' || option === '--image') {
        // A separate image list can swallow the subcommand.
        if (arg.length <= option.length + 1) break;
        k += 1;
      } else if (CODEX_ROOT_FLAGS.has(arg) || (arg !== option && CODEX_ROOT_VALUE_OPTIONS.has(option))) {
        k += 1;
      } else if (CODEX_ROOT_VALUE_OPTIONS.has(arg)) {
        const value = rest[k + 1];
        if (!value || value.startsWith('-') || CODEX_ROOT_SHELL_EXPANSION.test(value)) break;
        k += 2;
      } else {
        break;
      }
    }
    const rootArg = rest[k] || '';
    if (CODEX_ALLOWED_SUBCOMMANDS.has(rootArg)) return '';
    if (rootArg === 'app-server' && ['generate-json-schema', 'generate-ts'].includes(rest[k + 1] || '')) {
      return '';
    }
    for (const arg of rest) {
      if (arg === '--') break;
      if (arg === '--help' || arg === '-h') return '';
    }
    return 'codex';
  }
  return '';
}

/** @param {Record<string, any>} data @returns {GuardResult | null} */
function checkDirectProviderGuard(data) {
  if (data.tool_name !== 'Bash') return null;
  const command = typeof data.tool_input?.command === 'string' ? data.tool_input.command : '';
  if (!command) return null;

  let segments;
  try {
    segments = extractProviderSegments(command);
  } catch {
    return decisionResult(
      'deny',
      'BLOCKED: direct provider CLI guard scanner could not safely parse the Bash command payload (fail-closed).',
    );
  }

  for (const seg of segments) {
    const provider = detectDirectProviderInSegment(seg);
    if (provider === 'codex') {
      return decisionResult(
        'deny',
        'BLOCKED: bare `codex "prompt"` launches interactive TUI and fails without a TTY. ' +
        'Flags such as `--approval-mode`, `--full-auto`, `-q`, and `--quiet` are not valid for current non-interactive Codex dispatch.\n\n' +
        'Use `codex exec` instead:\n```bash\ncodex exec --skip-git-repo-check "YOUR PROMPT"\n```\n\n' +
        'With model: `codex exec --skip-git-repo-check --model gpt-5.4 "YOUR PROMPT"`\n\n' +
        'For long prompts, pipe stdin to `codex exec --skip-git-repo-check -`.',
      );
    }
    if (provider === 'qwen') {
      return decisionResult(
        'deny',
        'BLOCKED: direct Qwen CLI prompt dispatch bypasses Octopus provider admission and authentication checks. ' +
        'If Qwen OAuth is absent or expired, the CLI opens chat.qwen.ai and waits for interactive authorization.\n\n' +
        'Run the workflow through an Octopus command or skill so Qwen is invoked non-interactively only after authentication is validated. ' +
        'Use `qwen --version` or `qwen --help` only for harmless inspection.',
      );
    }
    if (provider === 'gemini') {
      return decisionResult(
        'deny',
        'BLOCKED: the direct Gemini CLI individual client is retired and must not be dispatched by Octopus workflows. ' +
        'It can trigger obsolete OAuth/keychain flows before failing.\n\n' +
        'Use the Antigravity provider through an Octopus command or skill. `gemini --version` and `gemini --help` remain available for harmless inspection.',
      );
    }
  }
  return null;
}

// ── Gate 3: Freeze mode boundary guard ──────────────────────────────────────

/**
 * Strict apply_patch parser matching hooks/safety-contract.py patch_paths().
 * @param {unknown} command
 * @returns {string[]}
 */
function parseStrictFreezePatchPaths(command) {
  if (typeof command !== 'string' || command.includes('\0')) {
    throw Error('expected a string without NUL bytes');
  }
  let text = command.replace(/\r\n/g, '\n').trim();
  if (!text.startsWith('*** Begin Patch\n')) {
    const wrapper = /^apply_patch[ \t]+<<[ \t]*(['"])([A-Za-z_][A-Za-z_0-9]*)\1[ \t]*\n([\s\S]*)\n\2$/.exec(text);
    if (!wrapper) throw Error('unrecognized apply_patch command');
    text = wrapper[3];
  }
  const lines = text.split('\n');
  if (lines[0] !== '*** Begin Patch' || lines[lines.length - 1] !== '*** End Patch') {
    throw Error('incomplete patch envelope');
  }
  /** @type {string[]} */
  const paths = [];
  let i = 1;
  while (i < lines.length - 1) {
    const header = /^\*\*\* (Add File|Update File|Delete File): (.+)$/.exec(lines[i]);
    if (!header) throw Error('unknown patch operation or missing filename');
    const [, op, filename] = header;
    paths.push(filename);
    i++;
    if (op === 'Update File' && lines[i]?.startsWith('*** Move to: ')) {
      paths.push(lines[i].slice('*** Move to: '.length));
      i++;
    }
    if (op === 'Delete File') continue;
    let bodyCount = 0;
    let hunkCount = 0;
    while (i < lines.length - 1) {
      const line = lines[i];
      if (line.startsWith('*** ') && line !== '*** End of File') break;
      if (op === 'Add File') {
        if (!line.startsWith('+')) throw Error('invalid Add File body');
      } else if (line === '@@' || line.startsWith('@@ ')) {
        if (bodyCount && !hunkCount) throw Error('empty update hunk');
        hunkCount = 0;
        i++;
        if (i >= lines.length - 1 || ![' ', '+', '-'].includes(lines[i][0] || '')) {
          throw Error('empty update hunk');
        }
        continue;
      } else if (line === '*** End of File') {
        if (!hunkCount) throw Error('misplaced end-of-file marker');
        i++;
        break;
      } else if (![' ', '+', '-'].includes(line[0] || '')) {
        throw Error('invalid Update File body');
      }
      bodyCount++;
      hunkCount++;
      i++;
    }
    if (op === 'Update File' && !bodyCount) throw Error('missing Update File body');
  }
  if (!paths.length) throw Error('patch contains no file operations');
  return paths;
}

/**
 * @param {Record<string, any>} data
 * @param {string} freezeFile
 * @param {string} platform
 * @returns {GuardResult | null}
 */
function checkFreezeGuard(data, freezeFile, platform) {
  const toolName = typeof data.tool_name === 'string' ? data.tool_name : '';
  if (!['Edit', 'Write', 'apply_patch'].includes(toolName)) return null;

  try {
    const boundary = fs.readFileSync(freezeFile, 'utf8').trim();
    const cwdRaw = typeof data.cwd === 'string' ? data.cwd : process.cwd();
    if (!path.isAbsolute(cwdRaw)) throw Error('hook cwd must be absolute');
    const cwd = canonicalizeForContainment(cwdRaw, '', platform);
    const root = canonicalizeForContainment(boundary, cwd, platform);
    const toolInput = data.tool_input && typeof data.tool_input === 'object' && !Array.isArray(data.tool_input)
      ? data.tool_input
      : null;
    if (!toolInput) throw Error('expected a tool_input object');

    const targets = toolName === 'apply_patch'
      ? parseStrictFreezePatchPaths(toolInput.command)
      : [toolInput.file_path];

    for (const raw of targets) {
      const resolved = canonicalizeForContainment(raw, cwd, platform);
      if (!isPathInside(resolved, root, platform)) {
        return decisionResult(
          'deny',
          `Edit blocked: ${raw} is outside freeze boundary (${root}). Use /octo:unfreeze to remove the restriction.`,
        );
      }
    }
    return null;
  } catch (error) {
    return decisionResult(
      'deny',
      `Safety check could not validate this operation: ${error instanceof Error ? error.message : String(error)}. ` +
      'Correct the hook input or patch before retrying.',
    );
  }
}

// ── Gate 4: Careful mode destructive Bash guard ─────────────────────────────

/**
 * Simple POSIX-like shell tokenizer for careful-mode recursive rm inspection.
 * @param {string} command
 * @returns {Array<{ tokens: string[], piped: boolean }>}
 */
function splitCarefulSegments(command) {
  /** @type {Array<{ tokens: string[], piped: boolean }>} */
  const segments = [];
  /** @type {string[]} */
  let current = [];
  let token = '';
  let hasToken = false;
  let quote = '';
  let escaped = false;
  let piped = false;

  const flushToken = () => {
    if (hasToken) {
      current.push(token);
      token = '';
      hasToken = false;
    }
  };
  /** @param {boolean} nextPiped */
  const flushSegment = nextPiped => {
    flushToken();
    if (current.length) segments.push({tokens: current, piped});
    current = [];
    piped = nextPiped;
  };

  for (let i = 0; i < command.length; i++) {
    const ch = command[i];
    if (escaped) {
      if (ch !== '\n') { token += ch; hasToken = true; }
      escaped = false;
      continue;
    }
    if (quote === "'") {
      if (ch === "'") quote = '';
      else { token += ch; hasToken = true; }
      continue;
    }
    if (quote === '"') {
      if (ch === '"') quote = '';
      else if (ch === '\\') escaped = true;
      else { token += ch; hasToken = true; }
      continue;
    }
    if (ch === '\\') { escaped = true; hasToken = true; continue; }
    if (ch === "'" || ch === '"') { quote = ch; hasToken = true; continue; }
    if (ch === ' ' || ch === '\t' || ch === '\r') { flushToken(); continue; }
    if (ch === '|' && command[i + 1] !== '|') {
      flushSegment(true);
      if (command[i + 1] === '&') i++;
      continue;
    }
    if (';&|()\n'.includes(ch)) {
      if ((ch === '&' || ch === '|') && command[i + 1] === ch) i++;
      flushSegment(false);
      continue;
    }
    token += ch;
    hasToken = true;
  }
  if (quote) throw Error('unclosed quote');
  flushSegment(false);
  return segments;
}

/** @param {string} command @param {string} cwd @param {string} platform */
function isUnsafeCarefulRm(command, cwd, platform) {
  const literal = command.replace(/\\\n/g, '').replace(/['"\\]/g, '');
  const mentionsRm = /\brm\b/.test(literal);
  if (mentionsRm && (command.includes('$(') || command.includes('`'))) return true;

  let segments;
  try {
    segments = splitCarefulSegments(command);
  } catch {
    return mentionsRm;
  }

  let workingDir = canonicalizeForContainment(cwd || process.cwd(), '', platform);
  const wrappers = new Set(['sudo', 'env', 'command', 'exec', 'nohup', 'time', 'doas', 'nice', 'setsid', 'stdbuf', 'timeout']);

  for (const {tokens, piped} of segments) {
    let idx = 0;
    let wrapperQuery = false;
    while (idx < tokens.length) {
      const tok = tokens[idx];
      if (tok === '!' || /^[A-Za-z_][A-Za-z0-9_]*=/.test(tok)) { idx++; continue; }
      const base = (tok.split(/[/\\]/).pop() || '').replace(/\.(?:exe|cmd|bat)$/i, '').toLowerCase();
      if (wrappers.has(base)) {
        const argFlags = WRAPPER_ARG_FLAGS[base];
        idx++;
        while (idx < tokens.length && tokens[idx].startsWith('-')) {
          const opt = tokens[idx];
          if (opt === '--') {
            idx++;
            break;
          }
          if (opt === '--help' || opt === '--version' || (base === 'command' && (opt === '-v' || opt === '-V'))) {
            wrapperQuery = true;
            break;
          }
          idx++;
          if (argFlags?.has(opt) && idx < tokens.length) {
            idx++;
          }
        }
        if (wrapperQuery) break;
        if (base === 'timeout' && idx < tokens.length) {
          const duration = tokens[idx];
          if (duration.includes('$') || duration.includes('`')) return true;
          idx++;
        }
        continue;
      }
      break;
    }
    if (wrapperQuery) continue;
    const args = tokens.slice(idx);
    if (!args.length) continue;
    const execName = args[0] === '.' ? '.' : (args[0].split(/[/\\]/).pop() || '').replace(/\.(?:exe|cmd|bat)$/i, '').toLowerCase();

    if (args[0].includes('$') || args[0].includes('`') || /[*?{}[]/.test(args[0])) return true;
    if (execName === 'cd' || execName === 'pushd' || execName === 'popd') {
      workingDir = '';
      continue;
    }
    if (SHELL_READERS.has(execName) && (mentionsRm || piped)) return true;
    if (execName !== 'rm') {
      if (!['echo', 'printf', 'grep', 'rg'].includes(execName) && args.some(a => /\brm\b/.test(a))) {
        return true;
      }
      continue;
    }

    let recursive = false;
    let force = false;
    let opts = true;
    /** @type {string[]} */
    const targets = [];
    for (const arg of args.slice(1)) {
      if (opts && arg === '--') { opts = false; continue; }
      if (opts && arg.startsWith('--')) {
        if (arg === '--recursive') recursive = true;
        else if (arg === '--force') force = true;
        else if (!['--verbose', '--dir', '--interactive', '--preserve-root'].includes(arg)) return true;
      } else if (opts && arg.startsWith('-')) {
        if (arg.includes('r') || arg.includes('R')) recursive = true;
        if (arg.includes('f')) force = true;
      } else {
        targets.push(arg);
      }
    }
    if (!(recursive && force)) {
      if (args.slice(1).some(a => a.includes('$') || a.includes('`'))) return true;
      continue;
    }
    if (!workingDir || !targets.length) return true;
    for (const target of targets) {
      if (/[$`*?[~{}]/.test(target)) return true;
      let resolved;
      try { resolved = canonicalizeForContainment(target, workingDir, platform); }
      catch { return true; }
      if (!isPathInside(resolved, workingDir, platform) || resolved === workingDir) return true;
      const rel = path.relative(workingDir, resolved);
      const parts = rel.split(path.sep).filter(Boolean);
      if (!parts.some(p => SAFE_RM_DIRS.has(p))) return true;
    }
  }
  return false;
}

/** @param {string} command */
function matchDestructiveSql(command) {
  const sqlClientRe = /(?:^|[;&|]\s*)(?:(?:sudo|command|env)\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*(?:psql|mysql|mariadb|sqlite3|sqlcmd|cockroach\s+sql)(?:\s|$)/i;
  const dropRe = /\bDROP\s+(?:TABLE|DATABASE)(?:\s+IF\s+EXISTS)?\s+(?:["'`]?[A-Za-z0-9_.$-]+["'`]?)/i;
  const truncRe = /\bTRUNCATE\s+(?:TABLE\s+)?(?:["'`]?[A-Za-z0-9_.$-]+["'`]?)/i;
  const directRe = /^\s*(?:DROP\s+(?:TABLE|DATABASE)|TRUNCATE\s+)/i;

  if (!sqlClientRe.test(command) && !directRe.test(command)) return '';
  const dm = dropRe.exec(command);
  if (dm) return dm[0];
  const tm = truncRe.exec(command);
  if (tm) {
    const tokens = tm[0].trim().split(/\s+/);
    if (tokens.length === 2 && tokens[1].toLowerCase() === 'table') return '';
    return tm[0];
  }
  return '';
}

/**
 * @param {Record<string, any>} data
 * @param {NodeJS.ProcessEnv} env
 * @param {string} platform
 * @returns {GuardResult | null}
 */
function checkCarefulGuard(data, env, platform) {
  if (data.tool_name !== 'Bash') return null;
  const command = typeof data.tool_input?.command === 'string'
    ? data.tool_input.command
    : typeof data.command === 'string'
      ? data.command
      : '';
  if (!command) return null;

  const isCodex = env.OCTOPUS_HOST === 'codex' ||
    (env.OCTOPUS_HOST !== 'claude' && detectHostRuntime('', env) === 'codex');
  /** @param {string} reason */
  const emit = reason => isCodex
    ? decisionResult(
        'deny',
        reason + ' Codex cannot ask for approval from a hook. Ask the user to review the command ' +
        'and authorize deactivating /octo:careful for this session before retrying. ' +
        'The hook environment also supports OCTO_CAREFUL_MODE=off.',
      )
    : decisionResult('ask', reason + ' Confirm you want to proceed.');

  const cwd = typeof data.cwd === 'string' ? data.cwd : process.cwd();
  if (isUnsafeCarefulRm(command, cwd, platform)) {
    return emit('Careful mode requires review: recursive deletion or unclassified executable input.');
  }

  const sql = matchDestructiveSql(command);
  if (sql) {
    return emit(`Destructive SQL detected: ${sql}. This permanently destroys data.`);
  }

  if (/git\s+push\s+(?:[^|;&]*\s)?(?:-[a-zA-Z]*f|--force(?:-with-lease)?(?:=[^ ]*)?)(?:\s|$)/.test(command)) {
    return emit('Destructive command detected: git push --force. This rewrites remote history and can cause data loss for collaborators.');
  }
  if (/git\s+reset\s+--hard/.test(command)) {
    return emit('Destructive command detected: git reset --hard. This discards all uncommitted changes.');
  }
  if (/git\s+(?:checkout|restore)\s+(?:--\s+)?["']?\.(?:\/)?["']?(?:[\s;|&]|$)/.test(command)) {
    return emit('Destructive command detected: git checkout/restore. This discards all unstaged changes.');
  }
  if (/kubectl\s+delete/.test(command)) {
    return emit('Destructive command detected: kubectl delete. This removes Kubernetes resources.');
  }
  const dockerMatch = /docker\s+(rm\s+-f|system\s+prune)/.exec(command);
  if (dockerMatch) {
    return emit(`Destructive command detected: docker ${dockerMatch[1]}. This forcefully removes Docker resources.`);
  }

  return null;
}

// ── Main Guard Evaluator ────────────────────────────────────────────────────

/**
 * Evaluate all PreToolUse safety gates on raw stdin bytes or string.
 * Pure in-process zero-spawn execution.
 *
 * @param {Buffer | string} rawInput
 * @param {NodeJS.ProcessEnv} [env]
 * @param {{ platform?: string }} [options]
 * @returns {GuardResult}
 */
export function evaluateGuard(rawInput, env = process.env, options = {}) {
  const platform = options.platform || process.platform;
  const buf = Buffer.isBuffer(rawInput) ? rawInput : Buffer.from(rawInput, 'utf8');

  if (buf.includes(0)) {
    return failClosed('stdin contained a NUL byte; blocking fail-closed');
  }

  let text;
  try {
    text = UTF8_DECODER.decode(buf);
  } catch {
    return failClosed('stdin contained invalid UTF-8; blocking fail-closed');
  }

  const trimmed = text.trim();
  let data;
  if (!trimmed) {
    data = {};
  } else {
    try {
      data = JSON.parse(trimmed);
    } catch {
      return failClosed('stdin contained invalid JSON; blocking fail-closed');
    }
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    return failClosed('stdin JSON must be an object; blocking fail-closed');
  }

  const sid = resolveSessionId(env, data);
  const freezeState = env.OCTO_FREEZE_MODE !== 'off'
    ? findStateFile('freeze', sid, env, platform)
    : {file: '', error: ''};
  const carefulState = env.OCTO_CAREFUL_MODE !== 'off'
    ? findStateFile('careful', sid, env, platform)
    : {file: '', error: ''};
  const hasJob = Boolean(env.OCTOPUS_JOB_ID);
  const toolName = typeof data.tool_name === 'string' ? data.tool_name : '';
  const isFreezeTool = toolName === 'Edit' || toolName === 'Write' || toolName === 'apply_patch';
  const freezeRelevant = isFreezeTool && Boolean(freezeState.file || freezeState.error);
  const carefulRelevant = toolName === 'Bash' && Boolean(carefulState.file || carefulState.error);

  // Pure zero-spawn dormant fast-exit when no safety mode or scheduler job is active
  // for this tool and the tool is not Bash. Ordinary reads remain unaffected even if
  // a guard state directory is inaccessible.
  if (!hasJob && !freezeRelevant && !carefulRelevant && toolName !== 'Bash') {
    return {exitCode: 0, stdout: '', stderr: ''};
  }

  // 1. Scheduler security gate (runs first so policy cannot be starved)
  if (hasJob) {
    const res = checkSchedulerGate(data, env, platform);
    if (res) return res;
  }

  // 2. Direct provider CLI guard (Bash only; always deny when triggered)
  if (toolName === 'Bash') {
    const res = checkDirectProviderGuard(data);
    if (res) return res;
  }

  // 3. Freeze mode boundary guard (Edit/Write/apply_patch)
  if (isFreezeTool) {
    if (freezeState.error) {
      return decisionResult(
        'deny',
        `Safety check could not verify freeze mode state: ${freezeState.error}. ` +
        'Fix state directory permissions or set OCTO_FREEZE_MODE=off before retrying.',
      );
    }
    if (freezeState.file) {
      const res = checkFreezeGuard(data, freezeState.file, platform);
      if (res) return res;
    }
  }

  // 4. Careful mode destructive Bash guard (Bash only)
  if (toolName === 'Bash') {
    if (carefulState.error) {
      return decisionResult(
        'deny',
        `Safety check could not verify careful mode state: ${carefulState.error}. ` +
        'Fix state directory permissions or set OCTO_CAREFUL_MODE=off before retrying.',
      );
    }
    if (carefulState.file) {
      const res = checkCarefulGuard(data, env, platform);
      if (res) return res;
    }
  }

  return {exitCode: 0, stdout: '', stderr: ''};
}

/**
 * Read stdin with a hard timeout; rejects on timeout or raw NUL byte.
 * @param {NodeJS.ReadableStream} stream
 * @param {number} timeoutMs
 * @returns {Promise<Buffer>}
 */
function readStdinBounded(stream, timeoutMs) {
  return new Promise((resolve, reject) => {
    /** @type {Buffer[]} */
    const chunks = [];
    let settled = false;

    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      stream.pause?.();
      reject(Object.assign(Error(`stdin read timed out after ${Math.round(timeoutMs / 1000)}s; blocking fail-closed`), {code: 'ETIMEDOUT'}));
    }, timeoutMs);
    timer.unref?.();

    const finish = (/** @type {Error | null} */ err, /** @type {Buffer} */ buf) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (err) reject(err);
      else resolve(buf);
    };

    stream.on('data', (/** @type {Buffer | string} */ chunk) => {
      const b = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      if (b.includes(0)) {
        stream.pause?.();
        finish(Object.assign(Error('stdin contained a NUL byte; blocking fail-closed'), {code: 'ENUL'}), Buffer.alloc(0));
        return;
      }
      chunks.push(b);
    });
    stream.once('end', () => finish(null, Buffer.concat(chunks)));
    stream.once('error', err => finish(err, Buffer.alloc(0)));
  });
}

async function runCli() {
  const rawTimeout = Number(process.env.OCTOPUS_GUARD_READ_TIMEOUT_MS);
  const timeoutMs = Number.isFinite(rawTimeout) && rawTimeout > 0 ? rawTimeout : DEFAULT_READ_TIMEOUT_MS;
  let buf = Buffer.alloc(0);
  if (!process.stdin.isTTY) {
    try {
      buf = await readStdinBounded(process.stdin, timeoutMs);
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      process.stderr.write(`[hook:guard.mjs] ${msg}\n`);
      process.exit(2);
    }
  }
  const result = evaluateGuard(buf, process.env, {platform: process.platform});
  if (result.stdout) process.stdout.write(result.stdout);
  if (result.stderr) process.stderr.write(result.stderr);
  process.exit(result.exitCode);
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  runCli().catch(error => {
    process.stderr.write(`[hook:guard.mjs] unexpected error: ${error instanceof Error ? error.message : String(error)}; blocking fail-closed\n`);
    process.exit(2);
  });
}
