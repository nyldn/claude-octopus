// @ts-check
import fs from 'node:fs';
import {fileURLToPath} from 'node:url';
import {childPath, homeDir, isWindows} from './platform.mjs';

export const installedRoot = fileURLToPath(new URL('../', import.meta.url)).replace(/[/\\]$/, '');

/** @param {string} candidate */
export function canonicalRealpath(candidate) {
  if (!candidate) return '';
  // Let the filesystem follow symlinks before resolving later ".." components.
  try { return fs.realpathSync.native(candidate); } catch { return ''; }
}

/** @param {string} root @param {string} [platform] */
export function isValidPluginRoot(root, platform = process.platform) {
  if (!root) return false;
  const windows = isWindows(platform);
  const entry = childPath(root, windows ? 'runtime/cli.mjs' : 'scripts/orchestrate.sh');
  try {
    fs.accessSync(entry, windows ? fs.constants.R_OK : fs.constants.X_OK);
    return fs.statSync(entry).isFile();
  } catch { return false; }
}

/** @param {string} [hint] @param {NodeJS.ProcessEnv} [env] */
export function resolvePluginRoot(hint = '', env = process.env) {
  for (const root of [env.OCTOPUS_PLUGIN_ROOT, hint, env.CLAUDE_PLUGIN_ROOT, installedRoot, childPath(homeDir(env), '.claude-octopus/plugin')]) {
    const resolved = canonicalRealpath(root || '');
    if (isValidPluginRoot(resolved)) return resolved;
  }
  return '';
}

/** @param {string} value */
function hostPath(value) {
  return isWindows() ? value.replaceAll('\\', '/') : value;
}

/** @param {string} [root] @param {NodeJS.ProcessEnv} [env] */
export function detectHostRuntime(root = '', env = process.env) {
  if (env.DROID_PLUGIN_ROOT) return 'factory';
  if (env.CODEX_THREAD_ID || env.CODEX_SESSION_ID || env.CODEX_SANDBOX || env.CODEX_PLUGIN_ROOT) return 'codex';
  const plugin = hostPath(env.CLAUDE_PLUGIN_ROOT || '');
  const home = hostPath(env.CODEX_HOME || '').replace(/\/$/, '');
  if (plugin.includes('/.codex/plugins/cache/') || (home && plugin.startsWith(home + '/plugins/cache/'))) return 'codex';
  if (plugin || env.CLAUDECODE || env.CLAUDE_CODE_ENTRYPOINT || env.CLAUDE_CODE_SESSION_ID) return 'claude';
  root = hostPath(root);
  if (root.includes('/.codex/')) return 'codex';
  if (root.includes('/.claude/')) return 'claude';
  return env.CODEX_HOME ? 'codex' : 'standalone';
}
