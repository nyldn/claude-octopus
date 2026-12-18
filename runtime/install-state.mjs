// @ts-check
import fs from 'node:fs';
import {canonicalRealpath, detectHostRuntime, installedRoot} from './host-runtime.mjs';
import {profile, hookProfile, version} from './config.mjs';
import {childPath, homeDir} from './platform.mjs';
import {JsonNumber, readJson, updateJson} from './json-store.mjs';

/** @param {NodeJS.ProcessEnv} env */
export function receiptPath(env) {
  return env.OCTOPUS_INSTALL_STATE_FILE || childPath(homeDir(env), '.claude-octopus/install-state.json');
}

/** @param {NodeJS.ProcessEnv} [env] */
export function snapshot(env = process.env) {
  const host = env.OCTOPUS_HOST || detectHostRuntime(installedRoot, env);
  const candidate = (host === 'codex' ? env.CODEX_PLUGIN_ROOT : host === 'claude' ? env.CLAUDE_PLUGIN_ROOT : env.CLAUDE_PLUGIN_ROOT || env.CODEX_PLUGIN_ROOT) || installedRoot;
  const root = canonicalRealpath(candidate) || candidate;
  const context = profile(env);
  return {host, plugin_version: version(root), plugin_root: root,
    stable_root: env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env), '.claude-octopus/plugin'),
    install_scope: env.OCTOPUS_INSTALL_SCOPE || 'user', context_profile: context,
    hook_profile: hookProfile(env)};
}

/** @param {unknown} value */
function object(value) { return value !== null && typeof value === 'object' && !Array.isArray(value) && !(value instanceof JsonNumber); }

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
export function installState(args, env = process.env) {
  const action = args[0] || 'show';
  if (!['show','status','--json','record'].includes(action)) {
    console.error('Unknown install-state action: ' + action); return 2;
  }
  if (args.length > 1) { console.error('Usage: orchestrate.sh install-state [show|record]'); return 2; }
  const expected = snapshot(env);
  const file = receiptPath(env);
  if (action === 'record') {
    /** @type {{ cleanupPaths: string[], writtenPath?: string }} */
    const report = {cleanupPaths: []};
    const rc = record(expected, file, report);
    if (rc === 0) console.log('Install state recorded at ' + file);
    if (report.writtenPath) console.error('Install state recorded at ' + report.writtenPath + ' but the configured destination changed');
    for (const retained of report.cleanupPaths) console.error('Retired install-state lock could not be removed: ' + retained);
    return rc;
  }
  let state;
  try { state = readJson(file); } catch {}
  const recorded = object(state?.hosts) ? state.hosts[expected.host] ?? null : null;
  const current = state?.schema === 2 && object(state.hosts) && Object.entries(expected).every(([key,val]) => recorded?.[key] === val);
  console.log(JSON.stringify({schema: 2, current, state_file: file, expected, recorded}));
  return 0;
}

/**
 * @param {ReturnType<typeof snapshot>} entry @param {string} file
 * @param {{ cleanupPaths: string[], writtenPath?: string }} report
 */
export function record(entry, file, report) {
  if (!/^[A-Za-z0-9._-]+$/.test(entry.host)) return 2;
  let rootIsDir = false;
  try { rootIsDir = Boolean(fs.statSync(entry.plugin_root, {throwIfNoEntry: false})?.isDirectory()); } catch {}
  if (!rootIsDir) return 4;
  try {
    updateJson(file, state => {
      if (state === undefined) state = {schema: 2, hosts: Object.create(null)};
      const schemaVersion = state?.schema instanceof JsonNumber ? Number(state.schema.literal) : state?.schema;
      if (schemaVersion === 1 && typeof state.host === 'string') {
        const {schema, host, recorded, ...legacy} = state;
        state = {schema: 2, hosts: Object.assign(Object.create(null), {[host]: legacy})};
      } else if (schemaVersion !== 2 || !object(state.hosts)) {
        throw Error('Invalid install state');
      }
      state.hosts[entry.host] = {...entry, recorded_at: new Date().toISOString().replace(/\.\d{3}Z$/, 'Z')};
      return state;
    }, undefined, {preserveNumbers:true, cleanupPaths:report.cleanupPaths});
    return 0;
  } catch (error) {
    if (error && typeof error === 'object' && 'writtenPath' in error && typeof error.writtenPath === 'string') {
      report.writtenPath = error.writtenPath;
    }
    return error && typeof error === 'object' && 'exitCode' in error
      ? Number(/** @type {{ exitCode?: number }} */ (error).exitCode) || 5
      : 5;
  }
}
