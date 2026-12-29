#!/usr/bin/env python3
"""Read captured workflow report bytes after verifying their digest."""

import hashlib
import os
import re
import shutil
import stat
import sys
import tempfile


IN_MEMORY_BYTES = 1024 * 1024


def main():
    report, expected, *limits = sys.argv[1:]
    try:
        if not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ValueError("missing or invalid SHA-256")
        preview = limits == ["--preview"]
        lines = int(limits[0]) if limits and not preview else None
        if lines is not None and lines < 0:
            raise ValueError("line limit must be nonnegative")
        digest = hashlib.sha256()
        descriptor = os.open(report, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        # Buffer small outputs in memory and spool larger outputs privately.
        # Emit only the captured bytes after checking the complete digest.
        with os.fdopen(descriptor, "rb") as stream, tempfile.SpooledTemporaryFile(max_size=IN_MEMORY_BYTES) as verified:
            if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
                raise ValueError("expected a regular file")
            for chunk in iter(lambda: stream.read(64 * 1024), b""):
                digest.update(chunk)
                if preview:
                    remaining = IN_MEMORY_BYTES - verified.tell()
                    verified.write(chunk[:remaining])
                elif lines is None:
                    verified.write(chunk)
                elif lines:
                    parts = chunk.split(b"\n", min(lines, len(chunk)))
                    lines -= len(parts) - 1
                    end = len(chunk) if lines else len(chunk) - len(parts[-1])
                    verified.write(chunk[:end])
            if stream.tell() == 0 or digest.hexdigest() != expected:
                raise ValueError("report bytes changed")
            if preview and stream.tell() > verified.tell():
                print("Verified preview of the first 1 MiB. The full report is available at its saved path.",
                      file=sys.stderr)
            verified.seek(0)
            shutil.copyfileobj(verified, sys.stdout.buffer)
    except (OSError, ValueError) as error:
        sys.exit(f"Cannot read the validated report: {error}")


if __name__ == "__main__":
    main()
