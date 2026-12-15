#!/usr/bin/env python3
"""Publish a staged receipt lock without replacing an existing claim."""

import ctypes
import errno
import os
import sys


def publish(source, destination):
    libc = ctypes.CDLL(None, use_errno=True)
    source = os.fsencode(source)
    destination = os.fsencode(destination)
    if sys.platform == "linux":
        at_fdcwd = -100
        rename_noreplace = 1
        rename = libc.renameat2
        rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        result = rename(at_fdcwd, source, at_fdcwd, destination, rename_noreplace)
    elif sys.platform == "darwin":
        rename_excl = 4
        rename = libc.renamex_np
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        result = rename(source, destination, rename_excl)
    else:
        raise OSError(errno.ENOTSUP, "Exclusive directory rename unavailable")
    if result != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


if __name__ == "__main__":
    try:
        publish(*sys.argv[1:])
    except (TypeError, AttributeError) as error:
        sys.exit(str(error))
    except OSError as error:
        if error.errno in (errno.EEXIST, errno.ENOTEMPTY):
            sys.exit(75)
        sys.exit(str(error))
