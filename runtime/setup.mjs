// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  canonicalRealpath,
  contained,
  detectHostRuntime,
  installedRoot,
  isValidPluginRoot,
  resolvePluginRoot,
} from './host-runtime.mjs';
import {version as readPluginVersion} from './config.mjs';
import {childPath, codexHome, homeDir, isWindows} from './platform.mjs';
import {ensureStablePluginRoot, stableStatus, validateRootResult} from './plugin-root.mjs';
import {inspectReceipt, record, snapshot} from './install-state.mjs';
import {detectAllProviders, resolveExecutable} from './provider-detect.mjs';
import {isEphemeralNpxRoot, PACKAGE_NAME} from './install.mjs';

/**
 * Resolve the plugin root for `setup`, honoring explicit environment overrides
 * (`OCTOPUS_PLUGIN_ROOT`, `CLAUDE_PLUGIN_ROOT`, `CODEX_PLUGIN_ROOT`) without
 * silently falling back to `installedRoot` when an explicit override is
 * nonexistent or invalid.
 *
 * @param {string} explicitOption
 * @param {string} activeHost
 * @param {NodeJS.ProcessEnv} env
 * @param {string} platform
 * @returns {{ root: string, valid: boolean, overrideSource: string, overrideError: string }}
 */
function resolveSetupPluginRoot(explicitOption, activeHost, env, platform) {
  /** @type {{ source: string, raw: string } | null} */
  let override = null;
  if (typeof env.OCTOPUS_PLUGIN_ROOT === 'string' && env.OCTOPUS_PLUGIN_ROOT.length > 0) {
    override = {source: 'OCTOPUS_PLUGIN_ROOT', raw: env.OCTOPUS_PLUGIN_ROOT};
  } else if (typeof explicitOption === 'string' && explicitOption.length > 0) {
    override = {source: 'pluginRoot', raw: explicitOption};
  } else if (activeHost === 'codex' && typeof env.CODEX_PLUGIN_ROOT === 'string' && env.CODEX_PLUGIN_ROOT.length > 0) {
    override = {source: 'CODEX_PLUGIN_ROOT', raw: env.CODEX_PLUGIN_ROOT};
  } else if (typeof env.CLAUDE_PLUGIN_ROOT === 'string' && env.CLAUDE_PLUGIN_ROOT.length > 0) {
    override = {source: 'CLAUDE_PLUGIN_ROOT', raw: env.CLAUDE_PLUGIN_ROOT};
  } else if (typeof env.CODEX_PLUGIN_ROOT === 'string' && env.CODEX_PLUGIN_ROOT.length > 0) {
    override = {source: 'CODEX_PLUGIN_ROOT', raw: env.CODEX_PLUGIN_ROOT};
  }

  if (override) {
    const resolved = canonicalRealpath(override.raw);
    const valid = Boolean(resolved && isValidPluginRoot(resolved, platform));
    if (!valid) {
      return {
        root: resolved || override.raw,
        valid: false,
        overrideSource: override.source,
        overrideError: `Invalid ${override.source} override (${override.raw}): directory does not exist or is not a valid Octopus plugin root`,
      };
    }
    return {
      root: resolved,
      valid: true,
      overrideSource: override.source,
      overrideError: '',
    };
  }

  const resolved = resolvePluginRoot('', env);
  const valid = Boolean(resolved && isValidPluginRoot(resolved, platform));
  return {
    root: resolved,
    valid,
    overrideSource: '',
    overrideError: '',
  };
}

/**
 * Construct an isolated child environment that pins all plugin-root variables
 * to the verified root so stale ambient values (e.g. CODEX_PLUGIN_ROOT) cannot
 * override the install-state receipt.
 *
 * @param {NodeJS.ProcessEnv} env
 * @param {{ host: string, verifiedRoot: string, stableRoot: string, receiptFile: string }} pinned
 * @returns {NodeJS.ProcessEnv}
 */
function buildPinnedInstallEnv(env, {host, verifiedRoot, stableRoot, receiptFile}) {
  return {
    ...env,
    OCTOPUS_HOST: host,
    CLAUDE_PLUGIN_ROOT: verifiedRoot,
    CODEX_PLUGIN_ROOT: verifiedRoot,
    OCTOPUS_PLUGIN_ROOT: verifiedRoot,
    PLUGIN_DIR: verifiedRoot,
    OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  };
}

