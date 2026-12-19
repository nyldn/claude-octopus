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
 * Unified Octopus state/workspace directory shared across config, state-path,
 * and doctor on both POSIX and Windows.
 * Precedence: CLAUDE_PLUGIN_DATA > CLAUDE_OCTOPUS_WORKSPACE > <homeDir>/.claude-octopus
 * (Never diverges to LOCALAPPDATA; expands leading `~` via `homeDir`.)
 *
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {string}
 */
export function resolveStateDir(env = process.env, platform = process.platform) {
  const home = homeDir(env, platform);
  const override = env.CLAUDE_PLUGIN_DATA || env.CLAUDE_OCTOPUS_WORKSPACE;
  if (override) {
    if (override === '~') return home;
    if (override.startsWith('~/') || (isWindows(platform) && override.startsWith('~\\'))) {
      return childPath(home, override.slice(2), platform);
    }
    if (!isWindows(platform) && override.startsWith('~')) {
      return home + override.slice(1);
    }
    return override;
  }
  return childPath(home, '.claude-octopus', platform);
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
