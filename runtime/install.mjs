// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalRealpath, contained, installedRoot, resolvePluginRoot} from './host-runtime.mjs';
import {childPath, codexHome, homeDir, isWindows, linkDirectory, resolveStateDir} from './platform.mjs';
import {version as readPluginVersion} from './config.mjs';
import {ensureStablePluginRoot, stableStatus, validateRootResult} from './plugin-root.mjs';
import {record, snapshot} from './install-state.mjs';

export const PACKAGE_NAME = '@nyldn/octopus';
export const SUPPORTED_HOSTS = Object.freeze(['claude', 'codex', 'cursor', 'factory', 'opencode']);
export const VALID_HOST_OPTIONS = Object.freeze(['auto', 'all', ...SUPPORTED_HOSTS]);
export const STARTER_HOOK_FREE_MANIFEST_REL = 'config/starter-hook-free-manifest.json';
export const STARTER_LINK_DIRS = Object.freeze(['commands', 'skills', 'scripts', 'runtime', 'config']);

/**
 * @typedef {'claude' | 'codex' | 'cursor' | 'factory' | 'opencode'} SupportedHost
 * @typedef {'auto' | 'all' | SupportedHost} HostOption
 * @typedef {{
 *   host?: string,
 *   hookFree?: boolean,
 *   allowEphemeral?: boolean,
 *   dryRun?: boolean,
 *   apply?: boolean,
 *   json?: boolean,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   pluginRoot?: string,
 * }} InstallOptions
 * @typedef {{
 *   stdout?: (line: string) => void,
 *   stderr?: (line: string) => void,
 *   platform?: string,
 *   pluginRoot?: string,
 * }} CliIo
 */

const USAGE = [
  `Usage: npx ${PACKAGE_NAME} install [options]`,
  '',
  'Zero-dependency installer and setup planner for Claude Octopus.',
  'Defaults to a safe preview (--dry-run); pass --apply to create/repair',
  'the stable plugin root and record host install-state metadata.',
  '',
  'Options:',
  '  --host <target>    Target host: auto (default), claude, codex, cursor, factory, opencode, all',
  '  --hook-free        Materialize a zero-hook starter plugin directory from starter-hook-free-manifest.json',
  '  --allow-ephemeral  Allow --apply from an ephemeral npx/npm cache directory (not recommended)',
  '  --dry-run          Preview actions without modifying files (default)',
  '  --apply            Create/repair stable plugin root and record install-state receipt',
  '  --json             Emit structured JSON output for scripting',
  '  -h, --help         Show this help message',
].join('\n');

/** @param {string} target */
function dirExists(target) {
  if (!target) return false;
  try { return fs.statSync(target).isDirectory(); } catch { return false; }
}

/**
 * Normalize a filesystem path to forward-slash form for cross-platform prefix checks.
 * @param {string} value
 * @param {string} platform
 */
function normalizeComparablePath(value, platform) {
  const replaced = value.replaceAll('\\', '/').replace(/\/+$/, '');
  return isWindows(platform) ? replaced.toLowerCase() : replaced;
}

/**
 * Detect whether the resolved plugin root resides inside an ephemeral `npx` or
 * `npm_config_cache` directory that npm may purge later.
 *
 * @param {string} pluginRoot
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {boolean}
 */
export function isEphemeralNpxRoot(pluginRoot, env = process.env, platform = process.platform) {
  if (!pluginRoot) return false;
  const candidates = [pluginRoot];
  const real = canonicalRealpath(pluginRoot);
  if (real && real !== pluginRoot) candidates.push(real);

  for (const candidate of candidates) {
    const norm = normalizeComparablePath(candidate, platform);
    if (/(?:^|\/)_npx(?:\/|$)/.test(norm)) return true;
  }

  const rawCache = env.npm_config_cache || env.NPM_CONFIG_CACHE || '';
  if (rawCache && rawCache.trim()) {
    const trimmedCache = rawCache.trim();
    const cacheCandidates = [trimmedCache];
    const resolvedCache = canonicalRealpath(trimmedCache) || path.resolve(trimmedCache);
    if (resolvedCache && !cacheCandidates.includes(resolvedCache)) cacheCandidates.push(resolvedCache);

    for (const candidate of candidates) {
      const normRoot = normalizeComparablePath(candidate, platform);
      for (const cacheDir of cacheCandidates) {
        const normCache = normalizeComparablePath(cacheDir, platform);
        if (!normCache) continue;
        if (normRoot === normCache || normRoot.startsWith(normCache + '/')) return true;
      }
    }
  }

  return false;
}