export const MIN_NODE_MAJOR = 20;

const HOST_SPECS = Object.freeze([
  {
    id: 'claude',
    label: 'Claude Code',
    binaries: ['claude'],
    envVars: ['CLAUDE_PLUGIN_ROOT', 'CLAUDE_CONFIG_DIR'],
    configDirs: ['.claude'],
    hooksSupported: true,
    nextCommand: '/octo:setup',
  },
  {
    id: 'codex',
    label: 'Codex CLI',
    binaries: ['codex'],
    envVars: ['CODEX_PLUGIN_ROOT', 'CODEX_HOME', 'CODEX_THREAD_ID'],
    configDirs: ['.codex'],
    hooksSupported: false,
    nextCommand: 'codex --help',
  },
  {
    id: 'cursor',
    label: 'Cursor',
    binaries: ['cursor', 'agent'],
    envVars: ['CURSOR_CLI'],
    configDirs: ['.cursor'],
    hooksSupported: false,
    nextCommand: 'octopus adapt cursor',
  },
  {
    id: 'factory',
    label: 'Factory Droid',
    binaries: ['droid'],
    envVars: ['DROID_PLUGIN_ROOT'],
    configDirs: ['.factory'],
    hooksSupported: false,
    nextCommand: 'octopus adapt factory',
  },
  {
    id: 'opencode',
    label: 'OpenCode',
    binaries: ['opencode'],
    envVars: ['OPENCODE_CONFIG'],
    configDirs: ['.opencode', '.config/opencode'],
    hooksSupported: false,
    nextCommand: 'octopus adapt opencode',
  },
]);

/**
 * Check Node.js major version against MIN_NODE_MAJOR.
 *
 * @param {string} [nodeVersion]
 */
export function checkNodeVersion(nodeVersion = process.versions.node) {
  const raw = String(nodeVersion || '').replace(/^v/, '');
  const major = Number.parseInt(raw.split('.')[0] || '0', 10);
  const ok = Number.isFinite(major) && major >= MIN_NODE_MAJOR;
  return {
    current: raw || 'unknown',
    major: Number.isFinite(major) ? major : 0,
    required: `>=${MIN_NODE_MAJOR}`,
    ok,
  };
}

/**
 * Detect installed host runtimes (Claude Code, Codex, Cursor, Factory, OpenCode)
 * without mutating the filesystem or spawning subprocesses.
 *
 * @param {{ env?: NodeJS.ProcessEnv, platform?: string, includeWellKnown?: boolean }} [options]
 */
export function detectInstalledHosts(options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const includeWellKnown = options.includeWellKnown ?? false;
  const home = homeDir(env, platform);

  return HOST_SPECS.map(spec => {
    let binary = '';
    let binaryPath = '';
    for (const candidate of spec.binaries) {
      const resolved = resolveExecutable(candidate, {env, platform, includeWellKnown});
      if (resolved) {
        binary = candidate;
        binaryPath = resolved;
        break;
      }
    }

    const activeEnv = spec.envVars.filter(key => Boolean(env[key]));
    const configDirs = [];
    if (spec.id === 'codex') {
      const ch = codexHome(env, platform);
      if (ch && fs.existsSync(ch)) configDirs.push(ch);
    } else if (home) {
      for (const rel of spec.configDirs) {
        const candidate = childPath(home, rel, platform);
        if (fs.existsSync(candidate)) configDirs.push(candidate);
      }
    }

    const detected = Boolean(binaryPath || activeEnv.length > 0 || configDirs.length > 0);
    return {
      id: spec.id,
      label: spec.label,
      detected,
      binary,
      path: binaryPath,
      config_dirs: configDirs,
      env_hints: activeEnv,
      hooks_supported: spec.hooksSupported,
    };
  });
}

/**
 * Verify hook manifest and safety guard readiness under the resolved plugin root.
 *
 * @param {string} root
 * @param {string} [platform]
 */
