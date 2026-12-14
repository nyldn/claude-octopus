// @ts-check
import path from 'node:path';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {canonicalRealpath, detectHostRuntime, installedRoot} from './host-runtime.mjs';
import {homeDir} from './platform.mjs';
import {readJson, updateJson} from './json-store.mjs';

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
  try { return manifestVersion(root); } catch { return 'unknown'; }
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [project] */
export function statePath(env = process.env, project = env.OCTOPUS_STATE_PROJECT_ROOT || process.cwd()) {
  if (env.OCTOPUS_WORKFLOW_STATE_DIR) return env.OCTOPUS_WORKFLOW_STATE_DIR + '/state.json';
  const home = env.HOME || (process.platform === 'win32' ? homeDir(env) : env.PWD || process.cwd());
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
function profileFile(env) { return path.join(homeDir(env), '.claude-octopus/user-config.json'); }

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

/** @param {NodeJS.ProcessEnv} env */
function snapshotProfile(env) {
  if (!claudeContext(env)) return '';
  const dir = env.CLAUDE_CONFIG_DIR;
  const profile = dir ? dir.replace(/\/+$/, '') || '/' : '';
  const suffix = profile && profile !== homeDir(env).replace(/\/$/, '') + '/.claude'
    ? '-' + createHash('sha256').update(profile).digest('hex') : '';
  const file = env.CLAUDE_PLUGIN_DATA
    ? path.join(env.CLAUDE_PLUGIN_DATA, 'user-config.json')
    : path.join(path.dirname(profileFile(env)), 'plugin-user-config' + suffix + '.json');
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
    // Existing POSIX writers share a persistent flock on user-config.json.lock.
    // Use their transaction when available so mixed runtimes serialize updates.
    const request = JSON.stringify({schema_version:1, action:'legacy-update', key:'context_profile', value:action});
    const helper = process.platform !== 'win32' ? spawnSync('python3',
      [path.join(installedRoot,'scripts/helpers/setup-state.py'),'--input','-'], {input:request, env}) : null;
    if (!helper || errorCode(helper.error) === 'ENOENT') {
      updateJson(profileFile(env), value => {
        if (value !== undefined && (!value || typeof value !== 'object' || Array.isArray(value))) throw Error('Invalid user configuration');
        return {...value, context_profile: action};
      });
    } else if (helper.status !== 0) {
      console.error('Unable to persist context profile: ' + action);
      return 1;
    }
    console.log('context profile: ' + action);
  }
  return 0;
}
