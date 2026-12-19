// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {childPath, homeDir, isWindows} from './platform.mjs';

/**
 * @typedef {{
 *   id: string,
 *   binary: string,
 *   aliases?: string[],
 *   versionArgs?: string[],
 *   label: string,
 * }} ProviderSpec
 */

/** @type {readonly ProviderSpec[]} */
export const KNOWN_PROVIDERS = Object.freeze([
  {id: 'codex', binary: 'codex', versionArgs: ['--version'], label: 'OpenAI Codex CLI'},
  {id: 'claude', binary: 'claude', versionArgs: ['--version'], label: 'Claude Code CLI'},
  {id: 'agy', binary: 'agy', versionArgs: ['--version'], label: 'Antigravity CLI'},
  {id: 'copilot', binary: 'copilot', versionArgs: ['--version'], label: 'GitHub Copilot CLI'},
  {id: 'qwen', binary: 'qwen', versionArgs: ['--version'], label: 'Qwen Code CLI'},
  {id: 'cursor-agent', binary: 'cursor-agent', aliases: ['agent'], versionArgs: ['--version'], label: 'Cursor Agent CLI'},
  {id: 'ollama', binary: 'ollama', versionArgs: ['--version'], label: 'Ollama CLI'},
  {id: 'opencode', binary: 'opencode', versionArgs: ['--version'], label: 'OpenCode CLI'},
  {id: 'vibe', binary: 'vibe', versionArgs: ['--version'], label: 'Mistral Vibe CLI'},
  {id: 'kimi', binary: 'kimi', versionArgs: ['--version'], label: 'Kimi CLI'},
  {id: 'droid', binary: 'droid', versionArgs: ['--version'], label: 'Factory Droid CLI'},
]);