export function checkHooksReadiness(root, platform = process.platform) {
  if (!root) {
    return {
      ok: false,
      manifest_valid: false,
      guard_script: false,
      guard_runtime: false,
      codex_boundary_clean: false,
      issues: ['Plugin root could not be resolved'],
    };
  }

  /** @type {string[]} */
  const issues = [];
  let manifestValid = false;
  const manifestRel = 'hooks/claude-hooks.json';
  if (contained(root, manifestRel, 'file')) {
    try {
      const parsed = JSON.parse(fs.readFileSync(path.join(root, manifestRel), 'utf8'));
      manifestValid = Boolean(parsed && typeof parsed === 'object' && parsed.hooks && typeof parsed.hooks === 'object');
      if (!manifestValid) issues.push('hooks/claude-hooks.json is missing a top-level hooks object');
    } catch {
      issues.push('hooks/claude-hooks.json is not valid JSON');
    }
  } else {
    issues.push('hooks/claude-hooks.json is missing');
  }

  const guardScriptKind = isWindows(platform) ? 'file' : 'executable';
  const guardScript = contained(root, 'hooks/guard.sh', guardScriptKind);
  if (!guardScript) {
    issues.push(isWindows(platform) ? 'hooks/guard.sh is missing' : 'hooks/guard.sh is missing or not executable');
  }

  const guardRuntime = contained(root, 'runtime/hooks/guard.mjs', 'file');
  if (!guardRuntime) {
    issues.push('runtime/hooks/guard.mjs is missing');
  }

  const codexBoundaryClean = !fs.existsSync(path.join(root, 'hooks', 'hooks.json'));
  if (!codexBoundaryClean) {
    issues.push('hooks/hooks.json must not exist at root (auto-discovered by Codex)');
  }

  return {
    ok: manifestValid && guardScript && guardRuntime && codexBoundaryClean,
    manifest_valid: manifestValid,
    guard_script: guardScript,
    guard_runtime: guardRuntime,
    codex_boundary_clean: codexBoundaryClean,
    issues,
  };
}

/**
 * Run deterministic Octopus setup inspection (and optional explicit --apply).
 * Read-only by default: zero writes to HOME or TMPDIR unless options.apply === true.
 *
 * @param {{
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   nodeVersion?: string,
 *   pluginRoot?: string,
 *   apply?: boolean,
 *   allowEphemeral?: boolean,
 *   check?: boolean,
 *   nonInteractive?: boolean,
 *   includeWellKnown?: boolean,
 *   probeVersion?: boolean,
 * }} [options]
 */
