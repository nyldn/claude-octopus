#!/usr/bin/env node
// @ts-check
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {main} from '../runtime/cli.mjs';
import {canonicalRealpath, installedRoot} from '../runtime/host-runtime.mjs';

export const NODE_NATIVE_COMMANDS = Object.freeze(new Set([
  'root',
  'version',
  'state-path',
  'profile',
  'install-state',
  'repair',
  'cache-check',
  'check-cache',
  'doctor',
  'adapt',
  'band-state',
  'statusline',
  'map',
  'setup',
  'install',
  'help',
  '--help',
  '-h',
]));

export const BASH_ONLY_COMMANDS = Object.freeze(new Set([
  'session',
  'fleet',
  'guide',
  'explain',
  'capabilities',
  'security-audit',
  'handoff',
  'agent-summary',
  'summary',
]));

const NODE_NATIVE_DISPLAY_LIST = [
  'root',
  'version',
  'state-path',
  'profile',
  'install-state',
  'repair',
  'cache-check',
  'doctor',
  'adapt',
  'band-state',
  'statusline',
  'map',
  'setup',
  'install',
  'help',
];

/**
 * Detect whether the environment indicates Git Bash, MSYS, MinGW, or Cygwin.
 *
 * @param {NodeJS.ProcessEnv} [env]
 * @returns {boolean}
 */
export function isGitBashEnv(env = process.env) {
  return Boolean(env.MSYSTEM || /^(msys|cygwin|mingw)/i.test(env.OSTYPE || ''));
}

/**
 * Under Git Bash / MSYS / Cygwin, translate POSIX `HOME` via `cygpath -am -- <HOME>`
 * so `bin/octopus.mjs` and `bin/octopus` address the exact same state directory.
 *
 * @param {NodeJS.ProcessEnv} [env]
 * @param {typeof spawnSync} [spawn]
 * @returns {string}
 */
export function resolveGitBashHome(env = process.env, spawn = spawnSync) {
  if (env.OCTOPUS_BASH_HOME) return env.OCTOPUS_BASH_HOME;
  if (!isGitBashEnv(env) || !env.HOME) return '';
  const result = spawn('cygpath', ['-am', '--', env.HOME], {encoding: 'utf8', shell: false, env});
  if (result.error || result.status !== 0) return '';
  return String(result.stdout || '').trim();
}

/**
 * Cross-platform npm CLI entrypoint for `@nyldn/octopus` (`octopus` / `octo`).
 * Runs all Node-native commands directly via `runtime/cli.mjs` with zero Bash
 * dependency on both Windows and POSIX. Delegates Bash-only workflow commands
 * to `bin/octopus` on POSIX, or exits 78 with WSL guidance on native Windows.
 *
 * @param {string[]} [args]
 * @param {{
 *   platform?: string,
 *   env?: NodeJS.ProcessEnv,
 *   stderr?: (line: string) => void,
 *   nodeVersion?: string,
 *   spawn?: typeof spawnSync,
 * }} [options]
 * @returns {number}
 */
export function runBinCli(args = [], options = {}) {
  const platform = options.platform || process.platform;
  const env = options.env || process.env;
  const stderr = options.stderr || (line => console.error(line));
  const nodeVersion = options.nodeVersion || process.versions.node;
  const spawn = options.spawn || spawnSync;
  const major = Number.parseInt(String(nodeVersion || '').replace(/^v/, '').split('.')[0] || '0', 10);

  if (!Number.isFinite(major) || major < 20) {
    stderr(`octopus requires Node.js 20 or newer (found v${nodeVersion || 'unknown'}).`);
    return 1;
  }

  const syncGitBashHome = () => {
    const bashHome = resolveGitBashHome(env, spawn);
    if (bashHome && !env.OCTOPUS_BASH_HOME) {
      env.OCTOPUS_BASH_HOME = bashHome;
    }
    if (bashHome && env === process.env && !process.env.OCTOPUS_BASH_HOME) {
      process.env.OCTOPUS_BASH_HOME = bashHome;
    }
  };

  const command = args[0] || 'help';

  if (NODE_NATIVE_COMMANDS.has(command)) {
    syncGitBashHome();
    if (env === process.env && !process.env.PLUGIN_DIR) {
      process.env.PLUGIN_DIR = installedRoot;
    }
    return main(args);
  }

  if (BASH_ONLY_COMMANDS.has(command)) {
    if (platform === 'win32') {
      stderr(
        `octopus ${command} is a Bash-only workflow command and requires WSL on Windows.\n` +
        `Run it inside WSL (for example: \`wsl octopus ${command}\`), or use a native Windows Node command:\n` +
        `  ${NODE_NATIVE_DISPLAY_LIST.join(', ')}`,
      );
      return 78;
    }
    const bashEntry = path.join(installedRoot, 'bin', 'octopus');
    const result = spawn(bashEntry, args, {
      stdio: 'inherit',
      shell: false,
      env: {PLUGIN_DIR: installedRoot, ...env},
    });
    if (result.error) {
      stderr(result.error.message);
      return 1;
    }
    if (result.signal) return 1;
    return result.status ?? 1;
  }

  syncGitBashHome();
  return main(args);
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = runBinCli(process.argv.slice(2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
