// @ts-check
import path from 'node:path';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {canonicalRealpath, detectHostRuntime, installedRoot} from './host-runtime.mjs';
import {childPath, homeDir} from './platform.mjs';
import {readJson, updateWindowsSetting} from './json-store.mjs';

/** @param {unknown} error @returns {string | undefined} */
function errorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/** @param {string} [root] */
export function manifestVersion(root = installedRoot) {
  const resolved = fs.realpathSync.native(root);
  let raw;
  try { raw = fs.readFileSync(path.join(resolved,'.claude-plugin/plugin.json'),'utf8'); }
  catch (error) {
    if (errorCode(error) !== 'ENOENT') throw error;
    raw = fs.readFileSync(path.join(resolved,'.codex-plugin/plugin.json'),'utf8');
  }
  return JSON.parse(raw).version ?? 'unknown';
}

/** @param {string} [root] */
export function version(root = installedRoot) {
  try {
    // Lifecycle snapshots use jq -r followed by shell command substitution.
    const value = manifestVersion(root);
    if (value === false) return 'unknown';
    return typeof value === 'string' ? value.replace(/\n+$/, '') : JSON.stringify(value, null, 2);
  } catch { return 'unknown'; }
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [project] */
export function windowsStatePath(env = process.env, project = env.OCTOPUS_STATE_PROJECT_ROOT || process.cwd()) {
  if (env.OCTOPUS_WORKFLOW_STATE_DIR) return env.OCTOPUS_WORKFLOW_STATE_DIR + '/state.json';
  const home = env.HOME || homeDir(env);
  const workspace = (env.CLAUDE_PLUGIN_DATA || env.CLAUDE_OCTOPUS_WORKSPACE || home + '/.claude-octopus').replace(/^~/, () => home);
  const git = spawnSync('git', ['-C', project, 'config', '--get', 'remote.origin.url'], {encoding: 'utf8', env});
  const remote = git.stdout?.replace(/\n+$/, '') || '';
  const hash = createHash('sha256').update(remote + '|' + (canonicalRealpath(project) || project)).digest('hex');
  return workspace + '/projects/' + hash + '/state.json';
}

/** @param {string} value */
export function normalizeProfile(value) {
  if (['workflow', 'orchestration'].includes(value)) return 'orchestration';
  if (['full', 'all'].includes(value)) return 'full';
  return 'core';
}

/** @param {NodeJS.ProcessEnv} env */
function profileFile(env) { return childPath(homeDir(env), '.claude-octopus/user-config.json'); }

/** @param {unknown} value */
function scalar(value) {
  return value != null && typeof value !== 'object' ? String(value).replace(/\n+$/, '') : '';
}

/** @param {NodeJS.ProcessEnv} env */
function legacyProfiles(env) {
  // Only legacy reads follow a dotfile symlink. Writes still use checkPath.
  try { return readJson(fs.realpathSync.native(profileFile(env))); } catch { return null; }
}

/** @param {NodeJS.ProcessEnv} [env] */
export function profile(env = process.env) {
  return normalizeProfile(env.OCTOPUS_CONTEXT_PROFILE || scalar(legacyProfiles(env)?.context_profile));
}

/** @param {NodeJS.ProcessEnv} env */
function claudeContext(env) {
  if (env.OCTOPUS_HOST) return ['claude','claude-code'].includes(env.OCTOPUS_HOST);
  if (/\/\.codex\/|\/codex-skills/.test(env.CLAUDE_PLUGIN_ROOT || '')) return false;
  // Plugin data and session markers outrank the weak CODEX_HOME hint only.
  const marker = env.CLAUDECODE || env.CLAUDE_PLUGIN_DATA || env.CLAUDE_SESSION_ID;
  return detectHostRuntime('', {...env, CLAUDECODE:marker}) === 'claude';
}

// Keep diagnostics usable in a partial installation without the optional
// mirror reader. Its filename rule hashes raw environment bytes on Linux.
const band = fs.existsSync(new URL('../scripts/band-state.mjs', import.meta.url))
  ? await import('../scripts/band-state.mjs') : null;

/** @param {NodeJS.ProcessEnv} env */
function snapshotProfile(env) {
  if (!claudeContext(env)) return '';
  const name = env.CLAUDE_PLUGIN_DATA ? 'user-config.json' : band?.pluginConfigMirrorName(env, homeDir(env));
  if (!name) return '';
  const file = childPath(env.CLAUDE_PLUGIN_DATA || path.dirname(profileFile(env)), name);
  try {
    if (!fs.lstatSync(path.dirname(file)).isDirectory()) return '';
    const stat = fs.lstatSync(file);
    let legacy;
    try { legacy = fs.statSync(profileFile(env), {throwIfNoEntry:false}); } catch {}
    if (!stat.isFile() || (legacy && stat.dev === legacy.dev && stat.ino === legacy.ino)) return '';
    return scalar(readJson(file)?.hook_profile);
  } catch { return ''; }
}

/** @param {NodeJS.ProcessEnv} env */
export function hookProfile(env) {
  const override = env.OCTOPUS_HOOK_PROFILE || env.OCTOPUS_CONTEXT_PROFILE ||
    env.CLAUDE_PLUGIN_OPTION_HOOK_PROFILE || snapshotProfile(env);
  if (override) return normalizeProfile(override);
  const legacy = legacyProfiles(env);
  return normalizeProfile(scalar(legacy?.hook_profile) || scalar(legacy?.context_profile));
}

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
export function profileCommand(args, env = process.env) {
  const usage = 'Usage: profile.sh [show|core|orchestration|full]';
  const action = args[0] || 'show';
  if (['-h','--help'].includes(action)) { console.log(usage); return 0; }
  if (!['show','status','core','orchestration','full'].includes(action)) {
    console.error('Unknown profile: ' + action); return 2;
  }
  if (args.length > 1) { console.error(usage); return 2; }
  if (action === 'show' || action === 'status') console.log(profile(env));
  else {
    if (process.platform === 'win32') {
      updateWindowsSetting(profileFile(env), 'context_profile', action);
    } else {
      // POSIX writers must use the same persistent flock as setup-state.py.
      const request = JSON.stringify({schema_version:1, action:'legacy-update', key:'context_profile', value:action});
      const helper = spawnSync('python3', [path.join(installedRoot,'scripts/helpers/setup-state.py'),'--input','-'],
        {input:request, env});
      if (errorCode(helper.error) === 'ENOENT') console.error('Saving a context profile requires python3 on POSIX.');
    }
    // Bash checks the persisted value even after a rejected write. An
    // environment override must never make a failed update appear successful.
    if (legacyProfiles(env)?.context_profile !== action) {
      console.error('Unable to persist context profile: ' + action);
      return 1;
    }
    console.log('context profile: ' + action);
  }
  return 0;
}