export function runSetup(options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const apply = Boolean(options.apply);
  const allowEphemeral = Boolean(options.allowEphemeral);
  const nonInteractive = Boolean(options.nonInteractive);
  const includeWellKnown = options.includeWellKnown ?? false;
  const probeVersion = Boolean(options.probeVersion);

  const node = checkNodeVersion(options.nodeVersion);
  const activeHost = env.OCTOPUS_HOST || detectHostRuntime(options.pluginRoot || installedRoot, env);
  const rootResolution = resolveSetupPluginRoot(options.pluginRoot || '', activeHost, env, platform);
  const pluginRoot = rootResolution.root;
  const pluginRootValid = rootResolution.valid;
  const version = pluginRootValid ? readPluginVersion(pluginRoot) : 'unknown';

  const stableRoot = env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env, platform), '.claude-octopus/plugin', platform);
  const stateFile = env.OCTOPUS_INSTALL_STATE_FILE || childPath(homeDir(env, platform), '.claude-octopus/install-state.json', platform);
  const rootValidation = pluginRootValid
    ? validateRootResult(pluginRoot, activeHost, platform)
    : {
        ok: false,
        status: /** @type {'fail'} */ ('fail'),
        detail: rootResolution.overrideError || 'plugin root is missing or inaccessible',
      };
  const ephemeralRoot = pluginRootValid && isEphemeralNpxRoot(pluginRoot, env, platform);

  const expectedSnapshot = snapshot(
    pluginRootValid
      ? buildPinnedInstallEnv(env, {
          host: activeHost,
          verifiedRoot: pluginRoot,
          stableRoot,
          receiptFile: stateFile,
        })
      : env,
  );
  if (pluginRootValid) {
    expectedSnapshot.plugin_root = pluginRoot;
    expectedSnapshot.plugin_version = version;
  }

  let stable = pluginRootValid ? stableStatus(pluginRoot, stableRoot, activeHost, platform) : 'invalid-target';
  let receipt = inspectReceipt(stateFile, expectedSnapshot);

  const hosts = detectInstalledHosts({env, platform, includeWellKnown});
  const providers = detectAllProviders({env, platform, includeWellKnown, probeVersion});
  const hooks = checkHooksReadiness(pluginRootValid ? pluginRoot : '', platform);

  /** @type {{ attempted: boolean, stable_root_updated: boolean, install_state_recorded: boolean, errors: string[], warnings: string[], cleanup_paths?: string[] }} */
  const applied = {
    attempted: apply,
    stable_root_updated: false,
    install_state_recorded: false,
    errors: [],
    warnings: [],
  };

  if (apply) {
    if (!node.ok) {
      applied.errors.push(`Node.js ${node.required} is required (found ${node.current})`);
    } else if (!pluginRootValid || !rootValidation.ok) {
      applied.errors.push(`Cannot apply setup: ${rootValidation.detail}`);
    } else if (ephemeralRoot && !allowEphemeral) {
      applied.errors.push(
        `Refusing to --apply from ephemeral npx/npm cache (${pluginRoot}): npm may purge this cache and break the stable plugin link. ` +
        `Install persistently via \`npm install -g ${PACKAGE_NAME}\` or \`/plugin install octo@nyldn-plugins\`, or pass --allow-ephemeral to override.`,
      );
    } else {
      if (ephemeralRoot && allowEphemeral) {
        applied.warnings.push(`Proceeding with --allow-ephemeral from ephemeral cache root: ${pluginRoot}`);
      }
      /** @type {string[]} */
      const cleanupPaths = [];
      try {
        ensureStablePluginRoot(pluginRoot, stableRoot, platform, cleanupPaths);
        applied.stable_root_updated = true;
      } catch (error) {
        applied.errors.push(`stable root: ${error instanceof Error ? error.message : String(error)}`);
        if (error instanceof Error && 'recoveryPath' in error && typeof error.recoveryPath === 'string') {
          applied.warnings.push(`Repair backup retained at ${error.recoveryPath}`);
        }
      }
      if (cleanupPaths.length > 0) {
        applied.warnings.push(`Repair staging could not be removed: ${cleanupPaths.join(', ')}`);
      }

      stable = stableStatus(pluginRoot, stableRoot, activeHost, platform);
      if (applied.errors.length === 0) {
        if (!['ok', 'shim'].includes(stable)) {
          applied.errors.push(`stable root verification failed after apply (status: ${stable})`);
        } else {
          const repairedRoot = stable === 'ok' ? stableRoot : pluginRoot;
          const postValidation = validateRootResult(repairedRoot, activeHost, platform);
          if (!postValidation.ok) {
            applied.errors.push(`post-repair root validation failed: ${postValidation.detail}`);
          } else {
            const verifiedRoot = canonicalRealpath(repairedRoot) || pluginRoot;
            const recordEnv = buildPinnedInstallEnv(env, {
              host: activeHost,
              verifiedRoot,
              stableRoot,
              receiptFile: stateFile,
            });
            const recordSnapshot = snapshot(recordEnv);
            /** @type {import('./install-state.mjs').ReceiptReport} */
            const report = {cleanupPaths: []};
            const rc = record(recordSnapshot, stateFile, report);
            if (report.writtenPath) {
              applied.warnings.push(`Install state recorded at ${report.writtenPath} but the configured destination changed`);
            }
            if (report.committedPath) {
              applied.warnings.push(`Install state recorded at ${report.committedPath}`);
            }
            if (report.lockReleaseError) {
              applied.warnings.push(report.lockReleaseError);
            }
            if (report.lockUnsupportedError) {
              applied.warnings.push(report.lockUnsupportedError);
            }
            for (const retained of report.cleanupPaths) {
              cleanupPaths.push(retained);
              applied.warnings.push(`Retired install-state lock could not be removed: ${retained}`);
            }
            if (rc === 0) {
              applied.install_state_recorded = true;
            } else {
              applied.errors.push(
                report.lockUnsupportedError ||
                report.lockReleaseError ||
                `install-state record exited with code ${rc}`,
              );
            }
          }
        }
      }

      if (cleanupPaths.length > 0) {
        applied.cleanup_paths = cleanupPaths;
      }
      receipt = inspectReceipt(stateFile, expectedSnapshot);
    }
  }

  const availableProviders = providers.filter(p => p.found);
  const detectedHosts = hosts.filter(h => h.detected);
  const stableReady = stable === 'ok' || stable === 'shim';

  /** @type {Array<{ id: string, status: 'pass' | 'warn' | 'fail', summary: string, command?: string }>} */
  const plan = [
    {
      id: 'node',
      status: node.ok ? 'pass' : 'fail',
      summary: node.ok
        ? `Node.js ${node.current} satisfies ${node.required}`
        : `Upgrade Node.js to ${node.required} (found ${node.current})`,
    },
    {
      id: 'plugin-root',
      status: pluginRootValid && rootValidation.ok ? 'pass' : 'fail',
      summary: pluginRootValid && rootValidation.ok
        ? `Plugin root verified at ${pluginRoot} (v${version})`
        : pluginRootValid
          ? `Plugin root validation failed at ${pluginRoot}: ${rootValidation.detail}`
          : rootResolution.overrideError || 'Reinstall Claude Octopus or set OCTOPUS_PLUGIN_ROOT',
    },
    {
      id: 'hooks',
      status: hooks.ok ? 'pass' : 'fail',
      summary: hooks.ok
        ? 'Hook manifest and PreToolUse safety guard are ready'
        : `Hook readiness issues: ${hooks.issues.join('; ')}`,
    },
    {
      id: 'stable-root',
      status: stableReady ? 'pass' : 'warn',
      summary: stableReady
        ? `Stable plugin root is linked (${stableRoot})`
        : `Stable plugin root status is "${stable}" (${stableRoot})`,
      command: stableReady ? undefined : 'node runtime/setup.mjs --apply',
    },
    {
      id: 'install-state',
      status: receipt.current ? 'pass' : 'warn',
      summary: receipt.current
        ? `Install-state receipt is current for host "${activeHost}"`
        : receipt.present
          ? `Install-state receipt is stale for host "${activeHost}"`
          : `Install-state receipt not yet recorded (${stateFile})`,
      command: receipt.current ? undefined : 'octopus install-state record',
    },
    {
      id: 'providers',
      status: availableProviders.length > 0 ? 'pass' : 'warn',
      summary: availableProviders.length > 0
        ? `Detected ${availableProviders.length} provider CLI(s): ${availableProviders.map(p => p.id).join(', ')}`
        : 'No external provider CLIs found on PATH (Claude-only workflows still work)',
      command: availableProviders.length > 0 ? undefined : '/octo:setup',
    },
  ];

  /** @type {string[]} */
  const nextCommands = [];
  if (!stableReady || !receipt.current) {
    nextCommands.push(
      ephemeralRoot
        ? `npm install -g ${PACKAGE_NAME} && octopus install --host auto --apply && octopus setup`
        : 'node runtime/setup.mjs --apply',
    );
  }
  if (availableProviders.length === 0) {
    nextCommands.push('/octo:setup');
  }
  nextCommands.push('octopus doctor');
  if (detectedHosts.some(h => h.id === 'claude')) {
    nextCommands.push('/octo:auto "review my changes"');
  }

  const hasFailure = !node.ok || !pluginRootValid || !rootValidation.ok || !hooks.ok || applied.errors.length > 0;
  const hasWarning = plan.some(step => step.status === 'warn');
  const status = hasFailure ? 'error' : hasWarning ? 'needs_setup' : 'ready';

  return {
    schema: 'octopus/setup-v1',
    mode: apply ? 'apply' : 'check',
    non_interactive: nonInteractive,
    status,
    node,
    plugin: {
      root: pluginRoot,
      valid: pluginRootValid && rootValidation.ok,
      version,
      validation: rootValidation.status,
      validation_detail: rootValidation.detail,
      active_host: activeHost,
      stable_root: stableRoot,
      stable_status: stable,
    },
    hooks,
    install_state: {
      state_file: stateFile,
      present: receipt.present,
      current: receipt.current,
      recorded: receipt.recorded,
    },
    hosts,
    providers,
    applied,
    plan,
    next_commands: nextCommands,
  };
}

