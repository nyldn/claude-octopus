// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {
  canonicalRealpath,
  contained,
  detectHostRuntime,
  getHostRuntimeDiagnostic,
  installedRoot,
} from './host-runtime.mjs';
import {childPath, codexHome, homeDir, isWindows, resolveStateDir} from './platform.mjs';
import {hookProfile, profile, version} from './config.mjs';
import {receiptPath, snapshot} from './install-state.mjs';
import {readJson} from './json-store.mjs';
import {stableStatus, validateRoot} from './plugin-root.mjs';
import {detectAllProviders, probeVersion, resolveExecutable} from './provider-detect.mjs';

export const SUPPORTED_NODE_CATEGORIES = Object.freeze([
  'installation', 'config', 'providers', 'cache', 'hooks', 'state',
]);
const SUPPORTED_CATEGORY_SET = new Set(SUPPORTED_NODE_CATEGORIES);

const PASS_ROOT_DETAIL = 'manifest, runtime, and typed references are valid';

/**
 * @typedef {'pass' | 'warn' | 'fail' | 'info'} CheckStatus
 * @typedef {{ name: string, category: string, status: CheckStatus, message: string, detail: string }} DoctorCheck
 * @typedef {{
 *   schema_version: '10.0',
 *   summary: { passed: number, warnings: number, failures: number, info: number, total: number, exit_code: number },
 *   results: DoctorCheck[],
 * }} DoctorReport
 */

/** @param {string} [host] */
function normalizeHostId(host) {
  if (!host) return '';
  const lowered = host.trim().toLowerCase().replaceAll('_', '-');
  /** @type {Record<string, string>} */
  const aliases = {
    claude: 'claude-code',
    'claude-code': 'claude-code',
    codex: 'codex',
    'codex-cli': 'codex',
    cursor: 'cursor',
    factory: 'factory',
    'factory-droid': 'factory',
    droid: 'factory',
    opencode: 'opencode',
    kilo: 'opencode',
    'opencode-kilo': 'opencode',
    copilot: 'copilot-cli',
    'copilot-cli': 'copilot-cli',
    'github-copilot': 'copilot-cli',
    'github-copilot-cli': 'copilot-cli',
    gemini: 'gemini-cli',
    'gemini-cli': 'gemini-cli',
    qwen: 'qwen-code',
    'qwen-code': 'qwen-code',
    devin: 'devin',
    pi: 'pi',
    omp: 'pi',
    'pi-omp': 'pi',
    windsurf: 'windsurf',
    cline: 'cline',
    antigravity: 'antigravity',
    agy: 'antigravity',
    goose: 'goose',
    kiro: 'kiro',
    zed: 'zed',
    amp: 'amp',
    junie: 'junie',
    jules: 'jules',
  };
  return aliases[lowered] || '';
}

/** Fallback host adapter file/dir requirements when config/adapters.json is absent. */
/** @type {Readonly<Record<string, { files: readonly string[], dirs: readonly string[] }>>} */
const FALLBACK_HOST_ADAPTER_SPECS = Object.freeze({
  'claude-code': {files: ['.claude-plugin/plugin.json', 'hooks/claude-hooks.json'], dirs: ['skills']},
  codex: {files: ['.codex-plugin/plugin.json'], dirs: ['codex-skills']},
  cursor: {files: ['.cursor-plugin/plugin.json'], dirs: []},
  factory: {files: ['adapters/factory/.factory-plugin/plugin.json'], dirs: ['adapters/factory']},
  opencode: {files: ['opencode.json', 'config/adapters.json'], dirs: []},
});

/**
 * Validate host adapter manifests and required files/directories for `--host <name>`.
 * Never blindly echoes pass; returns `fail` for unknown host IDs or missing/corrupt files.
 *
 * @param {string} pluginRoot
 * @param {string} rawHost
 * @returns {{ status: CheckStatus, message: string, detail: string }}
 */
