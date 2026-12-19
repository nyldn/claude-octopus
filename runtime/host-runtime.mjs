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
  'setup.mjs',
  'install.mjs',
  'lib/map.mjs',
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

export const WINDOWS_ROUTED_COMMAND_FILES = Object.freeze([
  'scripts/adapt.mjs',
  'scripts/generate-compatibility-table.mjs',
  'config/adapters.json',
  'portable/OCTOPUS.md',
  'scripts/band-state.mjs',
  'scripts/statusline-migrate.mjs',
]);

const installedRootReal = canonicalRealpath(installedRoot);

async function loadAdapterValidator() {
  if (!installedRootReal || !contained(installedRootReal, 'scripts/generate-compatibility-table.mjs', 'file')) {
    return {validator: null, error: null};
  }
  try {
    return {validator: await import('../scripts/generate-compatibility-table.mjs'), error: null};
  } catch (error) {
    return {validator: null, error};
  }
}

const {validator: adapterValidator, error: adapterValidatorLoadError} = await loadAdapterValidator();
const MAX_PORTABLE_INSTRUCTIONS_LINES = adapterValidator?.MAX_PORTABLE_INSTRUCTIONS_LINES ?? 60;

/**
 * Validate the adapter registry prerequisites required by `scripts/adapt.mjs`
 * (`adapt --list` runs `loadAdapterRegistry` and `validateAdapterRegistry`
 * before listing hosts): exact JSON decoding, `config/adapters.json` schema
 * and `tiers`, `portable_instructions` file & line budget, absence/accessibility
 * of forbidden auto-discovered root hook manifests, and containment of every
 * implemented adapter's `manifest_paths`, `context_file`, and `skills_dir`.
 *
 * @param {string} resolvedRoot
 * @returns {string[]}
 */
function missingAdaptRegistryAssets(resolvedRoot) {
  /** @type {string[]} */
  const missing = [];
  /** @param {string} rel */
  const addMissing = rel => {
    if (!missing.includes(rel)) missing.push(rel);
  };
  if (adapterValidatorLoadError) {
    addMissing('installed:scripts/generate-compatibility-table.mjs');
  }

  const registryRel = 'config/adapters.json';
  if (!contained(resolvedRoot, registryRel, 'file')) return missing;
  /** @type {any} */
  let registry;
  try {
    registry = adapterValidator
      ? adapterValidator.loadAdapterRegistry(resolvedRoot)
      : JSON.parse(fs.readFileSync(path.join(resolvedRoot, registryRel), 'utf8'));
  } catch {
    addMissing(registryRel);
    return missing;
  }
  if (!registry || typeof registry !== 'object' || Array.isArray(registry)) {
    addMissing(registryRel);
    return missing;
  }

  try {
    const hooksDirStat = fs.lstatSync(path.join(resolvedRoot, 'hooks'), {throwIfNoEntry: false});
    if (hooksDirStat && !hooksDirStat.isDirectory() && !contained(resolvedRoot, 'hooks', 'directory')) {
      addMissing('hooks/hooks.json');
    }
  } catch {
    addMissing('hooks/hooks.json');
  }

  for (const hookRel of ['hooks/hooks.json', 'hooks.json']) {
    try {
      if (fs.lstatSync(path.join(resolvedRoot, ...hookRel.split('/')), {throwIfNoEntry: false})) {
        addMissing(hookRel);
      }
    } catch {
      addMissing(hookRel);
    }
  }

  if (typeof registry.portable_instructions !== 'string' || !registry.portable_instructions) {
    addMissing('portable/OCTOPUS.md');
  } else if (!contained(resolvedRoot, registry.portable_instructions, 'file')) {
    addMissing(registry.portable_instructions);
  } else {
    try {
      const raw = fs.readFileSync(path.join(resolvedRoot, registry.portable_instructions), 'utf8').replace(/\r\n/g, '\n');
      const lines = raw.endsWith('\n') ? raw.slice(0, -1).split('\n') : raw.split('\n');
      if (lines.length > MAX_PORTABLE_INSTRUCTIONS_LINES) addMissing(registry.portable_instructions);
    } catch {
      addMissing(registry.portable_instructions);
    }
  }

  if (Array.isArray(registry.adapters)) {
    for (const adapter of registry.adapters) {
      if (!adapter || typeof adapter !== 'object' || adapter.implemented !== true) continue;
      if (Array.isArray(adapter.manifest_paths)) {
        for (const rel of adapter.manifest_paths) {
          if (typeof rel !== 'string' || !rel || !contained(resolvedRoot, rel, 'file')) {
            addMissing(typeof rel === 'string' && rel ? rel : registryRel);
            continue;
          }
          if (rel.endsWith('.json')) {
            try {
              const parsed = JSON.parse(fs.readFileSync(path.join(resolvedRoot, rel), 'utf8'));
              if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) addMissing(rel);
            } catch {
              addMissing(rel);
            }
          }
        }
      }
      if (typeof adapter.context_file === 'string' && adapter.context_file) {
        if (!contained(resolvedRoot, adapter.context_file, 'file')) {
          addMissing(adapter.context_file);
        }
      }
      if (typeof adapter.skills_dir === 'string' && adapter.skills_dir) {
        if (!contained(resolvedRoot, adapter.skills_dir, 'directory')) {
          addMissing(adapter.skills_dir);
        }
      }
    }
  }

  if (adapterValidator) {
    try {
      adapterValidator.validateAdapterRegistry(resolvedRoot, registry);
    } catch (error) {
      if (missing.length === 0) {
        const rawMessage = error instanceof Error ? error.message : String(error);
        const detail = rawMessage.split('\n').slice(1).map(line => line.replace(/^- /, '').trim()).find(Boolean) || rawMessage;
        addMissing(`${registryRel} (${detail})`);
      }
    }
  } else if (
    registry.schema_version !== 1 ||
    typeof registry.portable_skills_dir !== 'string' || !registry.portable_skills_dir ||
    !registry.tiers || typeof registry.tiers !== 'object' || Array.isArray(registry.tiers) ||
    !['1', '2', '3'].every(k => typeof registry.tiers[k] === 'string' && registry.tiers[k].trim()) ||
    !Array.isArray(registry.adapters) || registry.adapters.length === 0
  ) {
    addMissing(registryRel);
  }

  return missing;
}

