// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {randomUUID} from 'node:crypto';

const decoder = new TextDecoder('utf-8', {fatal: true});
const hostname = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
const pause = new Int32Array(new SharedArrayBuffer(4));

/**
 * @typedef {{ writeSync: typeof fs.writeSync, fsyncSync: typeof fs.fsyncSync }} StoreIo
 */

/** @param {unknown} error @returns {string | undefined} */
function errorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/**
 * Resolve a directory for reading/writing. When `boundary` is provided, every
 * component strictly beneath `boundary` must be a real directory (not a symlink).
 * Without `boundary`, symlinked ancestors such as `/home -> /var/home` or a
 * dotfile-managed `~/.claude-octopus` are followed cleanly, matching Bash.
 *
 * @param {string} dir
 * @param {boolean} [create]
 * @param {string} [boundary]
 * @returns {string}
 */
export function checkDirectory(dir, create = false, boundary = '') {
  if (boundary) {
    const base = fs.realpathSync.native(boundary);
    const rel = path.relative(boundary, dir);
    if (rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel)) {
      throw Error('Unsafe directory outside boundary: ' + dir);
    }
    let current = base;
    for (const component of rel.split(path.sep).filter(Boolean)) {
      current = path.join(current, component);
      if (create) {
        try { fs.mkdirSync(current, {mode: 0o700}); }
        catch (error) { if (errorCode(error) !== 'EEXIST') throw error; }
      }
      const stat = fs.lstatSync(current);
      if (!stat.isDirectory()) throw Error('Unsafe directory: ' + current);
    }
    return current;
  }
  if (create) {
    fs.mkdirSync(dir, {recursive: true, mode: 0o700});
  }
  const stat = fs.statSync(dir);
  if (!stat.isDirectory()) throw Error('Unsafe directory: ' + dir);
  return fs.realpathSync.native(dir);
}

/** @param {string} target @param {boolean} [create] @param {string} [boundary] @returns {string} */
function checkPath(target, create = false, boundary = '') {
  const realParent = checkDirectory(path.dirname(target), create, boundary);
  const realTarget = path.join(realParent, path.basename(target));
  const stat = fs.lstatSync(realTarget, {throwIfNoEntry: false});
  if (stat && !stat.isFile()) throw Error('Unsafe JSON target: ' + target);
  return realTarget;
}

/** @param {string} file @param {{ boundary?: string }} [options] */
export function readJson(file, options = {}) {
  const target = checkPath(file, false, options.boundary || '');
  return parseJson(readText(target));
}

