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
export function configDir(env = process.env, platform = process.platform) {
  const base = (isWindows(platform) && env.APPDATA) || env.XDG_CONFIG_HOME;
  return base ? paths(platform).join(base, 'claude-octopus') : paths(platform).join(homeDir(env, platform), '.claude-octopus');
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function claudeConfigDir(env = process.env, platform = process.platform) {
  return env.CLAUDE_CONFIG_DIR || paths(platform).join(homeDir(env, platform), '.claude');
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function codexHome(env = process.env, platform = process.platform) {
  return env.CODEX_HOME || paths(platform).join(homeDir(env, platform), '.codex');
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function tempDir(env = process.env, platform = process.platform) {
  if (isWindows(platform)) return env.TEMP || env.TMP || path.win32.join(env.LOCALAPPDATA || homeDir(env, platform), 'Temp');
  return env.TMPDIR || env.TMP || env.TEMP || '/tmp';
}

/** @param {string} value @param {string} [platform] */
export function normalizePath(value, platform = process.platform) {
  return paths(platform).normalize(value);
}

/** @param {string} [version] */
export function nodeMajorVersion(version = process.versions.node) {
  return Number(/^v?(\d+)\./.exec(version)?.[1]);
}

/** @param {string} target @param {string} link @param {string} [platform] @param {Pick<typeof fs, 'symlinkSync'>} [io] */
export function linkDirectory(target, link, platform = process.platform, io = fs) {
  io.symlinkSync(target, link, isWindows(platform) ? 'junction' : 'dir');
}
