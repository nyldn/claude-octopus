// @ts-check
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

/** @param {string} [platform] */
export function isWindows(platform = process.platform) {
  return platform === 'win32';
}

// path.join would collapse symlink/.. before POSIX has followed the link.
/** @param {string} base @param {string} child @param {string} [platform] */
export function childPath(base, child, platform = process.platform) {
  if (isWindows(platform)) return path.win32.join(base, child);
  return base.replace(/\/+$/, '') + '/' + child;
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function homeDir(env = process.env, platform = process.platform) {
  return (isWindows(platform) && (env.OCTOPUS_BASH_HOME || env.USERPROFILE)) || env.HOME || os.homedir();
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function stateRoot(env = process.env, platform = process.platform) {
  const home = homeDir(env, platform);
  const base = (isWindows(platform) && env.LOCALAPPDATA) || env.XDG_DATA_HOME;
  return base ? childPath(base, 'claude-octopus', platform) : childPath(home, '.claude-octopus', platform);
}

/**
 * Return the POSIX workflow workspace base matching Bash `home_base="${HOME:-$PWD}"`
 * in `scripts/state-manager.sh`. Honors logical `env.PWD` when it resolves to
 * the same directory as `process.cwd()` (matching Bash startup semantics), and
 * otherwise falls back to `cwd` / `process.cwd()`.
 *
 * @param {NodeJS.ProcessEnv} env
 * @param {string} [cwd]
 * @returns {string}
 */
function posixWorkspaceBase(env, cwd) {
  if (env.HOME) return env.HOME;
  if (cwd) return cwd;
  const actualCwd = process.cwd();
  const logicalPwd = env.PWD;
  if (logicalPwd && logicalPwd.startsWith('/')) {
    try {
      const a = fs.statSync(logicalPwd, {bigint: true});
      const b = fs.statSync(actualCwd, {bigint: true});
      if (a.dev === b.dev && a.ino === b.ino) return logicalPwd;
    } catch {}
  }
  return actualCwd;
}

/**
 * Unified Octopus state/workspace directory shared across config, state-path,
 * and doctor on both POSIX and Windows.
 * Precedence: CLAUDE_PLUGIN_DATA > CLAUDE_OCTOPUS_WORKSPACE > <base>/.claude-octopus
 * (Never diverges to LOCALAPPDATA; on POSIX matches `scripts/state-manager.sh`
 * `home_base="${HOME:-$PWD}"` when `HOME` is unset, while keeping `homeDir()`
 * unchanged for callers that need the OS account home.)
 *
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @param {string} [cwd]
 * @returns {string}
 */
export function resolveStateDir(env = process.env, platform = process.platform, cwd) {
  const win = isWindows(platform);
  const override = env.CLAUDE_PLUGIN_DATA || env.CLAUDE_OCTOPUS_WORKSPACE;
  const resolveBase = () => (win ? homeDir(env, platform) : posixWorkspaceBase(env, cwd));
  if (override) {
    if (override === '~') return resolveBase();
    if (override.startsWith('~/') || (win && override.startsWith('~\\'))) {
      return childPath(resolveBase(), override.slice(2), platform);
    }
    if (!win && override.startsWith('~')) {
      return resolveBase() + override.slice(1);
    }
    return override;
  }
  return childPath(resolveBase(), '.claude-octopus', platform);
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function codexHome(env = process.env, platform = process.platform) {
  return env.CODEX_HOME || childPath(homeDir(env, platform), '.codex', platform);
}

/**
 * @typedef {{ symlinkSync: typeof fs.symlinkSync }} LinkIo
 */

/** @param {string} target @param {string} link @param {string} [platform] @param {LinkIo} [io] */
export function linkDirectory(target, link, platform = process.platform, io = fs) {
  io.symlinkSync(target, link, isWindows(platform) ? 'junction' : 'dir');
}