/** @param {string} target */
function readText(target) {
  const fd = fs.openSync(target, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
  try { return decoder.decode(fs.readFileSync(fd)); }
  finally { fs.closeSync(fd); }
}

/** @param {string} source */
function parseJson(source) {
  return JSON.parse(source, (_, value) =>
    value && typeof value === 'object' && !Array.isArray(value)
      ? Object.assign(Object.create(null), value) : value);
}

const ownerPrefix = 'owner-' + hostname + '-';

/** @param {string} lock @param {string} owner */
function takeOver(lock, owner) {
  try {
    if (!fs.lstatSync(lock).isDirectory()) throw Error('Unsafe lock: ' + lock);
    const entries = fs.readdirSync(lock);
    if (entries.length !== 1 || !entries[0].startsWith(ownerPrefix)) return false;
    const stale = entries[0];
    const match = /^([1-9][0-9]*)(?:-[a-f0-9-]{36})?$/.exec(stale.slice(ownerPrefix.length));
    if (!match) return false;
    const marker = path.join(lock, stale);
    if (!fs.lstatSync(marker).isDirectory() || fs.readdirSync(marker).length) return false;
    try { process.kill(Number(match[1]), 0); return false; }
    catch (error) { if (errorCode(error) !== 'ESRCH') return false; }
    // Claim the exact dead owner's entry. Renaming the whole lock here could
    // steal a successor's lock if another reclaimer won while we were paused.
    fs.renameSync(marker, path.join(lock, owner));
    return true;
  } catch (error) {
    if (errorCode(error) === 'ENOENT') return false;
    throw error;
  }
}

/** @param {string} lock */
function acquire(lock) {
  // Match Bash _octo_lifecycle_lock's owner-<host>-<pid> name so both runtimes
  // can reclaim each other's crashed locks without stealing an in-progress lock.
  const owner = ownerPrefix + process.pid;
  const marker = path.join(lock, owner);
  for (let attempt = 0; ; attempt++) {
    try {
      fs.mkdirSync(lock, {mode: 0o700});
      try { fs.mkdirSync(marker, {mode: 0o700}); }
      catch (error) {
        try { fs.rmdirSync(lock); } catch {}
        throw error;
      }
      return marker;
    } catch (error) {
      if (errorCode(error) !== 'EEXIST') throw error;
      if (takeOver(lock, owner)) return marker;
      // Bash publishes its owner after mkdir. Even an old empty lock may
      // belong to a suspended creator, so only a known dead owner permits takeover.
      if (attempt >= 100) throw Object.assign(Error('JSON store is locked'), {exitCode: 6});
      Atomics.wait(pause, 0, 0, 20);
    }
  }
}

/**
 * @param {string} file
 * @param {(previous: any) => any} change
 * @param {StoreIo} [io]
 * @param {{ boundary?: string }} [options]
 */
export function updateJson(file, change, io = fs, options = {}) {
  replaceText(file, source => JSON.stringify(change(source === undefined ? undefined : parseJson(source))) + '\n',
    io, options.boundary || '', '.lock');
}

/**
 * Change one top-level setting without rounding unrelated numbers through JS.
 * Native Windows has no setup-state.py writer. Leave a migrated POSIX flock
 * file untouched and coordinate Windows writers under a separate name.
 * @param {string} file @param {string} key @param {string} value
 */
export function updateWindowsSetting(file, key, value) {
  replaceText(file, (source = '{}') => {
    const config = JSON.parse(source);
    if (!config || typeof config !== 'object' || Array.isArray(config)) throw Error('Invalid user configuration');
    const encoded = JSON.stringify(value);
    if (!Object.hasOwn(config, key)) {
      const comma = Object.keys(config).length ? ',' : '';
      return source.replace(/}\s*$/, () => comma + JSON.stringify(key) + ':' + encoded + '}\n');
    }

    // JSON.parse validated the syntax. Skip quoted strings and nested containers
    // while locating the requested value, including escaped property names.
    let depth = 0, start = -1, end = -1;
    for (const match of source.matchAll(/"(?:\\.|[^"\\])*"\s*:?|[{}\[\],]/g)) {
      const token = match[0];
      if (depth === 1 && token.endsWith(':') && JSON.parse(token.slice(0,-1)) === key) {
        if (start !== -1) throw Error('Duplicate setting: ' + key);
        start = match.index + token.length;
      }
      if (depth === 1 && start !== -1 && end === -1 && (token === ',' || token === '}')) end = match.index;
      if (token === '{' || token === '[') depth++;
      if (token === '}' || token === ']') depth--;
    }
    if (start < 0 || end <= start) throw Error('Unable to locate setting: ' + key);
    return source.slice(0,start) + encoded + source.slice(end);
  }, fs, '', '.node-lock');
}

/**
 * @param {string} file
 * @param {(source?: string) => string} change
 * @param {StoreIo} io
 * @param {string} boundary
 * @param {string} suffix
 */
function replaceText(file, change, io, boundary, suffix) {
  const target = checkPath(file, true, boundary);
  const lock = target + suffix;
  let temp = '';
  const marker = acquire(lock);
  const claim = fs.lstatSync(marker, {bigint:true});
  function ownsLock() {
    const current = fs.lstatSync(marker, {bigint:true, throwIfNoEntry:false});
    return current?.dev === claim.dev && current.ino === claim.ino && fs.readdirSync(lock).length === 1;
  }
  try {
    let previous;
    if (checkPath(file, false, boundary) !== target) throw Error('JSON destination changed while locking');
    try { previous = readText(target); }
    catch (error) { if (errorCode(error) !== 'ENOENT') throw error; }
    const bytes = Buffer.from(change(previous));
    const candidate = path.join(path.dirname(target), '.octopus-' + randomUUID());
    const fd = fs.openSync(candidate, 'wx', 0o600);
    temp = candidate;
    try {
      let offset = 0;
      while (offset < bytes.length) {
        const written = io.writeSync(fd, bytes, offset, bytes.length - offset);
        if (!written) throw Error('Short JSON write');
        offset += written;
      }
      io.fsyncSync(fd);
    } finally { fs.closeSync(fd); }
    if (checkPath(file, false, boundary) !== target) throw Error('JSON destination changed during write');
    if (!ownsLock()) throw Error('JSON lock ownership changed during write');
    fs.renameSync(temp, target);
    temp = '';
    if (process.platform !== 'win32') fs.chmodSync(target, 0o600);
  } finally {
    try { if (temp) fs.unlinkSync(temp); }
    finally {
      if (ownsLock()) {
        const retired = path.join(path.dirname(lock), '.octo-lock-' + process.pid + '-' + randomUUID());
        fs.renameSync(lock, retired);
        fs.rmSync(retired, {recursive:true, force:true});
      }
    }
  }
}
