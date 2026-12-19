// @ts-check
import path from 'node:path';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {canonicalRealpath, detectHostRuntime, installedRoot} from './host-runtime.mjs';
import {childPath, homeDir, resolveStateDir} from './platform.mjs';
export {resolveStateDir};
import {JsonNumber, parseWithNumberLiterals, readJson, stringifyWithNumberLiterals, updateWindowsSetting} from './json-store.mjs';

/** @param {unknown} error @returns {string | undefined} */
function errorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/** @param {string} literal */
function formatManifestNumber(literal) {
  const sign = literal.startsWith('-') ? '-' : '';
  const [mantissa, exponent = '0'] = literal.slice(sign.length).split(/[eE]/);
  const [whole, fraction = ''] = mantissa.split('.');
  const digits = (whole + fraction).replace(/^0+(?=\d)/,'');
  const scale = BigInt(exponent) - BigInt(fraction.length);
  const adjusted = scale + BigInt(digits.length - 1);
  const decimalLimit = 999_999_999n;
  if (adjusted > decimalLimit) {
    // jq's decimal overflow is printed as the largest finite double.
    return sign + (digits === '0' ? '0E+' + decimalLimit : String(Number.MAX_VALUE));
  }
  if (scale < -decimalLimit) {
    // Match the installed jq's subnormal formatting when available.
    const jq = spawnSync('jq',['-r','.'],{input:literal,encoding:'utf8'});
    if (jq.status === 0) return jq.stdout.trimEnd();
  }
  // jq's decimal formatting retains significant zeros and uses scientific
  // notation for positive scales and adjusted exponents below -6.
  if (scale > 0n || adjusted < -6n) {
    const coefficient = digits.length === 1 ? digits : digits[0] + '.' + digits.slice(1);
    return sign + coefficient + 'E' + (adjusted >= 0n ? '+' : '') + adjusted;
  }
  if (scale === 0n) return sign + digits;
  const point = Number(adjusted) + 1;
  return sign + (point > 0 ? digits.slice(0,point) + '.' + digits.slice(point) : '0.' + '0'.repeat(-point) + digits);
}

/** @param {string} file */
export function readManifestSource(file) {
  // Match jq's handling of a single leading UTF-8 byte order mark.
  return fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
}

/** @param {string} [root] @param {string} [fallback] */
export function manifestVersion(root = installedRoot, fallback) {
  const resolved = fs.realpathSync.native(root);
  let raw;
  try { raw = readManifestSource(path.join(resolved,'.claude-plugin/plugin.json')); }
  catch (error) {
    const code = errorCode(error);
    const lifecycleFallback = fallback !== undefined && ['EACCES','EPERM','ENOTDIR','ELOOP'].includes(code ?? '');
    if (code !== 'ENOENT' && !lifecycleFallback) throw error;
    raw = readManifestSource(path.join(resolved,'.codex-plugin/plugin.json'));
  }
  const manifest = parseWithNumberLiterals(raw);
  if (manifest !== null && (typeof manifest !== 'object' || Array.isArray(manifest) || manifest instanceof JsonNumber)) throw Error('Invalid plugin manifest');
  const value = manifest?.version;
  if (value == null || (value === false && fallback !== undefined)) return fallback ?? 'null';
  if (typeof value === 'string') return value;
  if (value instanceof JsonNumber) return formatManifestNumber(value.literal);
  return stringifyWithNumberLiterals(value, formatManifestNumber, 2);
}

/** @param {string} [root] */
export function version(root = installedRoot) {
  try {
    // Lifecycle snapshots use jq -r followed by shell command substitution.
    return manifestVersion(root, 'unknown').replace(/\n+$/, '');
  } catch { return 'unknown'; }
}

/** @param {NodeJS.ProcessEnv} [env] @param {string} [project] @param {string} [platform] */
export function windowsStatePath(env = process.env, project = env.OCTOPUS_STATE_PROJECT_ROOT || process.cwd(), platform = 'win32') {
  if (env.OCTOPUS_WORKFLOW_STATE_DIR) return childPath(env.OCTOPUS_WORKFLOW_STATE_DIR, 'state.json', platform);
  const workspace = resolveStateDir(env, platform);
  const git = spawnSync('git', ['-C', project, 'config', '--get', 'remote.origin.url'], {encoding: 'utf8', env});
  const remote = git.stdout?.replace(/\n+$/, '') || '';
  const hash = createHash('sha256').update(remote + '|' + (canonicalRealpath(project) || project)).digest('hex');
  return childPath(childPath(workspace, 'projects', platform), childPath(hash, 'state.json', platform), platform);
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
  return value != null && typeof value !== 'object' ? String(value) : '';
}