/**
 * Dynamically read the Factory AI Droid marketplace selector (`<plugin>@<marketplace>`)
 * from `.factory-plugin/marketplace.json` and `adapters/factory/.factory-plugin/plugin.json`.
 * Falls back to `claude-octopus@nyldn-plugins` (never `claude-octopus@claude-octopus`).
 *
 * @param {string} root
 * @returns {string}
 */
export function resolveFactorySelector(root) {
  let marketplaceName = 'nyldn-plugins';
  let pluginName = 'claude-octopus';
  if (root) {
    try {
      const mp = JSON.parse(fs.readFileSync(path.join(root, '.factory-plugin', 'marketplace.json'), 'utf8'));
      if (mp && typeof mp.name === 'string' && mp.name.trim()) {
        marketplaceName = mp.name.trim();
      }
    } catch {}
    try {
      const plugin = JSON.parse(
        fs.readFileSync(path.join(root, 'adapters', 'factory', '.factory-plugin', 'plugin.json'), 'utf8'),
      );
      if (plugin && typeof plugin.name === 'string' && plugin.name.trim()) {
        pluginName = plugin.name.trim();
      }
    } catch {}
  }
  return `${pluginName}@${marketplaceName}`;
}

/** @param {string} bin @param {NodeJS.ProcessEnv} env @param {string} platform */
function hasBinaryOnPath(bin, env, platform) {
  const pathEnv = env.PATH || env.Path || '';
  if (!pathEnv) return false;
  const sep = isWindows(platform) ? ';' : ':';
  const extensions = isWindows(platform)
    ? (env.PATHEXT || '.COM;.EXE;.BAT;.CMD').split(';').filter(Boolean)
    : [''];
  for (const rawDir of pathEnv.split(sep)) {
    if (!rawDir) continue;
    for (const ext of extensions) {
      const candidate = path.join(rawDir, bin + ext);
      try {
        const stat = fs.statSync(candidate);
        if (!stat.isFile()) continue;
        if (isWindows(platform)) return true;
        fs.accessSync(candidate, fs.constants.X_OK);
        return true;
      } catch {}
    }
  }
  return false;
}

/**
 * Detect installed AI coding hosts without mutating any host state.
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {SupportedHost[]}
 */
export function detectInstalledHosts(env = process.env, platform = process.platform) {
  const home = homeDir(env, platform);
  const xdgConfig = env.XDG_CONFIG_HOME || childPath(home, '.config', platform);
  /** @type {SupportedHost[]} */
  const detected = [];

  if (
    dirExists(env.CLAUDE_CONFIG_DIR || childPath(home, '.claude', platform)) ||
    Boolean(env.CLAUDE_PLUGIN_ROOT || env.CLAUDECODE || env.CLAUDE_CODE_ENTRYPOINT) ||
    hasBinaryOnPath('claude', env, platform)
  ) {
    detected.push('claude');
  }

  if (
    dirExists(codexHome(env, platform)) ||
    Boolean(env.CODEX_PLUGIN_ROOT || env.CODEX_SESSION_ID || env.CODEX_THREAD_ID) ||
    hasBinaryOnPath('codex', env, platform)
  ) {
    detected.push('codex');
  }

  if (
    dirExists(childPath(home, '.cursor', platform)) ||
    hasBinaryOnPath('cursor', env, platform)
  ) {
    detected.push('cursor');
  }

  if (
    dirExists(childPath(home, '.factory', platform)) ||
    Boolean(env.DROID_PLUGIN_ROOT) ||
    hasBinaryOnPath('droid', env, platform)
  ) {
    detected.push('factory');
  }

  if (
    dirExists(childPath(home, '.opencode', platform)) ||
    dirExists(childPath(xdgConfig, 'opencode', platform)) ||
    hasBinaryOnPath('opencode', env, platform)
  ) {
    detected.push('opencode');
  }

  return detected;
}

