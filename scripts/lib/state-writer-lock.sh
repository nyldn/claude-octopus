#!/usr/bin/env bash
# Call from a writer subshell. Its directory descriptor holds the lock until
# the state change is published or the writer exits.
octo_lock_state_writer_directory() {
    exec 9< "$1" || return 1
    python3 -I - "$2" <<'LOCK'
import fcntl
import sys
import time

deadline = time.monotonic() + 10
while True:
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        if time.monotonic() >= deadline:
            sys.exit(f"ERROR: Timed out waiting for the {sys.argv[1]} state writer")
        time.sleep(0.05)
LOCK
}