/**
 * Format a concise human-readable setup report for terminal output.
 *
 * @param {ReturnType<typeof runSetup>} result
 */
export function formatSetupReport(result) {
  const lines = [
    `Claude Octopus Setup (${result.mode}) — v${result.plugin.version} [${result.status.toUpperCase()}]`,
    '',
  ];
  const icons = {pass: 'PASS', warn: 'WARN', fail: 'FAIL'};
  for (const step of result.plan) {
    lines.push(`  [${icons[step.status]}] ${step.id}: ${step.summary}`);
  }

  const detectedHosts = result.hosts.filter(h => h.detected);
  lines.push('');
  lines.push(
    `Hosts: ${detectedHosts.length > 0 ? detectedHosts.map(h => h.label).join(', ') : 'none detected'}`,
  );

  const detectedProviders = result.providers.filter(p => p.found);
  lines.push(
    `Providers: ${detectedProviders.length > 0 ? detectedProviders.map(p => p.label).join(', ') : 'none detected'}`,
  );

  if (result.applied.errors.length > 0) {
    lines.push('');
    lines.push('Apply errors:');
    for (const err of result.applied.errors) {
      lines.push(`  - ${err}`);
    }
  }

  if (result.applied.warnings && result.applied.warnings.length > 0) {
    lines.push('');
    lines.push('Apply warnings:');
    for (const warning of result.applied.warnings) {
      lines.push(`  - ${warning}`);
    }
  }

  lines.push('');
  lines.push('Next commands:');
  for (const cmd of result.next_commands) {
    lines.push(`  ${cmd}`);
  }
  return lines.join('\n');
}