const DEFAULT_PATHEXT = ['.COM', '.EXE', '.BAT', '.CMD'];
const UNSAFE_NAME_RE = /[\x00-\x1f\x7f]/;
const WINDOWS_SHELL_META_RE = /[\x00-\x1f\x7f"&|<>^%]/;
const SEMVER_LINE_RE = /v?\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?/;

/** Minimal non-secret runtime/OS variables passed to live `--version` probes. */
const MINIMAL_PROBE_ENV_KEYS = new Set([
  'PATH',
  'HOME',
  'USERPROFILE',
  'HOMEDRIVE',
  'HOMEPATH',
  'SYSTEMROOT',
  'WINDIR',
  'TEMP',
  'TMP',
  'TMPDIR',
  'PATHEXT',
  'COMSPEC',
  'APPDATA',
  'LOCALAPPDATA',
  'LANG',
  'LC_ALL',
  'LC_CTYPE',
  'TERM',
  'XDG_CONFIG_HOME',
  'XDG_CACHE_HOME',
  'XDG_DATA_HOME',
  'XDG_STATE_HOME',
]);

/**
 * Build a minimal isolated environment for live `--version` probes so API keys,
 * tokens, secrets, and Octopus nonces are never leaked to probed CLIs.
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {NodeJS.ProcessEnv}
 */
export function buildMinimalProbeEnv(env = process.env, platform = process.platform) {
  /** @type {NodeJS.ProcessEnv} */
  const minimal = {};
  const win = isWindows(platform);
  for (const [key, value] of Object.entries(env)) {
    if (value === undefined) continue;
    const upper = key.toUpperCase();
    if (!MINIMAL_PROBE_ENV_KEYS.has(upper)) continue;
    if (!win && key !== upper && !['SystemRoot', 'ComSpec'].includes(key)) continue;
    minimal[key] = value;
  }
  return minimal;
}

/** @param {NodeJS.ProcessEnv} env @param {string} key */
function readEnvCaseInsensitive(env, key) {
  if (env[key] !== undefined) return env[key];
  const lower = key.toLowerCase();
  for (const [k, v] of Object.entries(env)) {
    if (k.toLowerCase() === lower) return v;
  }
  return undefined;
}

/** @param {NodeJS.ProcessEnv} env @param {string} [platform] */
export function parsePathExt(env = process.env, platform = process.platform) {
  if (!isWindows(platform)) return [''];
  const raw = readEnvCaseInsensitive(env, 'PATHEXT') || '';
  const entries = raw
    .split(';')
    .map(ext => ext.trim())
    .filter(ext => ext.length > 0 && ext.startsWith('.') && !UNSAFE_NAME_RE.test(ext));
  const list = entries.length ? entries : DEFAULT_PATHEXT;
  /** @type {string[]} */
  const seen = [];
  for (const ext of list) {
    const upper = ext.toUpperCase();
    if (!seen.some(item => item.toUpperCase() === upper)) seen.push(ext);
  }
  return seen;
}

/**
 * Candidate search directories from PATH plus well-known per-user install roots
 * (Windows AppData/npm, LocalAppData, ~/.local/bin, ~/.cargo/bin).
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @param {boolean} [includeWellKnown]
 */
export function searchDirectories(env = process.env, platform = process.platform, includeWellKnown = true) {
  const win = isWindows(platform);
  const sep = win ? ';' : ':';
  const rawPath = readEnvCaseInsensitive(env, 'PATH') || '';
  /** @type {string[]} */
  const dirs = [];
  const seen = new Set();

  /** @param {string | undefined} dir */
  const pushDir = dir => {
    if (!dir || UNSAFE_NAME_RE.test(dir)) return;
    const cleaned = dir.trim().replace(/^"(.*)"$/, '$1');
    if (!cleaned) return;
    const key = win ? cleaned.toLowerCase() : cleaned;
    if (seen.has(key)) return;
    seen.add(key);
    dirs.push(cleaned);
  };

  for (const entry of rawPath.split(sep)) pushDir(entry);

  if (includeWellKnown) {
    const home = homeDir(env, platform);
    /** @param {string} base @param {string} rel */
    const joinLocal = (base, rel) =>
      win && process.platform !== 'win32'
        ? path.join(base, ...rel.split(/[\\/]/))
        : childPath(base, rel, platform);
    if (win) {
      const appData = readEnvCaseInsensitive(env, 'APPDATA');
      const localAppData = readEnvCaseInsensitive(env, 'LOCALAPPDATA');
      if (appData) pushDir(joinLocal(appData, 'npm'));
      if (localAppData) {
        pushDir(joinLocal(localAppData, 'Programs'));
        pushDir(joinLocal(localAppData, 'Microsoft\\WindowsApps'));
      }
      if (home) {
        pushDir(joinLocal(home, '.local\\bin'));
        pushDir(joinLocal(home, '.cargo\\bin'));
        pushDir(joinLocal(home, 'AppData\\Roaming\\npm'));
      }
    } else if (home) {
      pushDir(childPath(home, '.local/bin', platform));
      pushDir(childPath(home, '.cargo/bin', platform));
    }
  }
  return dirs;
}

/**
 * Check if a file path exists and is executable for the target platform.
 * @param {string} candidate
 * @param {string} [platform]
 */
function isRunnableFile(candidate, platform = process.platform) {
  try {
    const stat = fs.statSync(candidate);
    if (!stat.isFile()) return false;
    if (isWindows(platform)) {
      fs.accessSync(candidate, fs.constants.R_OK);
      return true;
    }
    fs.accessSync(candidate, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/**
 * Resolve a CLI binary across POSIX PATH or Windows PATH + PATHEXT + AppData.
 * Returns the resolved file path, or '' when not found.
 *
 * @param {string} name
 * @param {{ env?: NodeJS.ProcessEnv, platform?: string, includeWellKnown?: boolean }} [options]
 * @returns {string}
 */
export function resolveExecutable(name, options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const includeWellKnown = options.includeWellKnown ?? true;
  if (!name || typeof name !== 'string' || UNSAFE_NAME_RE.test(name)) return '';

  const win = isWindows(platform);
  const pathMod = win ? path.win32 : path.posix;
  const hasSep = name.includes('/') || name.includes('\\');
  const exts = parsePathExt(env, platform);
  const hasExt = win && exts.some(ext => name.toLowerCase().endsWith(ext.toLowerCase()));

  /** @param {string} dir @param {string} base */
  const probeInDir = (dir, base) => {
    const join = (/** @type {string} */ candidate) =>
      win && process.platform !== 'win32'
        ? path.join(dir, candidate)
        : pathMod.join(dir, candidate);

    if (!win) {
      const full = join(base);
      return isRunnableFile(full, platform) ? full : '';
    }
    if (hasExt) {
      const full = join(base);
      return isRunnableFile(full, platform) ? full : '';
    }
    // Check PATHEXT order (.COM, .EXE, .BAT, .CMD) plus lowercase variants on case-sensitive FS.
    for (const ext of exts) {
      for (const variant of [ext.toLowerCase(), ext.toUpperCase()]) {
        const full = join(base + variant);
        if (isRunnableFile(full, platform)) return full;
      }
    }
    // Also accept extensionless shims (e.g., Git Bash / Cygwin / symlinked wrappers).
    const bare = join(base);
    return isRunnableFile(bare, platform) ? bare : '';
  };

  if (hasSep) {
    const dir = path.dirname(name);
    const base = path.basename(name);
    return probeInDir(dir, base);
  }

  for (const dir of searchDirectories(env, platform, includeWellKnown)) {
    const found = probeInDir(dir, name);
    if (found) return found;
  }
  return '';
}

/**
 * Extract a concise version string from CLI `--version` output.
 * @param {string} raw
 */
export function parseVersionOutput(raw) {
  const firstLine = raw
    .split(/\r?\n/)
    .map(line => line.trim())
    .find(Boolean) || '';
  if (!firstLine) return '';
  const match = SEMVER_LINE_RE.exec(firstLine);
  return match ? match[0].replace(/^v/, '') : firstLine.slice(0, 120);
}

/**
 * Safely probe a CLI's version using non-shell `execFileSync`.
 * Never uses `shell: true`. On Windows `.cmd`/`.bat` files are validated for
 * absence of shell metacharacters and executed via ComSpec with `shell: false`.
 *
 * @param {string} executable
 * @param {{
 *   args?: string[],
 *   timeoutMs?: number,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   execFile?: typeof execFileSync,
 * }} [options]
 */
export function probeVersion(executable, options = {}) {
  const args = options.args || ['--version'];
  const timeout = options.timeoutMs ?? 3000;
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const runner = options.execFile || execFileSync;

  if (!executable || UNSAFE_NAME_RE.test(executable)) {
    return {ok: false, version: '', raw: '', exitCode: 1, timedOut: false, error: 'Invalid executable path'};
  }
  for (const arg of args) {
    if (typeof arg !== 'string' || UNSAFE_NAME_RE.test(arg)) {
      return {ok: false, version: '', raw: '', exitCode: 1, timedOut: false, error: 'Invalid probe argument'};
    }
  }

  let file = executable;
  let argv = args;
  if (isWindows(platform) && /\.(?:cmd|bat)$/i.test(executable)) {
    if (WINDOWS_SHELL_META_RE.test(executable) || args.some(arg => WINDOWS_SHELL_META_RE.test(arg))) {
      return {ok: false, version: '', raw: '', exitCode: 1, timedOut: false, error: 'Unsafe characters in batch path or arguments'};
    }
    file = readEnvCaseInsensitive(env, 'ComSpec') || 'cmd.exe';
    argv = ['/d', '/c', executable, ...args];
  }

  const probeEnv = buildMinimalProbeEnv(env, platform);
  try {
    const out = runner(file, argv, {
      encoding: 'utf8',
      timeout,
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true,
      shell: false,
      env: probeEnv,
    });
    const raw = typeof out === 'string' ? out.trim() : String(out ?? '').trim();
    const parsed = parseVersionOutput(raw);
    return {ok: true, version: parsed, raw, exitCode: 0, timedOut: false, error: ''};
  } catch (error) {
    const err = /** @type {NodeJS.ErrnoException & { status?: number | null, stdout?: string | Buffer, stderr?: string | Buffer, signal?: string | null }} */ (error);
    const timedOut = err.code === 'ETIMEDOUT' || err.signal === 'SIGTERM' || err.signal === 'SIGKILL';
    const rawOut = [err.stdout, err.stderr]
      .map(chunk => (typeof chunk === 'string' ? chunk : chunk ? chunk.toString('utf8') : ''))
      .join('\n')
      .trim();
    const exitCode = typeof err.status === 'number' ? err.status : timedOut ? 124 : 1;
    return {
      ok: false,
      version: '',
      raw: rawOut,
      exitCode,
      timedOut,
      error: err.message || 'Version probe failed',
    };
  }
}

/**
 * Detect a single provider CLI and optionally probe its version.
 *
 * @param {string | ProviderSpec} specOrId
 * @param {{
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   execFile?: typeof execFileSync,
 * }} [options]
 */
export function detectProvider(specOrId, options = {}) {
  const spec = typeof specOrId === 'string'
    ? KNOWN_PROVIDERS.find(p => p.id === specOrId) || {id: specOrId, binary: specOrId, versionArgs: ['--version'], label: specOrId}
    : specOrId;

  const candidates = [spec.binary, ...(spec.aliases || [])];
  let resolvedPath = '';
  let matchedBinary = spec.binary;
  for (const bin of candidates) {
    const found = resolveExecutable(bin, options);
    if (found) {
      resolvedPath = found;
      matchedBinary = bin;
      break;
    }
  }

  let versionStr = '';
  let versionOk = false;
  let probeError = '';
  if (resolvedPath && options.probeVersion) {
    const probed = probeVersion(resolvedPath, {
      args: spec.versionArgs || ['--version'],
      timeoutMs: options.timeoutMs,
      env: options.env,
      platform: options.platform,
      execFile: options.execFile,
    });
    versionOk = probed.ok;
    versionStr = probed.version;
    probeError = probed.error;
  }

  return {
    id: spec.id,
    label: spec.label,
    binary: matchedBinary,
    found: Boolean(resolvedPath),
    path: resolvedPath,
    version: versionStr,
    versionOk,
    probeError,
  };
}

/**
 * Detect all known providers (or a specified subset).
 * @param {{
 *   providers?: readonly (string | ProviderSpec)[],
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   execFile?: typeof execFileSync,
 * }} [options]
 */
export function detectAllProviders(options = {}) {
  const list = options.providers || KNOWN_PROVIDERS;
  return list.map(spec => detectProvider(spec, options));
}
