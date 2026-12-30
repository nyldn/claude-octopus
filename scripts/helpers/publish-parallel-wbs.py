#!/usr/bin/env python3
"""Publish a Parallel work breakdown without truncating its saved plan."""

import ctypes
import errno
import fcntl
import json
import os
from pathlib import Path
import re
from runpy import run_path
import shutil
import stat
import struct
import sys
import tempfile


POSIX_ACL_ACCESS = 'system.posix_acl_access'
NO_POSIX_ACL = (errno.ENODATA, errno.ENOTSUP) if sys.platform == 'linux' else ()


def extended_attributes(path):
    try:
        return set(os.listxattr(path))
    except OSError as exc:
        if exc.errno in (errno.ENOTSUP, errno.EOPNOTSUPP):
            return set()
        raise


def publish_wbs(wbs_path, original, write):
    """Stage a complete update and preserve the existing plan's access settings."""
    if original is not None:
        if not stat.S_ISREG(original.st_mode) or original.st_nlink != 1:
            raise OSError('saved WBS must be a regular file with a single hard link')
        # Replacing the directory entry alone does not check access to the plan.
        # On macOS, copying the existing ACL also requires read access.
        access = os.O_RDWR if sys.platform == 'darwin' else os.O_WRONLY
        try:
            writable = os.open(wbs_path, access | os.O_NOFOLLOW | os.O_NONBLOCK)
        except PermissionError as exc:
            if sys.platform == 'darwin':
                raise OSError('read and write access to the saved WBS is required on macOS') from exc
            raise OSError('write access to the saved WBS is required') from exc
        try:
            opened = os.fstat(writable)
            if not os.path.samestat(original, opened) or opened.st_nlink != 1:
                raise OSError('saved WBS changed during publication; retry with the current plan')
        finally:
            os.close(writable)

    published = False
    try:
        with tempfile.TemporaryDirectory(dir=wbs_path.parent, prefix='.wbs.') as staging:
            staged = Path(staging) / wbs_path.name
            write(staged)
            publish_staged_wbs(wbs_path, staged, original)
            published = True
    except OSError as exc:
        if not published:
            raise
        print(f"WARNING: saved WBS but could not clean up staging: {exc}", file=sys.stderr)


def directory_group_can_publish(path, info):
    shared_access = stat.S_IWGRP | stat.S_IXGRP
    if info.st_mode & shared_access != shared_access:
        return False
    if sys.platform != 'linux':
        return True
    try:
        acl = os.getxattr(path, POSIX_ACL_ACCESS)
    except OSError as exc:
        if exc.errno in NO_POSIX_ACL:
            return True
        raise

    # Linux stores the ACL mask in st_mode's group bits. The owning
    # group's effective access also requires the ACL_GROUP_OBJ entry.
    for tag, permissions, _ in struct.iter_unpack('<HHI', acl[4:]):
        if tag == 0x04:  # ACL_GROUP_OBJ
            return permissions & 0o3 == 0o3  # write and search
    raise OSError(errno.EINVAL, 'plan directory ACL has no owning group entry', path)


def open_publication_lock(lock_path, staging_dir, original):
    flags = os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        return os.open(lock_path, flags)
    except FileNotFoundError:
        pass

    # Prepare the lock's permissions before making its name visible. An
    # interrupted or competing writer must not leave a half-initialized lock.
    descriptor, candidate = tempfile.mkstemp(dir=staging_dir, prefix='.publish-')
    try:
        publisher_uid = os.geteuid()
        staging_group = os.fstat(descriptor).st_gid
        owner, group = -1, staging_group
        if original is not None and original.st_uid != publisher_uid:
            owner, group = original.st_uid, original.st_gid
        owner_mode = stat.S_IRUSR | stat.S_IWUSR
        parent = lock_path.parent.stat()
        if directory_group_can_publish(lock_path.parent, parent):
            # A shared directory need not have setgid inheritance.
            if (group == parent.st_gid or publisher_uid == 0 or
                    parent.st_gid == os.getegid() or parent.st_gid in os.getgroups()):
                group = parent.st_gid
                owner_mode |= stat.S_IRGRP | stat.S_IWGRP
        if sys.platform == 'linux':
            # chmod would make any inherited named ACL entries effective
            # when it raises the ACL mask for the owning group.
            try:
                os.removexattr(descriptor, POSIX_ACL_ACCESS)
            except OSError as exc:
                if exc.errno not in NO_POSIX_ACL:
                    raise
        if owner != -1 or group != staging_group:
            os.fchown(descriptor, owner, group)
        os.fchmod(descriptor, owner_mode)

        publish_exclusive = run_path(str(Path(__file__).with_name('publish-receipt-lock.py')))['publish']
        try:
            publish_exclusive(candidate, lock_path)
        except FileExistsError:
            # Another publisher installed its lock first. Use that inode.
            pass
        except OSError as exc:
            if exc.errno in (errno.EINVAL, errno.ENOSYS, errno.ENOTSUP, errno.EOPNOTSUPP):
                raise OSError(
                    exc.errno, 'filesystem does not support exclusive lock installation', lock_path,
                ) from exc
            raise
    finally:
        os.close(descriptor)
    return os.open(lock_path, flags)


