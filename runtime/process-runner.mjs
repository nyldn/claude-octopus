// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {spawn, spawnSync} from 'node:child_process';
import {installedRoot} from './host-runtime.mjs';
import {isWindows} from './platform.mjs';

const DEFAULT_ALLOWLIST_PATH = path.join(installedRoot, 'config', 'provider-env-allowlist.json');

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
 * Build an isolated environment object for invoking a provider process:
 * - Loads `config/provider-env-allowlist.json`
 * - Strips every foreign provider credential key not allowed for `provider`
 * - Always strips `OCTOPUS_EARNED_SKILLS_NONCE` (and webhook tokens)
 * - Merges `extraEnv` after isolation (still stripping `ALWAYS_STRIPPED_ENV_KEYS`)
 *
 * @param {NodeJS.ProcessEnv} [baseEnv]
 * @param {{
 *   provider?: string,
 *   allowedKeys?: Iterable<string>,
 *   extraEnv?: Record<string, string | undefined>,
 *   preserveXdg?: boolean,
 *   allowlistPath?: string,
 * }} [options]
 * @returns {NodeJS.ProcessEnv}
 */
export function buildIsolatedEnv(baseEnv = process.env, options = {}) {
  const allowlist = loadEnvAllowlist(options.allowlistPath);
  const preserveXdg = options.preserveXdg ?? true;
  const allowed = new Set();

  if (preserveXdg) {
    for (const key of SHARED_XDG_KEYS) allowed.add(key);
  }
  if (options.provider) {
    const providerKeys = PROVIDER_ALLOWED_ENV_KEYS[options.provider.toLowerCase()];
    if (providerKeys) {
      for (const key of providerKeys) allowed.add(key);
    }
  }
  if (options.allowedKeys) {
    for (const key of options.allowedKeys) allowed.add(key);
  }

  const alwaysStripped = new Set(ALWAYS_STRIPPED_ENV_KEYS);
  /** @type {NodeJS.ProcessEnv} */
  const isolated = {};
  for (const [key, value] of Object.entries(baseEnv)) {
    if (value === undefined) continue;
    if (alwaysStripped.has(key)) continue;
    if (allowlist.has(key) && !allowed.has(key)) continue;
    isolated[key] = value;
  }

  if (options.extraEnv) {
    for (const [key, value] of Object.entries(options.extraEnv)) {
      if (alwaysStripped.has(key)) continue;
      if (value === undefined) delete isolated[key];
      else isolated[key] = value;
    }
  }
  return isolated;
}

/**
 * Terminate a child process and all of its descendants cleanly across POSIX and Windows.
 * - POSIX: sends SIGTERM to `-pgid` (process group), then SIGKILL after `killGraceMs`.
 * - Windows: invokes `taskkill /PID <pid> /T /F` (tree kill).
 *
 * @param {number} pid
 * @param {{
 *   platform?: string,
 *   killGraceMs?: number,
 *   killProcess?: (pid: number, signal?: NodeJS.Signals | number) => void,
 *   runTaskkill?: (args: string[]) => void,
 * }} [options]
 */
export function terminateProcessTree(pid, options = {}) {
  if (!Number.isInteger(pid) || pid <= 0) return;
  const platform = options.platform || process.platform;
  const killGraceMs = options.killGraceMs ?? 500;
  const killFn = options.killProcess || ((p, sig) => process.kill(p, sig));

  if (isWindows(platform)) {
    const args = ['/PID', String(pid), '/T', '/F'];
    if (options.runTaskkill) {
      options.runTaskkill(args);
    } else {
      try {
        spawnSync('taskkill', args, {stdio: 'ignore', windowsHide: true, shell: false});
      } catch {}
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
    return;
  }
  const timer = setTimeout(() => signalGroup('SIGKILL'), killGraceMs);
  timer.unref?.();
}

/**
 * @typedef {{
 *   exitCode: number | null,
 *   signal: NodeJS.Signals | null,
 *   stdout: string,
 *   stderr: string,
 *   timedOut: boolean,
 *   timeoutReason: 'wall' | 'stall' | null,
 *   durationMs: number,
 *   pid: number | undefined,
 *   truncated: boolean,
 * }} ProcessResult
 */

/**
 * Execute a subprocess with zero-dep cross-platform stdin delivery, wall-clock
 * and stall timeouts, process-group/tree termination, and credential isolation.
 * Never uses `shell: true`.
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
 *   maxOutputBytes?: number,
 *   platform?: string,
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
      })
    : {...baseEnv, ...(options.extraEnv || {})};

  const maxOutputBytes = options.maxOutputBytes ?? 10 * 1024 * 1024;
  const killGraceMs = options.killGraceMs ?? 500;
  const startedAt = Date.now();

  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      cwd: options.cwd,
      env,
      detached: !win,
      stdio: ['pipe', 'pipe', 'pipe'],
      windowsHide: true,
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
    /** @type {'wall' | 'stall' | null} */
    let timeoutReason = null;

    /** @type {ReturnType<typeof setTimeout> | null} */
    let wallTimer = null;
    /** @type {ReturnType<typeof setTimeout> | null} */
    let stallTimer = null;

    const clearTimers = () => {
      if (wallTimer) { clearTimeout(wallTimer); wallTimer = null; }
      if (stallTimer) { clearTimeout(stallTimer); stallTimer = null; }
    };

    /** @param {'wall' | 'stall'} reason */
    const triggerTimeout = reason => {
      if (settled || timedOut) return;
      timedOut = true;
      timeoutReason = reason;
      clearTimers();
      if (child.pid) {
        terminateProcessTree(child.pid, {platform, killGraceMs});
      }
    };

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

    child.stdout?.on('data', (/** @type {Buffer} */ chunk) => {
      resetStallTimer();
      if (stdoutBytes < maxOutputBytes) {
        const remaining = maxOutputBytes - stdoutBytes;
        stdoutChunks.push(chunk.length > remaining ? chunk.subarray(0, remaining) : chunk);
        stdoutBytes += Math.min(chunk.length, remaining);
      } else {
        truncated = true;
      }
    });

    child.stderr?.on('data', (/** @type {Buffer} */ chunk) => {
      resetStallTimer();
      if (stderrBytes < maxOutputBytes) {
        const remaining = maxOutputBytes - stderrBytes;
        stderrChunks.push(chunk.length > remaining ? chunk.subarray(0, remaining) : chunk);
        stderrBytes += Math.min(chunk.length, remaining);
      } else {
        truncated = true;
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

    child.once('error', error => {
      if (settled) return;
      settled = true;
      clearTimers();
      reject(error);
    });

    child.once('close', (exitCode, signal) => {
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
      });
    });
  });
}