const HELP_TEXT = [
  'Usage: node runtime/setup.mjs [--check] [--json] [--non-interactive] [--apply] [--allow-ephemeral] [--probe] [--help]',
  '',
  'Deterministic <60-second Claude Octopus onboarding and readiness check.',
  'Read-only by default (zero writes to HOME/TMPDIR unless --apply is passed).',
  '',
  'Options:',
  '  --check            Read-only readiness inspection (default)',
  '  --apply            Link stable plugin root and record install-state receipt',
  '  --allow-ephemeral  Allow --apply from an ephemeral npx/npm cache directory (not recommended)',
  '  --json             Emit deterministic JSON report',
  '  --non-interactive  Run without interactive prompts',
  '  --probe            Probe detected provider CLI versions',
  '  -h, --help         Show this help text',
].join('\n');

/**
 * Parse CLI arguments for runtime/setup.mjs.
 *
 * @param {string[]} argv
 */
export function parseSetupArgs(argv) {
  const opts = {
    json: false,
    check: false,
    apply: false,
    allowEphemeral: false,
    nonInteractive: false,
    probeVersion: false,
    help: false,
    unknown: /** @type {string[]} */ ([]),
  };

  for (const arg of argv) {
    switch (arg) {
      case '--json': opts.json = true; break;
      case '--check': opts.check = true; break;
      case '--apply': opts.apply = true; break;
      case '--allow-ephemeral': opts.allowEphemeral = true; break;
      case '--non-interactive': opts.nonInteractive = true; break;
      case '--probe': opts.probeVersion = true; break;
      case '-h':
      case '--help': opts.help = true; break;
      default: opts.unknown.push(arg); break;
    }
  }
  return opts;
}

/**
 * Execute the setup CLI and return a POSIX exit code.
 *
 * @param {string[]} [argv]
 * @param {NodeJS.ProcessEnv} [env]
 * @param {{ stdout?: (line: string) => void, stderr?: (line: string) => void, includeWellKnown?: boolean, nodeVersion?: string, pluginRoot?: string, platform?: string }} [io]
 */
export function runSetupCli(argv = [], env = process.env, io = {}) {
  const stdout = io.stdout || (line => console.log(line));
  const stderr = io.stderr || (line => console.error(line));
  const parsed = parseSetupArgs(argv);

  if (parsed.help) {
    stdout(HELP_TEXT);
    return 0;
  }
  if (parsed.unknown.length > 0) {
    stderr(`Unknown setup option(s): ${parsed.unknown.join(', ')}\nRun with --help for usage.`);
    return 2;
  }
  if (parsed.apply && parsed.check) {
    stderr('Cannot combine --apply with --check.');
    return 2;
  }

  const result = runSetup({
    env,
    platform: io.platform,
    apply: parsed.apply,
    allowEphemeral: parsed.allowEphemeral,
    check: parsed.check || !parsed.apply,
    nonInteractive: parsed.nonInteractive,
    probeVersion: parsed.probeVersion,
    includeWellKnown: io.includeWellKnown,
    nodeVersion: io.nodeVersion,
    pluginRoot: io.pluginRoot,
  });

  if (parsed.json) {
    stdout(JSON.stringify(result, null, 2));
  } else {
    stdout(formatSetupReport(result));
  }

  return result.status === 'error' ? 1 : 0;
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = runSetupCli(process.argv.slice(2), process.env);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
