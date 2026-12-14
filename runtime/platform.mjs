// @ts-check
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

/** @param {string} [platform] */
export function isWindows(platform = process.platform) {
  return platform === 'win32';
}

/** @param {string} platform */
function paths(platform) {
  return isWindows(platform) ? path.win32 : path.posix;
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function homeDir(env = process.env, platform = process.platform) {
  return (isWindows(platform) && env.USERPROFILE) || env.HOME || os.homedir();
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function stateRoot(env = process.env, platform = process.platform) {
  const home = homeDir(env, platform);
  const base = (isWindows(platform) && env.LOCALAPPDATA) || env.XDG_DATA_HOME;
  return base ? paths(platform).join(base, 'claude-octopus') : paths(platform).join(home, '.claude-octopus');
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function codexHome(env = process.env, platform = process.platform) {
  return env.CODEX_HOME || paths(platform).join(homeDir(env, platform), '.codex');
}

/**
 * @typedef {{ symlinkSync: typeof fs.symlinkSync }} LinkIo
 */

/** @param {string} target @param {string} link @param {string} [platform] @param {LinkIo} [io] */
export function linkDirectory(target, link, platform = process.platform, io = fs) {
  io.symlinkSync(target, link, isWindows(platform) ? 'junction' : 'dir');
}