/** @param {string} root */
function readStarterHookFreeManifest(root) {
  const realRoot = canonicalRealpath(root) || root;
  const manifestPath = path.join(realRoot, STARTER_HOOK_FREE_MANIFEST_REL);
  if (!contained(realRoot, STARTER_HOOK_FREE_MANIFEST_REL, 'file')) {
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: fs.existsSync(manifestPath),
      valid: false,
      command_count: 0,
      hooks_count: -1,
      commands: [],
    };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {
        path: STARTER_HOOK_FREE_MANIFEST_REL,
        exists: true,
        valid: false,
        command_count: 0,
        hooks_count: -1,
        commands: [],
      };
    }
    const commands = Array.isArray(parsed.commands)
      ? parsed.commands.filter(c => typeof c === 'string' && c.trim().length > 0)
      : [];
    const hooksObj = parsed.hooks && typeof parsed.hooks === 'object' && !Array.isArray(parsed.hooks)
      ? parsed.hooks
      : null;
    const hooksCount = hooksObj ? Object.keys(hooksObj).length : -1;
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: true,
      valid: Boolean(hooksObj && hooksCount === 0 && commands.length > 0),
      command_count: commands.length,
      hooks_count: hooksCount,
      commands,
    };
  } catch {
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: true,
      valid: false,
      command_count: 0,
      hooks_count: -1,
      commands: [],
    };
  }
}

/**
 * Materialize a self-contained hook-free starter plugin directory at `starterDir`
 * with `.claude-plugin/plugin.json` copied from `config/starter-hook-free-manifest.json`
 * (`"hooks": {}`) and symlinks/junctions to `commands/`, `skills/`, `scripts/`,
 * `runtime/`, and `config/` (explicitly excluding `hooks/`).
 *
 * @param {string} pluginRoot
 * @param {string} starterDir
 * @param {string} platform
 */
function materializeHookFreeStarter(pluginRoot, starterDir, platform) {
  const realRoot = canonicalRealpath(pluginRoot) || pluginRoot;
  const manifestInfo = readStarterHookFreeManifest(realRoot);
  if (!manifestInfo.valid) {
    throw Error(`Starter hook-free manifest at ${STARTER_HOOK_FREE_MANIFEST_REL} is missing or invalid`);
  }

  const starterStat = fs.lstatSync(starterDir, {throwIfNoEntry: false});
  if (starterStat && !starterStat.isDirectory()) {
    throw Error(`Refusing to overwrite non-directory entry at ${starterDir}`);
  }

  const hooksEntry = path.join(starterDir, 'hooks');
  if (fs.lstatSync(hooksEntry, {throwIfNoEntry: false})) {
    throw Error(`Refusing to materialize hook-free starter: unexpected hooks entry exists at ${hooksEntry}`);
  }

  const pluginMetaDir = path.join(starterDir, '.claude-plugin');
  fs.mkdirSync(pluginMetaDir, {recursive: true});

  const manifestSrc = path.join(realRoot, STARTER_HOOK_FREE_MANIFEST_REL);
  const manifestDst = path.join(pluginMetaDir, 'plugin.json');
  const existingManifest = fs.lstatSync(manifestDst, {throwIfNoEntry: false});
  if (existingManifest && existingManifest.isSymbolicLink()) {
    fs.unlinkSync(manifestDst);
  }
  fs.copyFileSync(manifestSrc, manifestDst);

  for (const dirName of STARTER_LINK_DIRS) {
    const srcDir = path.join(realRoot, dirName);
    if (!dirExists(srcDir)) continue;
    const realSrc = canonicalRealpath(srcDir) || srcDir;
    const dstDir = path.join(starterDir, dirName);
    const existing = fs.lstatSync(dstDir, {throwIfNoEntry: false});
    if (existing) {
      if (!existing.isSymbolicLink()) {
        throw Error(`Refusing to overwrite non-symlink entry at ${dstDir}`);
      }
      if (canonicalRealpath(dstDir) === realSrc) continue;
      try { fs.unlinkSync(dstDir); } catch { fs.rmdirSync(dstDir); }
    }
    linkDirectory(realSrc, dstDir, platform);
  }

  const written = JSON.parse(fs.readFileSync(manifestDst, 'utf8'));
  if (!written || typeof written !== 'object' || !written.hooks || typeof written.hooks !== 'object' ||
      Array.isArray(written.hooks) || Object.keys(written.hooks).length !== 0) {
    throw Error(`Materialized starter manifest at ${manifestDst} does not declare "hooks": {}`);
  }
  if (fs.lstatSync(hooksEntry, {throwIfNoEntry: false})) {
    throw Error(`Hook-free starter directory unexpectedly contains hooks/: ${hooksEntry}`);
  }
}

