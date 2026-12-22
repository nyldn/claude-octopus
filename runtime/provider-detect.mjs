// @ts-check
import path from 'node:path';
import {MessageChannel, Worker, receiveMessageOnPort} from 'node:worker_threads';
import {childPath, homeDir, isWindows} from './platform.mjs';
import {isExecutablePath, prepareSpawnSpec, runProcess, WINDOWS_RUNNABLE_EXTS} from './process-runner.mjs';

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
    if (v !== undefined && k.toLowerCase() === lower) return v;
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
  const runnable = new Set(WINDOWS_RUNNABLE_EXTS);
  const list = entries.length
    ? entries.filter(ext => runnable.has(ext.toLowerCase()))
    : DEFAULT_PATHEXT;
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
 * Collect the saved directory of each Windows drive (`=C:`). Windows omits these
 * from process.env enumeration, so object copies lose them; read each by name.
 * @param {NodeJS.ProcessEnv} env
 */
export function savedDriveDirectories(env) {
  /** @type {NodeJS.ProcessEnv} */
  const saved = {};
  for (const letter of 'ABCDEFGHIJKLMNOPQRSTUVWXYZ') {
    const directory = readEnvCaseInsensitive(env, `=${letter}:`);
    if (directory) saved[`=${letter}:`] = directory;
  }
  return saved;
}

/** @param {string} target @param {string} base @param {NodeJS.ProcessEnv} env */
function resolveWindowsPath(target, base, env) {
  const drive = /^([a-z]:)(?![\\/])/i.exec(target)?.[1];
  if (!drive) return path.win32.resolve(base, target);

  const sameDrive = base.slice(0, 2).toLowerCase() === drive.toLowerCase();
  const saved = readEnvCaseInsensitive(env, '=' + drive.toUpperCase());
  const savedOnDrive = saved && path.win32.isAbsolute(saved) &&
    saved.slice(0, 2).toLowerCase() === drive.toLowerCase();
  const directory = sameDrive ? base : savedOnDrive ? saved : drive + '\\';
  return path.win32.resolve(directory, target.slice(2));
}

/**
 * Resolve a CLI binary across POSIX PATH or Windows PATH + PATHEXT + AppData.
 * On `win32`, only files whose extension is in `WINDOWS_RUNNABLE_EXTS`
 * (`.exe`, `.cmd`, `.bat`, `.com`) intersecting `PATHEXT` are resolved.
 * Relative command paths and relative PATH entries are resolved against `cwd`
 * (default `process.cwd()`), and matched files are returned as absolute paths
 * so discovery and execution always target the same file.
 * Returns the resolved file path, or '' when not found.
 *
 * @param {string} name
 * @param {{ env?: NodeJS.ProcessEnv, platform?: string, cwd?: string, includeWellKnown?: boolean }} [options]
 * @returns {string}
 */