def publish_staged_wbs(wbs_path, staged, original):
    # Keep a stable sibling file so replacing the plan preserves the lock
    # and publishing only requires write and search access to its directory.
    lock_path = wbs_path.with_name(f'.publish-{wbs_path.name}.lock')
    lock = open_publication_lock(lock_path, staged.parent, original)
    try:
        opened = os.fstat(lock)
        if not stat.S_ISREG(opened.st_mode) or opened.st_nlink != 1 or opened.st_size != 0:
            raise OSError(
                errno.EINVAL, 'WBS publication lock must be an empty regular file with one link', lock_path,
            )
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise BlockingIOError('another WBS publication is in progress; retry with the current plan') from exc
        current = lock_path.lstat()
        if not os.path.samestat(opened, current) or current.st_nlink != 1 or current.st_size != 0:
            raise OSError('WBS publication lock changed; retry with the current plan')

        if original is None:
            if os.path.lexists(wbs_path):
                raise FileExistsError('a WBS was saved during publication; retry with the current plan')
        else:
            preserve_metadata(wbs_path, staged, original)
        os.replace(staged, wbs_path)
    finally:
        try:
            os.close(lock)
        except OSError as exc:
            print(f'WARNING: could not close the WBS publication lock: {exc}', file=sys.stderr)


def copy_darwin_acl(native, source, destination):
    native.acl_get_fd.argtypes = [ctypes.c_int]
    native.acl_get_fd.restype = ctypes.c_void_p
    native.acl_init.argtypes = [ctypes.c_int]
    native.acl_init.restype = ctypes.c_void_p
    native.acl_set_fd.argtypes = [ctypes.c_int, ctypes.c_void_p]
    native.acl_set_fd.restype = ctypes.c_int
    native.acl_free.argtypes = [ctypes.c_void_p]
    native.acl_to_text.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ssize_t)]
    native.acl_to_text.restype = ctypes.c_void_p

    def read_acl(fd):
        ctypes.set_errno(0)
        acl = native.acl_get_fd(fd)
        if not acl and ctypes.get_errno() == errno.ENOENT:
            acl = native.acl_init(0)
        if not acl:
            raise OSError(ctypes.get_errno(), 'could not read WBS ACL')
        return acl

    def acl_text(acl):
        length = ctypes.c_ssize_t()
        text = native.acl_to_text(acl, ctypes.byref(length))
        if not text:
            raise OSError(ctypes.get_errno(), 'could not inspect WBS ACL')
        try:
            return ctypes.string_at(text, length.value)
        finally:
            native.acl_free(text)

    original_acl = read_acl(source)
    try:
        if native.acl_set_fd(destination, original_acl) != 0:
            raise OSError(ctypes.get_errno(), 'could not set the staged WBS ACL')
        copied_acl = read_acl(destination)
        try:
            if acl_text(copied_acl) != acl_text(original_acl):
                raise OSError('the staged WBS ACL differs from the saved plan')
        finally:
            native.acl_free(copied_acl)
    finally:
        native.acl_free(original_acl)