/**
 * Build host-specific installation instructions.
 * @param {SupportedHost} host
 * @param {{ detected: boolean, hookFree: boolean, stableRoot: string, starterDir: string, factorySelector: string }} context
 */
function buildHostPlan(host, {detected, hookFree, stableRoot, starterDir, factorySelector}) {
  switch (host) {
    case 'claude':
      return {
        host,
        name: 'Claude Code',
        detected,
        hook_free: hookFree,
        manifest: hookFree ? STARTER_HOOK_FREE_MANIFEST_REL : '.claude-plugin/plugin.json',
        ...(hookFree ? {starter_dir: starterDir} : {}),
        commands: hookFree
          ? [
              `# Hook-free starter directory (manifest: ${STARTER_HOOK_FREE_MANIFEST_REL}, hooks: {})`,
              `claude --plugin-dir "${starterDir}"`,
              '/octo:setup',
            ]
          : [
              'claude plugin marketplace add https://github.com/nyldn/plugins.git',
              'claude plugin install octo@nyldn-plugins',
              '/octo:setup',
            ],
        notes: hookFree
          ? 'Uses the materialized zero-hook starter directory with no hooks/ directory attached.'
          : 'Dormant by default; commands remain explicit-only under /octo:*.',
      };
    case 'codex':
      return {
        host,
        name: 'Codex CLI',
        detected,
        hook_free: true,
        manifest: '.codex-plugin/plugin.json',
        commands: [
          'codex plugin marketplace add https://github.com/nyldn/plugins.git',
          'codex plugin add claude-octopus@nyldn-plugins',
        ],
        notes: 'Ships zero bundled hooks with dedicated codex-skills/ and explicit invocation.',
      };
    case 'cursor':
      return {
        host,
        name: 'Cursor',
        detected,
        hook_free: true,
        manifest: '.cursor-plugin/plugin.json',
        commands: [
          `# Load ${stableRoot} as a local Cursor plugin or install from Cursor Marketplace`,
          '/octo-setup',
        ],
        notes: 'Native hook-free Cursor plugin loading portable-skills/ and /octo-* commands.',
      };
    case 'factory':
      return {
        host,
        name: 'Factory AI Droid',
        detected,
        hook_free: true,
        manifest: 'adapters/factory/.factory-plugin/plugin.json',
        commands: [
          'droid plugin marketplace add https://github.com/nyldn/claude-octopus.git',
          `droid plugin install ${factorySelector}`,
          '/octo-setup',
        ],
        notes: 'Lightweight zero-hook Droid adapter that resolves the stable ~/.claude-octopus/plugin runtime.',
      };
    case 'opencode':
      return {
        host,
        name: 'OpenCode',
        detected,
        hook_free: true,
        manifest: 'opencode.json',
        commands: [
          'octopus adapt opencode --user',
          'octopus doctor --host opencode',
        ],
        notes: 'Zero-hook OpenCode/Kilo adapter merging portable/OCTOPUS.md and portable-skills/.',
      };
  }
}

/**
 * Execute the zero-dependency Octopus installer / setup planner.
 * Never mutates external files unless `options.apply === true` (and `dryRun !== true`).
 *
 * @param {InstallOptions} [options]
 */