function validateHostAdapter(pluginRoot, rawHost) {
  const normalizedHost = normalizeHostId(rawHost);
  if (!normalizedHost) {
    return {
      status: 'fail',
      message: `Unknown host adapter: ${rawHost}`,
      detail: 'Run "octopus adapt --list" to see supported hosts',
    };
  }

  const resolvedRoot = canonicalRealpath(pluginRoot);
  if (!resolvedRoot) {
    return {
      status: 'fail',
      message: `Host adapter '${normalizedHost}' cannot be validated: plugin root is inaccessible`,
      detail: pluginRoot,
    };
  }

  /** @type {string[]} */
  const requiredFiles = [];
  /** @type {string[]} */
  const requiredDirs = [];

  let adapterRecord = null;
  const hasAdaptersRegistry = contained(resolvedRoot, 'config/adapters.json', 'file');
  if (hasAdaptersRegistry) {
    try {
      const raw = fs.readFileSync(path.join(resolvedRoot, 'config/adapters.json'), 'utf8').replace(/^\uFEFF/, '');
      const parsed = JSON.parse(raw);
      if (parsed && Array.isArray(parsed.adapters)) {
        adapterRecord = parsed.adapters.find((/** @type {any} */ entry) => entry?.id === normalizedHost) || null;
      }
    } catch {
      return {
        status: 'fail',
        message: `Host adapter '${normalizedHost}' check failed: config/adapters.json is invalid JSON`,
        detail: path.join(resolvedRoot, 'config/adapters.json'),
      };
    }
  }

  if (adapterRecord) {
    if (Array.isArray(adapterRecord.manifest_paths)) {
      for (const rel of adapterRecord.manifest_paths) {
        if (typeof rel === 'string' && rel) requiredFiles.push(rel);
      }
    }
    if (typeof adapterRecord.hooks_manifest === 'string' && adapterRecord.hooks_manifest) {
      requiredFiles.push(adapterRecord.hooks_manifest);
    }
    if (typeof adapterRecord.context_file === 'string' && adapterRecord.context_file) {
      requiredFiles.push(adapterRecord.context_file);
    }
    if (typeof adapterRecord.skills_dir === 'string' && adapterRecord.skills_dir) {
      requiredDirs.push(adapterRecord.skills_dir);
    }
    if (!requiredFiles.length && !requiredDirs.length) {
      requiredFiles.push('config/adapters.json');
    }
  } else {
    const fallback = FALLBACK_HOST_ADAPTER_SPECS[normalizedHost];
    if (fallback) {
      requiredFiles.push(...fallback.files);
      requiredDirs.push(...fallback.dirs);
    } else {
      return {
        status: 'fail',
        message: hasAdaptersRegistry
          ? `Host adapter '${normalizedHost}' validation failed: missing registry record in config/adapters.json`
          : `Host adapter '${normalizedHost}' validation failed: missing config/adapters.json`,
        detail: path.join(resolvedRoot, 'config/adapters.json'),
      };
    }
  }

  /** @type {string[]} */
  const checked = [];
  /** @type {string[]} */
  const issues = [];

  for (const rel of requiredFiles) {
    checked.push(rel);
    if (!contained(resolvedRoot, rel, 'file')) {
      issues.push(`missing file ${rel}`);
      continue;
    }
    if (rel.endsWith('.json')) {
      try {
        const raw = fs.readFileSync(path.join(resolvedRoot, rel), 'utf8').replace(/^\uFEFF/, '');
        const parsed = JSON.parse(raw);
        if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
          issues.push(`invalid JSON object in ${rel}`);
        }
      } catch {
        issues.push(`invalid JSON in ${rel}`);
      }
    }
  }

  for (const rel of requiredDirs) {
    checked.push(rel);
    if (!contained(resolvedRoot, rel, 'directory')) {
      issues.push(`missing directory ${rel}`);
    }
  }

  if (issues.length > 0) {
    return {
      status: 'fail',
      message: `Host adapter '${normalizedHost}' validation failed: ${issues.join(', ')}`,
      detail: resolvedRoot,
    };
  }

  return {
    status: 'pass',
    message: `Host adapter '${normalizedHost}' files and manifests valid (${checked.length} checked)`,
    detail: checked.join(', '),
  };
}