export function resolveExecutable(name, options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const includeWellKnown = options.includeWellKnown ?? true;
  if (!name || typeof name !== 'string' || UNSAFE_NAME_RE.test(name)) return '';

  const win = isWindows(platform);
  const hasWindowsDevice = (/** @type {string} */ target) => /^(?:[a-z]:|\\\\)/i.test(target);
  const hasSep = name.includes('/') || name.includes('\\') || (win && hasWindowsDevice(name));
  const exts = parsePathExt(env, platform);
  const hasExt = win && exts.some(ext => name.toLowerCase().endsWith(ext.toLowerCase()));
  // POSIX fixture paths also support simulated win32 lookups in tests.
  const useWindowsPath = (/** @type {string} */ target, /** @type {string} */ base) =>
    win && (process.platform === 'win32' || hasWindowsDevice(target) || hasWindowsDevice(base));
  const resolveAgainst = (/** @type {string} */ target, /** @type {string} */ base) =>
    useWindowsPath(target, base)
      ? resolveWindowsPath(target, base, env)
      : path.posix.resolve(base, win ? target.replaceAll('\\', '/') : target);
  const requestedCwd = options.cwd || '';
  const cwdPath = useWindowsPath(requestedCwd, '') ? path.win32 : path.posix;
  const absoluteCwd = cwdPath.isAbsolute(requestedCwd) &&
    (cwdPath === path.posix || hasWindowsDevice(requestedCwd));
  const baseCwd = absoluteCwd ? cwdPath.normalize(requestedCwd) : resolveAgainst(requestedCwd, process.cwd());

  /** @param {string} dir @param {string} base */
  const probeInDir = (dir, base) => {
    const pathMod = useWindowsPath(dir, '') ? path.win32 : path.posix;
    const join = (/** @type {string} */ candidate) => pathMod.join(dir, candidate);

    if (!win) {
      const full = join(base);
      return isExecutablePath(full, platform) ? full : '';
    }
    if (hasExt) {
      const full = join(base);
      return isExecutablePath(full, platform) ? full : '';
    }
    // Check PATHEXT order intersected with WINDOWS_RUNNABLE_EXTS (.COM/.EXE/.BAT/.CMD).
    // Never fall back to extensionless or non-runnable (e.g. .mjs/.js) files on win32.
    for (const ext of exts) {
      for (const variant of [ext.toLowerCase(), ext.toUpperCase()]) {
        const full = join(base + variant);
        if (isExecutablePath(full, platform)) return full;
      }
    }
    return '';
  };

  if (hasSep) {
    const resolvedTarget = resolveAgainst(name, baseCwd);
    const sepMod = useWindowsPath(resolvedTarget, '') ? path.win32 : path.posix;
    return probeInDir(sepMod.dirname(resolvedTarget), sepMod.basename(resolvedTarget));
  }

  for (const dir of searchDirectories(env, platform, includeWellKnown)) {
    const found = probeInDir(resolveAgainst(dir, baseCwd), name);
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
 * @typedef {{
 *   ok: boolean,
 *   version: string,
 *   raw: string,
 *   exitCode: number,
 *   timedOut: boolean,
 *   error: string,
 * }} VersionProbeResult
 */

/**
 * Compute bounded kill grace and cleanup deadline durations for a live probe.
 * @param {number} timeoutMs
 * @param {number} [killGraceMs]
 * @param {number} [cleanupDeadlineMs]
 */
function probeDeadlines(timeoutMs, killGraceMs, cleanupDeadlineMs) {
  const safeTimeout = Number.isFinite(timeoutMs) && timeoutMs > 0 ? timeoutMs : 3000;
  const grace = killGraceMs ?? Math.min(100, Math.max(20, Math.floor(safeTimeout / 4)));
  const cleanup = cleanupDeadlineMs ?? Math.min(200, Math.max(grace + 20, grace * 2));
  return {timeoutMs: safeTimeout, killGraceMs: grace, cleanupDeadlineMs: cleanup};
}

/**
 * Validate probe inputs and Windows batch launch safety before spawning.
 * @param {string} executable
 * @param {string[]} args
 * @param {NodeJS.ProcessEnv} env
 * @param {string} platform
 * @param {string | undefined} cwd
 * @returns {{ spec: { file: string, args: string[], windowsVerbatimArguments: boolean } } | { errorResult: VersionProbeResult }}
 */
function validateProbeInputs(executable, args, env, platform, cwd) {
  if (!executable || UNSAFE_NAME_RE.test(executable)) {
    return {
      errorResult: {ok: false, version: '', raw: '', exitCode: 1, timedOut: false, error: 'Invalid executable path'},
    };
  }
  for (const arg of args) {
    if (typeof arg !== 'string' || UNSAFE_NAME_RE.test(arg)) {
      return {
        errorResult: {ok: false, version: '', raw: '', exitCode: 1, timedOut: false, error: 'Invalid probe argument'},
      };
    }
  }
  try {
    return {spec: prepareSpawnSpec(executable, args, {env, platform, cwd})};
  } catch (error) {
    return {
      errorResult: {
        ok: false,
        version: '',
        raw: '',
        exitCode: 1,
        timedOut: false,
        error: error instanceof Error ? error.message : 'Unsafe characters in batch path or arguments',
      },
    };
  }
}

const PROBE_WORKER_SOURCE = `
(async () => {
  const {workerData} = await import('node:worker_threads');
  const signalView = new Int32Array(workerData.sab);
  try {
    const {probeVersionAsync} = await import(workerData.providerDetectUrl);
    const results = await Promise.all(
      workerData.requests.map(req => probeVersionAsync(req.executable, req.options)),
    );
    workerData.port.postMessage({ok: true, results});
  } catch (error) {
    workerData.port.postMessage({
      ok: false,
      error: error instanceof Error ? error.message : String(error),
    });
  } finally {
    Atomics.store(signalView, 0, 1);
    Atomics.notify(signalView, 0);
  }
})();
`;

/**
 * Execute one or more `probeVersionAsync` calls from synchronous callers using
 * a worker thread running asynchronous `runProcess` supervision with bounded
 * SIGTERM -> SIGKILL -> pipe-destroy cleanup.
 *
 * @param {Array<{
 *   executable: string,
 *   options: {
 *     args?: string[],
 *     timeoutMs?: number,
 *     killGraceMs?: number,
 *     cleanupDeadlineMs?: number,
 *     env?: NodeJS.ProcessEnv,
 *     platform?: string,
 *     cwd?: string,
 *     spawnSpec?: ReturnType<typeof prepareSpawnSpec>,
 *   },
 * }>} requests
 * @returns {VersionProbeResult[]}
 */
function runProbeBatchSync(requests) {
  if (!requests.length) return [];

  let maxWaitMs = 0;
  const serialized = requests.map(req => {
    const platform = req.options.platform || process.platform;
    const {timeoutMs, killGraceMs, cleanupDeadlineMs} = probeDeadlines(
      req.options.timeoutMs ?? 3000,
      req.options.killGraceMs,
      req.options.cleanupDeadlineMs,
    );
    const budget = timeoutMs + cleanupDeadlineMs + 1000;
    if (budget > maxWaitMs) maxWaitMs = budget;
    return {
      executable: req.executable,
      options: {
        args: req.options.args || ['--version'],
        timeoutMs,
        killGraceMs,
        cleanupDeadlineMs,
        env: buildMinimalProbeEnv(req.options.env || process.env, platform),
        platform,
        cwd: req.options.cwd,
        spawnSpec: req.options.spawnSpec,
      },
    };
  });

  const sab = new SharedArrayBuffer(4);
  const signalView = new Int32Array(sab);
  const {port1, port2} = new MessageChannel();
  let worker;
  try {
    worker = new Worker(PROBE_WORKER_SOURCE, {
      eval: true,
      workerData: {
        providerDetectUrl: import.meta.url,
        requests: serialized,
        sab,
        port: port2,
      },
      transferList: [port2],
    });
  } catch (error) {
    try { port1.close(); } catch {}
    try { port2.close(); } catch {}
    const errMsg = error instanceof Error ? error.message : String(error);
    return serialized.map(() => ({
      ok: false,
      version: '',
      raw: '',
      exitCode: 1,
      timedOut: false,
      error: `Version probe worker startup failed: ${errMsg}`,
    }));
  }
  worker.on('error', () => {});
  worker.unref();

  try {
    const waitStatus = Atomics.wait(signalView, 0, 0, maxWaitMs);
    if (waitStatus === 'timed-out') {
      return serialized.map(req => ({
        ok: false,
        version: '',
        raw: '',
        exitCode: 124,
        timedOut: true,
        error: `Version probe timed out after ${req.options.timeoutMs}ms`,
      }));
    }
    const received = receiveMessageOnPort(port1);
    const payload = received?.message;
    if (payload?.ok && Array.isArray(payload.results)) {
      return payload.results;
    }
    const errMsg = payload?.error || 'Version probe worker failed';
    return serialized.map(() => ({
      ok: false,
      version: '',
      raw: '',
      exitCode: 1,
      timedOut: false,
      error: errMsg,
    }));
  } finally {
    port1.close();
    worker.terminate().catch(() => {});
  }
}

/**
 * Safely probe a CLI's version using asynchronous process supervision
 * (`runProcess`) with bounded SIGTERM -> SIGKILL -> pipe-destroy cleanup.
 * Never uses `shell: true` and passes only a minimal non-secret environment.
 *
 * @param {string} executable
 * @param {{
 *   args?: string[],
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   processRunner?: typeof runProcess,
 *   spawnSpec?: ReturnType<typeof prepareSpawnSpec>,
 * }} [options]
 * @returns {Promise<VersionProbeResult>}
 */
export async function probeVersionAsync(executable, options = {}) {
  const args = options.args || ['--version'];
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const runner = options.processRunner || runProcess;
  const {timeoutMs, killGraceMs, cleanupDeadlineMs} = probeDeadlines(
    options.timeoutMs ?? 3000,
    options.killGraceMs,
    options.cleanupDeadlineMs,
  );

  // Resolve with the full environment; the child receives only the minimal one.
  const validated = options.spawnSpec
    ? {spec: options.spawnSpec}
    : validateProbeInputs(executable, args, env, platform, options.cwd);
  if ('errorResult' in validated) return validated.errorResult;

  const probeEnv = buildMinimalProbeEnv(env, platform);
  try {
    const res = await runner(executable, args, {
      cwd: options.cwd,
      env: probeEnv,
      isolateEnv: false,
      spawnSpec: validated.spec,
      platform,
      timeoutMs,
      killGraceMs,
      cleanupDeadlineMs,
      maxOutputBytes: 64 * 1024,
    });
    if (res.timedOut) {
      const rawOut = [res.stdout, res.stderr].map(s => s.trim()).filter(Boolean).join('\n');
      return {
        ok: false,
        version: '',
        raw: rawOut,
        exitCode: 124,
        timedOut: true,
        error: `Version probe timed out after ${timeoutMs}ms${res.cleanupIncomplete ? '; a process it started may still be running' : ''}`,
      };
    }
    if (res.exitCode !== 0 || res.signal) {
      const rawOut = [res.stdout, res.stderr].map(s => s.trim()).filter(Boolean).join('\n');
      return {
        ok: false,
        version: '',
        raw: rawOut,
        exitCode: typeof res.exitCode === 'number' ? res.exitCode : 1,
        timedOut: false,
        error: rawOut || `Version probe failed (${res.signal || `exit ${res.exitCode}`})`,
      };
    }
    const raw = res.stdout.trim();
    const parsed = parseVersionOutput(raw);
    return {ok: true, version: parsed, raw, exitCode: 0, timedOut: false, error: ''};
  } catch (error) {
    return {
      ok: false,
      version: '',
      raw: '',
      exitCode: 1,
      timedOut: false,
      error: error instanceof Error ? error.message : 'Version probe failed',
    };
  }
}

/**
 * Safely probe a CLI's version with bounded asynchronous process supervision
 * (enforcing the deadline even when the child traps SIGTERM). Never uses
 * `shell: true` and passes only a minimal non-secret environment.
 *
 * @param {string} executable
 * @param {{
 *   args?: string[],
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   execFile?: (file: string, args: string[], options: Record<string, unknown>) => string | Buffer,
 * }} [options]
 * @returns {VersionProbeResult}
 */
export function probeVersion(executable, options = {}) {
  const args = options.args || ['--version'];
  const timeout = options.timeoutMs ?? 3000;
  const env = options.env || process.env;
  const platform = options.platform || process.platform;

  const validated = validateProbeInputs(executable, args, env, platform, options.cwd);
  if ('errorResult' in validated) return validated.errorResult;

  // Support injected synchronous test doubles without spawning workers.
  if (options.execFile) {
    const probeEnv = buildMinimalProbeEnv(env, platform);
    try {
      const out = options.execFile(validated.spec.file, validated.spec.args, {
        cwd: options.cwd,
        encoding: 'utf8',
        timeout,
        stdio: ['ignore', 'pipe', 'pipe'],
        windowsHide: true,
        windowsVerbatimArguments: validated.spec.windowsVerbatimArguments || undefined,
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

  return runProbeBatchSync([{
    executable,
    options: {
      args,
      timeoutMs: timeout,
      killGraceMs: options.killGraceMs,
      cleanupDeadlineMs: options.cleanupDeadlineMs,
      env,
      platform,
      cwd: options.cwd,
      spawnSpec: validated.spec,
    },
  }])[0];
}

/**
 * Resolve a provider spec and locate its executable on disk without probing.
 * @param {string | ProviderSpec} specOrId
 * @param {{ env?: NodeJS.ProcessEnv, platform?: string, cwd?: string, includeWellKnown?: boolean }} [options]
 */
function resolveProviderBinary(specOrId, options = {}) {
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
  return {spec, resolvedPath, matchedBinary};
}

/**
 * Detect a single provider CLI and optionally probe its version.
 *
 * @param {string | ProviderSpec} specOrId
 * @param {{
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   execFile?: (file: string, args: string[], options: Record<string, unknown>) => string | Buffer,
 * }} [options]
 */
export function detectProvider(specOrId, options = {}) {
  const {spec, resolvedPath, matchedBinary} = resolveProviderBinary(specOrId, options);

  let versionStr = '';
  let versionOk = false;
  let probeError = '';
  if (resolvedPath && options.probeVersion) {
    const probed = probeVersion(resolvedPath, {
      args: spec.versionArgs || ['--version'],
      timeoutMs: options.timeoutMs,
      killGraceMs: options.killGraceMs,
      cleanupDeadlineMs: options.cleanupDeadlineMs,
      env: options.env,
      platform: options.platform,
      cwd: options.cwd,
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
 * Asynchronously detect a single provider CLI and optionally probe its version.
 *
 * @param {string | ProviderSpec} specOrId
 * @param {{
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   processRunner?: typeof runProcess,
 * }} [options]
 */
export async function detectProviderAsync(specOrId, options = {}) {
  const {spec, resolvedPath, matchedBinary} = resolveProviderBinary(specOrId, options);

  let versionStr = '';
  let versionOk = false;
  let probeError = '';
  if (resolvedPath && options.probeVersion) {
    const probed = await probeVersionAsync(resolvedPath, {
      args: spec.versionArgs || ['--version'],
      timeoutMs: options.timeoutMs,
      killGraceMs: options.killGraceMs,
      cleanupDeadlineMs: options.cleanupDeadlineMs,
      env: options.env,
      platform: options.platform,
      cwd: options.cwd,
      processRunner: options.processRunner,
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
 * When `probeVersion: true`, probes all discovered binaries concurrently under
 * bounded asynchronous process supervision.
 *
 * @param {{
 *   providers?: readonly (string | ProviderSpec)[],
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   execFile?: (file: string, args: string[], options: Record<string, unknown>) => string | Buffer,
 * }} [options]
 */
export function detectAllProviders(options = {}) {
  const list = options.providers || KNOWN_PROVIDERS;
  if (!options.probeVersion || options.execFile) {
    return list.map(spec => detectProvider(spec, options));
  }

  const resolved = list.map(specOrId => resolveProviderBinary(specOrId, options));
  /** @type {Array<{ index: number, executable: string, options: { args: string[], timeoutMs?: number, killGraceMs?: number, cleanupDeadlineMs?: number, env?: NodeJS.ProcessEnv, platform?: string, cwd?: string } }>} */
  const batch = [];
  for (let i = 0; i < resolved.length; i++) {
    const entry = resolved[i];
    if (!entry.resolvedPath) continue;
    batch.push({
      index: i,
      executable: entry.resolvedPath,
      options: {
        args: entry.spec.versionArgs || ['--version'],
        timeoutMs: options.timeoutMs,
        killGraceMs: options.killGraceMs,
        cleanupDeadlineMs: options.cleanupDeadlineMs,
        env: options.env,
        platform: options.platform,
        cwd: options.cwd,
      },
    });
  }

  const probedList = runProbeBatchSync(batch.map(({executable, options: reqOpts}) => ({executable, options: reqOpts})));
  /** @type {Map<number, VersionProbeResult>} */
  const probedByIndex = new Map();
  for (let i = 0; i < batch.length; i++) {
    probedByIndex.set(batch[i].index, probedList[i]);
  }

  return resolved.map((entry, idx) => {
    const probed = probedByIndex.get(idx);
    return {
      id: entry.spec.id,
      label: entry.spec.label,
      binary: entry.matchedBinary,
      found: Boolean(entry.resolvedPath),
      path: entry.resolvedPath,
      version: probed?.version || '',
      versionOk: Boolean(probed?.ok),
      probeError: probed?.error || '',
    };
  });
}

/**
 * Asynchronously detect all known providers (or a specified subset), running
 * live probes concurrently with bounded supervision.
 *
 * @param {{
 *   providers?: readonly (string | ProviderSpec)[],
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   cwd?: string,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 *   timeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   processRunner?: typeof runProcess,
 * }} [options]
 */
export function detectAllProvidersAsync(options = {}) {
  const list = options.providers || KNOWN_PROVIDERS;
  return Promise.all(list.map(spec => detectProviderAsync(spec, options)));
}
