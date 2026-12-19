// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {childPath, homeDir, isWindows} from './platform.mjs';

export const installedRoot = fileURLToPath(new URL('../', import.meta.url)).replace(/[/\\]$/, '');

/** @param {string} candidate */
export function canonicalRealpath(candidate) {
  if (!candidate) return '';
  // Let the filesystem follow symlinks before resolving later ".." components.
  try { return fs.realpathSync.native(candidate); } catch { return ''; }
}

/** @param {string} root @param {string} ref @param {string} kind */
export function contained(root, ref, kind) {
  if (!ref || /[\x00-\x1f\x7f]/.test(ref) || /[:\\]/.test(ref) || path.isAbsolute(ref) || ref.split('/').includes('..')) return false;
  // Some realpath implementations strip directory syntax from a regular file.
  if (kind !== 'directory' && (ref.endsWith('/') || path.posix.basename(ref) === '.')) return false;
  const prefix = root.endsWith(path.sep) ? root : root + path.sep;
  const requested = prefix + ref;
  let target = requested;
  try {
    // Resolve the declared path before dirname/basename can normalize its tail.
    const resolved = fs.realpathSync.native(requested);
    for (let hops = 0; ; hops++) {
      target = path.join(fs.realpathSync.native(path.dirname(target)), path.basename(target));
      if (!(kind === 'directory' && target === root) && !target.startsWith(prefix)) return false;
      if (!fs.lstatSync(target).isSymbolicLink()) break;
      if (hops >= 40) return false;
      const link = fs.readlinkSync(target);
      // Preserve ".." until the filesystem has followed any parent symlinks.
      target = path.isAbsolute(link) ? link : path.dirname(target) + path.sep + link;
    }
    if (!(kind === 'directory' && resolved === root) && !resolved.startsWith(prefix)) return false;
    const s = fs.statSync(requested);
    if (kind === 'directory') return s.isDirectory();
    fs.accessSync(resolved, fs.constants.R_OK | (kind === 'executable' ? fs.constants.X_OK : 0));
    return s.isFile();
  } catch { return false; }
}

const windowsRuntimeFiles = [
  'cli.mjs',
  'config.mjs',
  'doctor.mjs',
  'host-runtime.mjs',
  'install-state.mjs',
  'json-store.mjs',
  'platform.mjs',
  'plugin-root.mjs',
  'process-runner.mjs',
  'provider-detect.mjs',
  'hooks/guard.mjs',
];

/** @param {string} root */
export function invalidWindowsRuntimeFile(root) {
  const missing = windowsRuntimeFiles.map(file => 'runtime/' + file).find(file => {
    if (!contained(root,file,'file')) return true;
    // Node resolves symlinks before loading relative imports or computing import.meta.url.
    const declared = path.join(root,file), real = canonicalRealpath(declared);
    return isWindows() ? real.toLowerCase() !== declared.toLowerCase() : real !== declared;
  });
  if (missing) return missing;

  // Follow a dangling optional link as a missing module, just as the loader does.
  const band = 'scripts/band-state.mjs';
  try {
    if (!fs.statSync(path.join(root,band), {throwIfNoEntry:false}) || contained(root,band,'file')) return;
  } catch {}
  return band;
}

/** @param {string} root @param {string} [platform] */
export function isValidPluginRoot(root, platform = process.platform) {
  if (!root) return false;
  if (isWindows(platform)) {
    const resolved = canonicalRealpath(root);
    return Boolean(resolved) && !invalidWindowsRuntimeFile(resolved);
  }
  const entry = childPath(root, 'scripts/orchestrate.sh');
  try {
    fs.accessSync(entry, fs.constants.X_OK);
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
