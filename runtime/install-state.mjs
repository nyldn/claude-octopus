// @ts-check
import fs from 'node:fs';
import {canonicalRealpath, detectHostRuntime, installedRoot} from './host-runtime.mjs';
import {profile, hookProfile, version} from './config.mjs';
import {childPath, homeDir} from './platform.mjs';
import {JsonNumber, readJson, stringifyWithNumberLiterals, updateJson} from './json-store.mjs';

/** @typedef {{ cleanupPaths: string[], writtenPath?: string, committedPath?: string, lockReleaseError?: string, lockUnsupportedError?: string }} ReceiptReport */

/** @param {NodeJS.ProcessEnv} env */
export function receiptPath(env) {
  return env.OCTOPUS_INSTALL_STATE_FILE || childPath(homeDir(env), '.claude-octopus/install-state.json');
}

/** @param {NodeJS.ProcessEnv} [env] */
export function snapshot(env = process.env) {
  const host = env.OCTOPUS_HOST || detectHostRuntime(installedRoot, env);
  const hostRoot = host === 'codex'
    ? env.CODEX_PLUGIN_ROOT
    : host === 'claude'
      ? env.CLAUDE_PLUGIN_ROOT
      : env.CLAUDE_PLUGIN_ROOT || env.CODEX_PLUGIN_ROOT;
  const candidate = hostRoot || env.PLUGIN_DIR || installedRoot;
  const root = canonicalRealpath(candidate) || candidate;
  const context = profile(env);
  return {host, plugin_version: version(root), plugin_root: root,
    stable_root: env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env), '.claude-octopus/plugin'),
    install_scope: env.OCTOPUS_INSTALL_SCOPE || 'user', context_profile: context,
    hook_profile: hookProfile(env)};
}

/** @param {unknown} value */
function object(value) { return value !== null && typeof value === 'object' && !Array.isArray(value) && !(value instanceof JsonNumber); }

/** @param {unknown} schema */
export function receiptSchema(schema) {
  if (schema instanceof JsonNumber) {
    const literal = schema.literal;
    if (literal.startsWith('-')) return null;
    const [mantissa, rawExp = '0'] = literal.split(/[eE]/);
    const [whole, fraction = ''] = mantissa.split('.');
    const digits = whole + fraction;
    let start = 0;
    while (start < digits.length && digits.charCodeAt(start) === 48) start++;
    if (start === digits.length) return 0;
    let end = digits.length;
    while (end > start && digits.charCodeAt(end - 1) === 48) end--;
    const trimmed = digits.slice(start, end);
    const trailingZeros = digits.length - end;
    const exp = rawExp.startsWith('+') ? rawExp.slice(1) : rawExp;
    const scale = BigInt(exp) - BigInt(fraction.length) + BigInt(trailingZeros);
    if (scale !== 0n) return null;
    if (trimmed === '1') return 1;
    if (trimmed === '2') return 2;
    return null;
  }
  return schema === 1 || schema === 2 ? schema : null;
}

/**
 * Inspect an install-state receipt using exact JSON numeric literal
 * preservation so `install-state show` and `doctor` agree on currency.
 *
 * @param {string} file
 * @param {ReturnType<typeof snapshot>} expected
 * @returns {{ present: boolean, current: boolean, recorded: Record<string, any> | null }}
 */
export function inspectReceipt(file, expected) {
  let state;
  try { state = readJson(file, {preserveNumbers: true}); } catch { return {present: false, current: false, recorded: null}; }
  if (!state) return {present: false, current: false, recorded: null};
  const recorded = object(state?.hosts) ? state.hosts[expected.host] ?? null : null;
  const current = receiptSchema(state?.schema) === 2 && object(state?.hosts) && object(recorded) &&
    Object.entries(expected).every(([key, val]) => recorded[key] === val);
  return {present: true, current, recorded};
}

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
    /** @type {ReceiptReport} */
    const report = {cleanupPaths: []};
    const rc = record(expected, file, report);
    if (rc === 0) console.log('Install state recorded at ' + file);
    if (report.writtenPath) console.error('Install state recorded at ' + report.writtenPath + ' but the configured destination changed');
    if (report.committedPath) console.error('Install state recorded at ' + report.committedPath);
    if (report.lockReleaseError) console.error(report.lockReleaseError);
    if (report.lockUnsupportedError) console.error(report.lockUnsupportedError);
    for (const retained of report.cleanupPaths) console.error('Retired install-state lock could not be removed: ' + retained);
    return rc;
  }
  const {current, recorded} = inspectReceipt(file, expected);
  console.log(stringifyWithNumberLiterals({schema: 2, current, state_file: file, expected, recorded}));
  return 0;
}

/**
 * @param {ReturnType<typeof snapshot>} entry @param {string} file
 * @param {ReceiptReport} report
 */
export function record(entry, file, report) {
  if (!/^[A-Za-z0-9._-]+$/.test(entry.host)) return 2;
  let rootIsDir = false;
  try { rootIsDir = Boolean(fs.statSync(entry.plugin_root, {throwIfNoEntry: false})?.isDirectory()); } catch {}
  if (!rootIsDir) return 4;
  try {
    updateJson(file, state => {
      if (state === undefined) state = {schema: 2, hosts: Object.create(null)};
      const schemaVersion = receiptSchema(state?.schema);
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
    if (error && typeof error === 'object' && 'committedPath' in error && typeof error.committedPath === 'string') {
      report.committedPath = error.committedPath;
    }
    if (error && typeof error === 'object' && 'lockReleaseError' in error && typeof error.lockReleaseError === 'string') {
      report.lockReleaseError = error.lockReleaseError;
    }
    if (error && typeof error === 'object' && 'code' in error && error.code === 'ENOTSUP') {
      report.lockUnsupportedError = error instanceof Error ? error.message : String(error);
    }
    return error && typeof error === 'object' && 'exitCode' in error
      ? Number(/** @type {{ exitCode?: number }} */ (error).exitCode) || 5
      : 5;
  }
}
