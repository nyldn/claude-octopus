// @ts-check
/**
 * Phase 4.1 zero-dependency subprocess execution substrate, staged for the
 * Phase 4.2 provider cutover. Never invokes `shell: true`; on Windows, prompts
 * containing shell metacharacters are delivered via stdin rather than `.cmd`/`.bat`
 * command-line arguments, and batch shims run under `ComSpec /d /s /v:off /c`.
 */
import fs from 'node:fs';
import path from 'node:path';
import {spawn} from 'node:child_process';
import {installedRoot} from './host-runtime.mjs';
import {isWindows} from './platform.mjs';
import {resolveExecutable, savedDriveDirectories} from './provider-detect.mjs';

const DEFAULT_ALLOWLIST_PATH = path.join(installedRoot, 'config', 'provider-env-allowlist.json');
const WINDOWS_SHELL_META_RE = /[\x00-\x1f\x7f"&|<>^%]/;

/** Directly runnable Windows executable extensions (explicit allowlist). */
export const WINDOWS_RUNNABLE_EXTS = Object.freeze(['.exe', '.cmd', '.bat', '.com']);
const WINDOWS_RUNNABLE_EXT_SET = new Set(WINDOWS_RUNNABLE_EXTS);

/**
 * Canonical executable-path classifier shared by `process-runner` and `provider-detect`.
 * - POSIX: existing regular file with execute permission (`X_OK`).
 * - Windows (`win32`): existing readable regular file whose extension is in
 *   `WINDOWS_RUNNABLE_EXTS` (`.exe`, `.cmd`, `.bat`, `.com`). Never classifies
 *   `.mjs`/`.js` scripts or extensionless files as directly runnable on `win32`.
 *
 * @param {string} candidate
 * @param {string} [platform]
 * @returns {boolean}
 */
export function isExecutablePath(candidate, platform = process.platform) {
  if (!candidate || typeof candidate !== 'string') return false;
  try {
    const stat = fs.statSync(candidate);
    if (!stat.isFile()) return false;
    if (isWindows(platform)) {
      const ext = path.extname(candidate).toLowerCase();
      if (!WINDOWS_RUNNABLE_EXT_SET.has(ext)) return false;
      fs.accessSync(candidate, fs.constants.R_OK);
      return true;
    }
    fs.accessSync(candidate, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/** Dynamic credential-name matcher shared across env isolation paths. */
export const DYNAMIC_CREDENTIAL_RE = /(?:_API_KEY$|_TOKEN$|_SECRET|_CREDENTIAL)/i;

/** Always stripped from child provider processes regardless of provider or allowlist. */
export const ALWAYS_STRIPPED_ENV_KEYS = Object.freeze([
  'OCTOPUS_EARNED_SKILLS_NONCE',
  'OCTOPUS_WEBHOOK_TOKEN',
  'CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN',
]);

/** Non-secret XDG directory vars in the allowlist that tools normally need. */
const SHARED_XDG_KEYS = Object.freeze([
  'XDG_CACHE_HOME',
  'XDG_CONFIG_HOME',
  'XDG_DATA_HOME',
  'XDG_STATE_HOME',
]);

/** Default per-provider credential allowlist mapping. */
/** @type {Readonly<Record<string, readonly string[]>>} */
export const PROVIDER_ALLOWED_ENV_KEYS = Object.freeze({
  codex: ['OPENAI_API_KEY', 'OPENAI_BASE_URL', 'OPENAI_COMPAT_API_KEY', 'OPENAI_COMPAT_API_KEY_ENV', 'OPENAI_COMPAT_BASE_URL'],
  claude: ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'CLAUDE_SDK_API_KEY'],
  agy: ['AGY_AUTH_TOKEN', 'ANTIGRAVITY_API_KEY', 'GOOGLE_API_KEY', 'VERTEXAI_API_KEY'],
  gemini: ['GOOGLE_API_KEY', 'VERTEXAI_API_KEY'],
  qwen: ['QWEN_API_KEY', 'OPENAI_COMPAT_API_KEY', 'OPENAI_COMPAT_BASE_URL'],
  copilot: ['COPILOT_GITHUB_TOKEN', 'GH_TOKEN', 'GITHUB_TOKEN'],
  perplexity: ['PERPLEXITY_API_KEY'],
  grok: ['XAI_API_KEY'],
  xai: ['XAI_API_KEY'],
  'cursor-agent': ['CURSOR_API_KEY'],
  cursor: ['CURSOR_API_KEY'],
  vibe: ['MISTRAL_API_KEY'],
  mistral: ['MISTRAL_API_KEY'],
  opencode: ['OPENCODE_CONFIG', 'OPENCODE_CONFIG_DIR', 'OPENCODE_DB'],
  openrouter: ['OPENROUTER_API_KEY'],
  litellm: ['LITELLM_API_KEY', 'LITELLM_BASE_URL', 'LITELLM_MODEL', 'LITELLM_ALLOWED_MODELS'],
  ollama: [],
});

/** @type {Set<string> | null} */
let cachedAllowlist = null;

/**
 * Load credential & provider environment variable names from
 * `config/provider-env-allowlist.json`.
 * @param {string} [allowlistPath]
 * @returns {Set<string>}
 */
export function loadEnvAllowlist(allowlistPath = DEFAULT_ALLOWLIST_PATH) {
  if (allowlistPath === DEFAULT_ALLOWLIST_PATH && cachedAllowlist) {
    return new Set(cachedAllowlist);
  }
  const raw = fs.readFileSync(allowlistPath, 'utf8');
  const parsed = JSON.parse(raw);
  if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.names)) {
    throw Error('Invalid provider-env-allowlist.json: expected object with names array');
  }
  const set = new Set(parsed.names.filter((/** @type {unknown} */ n) => typeof n === 'string' && n.length > 0));
  if (allowlistPath === DEFAULT_ALLOWLIST_PATH) cachedAllowlist = set;
  return new Set(set);
}

/**
 * Return true when `key` represents a sensitive credential/secret variable
 * (either in `ALWAYS_STRIPPED_ENV_KEYS`, `provider-env-allowlist.json`, or
 * matching dynamic credential patterns `*_API_KEY`, `*_TOKEN`, `*_SECRET*`,
 * `*_CREDENTIAL*`). Compares case-insensitively on Windows.
 *
 * @param {string} key
 * @param {ReadonlySet<string>} [allowlist]
 * @param {string} [platform]
 * @returns {boolean}
 */
export function isCredentialEnvKey(key, allowlist = loadEnvAllowlist(), platform = process.platform) {
  const win = isWindows(platform);
  const norm = win ? key.toUpperCase() : key;
  for (const stripped of ALWAYS_STRIPPED_ENV_KEYS) {
    if ((win ? stripped.toUpperCase() : stripped) === norm) return true;
  }
  if (win) {
    for (const entry of allowlist) {
      if (entry.toUpperCase() === norm) return true;
    }
  } else if (allowlist.has(key)) {
    return true;
  }
  return DYNAMIC_CREDENTIAL_RE.test(key);
}

/**
 * Build an isolated environment object for invoking a provider process:
 * - Merges `extraEnv` onto `baseEnv` BEFORE isolation so foreign keys in `extraEnv`
 *   cannot bypass credential filtering
 * - Loads `config/provider-env-allowlist.json` and strips foreign credentials plus
 *   dynamic credential names (`*_API_KEY`, `*_TOKEN`, `*_SECRET*`, `*_CREDENTIAL*`)
 * - Compares keys case-insensitively on Windows (`win32`)
 * - Always strips `OCTOPUS_EARNED_SKILLS_NONCE` and webhook tokens
 *
 * @param {NodeJS.ProcessEnv} [baseEnv]
 * @param {{
 *   provider?: string,
 *   allowedKeys?: Iterable<string>,
 *   extraEnv?: Record<string, string | undefined>,
 *   preserveXdg?: boolean,
 *   allowlistPath?: string,
 *   platform?: string,
 * }} [options]
 * @returns {NodeJS.ProcessEnv}
 */
export function buildIsolatedEnv(baseEnv = process.env, options = {}) {
  const platform = options.platform || process.platform;
  const win = isWindows(platform);
  const normKey = (/** @type {string} */ key) => (win ? key.toUpperCase() : key);

  const allowlist = loadEnvAllowlist(options.allowlistPath);
  const normalizedAllowlist = new Set();
  for (const key of allowlist) normalizedAllowlist.add(normKey(key));

  const preserveXdg = options.preserveXdg ?? true;
  const allowed = new Set();

  if (preserveXdg) {
    for (const key of SHARED_XDG_KEYS) allowed.add(normKey(key));
  }
  if (options.provider) {
    const providerKeys = PROVIDER_ALLOWED_ENV_KEYS[options.provider.toLowerCase()];
    if (providerKeys) {
      for (const key of providerKeys) allowed.add(normKey(key));
    }
  }
  if (options.allowedKeys) {
    for (const key of options.allowedKeys) allowed.add(normKey(key));
  }

  const alwaysStripped = new Set(ALWAYS_STRIPPED_ENV_KEYS.map(normKey));

  /** @type {NodeJS.ProcessEnv} */
  const merged = {};
  for (const [key, value] of Object.entries(baseEnv)) {
    if (value !== undefined) merged[key] = value;
  }
  if (options.extraEnv) {
    for (const [key, value] of Object.entries(options.extraEnv)) {
      if (win) {
        const target = key.toUpperCase();
        for (const existing of Object.keys(merged)) {
          if (existing.toUpperCase() === target) delete merged[existing];
        }
      }
      if (value === undefined) delete merged[key];
      else merged[key] = value;
    }
  }

  /** @type {NodeJS.ProcessEnv} */
  const isolated = {};
  for (const [key, value] of Object.entries(merged)) {
    if (value === undefined) continue;
    const nk = normKey(key);
    if (alwaysStripped.has(nk)) continue;
    const isRestricted = normalizedAllowlist.has(nk) || DYNAMIC_CREDENTIAL_RE.test(key);
    if (isRestricted && !allowed.has(nk)) continue;
    isolated[key] = value;
  }
  return isolated;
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

/**
 * Quote a single token for `cmd.exe /d /s /v:off /c "..."` after cmd.exe
 * metacharacters have already been rejected. Doubles any run of backslashes
 * immediately preceding `"` or the closing `"` so trailing backslashes
 * (e.g. `C:\Program Files\`) cannot escape the closing quote in CRT argv parsing.
 * Delayed `!VAR!` expansion is explicitly disabled via `/v:off`.
 * @param {string} value
 */
function quoteCmdArg(value) {
  if (value === '') return '""';
  if (!/[\s;,="]/.test(value)) return value;
  const escaped = value
    .replace(/(\\+)"/g, '$1$1\\"')
    .replace(/(\\+)$/g, '$1$1');
  return `"${escaped}"`;
}

/**
 * Resolve cross-platform spawn parameters without `shell: true`.
 * On Windows, resolves `.cmd`/`.bat` shims via `PATHEXT` and routes them safely
 * through ComSpec (`cmd.exe /d /s /v:off /c ...`) after rejecting cmd metacharacters
 * so npm shims execute reliably on Node 20.12.2+ with delayed expansion disabled.
 *
 * @param {string} command
 * @param {string[]} [args]
 * @param {{ env?: NodeJS.ProcessEnv, platform?: string, cwd?: string }} [options]
 * @returns {{ file: string, args: string[], windowsVerbatimArguments: boolean }}
 */
export function prepareSpawnSpec(command, args = [], options = {}) {
  const platform = options.platform || process.platform;
  const env = options.env || process.env;
  if (!isWindows(platform)) {
    return {file: command, args, windowsVerbatimArguments: false};
  }

  const resolved = resolveExecutable(command, {env, platform, cwd: options.cwd, includeWellKnown: true}) || command;
  if (!/\.(?:cmd|bat)$/i.test(resolved)) {
    return {file: resolved, args, windowsVerbatimArguments: false};
  }

  if (WINDOWS_SHELL_META_RE.test(resolved) || args.some(arg => typeof arg !== 'string' || WINDOWS_SHELL_META_RE.test(arg))) {
    throw Error('Unsafe characters in Windows batch command or arguments');
  }
  const comSpec = readEnvCaseInsensitive(env, 'ComSpec') || readEnvCaseInsensitive(process.env, 'ComSpec') || 'cmd.exe';
  const quotedResolved = `"${resolved.replace(/(\\+)$/g, '$1$1')}"`;
  const cmdLine = `"${[quotedResolved, ...args.map(quoteCmdArg)].join(' ')}"`;
  return {
    file: comSpec,
    args: ['/d', '/s', '/v:off', '/c', cmdLine],
    windowsVerbatimArguments: true,
  };
}

/**
 * Terminate a child process and all of its descendants cleanly across POSIX and Windows.
 * - POSIX: sends SIGTERM to `-pgid` (process group), then SIGKILL after `killGraceMs`.
 * - Windows: spawns `taskkill /PID <pid> /T /F` asynchronously with `.on('error')`
 *   and non-zero `close` checks, falling back to `fallbackKill` / `SIGKILL` on failure.
 *
 * @param {number} pid
 * @param {{
 *   platform?: string,
 *   killGraceMs?: number,
 *   killProcess?: (pid: number, signal?: NodeJS.Signals | number) => void,
 *   fallbackKill?: () => void,
 *   runTaskkill?: (args: string[]) => unknown,
 *   spawnTaskkill?: typeof spawn,
 *   onTaskkillDone?: (treeKilled: boolean) => void,
 * }} [options]
 */
export function terminateProcessTree(pid, options = {}) {
  if (!Number.isInteger(pid) || pid <= 0) return;
  const platform = options.platform || process.platform;
  const killGraceMs = options.killGraceMs ?? 500;
  const killFn = options.killProcess || ((p, sig) => process.kill(p, sig));
  let fallbackRan = false;
  const runFallback = () => {
    if (fallbackRan) return;
    fallbackRan = true;
    if (options.fallbackKill) {
      try { options.fallbackKill(); } catch {}
      return;
    }
    try { killFn(pid, 'SIGKILL'); } catch {}
  };

  if (isWindows(platform)) {
    let reported = false;
    /** @param {boolean} treeKilled */
    const taskkillDone = treeKilled => {
      if (reported) return;
      reported = true;
      if (!treeKilled) runFallback();
      options.onTaskkillDone?.(treeKilled);
    };
    const args = ['/PID', String(pid), '/T', '/F'];
    if (options.runTaskkill) {
      try {
        const res = options.runTaskkill(args);
        if (res === false || (typeof res === 'number' && res !== 0) ||
            (res && typeof res === 'object' && 'status' in res && /** @type {{ status?: number | null }} */ (res).status !== 0)) {
          taskkillDone(false);
        } else {
          taskkillDone(true);
        }
      } catch {
        taskkillDone(false);
      }
      return;
    }
    const spawner = options.spawnTaskkill || spawn;
    try {
      const killer = spawner('taskkill', args, {stdio: 'ignore', windowsHide: true, shell: false});
      killer.on('error', () => taskkillDone(false));
      killer.on('close', code => taskkillDone(code === 0));
      killer.unref?.();
    } catch {
      taskkillDone(false);
    }
    return;
  }

  /** @param {NodeJS.Signals} signal */
  const signalGroup = signal => {
    try {
      killFn(-pid, signal);
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error).code;
      if (code === 'ESRCH') return;
      try { killFn(pid, signal); } catch {}
    }
  };

  signalGroup('SIGTERM');
  if (killGraceMs <= 0) {
    signalGroup('SIGKILL');
    runFallback();
    return;
  }
  const timer = setTimeout(() => {
    signalGroup('SIGKILL');
    runFallback();
  }, killGraceMs);
  timer.unref?.();
}

/**
 * @typedef {{
 *   exitCode: number | null,
 *   signal: NodeJS.Signals | null,
 *   stdout: string,
 *   stderr: string,
 *   timedOut: boolean,
 *   timeoutReason: 'wall' | 'stall' | 'abort' | null,
 *   durationMs: number,
 *   pid: number | undefined,
 *   truncated: boolean,
 *   cleanupIncomplete: boolean,
 * }} ProcessResult
 */

/** @param {number | undefined} pgid */
function processGroupExists(pgid) {
  if (!pgid) return false;
  try {
    process.kill(-pgid, 0);
    return true;
  } catch (error) {
    return /** @type {NodeJS.ErrnoException} */ (error).code !== 'ESRCH';
  }
}

/**
 * `cleanupIncomplete` means that, after a timeout or abort, the process tree was not
 * confirmed gone by the cleanup deadline. A descendant may still be running, so a retry
 * could overlap it. A descendant that left the process group and closed the output pipes
 * cannot be seen.
 *
 * Execute a subprocess with zero-dep cross-platform stdin delivery, wall-clock
 * and stall timeouts, abort handling, bounded post-timeout cleanup, process-group/tree
 * termination, and credential isolation. Never uses `shell: true`.
 *
 * @param {string} command
 * @param {string[]} [args]
 * @param {{
 *   cwd?: string,
 *   env?: NodeJS.ProcessEnv,
 *   isolateEnv?: boolean,
 *   provider?: string,
 *   allowedEnvKeys?: Iterable<string>,
 *   extraEnv?: Record<string, string | undefined>,
 *   allowlistPath?: string,
 *   stdin?: string | Buffer,
 *   timeoutMs?: number,
 *   stallTimeoutMs?: number,
 *   killGraceMs?: number,
 *   cleanupDeadlineMs?: number,
 *   maxOutputBytes?: number,
 *   signal?: AbortSignal,
 *   platform?: string,
 *   runTaskkill?: (args: string[]) => unknown,
 *   spawnTaskkill?: typeof spawn,
 *   spawnSpec?: ReturnType<typeof prepareSpawnSpec>,
 * }} [options]
 * @returns {Promise<ProcessResult>}
 */
export function runProcess(command, args = [], options = {}) {
  const platform = options.platform || process.platform;
  const win = isWindows(platform);
  const isolateEnv = options.isolateEnv ?? true;
  const baseEnv = options.env || process.env;
  const env = isolateEnv
    ? buildIsolatedEnv(baseEnv, {
        provider: options.provider,
        allowedKeys: options.allowedEnvKeys,
        extraEnv: options.extraEnv,
        allowlistPath: options.allowlistPath,
        platform,
      })
    : {...baseEnv, ...(options.extraEnv || {})};

  const maxOutputBytes = options.maxOutputBytes ?? 10 * 1024 * 1024;
  const killGraceMs = options.killGraceMs ?? 500;
  const cleanupDeadlineMs = options.cleanupDeadlineMs ?? Math.max(killGraceMs * 2, killGraceMs + 250);
  const startedAt = Date.now();

  return new Promise((resolve, reject) => {
    if (options.signal?.aborted) {
      resolve({
        exitCode: null,
        signal: null,
        stdout: '',
        stderr: '',
        timedOut: true,
        timeoutReason: 'abort',
        durationMs: Date.now() - startedAt,
        pid: undefined,
        truncated: false,
        cleanupIncomplete: false,
      });
      return;
    }

    let spec;
    try {
      const lookupEnv = win ? {...env, ...savedDriveDirectories(baseEnv)} : env;
      for (const [key, value] of Object.entries(options.extraEnv || {})) {
        // An empty override clears the saved directory.
        if (win && /^=[a-z]:$/i.test(key)) lookupEnv[key.toUpperCase()] = value || '';
      }
      spec = options.spawnSpec || prepareSpawnSpec(command, args, {env: lookupEnv, platform, cwd: options.cwd});
    } catch (error) {
      reject(error);
      return;
    }

    const child = spawn(spec.file, spec.args, {
      cwd: options.cwd,
      env,
      detached: !win,
      stdio: ['pipe', 'pipe', 'pipe'],
      windowsHide: true,
      windowsVerbatimArguments: spec.windowsVerbatimArguments || undefined,
      shell: false,
    });

    /** @type {Buffer[]} */
    const stdoutChunks = [];
    /** @type {Buffer[]} */
    const stderrChunks = [];
    let stdoutBytes = 0;
    let stderrBytes = 0;
    let truncated = false;
    let settled = false;
    let timedOut = false;
    let childExited = false;
    let cleanupIncomplete = false;
    /** Windows only: null until taskkill reports whether it ended the tree. @type {boolean | null} */
    let treeKilled = null;
    /** @type {(() => void) | null} */
    let finishClosed = null;
    /** @type {'wall' | 'stall' | 'abort' | null} */
    let timeoutReason = null;
    /** @type {number | null} */
    let observedExitCode = null;
    /** @type {NodeJS.Signals | null} */
    let observedSignal = null;

    /** @type {ReturnType<typeof setTimeout> | null} */
    let wallTimer = null;
    /** @type {ReturnType<typeof setTimeout> | null} */
    let stallTimer = null;
    /** @type {ReturnType<typeof setTimeout> | null} */
    let cleanupTimer = null;
    /** @type {ReturnType<typeof setTimeout> | null} */
    let groupPollTimer = null;

    const clearTimers = () => {
      if (groupPollTimer) { clearTimeout(groupPollTimer); groupPollTimer = null; }
      if (wallTimer) { clearTimeout(wallTimer); wallTimer = null; }
      if (stallTimer) { clearTimeout(stallTimer); stallTimer = null; }
      if (cleanupTimer) { clearTimeout(cleanupTimer); cleanupTimer = null; }
      if (options.signal) {
        options.signal.removeEventListener('abort', onAbort);
      }
    };

    /** @param {number | null} exitCode @param {NodeJS.Signals | null} signal */
    const settleResult = (exitCode, signal) => {
      if (settled) return;
      settled = true;
      clearTimers();
      resolve({
        exitCode,
        signal,
        stdout: Buffer.concat(stdoutChunks).toString('utf8'),
        stderr: Buffer.concat(stderrChunks).toString('utf8'),
        timedOut,
        timeoutReason,
        durationMs: Date.now() - startedAt,
        pid: child.pid,
        truncated,
        cleanupIncomplete,
      });
    };

    const forceFallbackKill = () => {
      if (!childExited) {
        try { child.kill('SIGKILL'); } catch {}
      }
      if (!win && child.pid) {
        try { process.kill(-child.pid, 'SIGKILL'); } catch {}
      }
    };

    /** @param {'wall' | 'stall' | 'abort'} reason */
    const triggerTimeout = reason => {
      if (settled || timedOut) return;
      timedOut = true;
      timeoutReason = reason;
      if (wallTimer) { clearTimeout(wallTimer); wallTimer = null; }
      if (stallTimer) { clearTimeout(stallTimer); stallTimer = null; }
      // On Windows a descendant can hold the pipes after the parent exits.
      // Do not send taskkill a PID Windows may have already reassigned.
      if (child.pid && (!win || !childExited)) {
        terminateProcessTree(child.pid, {
          platform,
          killGraceMs,
          fallbackKill: forceFallbackKill,
          runTaskkill: options.runTaskkill,
          spawnTaskkill: options.spawnTaskkill,
          onTaskkillDone: killed => {
            treeKilled = killed;
            finishClosed?.();
          },
        });
      } else {
        treeKilled = false;
        forceFallbackKill();
      }
      // Bounded final cleanup deadline: guarantee runProcess never hangs if
      // taskkill fails or a descendant keeps stdout/stderr pipes open.
      // Keep this timer referenced: it can be the last thing that settles the result.
      cleanupTimer = setTimeout(() => {
        if (settled) return;
        cleanupIncomplete = true;
        forceFallbackKill();
        try { child.stdin?.destroy(); } catch {}
        try { child.stdout?.destroy(); } catch {}
        try { child.stderr?.destroy(); } catch {}
        settleResult(observedExitCode, observedSignal);
      }, cleanupDeadlineMs);
    };

    function onAbort() {
      triggerTimeout('abort');
    }

    const resetStallTimer = () => {
      if (!options.stallTimeoutMs || options.stallTimeoutMs <= 0) return;
      if (stallTimer) clearTimeout(stallTimer);
      stallTimer = setTimeout(() => triggerTimeout('stall'), options.stallTimeoutMs);
      stallTimer.unref?.();
    };

    if (options.timeoutMs && options.timeoutMs > 0) {
      wallTimer = setTimeout(() => triggerTimeout('wall'), options.timeoutMs);
      wallTimer.unref?.();
    }
    resetStallTimer();

    if (options.signal) {
      if (options.signal.aborted) {
        triggerTimeout('abort');
      } else {
        options.signal.addEventListener('abort', onAbort, {once: true});
      }
    }

    child.stdout?.on('data', (/** @type {Buffer} */ chunk) => {
      resetStallTimer();
      const remaining = maxOutputBytes - stdoutBytes;
      if (chunk.length > remaining) truncated = true;
      if (remaining > 0) {
        stdoutChunks.push(chunk.length > remaining ? chunk.subarray(0, remaining) : chunk);
        stdoutBytes += Math.min(chunk.length, remaining);
      }
    });

    child.stderr?.on('data', (/** @type {Buffer} */ chunk) => {
      resetStallTimer();
      const remaining = maxOutputBytes - stderrBytes;
      if (chunk.length > remaining) truncated = true;
      if (remaining > 0) {
        stderrChunks.push(chunk.length > remaining ? chunk.subarray(0, remaining) : chunk);
        stderrBytes += Math.min(chunk.length, remaining);
      }
    });

    child.stdin?.on('error', () => {
      // Child closed stdin early (EPIPE); handle exit normally.
    });
    if (options.stdin !== undefined) {
      child.stdin?.end(options.stdin);
    } else {
      child.stdin?.end();
    }

    child.once('exit', (exitCode, signal) => {
      childExited = true;
      observedExitCode = exitCode;
      observedSignal = signal;
    });

    child.once('error', error => {
      if (settled) return;
      settled = true;
      clearTimers();
      reject(error);
    });

    child.once('close', (exitCode, signal) => {
      // Closed pipes do not prove that the tree is gone: a descendant may have its own stdio.
      // After a timeout, wait for the tree too. cleanupTimer bounds the wait.
      finishClosed = () => {
        if (settled) return;
        if (timedOut && win) {
          if (treeKilled === null) return;
          cleanupIncomplete = !treeKilled;
        } else if (timedOut && processGroupExists(child.pid)) {
          groupPollTimer = setTimeout(() => finishClosed?.(), 10);
          return;
        }
        settleResult(exitCode, signal);
      };
      finishClosed();
    });
  });
}