export function runInstall(options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const requestedHost = options.host ?? 'auto';
  const hookFree = Boolean(options.hookFree);
  const allowEphemeral = Boolean(options.allowEphemeral);

  if (options.apply && options.dryRun) {
    return {
      schema: 1,
      package: PACKAGE_NAME,
      version: '',
      mode: 'dry-run',
      requested_host: requestedHost,
      detected_hosts: [],
      selected_hosts: [],
      hook_free: hookFree,
      starter_manifest: null,
      starter_dir: null,
      starter_materialized: false,
      plugin_root: '',
      stable_root: '',
      receipt_file: '',
      stable_status_before: '',
      stable_status_after: '',
      applied: false,
      recorded_hosts: [],
      hosts: [],
      next_steps: [],
      warnings: [],
      error: 'Choose either --apply or --dry-run',
      exitCode: 2,
    };
  }

  if (typeof requestedHost !== 'string' || !VALID_HOST_OPTIONS.includes(requestedHost)) {
    return {
      schema: 1,
      package: PACKAGE_NAME,
      version: '',
      mode: options.apply ? 'apply' : 'dry-run',
      requested_host: String(requestedHost),
      detected_hosts: [],
      selected_hosts: [],
      hook_free: hookFree,
      starter_manifest: null,
      starter_dir: null,
      starter_materialized: false,
      plugin_root: '',
      stable_root: '',
      receipt_file: '',
      stable_status_before: '',
      stable_status_after: '',
      applied: false,
      recorded_hosts: [],
      hosts: [],
      next_steps: [],
      warnings: [],
      error: `Unknown host: ${requestedHost}. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`,
      exitCode: 2,
    };
  }

  const mode = options.apply ? 'apply' : 'dry-run';
  const candidateRoot = options.pluginRoot || resolvePluginRoot(installedRoot, env) || installedRoot;
  const pluginRoot = canonicalRealpath(candidateRoot) || candidateRoot;
  const pluginVersion = readPluginVersion(pluginRoot);
  const stateDir = resolveStateDir(env, platform);
  const stableRoot = env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env, platform), '.claude-octopus/plugin', platform);
  const receiptFile = env.OCTOPUS_INSTALL_STATE_FILE || childPath(homeDir(env, platform), '.claude-octopus/install-state.json', platform);
  const starterDir = childPath(stateDir, 'starter-hook-free', platform);
  const factorySelector = resolveFactorySelector(pluginRoot);

  const detectedHosts = detectInstalledHosts(env, platform);
  /** @type {SupportedHost[]} */
  let selectedHosts;
  /** @type {string[]} */
  const warnings = [];
  if (requestedHost === 'all') {
    selectedHosts = [...SUPPORTED_HOSTS];
  } else if (requestedHost === 'auto') {
    if (detectedHosts.length > 0) {
      selectedHosts = [...detectedHosts];
    } else {
      selectedHosts = ['claude'];
      warnings.push('No supported host installation detected automatically; defaulting guidance to claude.');
    }
  } else {
    selectedHosts = [/** @type {SupportedHost} */ (requestedHost)];
  }

  const starterManifest = hookFree ? readStarterHookFreeManifest(pluginRoot) : null;
  const ephemeralRoot = isEphemeralNpxRoot(pluginRoot, env, platform);
  if (ephemeralRoot && mode === 'dry-run') {
    warnings.push(
      `Plugin root (${pluginRoot}) is inside an ephemeral npx/npm cache. ` +
      `Install persistently via \`npm i -g ${PACKAGE_NAME}\` or \`/plugin install octo@nyldn-plugins\` before running --apply (or pass --allow-ephemeral).`,
    );
  }

  const primaryHost = selectedHosts[0] || 'claude';
  const validationHost = primaryHost === 'codex' ? 'codex' : 'claude';
  const statusBefore = stableStatus(pluginRoot, stableRoot, validationHost, platform);
  let statusAfter = statusBefore;
  let applied = false;
  let starterMaterialized = false;
  /** @type {string[]} */
  const recordedHosts = [];
  /** @type {string[]} */
  const cleanupPaths = [];
  /** @type {string | undefined} */
  let errorDetail;
  /** @type {'ready' | 'applied' | 'blocked' | 'failed'} */
  let result = statusBefore.startsWith('invalid') || statusBefore === 'inaccessible' ? 'blocked' : 'ready';
  let exitCode = result === 'blocked' ? 1 : 0;

  if (hookFree && (!starterManifest || !starterManifest.valid)) {
    result = 'blocked';
    exitCode = 1;
    errorDetail = `Cannot use --hook-free: ${STARTER_HOOK_FREE_MANIFEST_REL} is missing or invalid (must be valid JSON with "hooks": {} and non-empty "commands").`;
  } else if (mode === 'apply' && ephemeralRoot && !allowEphemeral) {
    result = 'blocked';
    exitCode = 1;
    errorDetail =
      `Refusing to --apply from ephemeral npx/npm cache (${pluginRoot}): npm may purge this cache and break the stable plugin link. ` +
      `Install persistently via \`npm i -g ${PACKAGE_NAME}\` or \`/plugin install octo@nyldn-plugins\`, or pass --allow-ephemeral to override.`;
  } else if (mode === 'apply') {
    if (ephemeralRoot && allowEphemeral) {
      warnings.push(`Proceeding with --allow-ephemeral from ephemeral cache root: ${pluginRoot}`);
    }
    if (result === 'blocked') {
      errorDetail = `Cannot apply install while stable plugin root status is "${statusBefore}" (${stableRoot}).`;
      exitCode = 1;
    } else {
      try {
        ensureStablePluginRoot(pluginRoot, stableRoot, platform, cleanupPaths);
        statusAfter = stableStatus(pluginRoot, stableRoot, validationHost, platform);
        const repairedRoot = statusAfter === 'ok' ? stableRoot : pluginRoot;
        const postValidation = ['ok', 'shim'].includes(statusAfter)
          ? validateRootResult(repairedRoot, validationHost, platform)
          : {ok: false, status: /** @type {'fail'} */ ('fail'), detail: `stable root status is ${statusAfter}`};
        if (!['ok', 'shim'].includes(statusAfter) || !postValidation.ok) {
          result = 'failed';
          errorDetail = `Stable plugin root verification failed after apply (${postValidation.detail}).`;
          exitCode = 1;
        } else {
          const verifiedRoot = canonicalRealpath(repairedRoot) || pluginRoot;
          if (hookFree) {
            materializeHookFreeStarter(verifiedRoot, starterDir, platform);
            starterMaterialized = true;
          }
          for (const host of selectedHosts) {
            /** @type {NodeJS.ProcessEnv} */
            const hostEnv = {
              ...env,
              OCTOPUS_HOST: host,
              CLAUDE_PLUGIN_ROOT: verifiedRoot,
              CODEX_PLUGIN_ROOT: verifiedRoot,
              OCTOPUS_PLUGIN_ROOT: verifiedRoot,
              PLUGIN_DIR: verifiedRoot,
              OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
              OCTOPUS_INSTALL_STATE_FILE: receiptFile,
            };
            const entry = snapshot(hostEnv);
            /** @type {import('./install-state.mjs').ReceiptReport} */
            const report = {cleanupPaths};
            const rc = record(entry, receiptFile, report);
            if (report.writtenPath) {
              warnings.push(`Install state recorded at ${report.writtenPath} but the configured destination changed`);
            }
            if (report.committedPath) {
              warnings.push(`Install state recorded at ${report.committedPath}`);
            }
            if (rc !== 0) {
              result = 'failed';
              errorDetail = report.lockUnsupportedError || report.lockReleaseError ||
                `Failed to record install-state receipt for host "${host}" (rc=${rc}).`;
              exitCode = 1;
              break;
            }
            recordedHosts.push(host);
          }
          if (exitCode === 0) {
            applied = true;
            result = 'applied';
          }
        }
      } catch (error) {
        result = 'failed';
        errorDetail = error instanceof Error ? error.message : String(error);
        exitCode = 1;
      }
    }
  }

  const hosts = selectedHosts.map(host =>
    buildHostPlan(host, {
      detected: detectedHosts.includes(host),
      hookFree,
      stableRoot,
      starterDir,
      factorySelector,
    }),
  );

  const nextSteps = mode === 'apply'
    ? [
        'Run `octopus doctor installation` to verify the stable plugin root and install-state receipt.',
        'Run `/octo:setup` inside your host session to detect available AI providers.',
      ]
    : [
        `Re-run with --apply (e.g. \`npx ${PACKAGE_NAME} install --host ${requestedHost}${hookFree ? ' --hook-free' : ''} --apply\`) to create/repair the stable plugin root and record install state.`,
        'Follow the host-specific commands above to enable Octopus in your AI coding host.',
      ];

  return {
    schema: 1,
    package: PACKAGE_NAME,
    version: pluginVersion,
    mode,
    requested_host: requestedHost,
    detected_hosts: detectedHosts,
    selected_hosts: selectedHosts,
    hook_free: hookFree,
    starter_manifest: starterManifest,
    starter_dir: hookFree ? starterDir : null,
    starter_materialized: starterMaterialized,
    plugin_root: pluginRoot,
    stable_root: stableRoot,
    receipt_file: receiptFile,
    stable_status_before: statusBefore,
    stable_status_after: statusAfter,
    applied,
    recorded_hosts: recordedHosts,
    cleanup_paths: cleanupPaths.length ? cleanupPaths : undefined,
    result,
    hosts,
    next_steps: nextSteps,
    warnings,
    ...(errorDetail ? {error: errorDetail} : {}),
    exitCode,
  };
}

