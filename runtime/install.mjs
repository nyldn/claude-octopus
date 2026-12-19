// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalRealpath, installedRoot, resolvePluginRoot} from './host-runtime.mjs';
import {childPath, codexHome, homeDir, isWindows} from './platform.mjs';
import {version as readPluginVersion} from './config.mjs';
import {ensureStablePluginRoot, stableStatus} from './plugin-root.mjs';
import {receiptPath, record, snapshot} from './install-state.mjs';

export const PACKAGE_NAME = '@nyldn/octopus';
export const SUPPORTED_HOSTS = Object.freeze(['claude', 'codex', 'cursor', 'factory', 'opencode']);
export const VALID_HOST_OPTIONS = Object.freeze(['auto', 'all', ...SUPPORTED_HOSTS]);
export const STARTER_HOOK_FREE_MANIFEST_REL = 'config/starter-hook-free-manifest.json';

/**
 * @typedef {'claude' | 'codex' | 'cursor' | 'factory' | 'opencode'} SupportedHost
 * @typedef {'auto' | 'all' | SupportedHost} HostOption
 * @typedef {{
 *   host?: string,
 *   hookFree?: boolean,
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
  '  --host <target>  Target host: auto (default), claude, codex, cursor, factory, opencode, all',
  '  --hook-free      Use the lean zero-hook starter manifest guidance',
  '  --dry-run        Preview actions without modifying files (default)',
  '  --apply          Create/repair stable plugin root and record install-state receipt',
  '  --json           Emit structured JSON output for scripting',
  '  -h, --help       Show this help message',
].join('\n');

/** @param {string} target */
function dirExists(target) {
  if (!target) return false;
  try { return fs.statSync(target).isDirectory(); } catch { return false; }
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
  const manifestPath = path.join(root, STARTER_HOOK_FREE_MANIFEST_REL);
  if (!fs.existsSync(manifestPath)) {
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: false,
      valid: false,
      command_count: 0,
      hooks_count: 0,
      commands: [],
    };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    const commands = Array.isArray(parsed.commands) ? parsed.commands.filter(c => typeof c === 'string') : [];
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
 * Build host-specific installation instructions.
 * @param {SupportedHost} host
 * @param {{ detected: boolean, hookFree: boolean, stableRoot: string }} context
 */
function buildHostPlan(host, {detected, hookFree, stableRoot}) {
  switch (host) {
    case 'claude':
      return {
        host,
        name: 'Claude Code',
        detected,
        hook_free: hookFree,
        manifest: hookFree ? STARTER_HOOK_FREE_MANIFEST_REL : '.claude-plugin/plugin.json',
        commands: hookFree
          ? [
              `# Hook-free starter manifest: ${STARTER_HOOK_FREE_MANIFEST_REL}`,
              `claude --plugin-dir "${stableRoot}"`,
              '/octo:setup',
            ]
          : [
              'claude plugin marketplace add https://github.com/nyldn/plugins.git',
              'claude plugin install octo@nyldn-plugins',
              '/octo:setup',
            ],
        notes: hookFree
          ? 'Uses the lean 10-command zero-hook starter manifest with no shell hooks attached.'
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
          'droid plugin install claude-octopus@claude-octopus',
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
  const stableRoot = env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env, platform), '.claude-octopus/plugin', platform);
  const receiptFile = receiptPath(env);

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
  if (hookFree && starterManifest && !starterManifest.valid) {
    warnings.push(`Starter hook-free manifest at ${STARTER_HOOK_FREE_MANIFEST_REL} is missing or invalid.`);
  }

  const primaryHost = selectedHosts[0] || 'claude';
  const validationHost = primaryHost === 'codex' ? 'codex' : 'claude';
  const statusBefore = stableStatus(pluginRoot, stableRoot, validationHost, platform);
  let statusAfter = statusBefore;
  let applied = false;
  /** @type {string[]} */
  const recordedHosts = [];
  /** @type {string[]} */
  const cleanupPaths = [];
  /** @type {string | undefined} */
  let errorDetail;
  /** @type {'ready' | 'applied' | 'blocked' | 'failed'} */
  let result = statusBefore.startsWith('invalid') || statusBefore === 'inaccessible' ? 'blocked' : 'ready';
  let exitCode = result === 'blocked' ? 1 : 0;

  if (mode === 'apply') {
    if (result === 'blocked') {
      errorDetail = `Cannot apply install while stable plugin root status is "${statusBefore}" (${stableRoot}).`;
      exitCode = 1;
    } else {
      try {
        ensureStablePluginRoot(pluginRoot, stableRoot, platform, cleanupPaths);
        statusAfter = stableStatus(pluginRoot, stableRoot, validationHost, platform);
        if (!['ok', 'shim'].includes(statusAfter)) {
          result = 'failed';
          errorDetail = `Stable plugin root verification failed after apply (status: ${statusAfter}).`;
          exitCode = 1;
        } else {
          for (const host of selectedHosts) {
            /** @type {NodeJS.ProcessEnv} */
            const hostEnv = {
              ...env,
              OCTOPUS_HOST: host,
              PLUGIN_DIR: pluginRoot,
              OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
              OCTOPUS_INSTALL_STATE_FILE: receiptFile,
            };
            const entry = snapshot(hostEnv);
            /** @type {import('./install-state.mjs').ReceiptReport} */
            const report = {cleanupPaths};
            const rc = record(entry, receiptFile, report);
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

  return {host, hookFree, dryRun, apply, json, help, error: ''};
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