/** @param {NodeJS.ProcessEnv} env */
function legacyProfiles(env) {
  // Only legacy reads follow a dotfile symlink. Writes still use checkPath.
  try { return readJson(fs.realpathSync.native(profileFile(env))); } catch { return null; }
}

/** @param {NodeJS.ProcessEnv} [env] */
export function profile(env = process.env) {
  return normalizeProfile(env.OCTOPUS_CONTEXT_PROFILE || scalar(legacyProfiles(env)?.context_profile).replace(/\n+$/, ''));
}

/** @param {NodeJS.ProcessEnv} env */
function claudeContext(env) {
  if (env.OCTOPUS_HOST) return ['claude','claude-code'].includes(env.OCTOPUS_HOST);
  if (/\/\.codex\/|\/codex-skills/.test(env.CLAUDE_PLUGIN_ROOT || '')) return false;
  // Plugin data and session markers outrank the weak CODEX_HOME hint only.
  const marker = env.CLAUDECODE || env.CLAUDE_PLUGIN_DATA || env.CLAUDE_SESSION_ID;
  return detectHostRuntime('', {...env, CLAUDECODE:marker}) === 'claude';
}

async function loadBandState() {
  // The mirror reader is optional. Its filename rule hashes raw environment bytes on Linux.
  const file = new URL('../scripts/band-state.mjs', import.meta.url);
  try {
    if (!fs.statSync(file,{throwIfNoEntry:false})) return null;
  } catch (error) {
    if (['ENOENT','ENOTDIR'].includes(errorCode(error) || '')) return null;
    console.error('Cannot read scripts/band-state.mjs: ' + (error instanceof Error ? error.message : String(error)));
    return null;
  }
  try { return await import('../scripts/band-state.mjs'); }
  catch (error) {
    console.error('Cannot load scripts/band-state.mjs: ' + (error instanceof Error ? error.message : String(error)));
    return null;
  }
}

const band = await loadBandState();

/** @param {NodeJS.ProcessEnv} env */
function snapshotProfile(env) {
  if (!claudeContext(env)) return '';
  const name = env.CLAUDE_PLUGIN_DATA ? 'user-config.json' : band?.pluginConfigMirrorName?.(env, homeDir(env));
  if (!name) return '';
  const file = childPath(env.CLAUDE_PLUGIN_DATA || path.dirname(profileFile(env)), name);
  try {
    if (!fs.lstatSync(path.dirname(file)).isDirectory()) return '';
    const stat = fs.lstatSync(file);
    let legacy;
    try { legacy = fs.statSync(profileFile(env), {throwIfNoEntry:false}); } catch {}
    if (!stat.isFile() || (legacy && stat.dev === legacy.dev && stat.ino === legacy.ino)) return '';
    return scalar(readJson(file)?.hook_profile).replace(/\n+$/, '');
  } catch { return ''; }
}

/** @param {NodeJS.ProcessEnv} env */
export function hookProfile(env) {
  const override = env.OCTOPUS_HOOK_PROFILE || env.OCTOPUS_CONTEXT_PROFILE ||
    env.CLAUDE_PLUGIN_OPTION_HOOK_PROFILE || snapshotProfile(env);
  if (override) return normalizeProfile(override);
  const legacy = legacyProfiles(env);
  return normalizeProfile((scalar(legacy?.hook_profile) || scalar(legacy?.context_profile)).replace(/\n+$/, ''));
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
      if (helper.stderr?.length) process.stderr.write(helper.stderr);
    }
    // Bash checks the persisted value even after a rejected write. An
    // environment override must never make a failed update appear successful.
    const saved = legacyProfiles(env)?.context_profile;
    const persisted = process.platform === 'win32' ? saved : scalar(saved).replace(/\n+$/, '');
    if (persisted !== action) {
      console.error('Unable to persist context profile: ' + action);
      return 1;
    }
    console.log('context profile: ' + action);
  }
  return 0;
}