/**
 * Parse CLI arguments for `install`.
 * @param {string[]} argv
 */
function parseInstallArgs(argv) {
  let host = 'auto';
  let hookFree = false;
  let allowEphemeral = false;
  let dryRun = false;
  let apply = false;
  let json = false;
  let help = false;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      help = true;
    } else if (arg === '--hook-free') {
      hookFree = true;
    } else if (arg === '--allow-ephemeral') {
      allowEphemeral = true;
    } else if (arg === '--dry-run') {
      dryRun = true;
    } else if (arg === '--apply') {
      apply = true;
    } else if (arg === '--json') {
      json = true;
    } else if (arg === '--host') {
      if (i + 1 >= argv.length || argv[i + 1].startsWith('-')) {
        return {error: `Missing value for --host. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`};
      }
      host = argv[++i];
    } else if (arg.startsWith('--host=')) {
      host = arg.slice('--host='.length);
      if (!host) {
        return {error: `Missing value for --host. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`};
      }
    } else {
      return {error: `Unknown install option: ${arg}\nRun with --help for usage.`};
    }
  }

  return {host, hookFree, allowEphemeral, dryRun, apply, json, help, error: ''};
}

/** @param {ReturnType<typeof runInstall>} output */
function formatHumanOutput(output) {
  const lines = [
    `Claude Octopus Installer (${output.package} v${output.version || 'unknown'})`,
    `  mode: ${output.mode}${output.hook_free ? ' (hook-free starter)' : ''}`,
    `  hosts: ${output.selected_hosts.join(', ')} (detected: ${output.detected_hosts.length ? output.detected_hosts.join(', ') : 'none'})`,
    `  plugin root: ${output.plugin_root}`,
    `  stable root: ${output.stable_root} (${output.stable_status_before}${output.applied ? ` -> ${output.stable_status_after}` : ''})`,
    `  receipt: ${output.receipt_file}`,
    `  result: ${output.result}`,
  ];
  if (output.starter_manifest) {
    lines.push(`  starter manifest: ${output.starter_manifest.path} (${output.starter_manifest.command_count} commands, ${output.starter_manifest.hooks_count} hooks)`);
  }
  if (output.starter_dir) {
    lines.push(`  starter dir: ${output.starter_dir}${output.starter_materialized ? ' (materialized)' : ' (preview)'}`);
  }
  for (const hostPlan of output.hosts) {
    lines.push('');
    lines.push(`${hostPlan.name} (${hostPlan.host}) — manifest: ${hostPlan.manifest}`);
    for (const cmd of hostPlan.commands) lines.push(`  ${cmd}`);
  }
  if (output.warnings.length) {
    lines.push('');
    for (const warning of output.warnings) lines.push(`Warning: ${warning}`);
  }
  if (output.next_steps.length) {
    lines.push('');
    lines.push('Next steps:');
    for (const step of output.next_steps) lines.push(`  - ${step}`);
  }
  return lines.join('\n');
}

