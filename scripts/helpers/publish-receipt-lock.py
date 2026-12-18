#!/usr/bin/env python3
"""Publish without replacement, or atomically exchange two existing entries."""

import ctypes
import errno
import os
import sys


# Linux UAPI syscall numbers for the Node distribution architectures.
LINUX_RENAMEAT2 = {
    ("x86_64", 8): 316,
    ("i386", 4): 353,
    ("i486", 4): 353,
    ("i586", 4): 353,
    ("i686", 4): 353,
    ("aarch64", 8): 276,
    ("armv6l", 4): 382,
    ("armv7l", 4): 382,
    ("armv8l", 4): 382,
    ("ppc64le", 8): 357,
    ("ppc64", 8): 357,
    ("riscv64", 8): 276,
    ("s390x", 8): 347,
    ("loongarch64", 8): 276,
}


def linux_rename(libc, source, destination, flags):
    at_fdcwd = -100
    rename = getattr(libc, "renameat2", None)
    if rename is not None:
        rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        return rename(at_fdcwd, source, at_fdcwd, destination, flags)

    # Older musl versions lack the wrapper even when the kernel supports it.
    abi = (os.uname().machine, ctypes.sizeof(ctypes.c_void_p))
    number = LINUX_RENAMEAT2.get(abi)
    if number is None:
        raise OSError(errno.ENOTSUP, "Flagged rename unavailable for this Linux ABI")
    syscall = libc.syscall
    syscall.argtypes = [ctypes.c_long]
    syscall.restype = ctypes.c_long
    return syscall(number, ctypes.c_int(at_fdcwd), ctypes.c_char_p(source),
                   ctypes.c_int(at_fdcwd), ctypes.c_char_p(destination), ctypes.c_uint(flags))


def publish(source, destination, exchange=False):
    libc = ctypes.CDLL(None, use_errno=True)
    source = os.fsencode(source)
    destination = os.fsencode(destination)
    if sys.platform == "linux":
        result = linux_rename(libc, source, destination, 2 if exchange else 1)
    elif sys.platform == "darwin":
        rename_swap, rename_excl = 2, 4
        rename = getattr(libc, "renamex_np", None)
        if rename is None:
            raise OSError(errno.ENOTSUP, "Flagged rename unavailable")
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        result = rename(source, destination, rename_swap if exchange else rename_excl)
    else:
        raise OSError(errno.ENOTSUP, "Flagged rename unavailable")
    if result != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


if __name__ == "__main__":
    arguments = sys.argv[1:]
    exchange = arguments[:1] == ["--exchange"]
    if exchange:
        arguments = arguments[1:]
    try:
        publish(*arguments, exchange=exchange)
    except (TypeError, AttributeError) as error:
        sys.exit(str(error))
    except OSError as error:
        if error.errno in (errno.EEXIST, errno.ENOTEMPTY):
            sys.exit(75)
        if error.errno in (errno.EINVAL, errno.ENOSYS, errno.ENOTSUP):
            sys.stderr.write(str(error) + "\n")
            sys.exit(76)
        sys.exit(str(error))