function doctorUsage() {
  return [
    'Usage: octopus doctor [CATEGORY] [--category <category>] [--host <host>] [--verbose] [--json] [--live]',
    '',
    'Supported Node categories:',
    `  ${SUPPORTED_NODE_CATEGORIES.join(' ')}`,
    '',
    'Options:',
    '  --category <cat>  Run checks for a single supported Node category',
    '  --host <host>     Inspect adapter readiness for a specific host',
    '  -v, --verbose     Include details for passing checks',
    '  --json            Emit the Doctor 2.0 JSON contract (schema_version 10.0)',
    '  --live            Run bounded live provider CLI version probes',
    '  -h, --help        Show this help',
  ].join('\n');
}

/**
 * Pure read-only diagnostics runner. Performs zero filesystem writes.
 *
 * @param {{
 *   category?: string,
 *   hostFilter?: string,
 *   live?: boolean,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   nodeVersion?: string,
 * }} [options]
 * @returns {DoctorReport}
 */
export function runDoctor(options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const nodeVersion = options.nodeVersion || process.versions.node;
  const categoryFilter = options.category || '';
  if (categoryFilter && !SUPPORTED_CATEGORY_SET.has(categoryFilter)) {
    throw Error(
      `Unsupported doctor category in Node runtime: ${categoryFilter}. ` +
      `Supported categories: ${SUPPORTED_NODE_CATEGORIES.join(', ')}`,
    );
  }
  if (options.hostFilter && categoryFilter && categoryFilter !== 'installation') {
    throw Error(
      `--host cannot be combined with doctor category '${categoryFilter}'. ` +
      `Select 'installation' or omit the category to validate host adapter '${options.hostFilter}'.`,
    );
  }
  const live = Boolean(options.live);
  const win = isWindows(platform);

  /** @type {DoctorCheck[]} */
  const results = [];
  /** @param {string} name @param {string} category @param {CheckStatus} status @param {string} message @param {string} [detail] */
  const add = (name, category, status, message, detail = '') => {
    if (categoryFilter && category !== categoryFilter) return;
    results.push({name, category, status, message, detail});
  };

  const snap = snapshot(env);
  const pluginRoot = snap.plugin_root;
  const stableRoot = snap.stable_root;
  const detectedHost = env.OCTOPUS_HOST || detectHostRuntime(installedRoot, env);

  // ── installation ────────────────────────────────────────────────────────
  if (!categoryFilter || categoryFilter === 'installation') {
    const rootValidation = validateRoot(pluginRoot, detectedHost, platform);
    add(
      'plugin-root',
      'installation',
      rootValidation === PASS_ROOT_DETAIL ? 'pass' : 'fail',
      rootValidation === PASS_ROOT_DETAIL ? `Plugin root valid: ${pluginRoot}` : `Plugin root invalid: ${rootValidation}`,
      pluginRoot,
    );

    const ver = snap.plugin_version || version(pluginRoot);
    add(
      'plugin-version',
      'installation',
      ver && ver !== 'unknown' ? 'pass' : 'warn',
      ver && ver !== 'unknown' ? `Claude Octopus v${ver}` : 'Plugin version could not be determined',
      `Manifest root: ${pluginRoot}`,
    );

    add(
      'host-runtime',
      'installation',
      'pass',
      `Detected host runtime: ${detectedHost}`,
      `platform=${platform}, runtime=node`,
    );

    const sStatus = stableStatus(pluginRoot, stableRoot, detectedHost, platform);
    if (sStatus === 'ok' || sStatus === 'shim') {
      add('stable-plugin-root', 'installation', 'pass', `Stable plugin root resolves (${sStatus})`, stableRoot);
    } else if (sStatus === 'missing') {
      add('stable-plugin-root', 'installation', 'info', 'Stable plugin root not yet created', `Run: octopus repair --apply (${stableRoot})`);
    } else {
      add('stable-plugin-root', 'installation', 'warn', `Stable plugin root status: ${sStatus}`, `Run: octopus repair --apply (${stableRoot})`);
    }

    const rPath = receiptPath(env);
    let receipt = null;
    try { receipt = readJson(rPath); } catch {}
    if (!receipt) {
      add('install-state', 'installation', 'info', 'Install state receipt absent', rPath);
    } else {
      const recorded = receipt?.hosts && typeof receipt.hosts === 'object' ? receipt.hosts[snap.host] : null;
      const isCurrent = receipt?.schema === 2 && recorded &&
        Object.entries(snap).every(([k, v]) => recorded[k] === v);
      add(
        'install-state',
        'installation',
        isCurrent ? 'pass' : 'warn',
        isCurrent ? `Install state current for ${snap.host}` : `Install state stale or mismatched for ${snap.host}`,
        rPath,
      );
    }

    // Native Windows compatibility readiness
    const major = Number(nodeVersion.split('.')[0]);
    const winDiag = getHostRuntimeDiagnostic(pluginRoot, env, platform);
    if (major >= 20 && winDiag.windowsReady) {
      add(
        'windows-readiness',
        'installation',
        'pass',
        'Native Windows Node 20+ runtime and safety guard ready',
        `node=v${nodeVersion}, launcher=bin/octopus.cmd, guard=runtime/hooks/guard.mjs, commands=${winDiag.availableCommandFiles.join(',')}`,
      );
    } else {
      const issues = [];
      if (major < 20) issues.push(`Node v${nodeVersion} < 20`);
      if (winDiag.missingRuntimeFile) issues.push(`missing ${winDiag.missingRuntimeFile}`);
      if (!winDiag.hasCmdLauncher) issues.push('missing bin/octopus.cmd');
      if (!winDiag.hasGuardMjs) issues.push('missing runtime/hooks/guard.mjs');
      for (const cmdFile of winDiag.missingCommandFiles) {
        issues.push(`missing ${cmdFile}`);
      }
      add(
        'windows-readiness',
        'installation',
        win ? 'fail' : 'warn',
        `Windows compatibility incomplete: ${issues.join(', ')}`,
        winDiag.root,
      );
    }

    if (options.hostFilter) {
      const adapterCheck = validateHostAdapter(pluginRoot, options.hostFilter);
      add(
        'host-adapter',
        'installation',
        adapterCheck.status,
        adapterCheck.message,
        adapterCheck.detail,
      );
    }
  }

  // ── config (core runtime & system tools) ────────────────────────────────
  if (!categoryFilter || categoryFilter === 'config') {
    const major = Number(nodeVersion.split('.')[0]);
    add(
      'node-runtime',
      'config',
      major >= 20 ? 'pass' : 'fail',
      major >= 20 ? `Node.js v${nodeVersion} meets >=20 requirement` : `Node.js v${nodeVersion} is below required >=20`,
      process.execPath,
    );

    const bashPath = resolveExecutable('bash', {env, platform, includeWellKnown: false});
    add(
      'bash-cli',
      'config',
      bashPath ? 'pass' : win ? 'info' : 'warn',
      bashPath ? `Bash available: ${bashPath}` : win ? 'Bash not on PATH (Node runtime handles core commands natively)' : 'Bash not found on PATH',
      bashPath || 'Install Git Bash or WSL for Bash-only workflows',
    );

    const gitPath = resolveExecutable('git', {env, platform});
    add(
      'git-cli',
      'config',
      gitPath ? 'pass' : 'warn',
      gitPath ? `Git available: ${gitPath}` : 'Git not found on PATH',
      gitPath || 'Install Git for repository context and state-path hashing',
    );

    const jqPath = resolveExecutable('jq', {env, platform});
    add(
      'jq-cli',
      'config',
      jqPath ? 'pass' : win ? 'info' : 'warn',
      jqPath ? `jq available: ${jqPath}` : win ? 'jq not found (optional under Node runtime)' : 'jq not found on PATH',
      jqPath || 'Node runtime parses JSON natively without jq',
    );

    add(
      'context-profile',
      'config',
      'pass',
      `Context profile: ${profile(env)} (hooks: ${hookProfile(env)})`,
      `host=${detectedHost}`,
    );
  }

  // ── providers ───────────────────────────────────────────────────────────
  if (!categoryFilter || categoryFilter === 'providers') {
    const detected = detectAllProviders({
      env,
      platform,
      probeVersion: live,
      timeoutMs: 3000,
    });
    for (const item of detected) {
      const checkName = item.id === 'cursor-agent' || item.id === 'ollama'
        ? item.id
        : `${item.id}-cli`;
      if (item.found) {
        if (live && !item.versionOk) {
          add(
            checkName,
            'providers',
            'fail',
            `${item.label} found at ${item.path} but version probe failed`,
            item.probeError || 'Version probe returned non-zero status',
          );
        } else {
          const verSuffix = item.version ? ` (v${item.version})` : '';
          add(
            checkName,
            'providers',
            'pass',
            `${item.label} available${verSuffix}`,
            item.path,
          );
        }
      } else {
        add(
          checkName,
          'providers',
          'info',
          `${item.label} not installed`,
          `Binary '${item.binary}' not found on PATH`,
        );
      }
    }
  }

  // ── cache ───────────────────────────────────────────────────────────────
  if (!categoryFilter || categoryFilter === 'cache') {
    /** @type {Array<[string, string]>} */
    const cacheDirs = [
      ['claude', env.OCTOPUS_CLAUDE_CACHE_DIR || childPath(homeDir(env, platform), '.claude/plugins/cache/nyldn-plugins/octo', platform)],
      ['codex', env.OCTOPUS_CODEX_CACHE_DIR || childPath(codexHome(env, platform), 'plugins/cache/nyldn-plugins/claude-octopus', platform)],
    ];
    for (const [hostName, cacheDir] of cacheDirs) {
      const realDir = canonicalRealpath(cacheDir);
      if (!realDir) {
        add(`cache-${hostName}`, 'cache', 'info', `${hostName} plugin cache absent`, cacheDir);
        continue;
      }
      /** @type {string[]} */
      let versions = [];
      try {
        versions = fs.readdirSync(realDir, {withFileTypes: true})
          .filter(e => e.isDirectory() && /^\d+\.\d+\.\d+$/.test(e.name))
          .map(e => e.name)
          .sort((a, b) => a.localeCompare(b, 'en', {numeric: true}));
      } catch {}
      if (!versions.length) {
        add(`cache-${hostName}`, 'cache', 'info', `${hostName} plugin cache has no versions`, cacheDir);
        continue;
      }
      const newest = versions[versions.length - 1];
      const detail = validateRoot(path.join(realDir, newest), hostName, platform);
      add(
        `cache-${hostName}`,
        'cache',
        detail === PASS_ROOT_DETAIL ? 'pass' : 'fail',
        detail === PASS_ROOT_DETAIL
          ? `${hostName} newest cached version v${newest} is valid (${versions.length} cached)`
          : `${hostName} cached version v${newest} failed validation: ${detail}`,
        path.join(cacheDir, newest),
      );
    }
  }

  // ── hooks ───────────────────────────────────────────────────────────────
  if (!categoryFilter || categoryFilter === 'hooks') {
    const hooksFile = path.join(pluginRoot, 'hooks', 'claude-hooks.json');
    let hooksData = null;
    try {
      hooksData = JSON.parse(fs.readFileSync(hooksFile, 'utf8'));
    } catch {}
    if (
      !hooksData ||
      typeof hooksData !== 'object' ||
      Array.isArray(hooksData) ||
      !hooksData.hooks ||
      typeof hooksData.hooks !== 'object' ||
      Array.isArray(hooksData.hooks)
    ) {
      add('hooks-manifest', 'hooks', 'fail', 'hooks/claude-hooks.json is missing or invalid JSON', hooksFile);
    } else {
      const eventEntries = Object.entries(hooksData.hooks);
      /** @type {string[]} */
      const invalidGroups = [];
      for (const [eventName, groups] of eventEntries) {
        if (!Array.isArray(groups)) {
          invalidGroups.push(`${eventName} (expected array)`);
          continue;
        }
        for (let idx = 0; idx < groups.length; idx++) {
          const group = groups[idx];
          if (!group || typeof group !== 'object' || Array.isArray(group) || !Array.isArray(group.hooks)) {
            invalidGroups.push(`${eventName}[${idx}]`);
          } else if (group.hooks.some((/** @type {unknown} */ entry) => !entry || typeof entry !== 'object' || Array.isArray(entry))) {
            invalidGroups.push(`${eventName}[${idx}].hooks`);
          }
        }
      }

      if (invalidGroups.length > 0) {
        add(
          'hooks-manifest',
          'hooks',
          'fail',
          `Hook manifest contains malformed hook group(s): ${invalidGroups.join(', ')}`,
          hooksFile,
        );
      } else {
        const eventCount = eventEntries.length;
        add('hooks-manifest', 'hooks', 'pass', `Hook manifest valid (${eventCount} events registered)`, hooksFile);
      }

      const preToolEntries = Array.isArray(hooksData.hooks.PreToolUse) ? hooksData.hooks.PreToolUse : [];
      const guardEntry = preToolEntries
        .flatMap((/** @type {unknown} */ g) =>
          g && typeof g === 'object' && !Array.isArray(g) && Array.isArray(/** @type {{ hooks?: unknown[] }} */ (g).hooks)
            ? /** @type {{ hooks: unknown[] }} */ (g).hooks
            : [],
        )
        .find((/** @type {any} */ h) => h && typeof h === 'object' && typeof h.command === 'string' && h.command.includes('guard.sh'));
      if (!guardEntry) {
        add('windows-safety-guard', 'hooks', 'fail', 'PreToolUse guard.sh hook entry missing', hooksFile);
      } else {
        const hasBlock = guardEntry.onFailure === 'block';
        const hasWinGuard = typeof guardEntry.commandWindows === 'string' &&
          guardEntry.commandWindows.includes('runtime/hooks/guard.mjs');
        const guardExists = fs.existsSync(path.join(pluginRoot, 'runtime', 'hooks', 'guard.mjs'));
        // Restrict lookup to PATH only: Claude Code's commandWindows invokes bare `node`.
        const nodePath = resolveExecutable('node', {env, platform, includeWellKnown: false});
        if (!hasBlock || !hasWinGuard || !guardExists) {
          add(
            'windows-safety-guard',
            'hooks',
            'fail',
            'PreToolUse safety guard is missing fail-closed Windows commandWindows wiring',
            `onFailure=${String(guardEntry.onFailure)}, commandWindows=${String(guardEntry.commandWindows)}, guardExists=${String(guardExists)}`,
          );
        } else if (!nodePath) {
          add(
            'windows-safety-guard',
            'hooks',
            'fail',
            'PreToolUse Windows safety guard cannot run: node executable not found on PATH',
            `Install Node.js 20+ on PATH so commandWindows (${guardEntry.commandWindows}) can execute`,
          );
        } else {
          // Verify the version of the PATH-resolved `node` interpreter that the hook will invoke.
          const resolvedNodeReal = canonicalRealpath(nodePath);
          const currentExecReal = canonicalRealpath(process.execPath);
          const sameInterpreter = Boolean(
            resolvedNodeReal &&
            currentExecReal &&
            win === isWindows(process.platform) &&
            (isWindows(process.platform)
              ? resolvedNodeReal.toLowerCase() === currentExecReal.toLowerCase()
              : resolvedNodeReal === currentExecReal),
          );

          if (sameInterpreter) {
            const nodeMajor = Number(nodeVersion.split('.')[0]);
            const nodeVersionOk = Number.isFinite(nodeMajor) && nodeMajor >= 20;
            if (!nodeVersionOk) {
              add(
                'windows-safety-guard',
                'hooks',
                'fail',
                `PreToolUse Windows safety guard cannot run: Node.js v${nodeVersion} is below required >=20`,
                `Install Node.js 20+ on PATH so commandWindows (${guardEntry.commandWindows}) can execute`,
              );
            } else {
              add(
                'windows-safety-guard',
                'hooks',
                'pass',
                'PreToolUse safety guard enforces fail-closed Node runtime on Windows',
                `${guardEntry.commandWindows} (node=${nodePath}, v${nodeVersion})`,
              );
            }
          } else if (live) {
            const probed = probeVersion(nodePath, {
              args: ['--version'],
              timeoutMs: 3000,
              env,
              platform,
            });
            const probedMajor = probed.ok && probed.version ? Number(probed.version.split('.')[0]) : NaN;
            if (!probed.ok || !Number.isFinite(probedMajor)) {
              add(
                'windows-safety-guard',
                'hooks',
                'fail',
                `PreToolUse Windows safety guard cannot run: unable to verify Node.js version at ${nodePath}`,
                probed.error || `Node probe returned unparseable output: ${probed.raw || '(empty)'}`,
              );
            } else if (probedMajor < 20) {
              add(
                'windows-safety-guard',
                'hooks',
                'fail',
                `PreToolUse Windows safety guard cannot run: Node.js v${probed.version} on PATH is below required >=20`,
                `Upgrade Node.js at ${nodePath} to 20+ so commandWindows (${guardEntry.commandWindows}) can execute`,
              );
            } else {
              add(
                'windows-safety-guard',
                'hooks',
                'pass',
                'PreToolUse safety guard enforces fail-closed Node runtime on Windows',
                `${guardEntry.commandWindows} (node=${nodePath}, v${probed.version})`,
              );
            }
          } else {
            add(
              'windows-safety-guard',
              'hooks',
              'warn',
              'PreToolUse Windows safety guard Node executable on PATH is unverified (differs from running Node runtime)',
              `${guardEntry.commandWindows} (PATH node=${nodePath}; run with --live to verify Node.js >=20)`,
            );
          }
        }
      }
    }
  }

  // ── state ───────────────────────────────────────────────────────────────
  if (!categoryFilter || categoryFilter === 'state') {
    const workspaceDir = resolveStateDir(env, platform);
    try {
      const stat = fs.statSync(workspaceDir, {throwIfNoEntry: false});
      if (!stat) {
        const parentDir = path.dirname(workspaceDir);
        let parentWritable = false;
        try {
          fs.accessSync(parentDir, fs.constants.W_OK);
          parentWritable = true;
        } catch {}
        add(
          'state-directory',
          'state',
          parentWritable ? 'info' : 'warn',
          parentWritable ? 'State directory does not exist yet (parent writable)' : 'State directory absent and parent not writable',
          workspaceDir,
        );
      } else if (!stat.isDirectory()) {
        add('state-directory', 'state', 'fail', 'State path exists but is not a directory', workspaceDir);
      } else {
        let writable = false;
        try {
          fs.accessSync(workspaceDir, fs.constants.W_OK);
          writable = true;
        } catch {}
        add(
          'state-directory',
          'state',
          writable ? 'pass' : 'fail',
          writable ? 'State directory accessible and writable' : 'State directory is not writable',
          workspaceDir,
        );
      }
    } catch (error) {
      add(
        'state-directory',
        'state',
        'fail',
        'State directory check failed',
        error instanceof Error ? error.message : String(error),
      );
    }
  }

  let passed = 0;
  let warnings = 0;
  let failures = 0;
  let info = 0;
  for (const row of results) {
    if (row.status === 'pass') passed++;
    else if (row.status === 'warn') warnings++;
    else if (row.status === 'fail') failures++;
    else info++;
  }
  const exit_code = failures > 0 ? 1 : 0;

  return {
    schema_version: '10.0',
    summary: {passed, warnings, failures, info, total: results.length, exit_code},
    results,
  };
}