/**
 * CLI entry point for `npx @nyldn/octopus install`.
 * @param {string[]} [argv]
 * @param {NodeJS.ProcessEnv} [env]
 * @param {CliIo} [io]
 * @returns {number}
 */
export function runInstallCli(argv = [], env = process.env, io = {}) {
  const stdout = io.stdout || (line => console.log(line));
  const stderr = io.stderr || (line => console.error(line));

  const parsed = parseInstallArgs(argv);
  if (parsed.error) {
    stderr(parsed.error);
    return 2;
  }
  if (parsed.help) {
    stdout(USAGE);
    return 0;
  }

  const output = runInstall({
    host: parsed.host,
    hookFree: parsed.hookFree,
    allowEphemeral: parsed.allowEphemeral,
    dryRun: parsed.dryRun,
    apply: parsed.apply,
    json: parsed.json,
    env,
    platform: io.platform,
    pluginRoot: io.pluginRoot,
  });

  if (output.exitCode === 2 && output.error) {
    if (parsed.json) stdout(JSON.stringify(output, null, 2));
    else stderr(output.error);
    return 2;
  }

  if (parsed.json) {
    stdout(JSON.stringify(output, null, 2));
  } else {
    stdout(formatHumanOutput(output));
    if (output.error) stderr(output.error);
  }
  return output.exitCode;
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = runInstallCli(process.argv.slice(2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
