#!/usr/bin/env python3
"""Hold the project Markdown writer lock across the state update."""

import fcntl
import os
import stat
import sys
import time


def main():
    path, *command = sys.argv[1:]
    try:
        # An exclusive NFS lock requires a writable descriptor. Honor the
        # workspace's umask or default ACL so a shared group can use one lock.
        descriptor = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o660)
        locked_file = os.fstat(descriptor)
        if not stat.S_ISREG(locked_file.st_mode) or locked_file.st_nlink != 1:
            sys.exit("ERROR: Project state lock must be a regular file with one link")

        deadline = time.monotonic() + 10
        while True:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    sys.exit("ERROR: Timed out waiting for the project state writer")
                time.sleep(0.05)

        current_file = os.stat(path, follow_symlinks=False)
        if not os.path.samestat(locked_file, current_file) or current_file.st_nlink != 1:
            sys.exit("ERROR: Project state lock changed while waiting")
        # The writer inherits the lock and releases it when it exits.
        os.set_inheritable(descriptor, True)
        os.execv(command[0], command)
    except OSError as exc:
        sys.exit(f"ERROR: Could not run the project state writer: {exc.strerror}")


if __name__ == "__main__":
    main()