/**
 * Format a human-readable doctor summary.
 * @param {DoctorReport} report
 * @param {boolean} [verbose]
 */
export function formatDoctorHuman(report, verbose = false) {
  const lines = [
    '═══════════════════════════════════════════════════════════',
    '  Claude Octopus Doctor (Node runtime)',
    '═══════════════════════════════════════════════════════════',
  ];
  const icons = {pass: '✓', warn: '!', fail: '✗', info: 'i'};
  for (const row of report.results) {
    lines.push(`  [${icons[row.status] || 'i'}] (${row.category}) ${row.name}: ${row.message}`);
    if ((verbose || row.status === 'fail' || row.status === 'warn') && row.detail) {
      lines.push(`      ${row.detail}`);
    }
  }
  const s = report.summary;
  lines.push('');
  lines.push(`Summary: ${s.passed} passed, ${s.warnings} warnings, ${s.failures} failures, ${s.info} info (${s.total} total)`);
  return lines.join('\n');
}

/**
 * CLI entry point for `octopus doctor`.
 * @param {string[]} args
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 */
export function doctor(args, env = process.env, platform = process.platform) {
  let category = '';
  let hostFilter = '';
  let verbose = false;
  let jsonOutput = false;
  let live = false;

  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === '--help' || arg === '-h') {
      console.log(doctorUsage());
      return 0;
    }
    if (arg === '--json') {
      jsonOutput = true;
      continue;
    }
    if (arg === '--verbose' || arg === '-v') {
      verbose = true;
      continue;
    }
    if (arg === '--live') {
      live = true;
      verbose = true;
      continue;
    }
    if (arg === '--host') {
      const next = args[++i];
      if (!next || next.startsWith('-')) {
        console.error('Missing value for --host');
        console.error(doctorUsage());
        return 2;
      }
      hostFilter = next;
      continue;
    }
    if (arg.startsWith('--host=')) {
      hostFilter = arg.slice('--host='.length);
      if (!hostFilter) {
        console.error('Missing value for --host');
        console.error(doctorUsage());
        return 2;
      }
      continue;
    }
    if (arg === '--category') {
      const next = args[++i];
      if (!next || next.startsWith('-')) {
        console.error('Missing value for --category');
        console.error(doctorUsage());
        return 1;
      }
      if (!SUPPORTED_CATEGORY_SET.has(next)) {
        console.error(
          `Unsupported doctor category in Node runtime: ${next}. ` +
          `Supported categories: ${SUPPORTED_NODE_CATEGORIES.join(', ')}`,
        );
        return 1;
      }
      if (category) {
        console.error(`Only one doctor category may be selected (got ${category} and ${next}).`);
        console.error(doctorUsage());
        return 2;
      }
      category = next;
      continue;
    }
    if (arg.startsWith('--category=')) {
      const next = arg.slice('--category='.length);
      if (!next) {
        console.error('Missing value for --category');
        console.error(doctorUsage());
        return 1;
      }
      if (!SUPPORTED_CATEGORY_SET.has(next)) {
        console.error(
          `Unsupported doctor category in Node runtime: ${next}. ` +
          `Supported categories: ${SUPPORTED_NODE_CATEGORIES.join(', ')}`,
        );
        return 1;
      }
      if (category) {
        console.error(`Only one doctor category may be selected (got ${category} and ${next}).`);
        console.error(doctorUsage());
        return 2;
      }
      category = next;
      continue;
    }
    if (arg.startsWith('-')) {
      console.error('Unknown doctor option: ' + arg);
      console.error(doctorUsage());
      return 2;
    }
    if (!SUPPORTED_CATEGORY_SET.has(arg)) {
      console.error(
        `Unsupported doctor category in Node runtime: ${arg}. ` +
        `Supported categories: ${SUPPORTED_NODE_CATEGORIES.join(', ')}`,
      );
      return 1;
    }
    if (category) {
      console.error(`Only one doctor category may be selected (got ${category} and ${arg}).`);
      console.error(doctorUsage());
      return 2;
    }
    category = arg;
  }

  let normalizedHost = '';
  if (hostFilter) {
    normalizedHost = normalizeHostId(hostFilter);
    if (!normalizedHost) {
      console.error('Unknown doctor host: ' + hostFilter);
      console.error('Run "octopus adapt --list" to see supported hosts.');
      return 2;
    }
    if (category && category !== 'installation') {
      console.error(
        `--host cannot be combined with category '${category}'. ` +
        `Select category 'installation' or omit the category to validate host adapter '${normalizedHost}'.`,
      );
      console.error(doctorUsage());
      return 2;
    }
  }

  const report = runDoctor({
    category,
    hostFilter: normalizedHost,
    live,
    env,
    platform,
  });

  if (jsonOutput) {
    console.log(JSON.stringify(report));
  } else {
    console.log(formatDoctorHuman(report, verbose));
  }
  return report.summary.exit_code;
}