/**
 * Return any missing or uncontained Node-routed Windows command entrypoints
 * and their required dependencies (`scripts/adapt.mjs`,
 * `scripts/generate-compatibility-table.mjs`, `config/adapters.json`,
 * `portable/OCTOPUS.md`, implemented adapter manifests/assets,
 * `scripts/band-state.mjs`, `scripts/statusline-migrate.mjs`).
 * @param {string} root
 * @returns {string[]}
 */
export function missingWindowsCommandFiles(root) {
  const resolved = canonicalRealpath(root);
  if (!resolved) return [...WINDOWS_ROUTED_COMMAND_FILES];
  const missing = WINDOWS_ROUTED_COMMAND_FILES.filter(file => !contained(resolved, file, 'file'));
  for (const asset of missingAdaptRegistryAssets(resolved)) {
    if (!missing.includes(asset)) missing.push(asset);
  }
  return missing;
}

/**
 * Inspect host runtime detection and Windows Node-routed capability readiness
 * (core `runtime/*` modules, `bin/octopus.cmd`, `runtime/hooks/guard.mjs`, and
 * Node-routed command entrypoints `scripts/adapt.mjs`, `scripts/band-state.mjs`,
 * `scripts/statusline-migrate.mjs`).
 *
 * @param {string} [root]
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 */
export function getHostRuntimeDiagnostic(root = installedRoot, env = process.env, platform = process.platform) {
  const host = env.OCTOPUS_HOST || detectHostRuntime(root, env);
  const resolvedRoot = canonicalRealpath(root);
  const missingRuntimeFile = resolvedRoot ? (invalidWindowsRuntimeFile(resolvedRoot) || '') : 'runtime/cli.mjs';
  const hasCmdLauncher = Boolean(resolvedRoot && contained(resolvedRoot, 'bin/octopus.cmd', 'file'));
  const hasGuardMjs = Boolean(resolvedRoot && contained(resolvedRoot, 'runtime/hooks/guard.mjs', 'file'));
  const missingCommandFiles = missingWindowsCommandFiles(resolvedRoot || root);
  const availableCommandFiles = WINDOWS_ROUTED_COMMAND_FILES.filter(file => !missingCommandFiles.includes(file));
  const windowsReady = Boolean(
    resolvedRoot &&
    !missingRuntimeFile &&
    hasCmdLauncher &&
    hasGuardMjs &&
    missingCommandFiles.length === 0,
  );

  return {
    host,
    platform,
    root: resolvedRoot || root,
    windowsReady,
    missingRuntimeFile,
    hasCmdLauncher,
    hasGuardMjs,
    availableCommandFiles,
    missingCommandFiles,
  };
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
