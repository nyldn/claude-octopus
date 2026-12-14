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
 * @param {string} directory
 * @param {boolean} [create]
 * @param {string} [boundary]
 * @returns {string}
 */
export function checkDirectory(directory, create = false, boundary = '') {
  const dir = path.resolve(directory);
  if (boundary) {
    const base = fs.realpathSync(path.resolve(boundary));
    const resolvedDir = path.resolve(dir);
    const rel = path.relative(path.resolve(boundary), resolvedDir);
    if (rel.startsWith('..') || path.isAbsolute(rel)) {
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
  return fs.realpathSync(dir);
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
  const fd = fs.openSync(target, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
  try {
    return JSON.parse(decoder.decode(fs.readFileSync(fd)), (_, value) =>
      value && typeof value === 'object' && !Array.isArray(value)
        ? Object.assign(Object.create(null), value) : value);
  } finally { fs.closeSync(fd); }
}

const ownerPrefix = 'owner-' + hostname + '-';
const staleEmptyLockMs = 300_000;

/** @param {string} lock @param {string} owner */
function takeOver(lock, owner) {
  try {
    if (!fs.lstatSync(lock).isDirectory()) throw Error('Unsafe lock: ' + lock);
    const entries = fs.readdirSync(lock);
    if (entries.length !== 1 || !entries[0].startsWith(ownerPrefix)) return false;
    const stale = entries[0];
    const match = /^([1-9][0-9]*)(?:-[a-f0-9-]{36})?$/.exec(stale.slice(ownerPrefix.length));
    if (!match) return false;
    try { process.kill(Number(match[1]), 0); return false; }
    catch (error) { if (errorCode(error) !== 'ESRCH') return false; }
    // Claim the exact dead owner's entry. Renaming the whole lock here could
    // steal a successor's lock if another reclaimer won while we were paused.
    fs.renameSync(path.join(lock, stale), path.join(lock, owner));
    return true;
  } catch (error) {
    if (errorCode(error) === 'ENOENT') return false;
    throw error;
  }
}

/** @param {string} lock */
function reclaimStaleEmpty(lock) {
  const guard = lock + '.reclaim';
  try { fs.mkdirSync(guard, {mode: 0o700}); }
  catch (error) {
    if (errorCode(error) !== 'EEXIST') throw error;
    try {
      const stat = fs.lstatSync(guard);
      if (stat.isDirectory() && Date.now() - stat.mtimeMs > staleEmptyLockMs) {
        fs.rmdirSync(guard);
      }
    } catch {}
    return false;
  }
  try {
    const stat = fs.lstatSync(lock, {throwIfNoEntry: false});
    if (!stat) return true;
    if (!stat.isDirectory()) throw Error('Unsafe lock: ' + lock);
    if (Date.now() - stat.mtimeMs <= staleEmptyLockMs) return false;
    if (fs.readdirSync(lock).length !== 0) return false;
    fs.rmdirSync(lock);
    return true;
  } catch (error) {
    if (['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(errorCode(error) || '')) return false;
    throw error;
  } finally {
    try { fs.rmdirSync(guard); } catch {}
  }
}

/** @param {string} lock */
function acquire(lock) {
  // Match Bash _octo_lifecycle_lock's owner-<host>-<pid> name so both runtimes
  // can reclaim each other's crashed locks without stealing an in-progress lock.
  const owner = ownerPrefix + process.pid;
  for (let attempt = 0; ; attempt++) {
    try {
      fs.mkdirSync(lock, {mode: 0o700});
      try { fs.mkdirSync(path.join(lock, owner), {mode: 0o700}); }
      catch (error) {
        try { fs.rmdirSync(lock); } catch {}
        throw error;
      }
      return;
    } catch (error) {
      if (errorCode(error) !== 'EEXIST') throw error;
      if (takeOver(lock, owner)) return;
      if (reclaimStaleEmpty(lock)) continue;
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
  const boundary = options.boundary || '';
  const target = checkPath(file, true, boundary);
  const lock = target + '.lock';
  let temp = '';
  acquire(lock);
  try {
    let previous;
    try { previous = readJson(target, options); }
    catch (error) { if (errorCode(error) !== 'ENOENT') throw error; }
    const bytes = Buffer.from(JSON.stringify(change(previous)) + '\n');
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
    checkPath(file, false, boundary);
    fs.renameSync(temp, target);
    temp = '';
    if (process.platform !== 'win32') fs.chmodSync(target, 0o600);
  } finally {
    try { if (temp) fs.unlinkSync(temp); }
    finally {
      const retired = path.join(path.dirname(lock), '.octo-lock-' + process.pid + '-' + randomUUID());
      fs.renameSync(lock, retired);
      fs.rmSync(retired, {recursive:true, force:true});
    }
  }
}