def preserve_metadata(wbs_path, staged, original):
    if sys.platform == 'darwin':
        native = ctypes.CDLL(None, use_errno=True)
        copyfile = native.copyfile
        copyfile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint]
        copyfile_metadata = 7
        with open(wbs_path, 'rb', opener=open_regular_plan) as source, staged.open('rb') as destination:
            if copyfile(os.fsencode(wbs_path), os.fsencode(staged), None, copyfile_metadata) != 0:
                code = ctypes.get_errno()
                raise OSError(code, os.strerror(code), wbs_path)
            # copyfile can keep inherited staging entries. Replace the full
            # ACL, including when the saved plan has no entries.
            copy_darwin_acl(native, source.fileno(), destination.fileno())
    else:
        copied = staged.stat()
        if (copied.st_uid, copied.st_gid) != (original.st_uid, original.st_gid):
            os.chown(staged, original.st_uid, original.st_gid)
        os.chmod(staged, stat.S_IMODE(original.st_mode))
        if hasattr(os, 'listxattr'):
            # Linux exposes POSIX access ACLs as extended attributes.
            source_attrs = extended_attributes(wbs_path)
            staged_attrs = extended_attributes(staged)
            for name in staged_attrs - source_attrs:
                os.removexattr(staged, name)
            for name in source_attrs:
                value = os.getxattr(wbs_path, name)
                if name not in staged_attrs or os.getxattr(staged, name) != value:
                    os.setxattr(staged, name, value)
    # Check the source first: a metadata copy may have seen an intervening edit.
    # ctime tracks ACL and other metadata changes. Ignore atime from reads.
    current = os.lstat(wbs_path)
    if not os.path.samestat(original, current) or (
        current.st_mode, current.st_uid, current.st_gid, current.st_nlink, current.st_size,
        current.st_mtime_ns, current.st_ctime_ns,
    ) != (
        original.st_mode, original.st_uid, original.st_gid, original.st_nlink, original.st_size,
        original.st_mtime_ns, original.st_ctime_ns,
    ):
        raise OSError('saved WBS changed during publication; retry with the current plan')
    copied = staged.stat()
    if (copied.st_uid, copied.st_gid, stat.S_IMODE(copied.st_mode)) != (
        original.st_uid, original.st_gid, stat.S_IMODE(original.st_mode),
    ):
        raise OSError('could not preserve ownership and mode')


def reject_constant(value):
    raise ValueError(f"{value} is not a valid JSON value")


def open_regular_plan(path, flags):
    descriptor = os.open(path, flags | os.O_NONBLOCK)
    if stat.S_ISREG(os.fstat(descriptor).st_mode):
        return descriptor
    os.close(descriptor)
    sys.exit("WBS validation: FAILED - plan must be a regular file")


def validate_wbs(path):
    try:
        with open(path, encoding="utf-8", opener=open_regular_plan) as wbs:
            document = json.load(wbs, parse_constant=reject_constant)
    except FileNotFoundError:
        sys.exit("WBS validation: FAILED - file not found")
    except (OSError, RecursionError, ValueError):
        sys.exit("WBS validation: FAILED - could not read valid JSON")

    packages = document.get("work_packages") if isinstance(document, dict) else None
    if not isinstance(packages, list) or not packages:
        sys.exit("WBS validation: FAILED - work_packages must be a nonempty list")

    id_pattern = re.compile(r"WP-[1-9][0-9]*")
    package_ids = set()
    for package in packages:
        package_id = package.get("id") if isinstance(package, dict) else None
        if not isinstance(package_id, str) or not id_pattern.fullmatch(package_id):
            sys.exit("WBS validation: FAILED - each work package needs a WP-N ID")
        if package_id in package_ids:
            sys.exit(f"WBS validation: FAILED - duplicate package ID {package_id}")
        package_ids.add(package_id)
        dependencies = package.get("dependencies", [])
        if not isinstance(dependencies, list) or any(
            not isinstance(dep, str) or not id_pattern.fullmatch(dep) for dep in dependencies
        ):
            sys.exit(f"WBS validation: FAILED - {package_id} dependencies must be a list of WP-N IDs")


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        validate_wbs(Path(sys.argv[2]))
        print('WBS validation: PASSED')
        return
    try:
        wbs_path = Path(sys.argv[1]).resolve()
        wbs_path.parent.mkdir(parents=True, exist_ok=True)
        try:
            original = wbs_path.stat()
        except FileNotFoundError:
            original = None

        def write(staged):
            with staged.open('wb') as f:
                shutil.copyfileobj(sys.stdin.buffer, f)
            validate_wbs(staged)

        publish_wbs(wbs_path, original, write)
    except (OSError, RuntimeError) as exc:
        sys.exit(f"WBS publication: FAILED - could not save the plan: {exc}")


if __name__ == '__main__':
    main()
