#!/usr/bin/env python3
"""Reconcile a completed Parallel worktree using data from the wave monitor."""

import fcntl
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

COMMIT_ID = re.compile(rb"[a-f0-9]{40}(?:[a-f0-9]{24})?")
INVOCATION_ID = re.compile(rb"run-results\.[A-Za-z0-9]+")


def open_regular(path, flags):
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise ValueError(f"not a regular file: {path}")
    return fd


def reconcile(git_path, project, package, branch, base, request):
    if not re.fullmatch(r"WP-[1-9][0-9]*", package):
        raise ValueError("invalid package identity")
    with os.fdopen(open_regular(request, os.O_RDONLY), "rb") as receipt:
        fields = receipt.read(256).split()
    base = base.encode("ascii")
    if (len(fields) != 2 or not COMMIT_ID.fullmatch(base)
            or not COMMIT_ID.fullmatch(fields[0]) or not INVOCATION_ID.fullmatch(fields[1])):
        raise ValueError("invalid completion identity")
    commit, owner = fields

    project = Path(project).resolve(strict=True)
    worktree = project.parent / f".octo-worktree-{project.name}-{package}"
    package_dir = project / ".octo" / "parallel" / package

    def git(directory, *args):
        return subprocess.check_output([
            git_path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
            "-C", directory, *args,
        ], stderr=subprocess.DEVNULL)

    # Use the same lock as launch admission and never hold it in a Git child.
    with os.fdopen(open_regular(package_dir / ".launch.lock", os.O_RDWR), "r+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if not worktree.exists() and not worktree.is_symlink():
            return
        with os.fdopen(open_regular(package_dir / ".done", os.O_RDONLY), "rb") as marker:
            completion = marker.read(256).split()
        if (len(completion) != 3 or completion[0] != b"cleanup"
                or not COMMIT_ID.fullmatch(completion[1]) or not INVOCATION_ID.fullmatch(completion[2])):
            raise ValueError("cannot confirm the current completion marker")
        if completion[2] != owner:
            return  # A newer run owns this checkout and its cleanup decision.
        if completion[1] != commit:
            raise ValueError("completion marker references a different commit")
        if branch == "-":
            raise ValueError("saved work breakdown has no package branch")

        def git_path_at(directory, option):
            value = git(directory, "rev-parse", option)[:-1]
            return (directory / os.fsdecode(value)).resolve(strict=True)

        if (worktree.is_symlink()
                or git_path_at(worktree, "--show-toplevel") != worktree
                or git_path_at(worktree, "--git-common-dir") != git_path_at(project, "--git-common-dir")
                or git(worktree, "symbolic-ref", "--quiet", "HEAD")[:-1]
                != os.fsencode(f"refs/heads/{branch}")
                or git(worktree, "rev-parse", "--verify", "HEAD").strip() != commit
                or commit == base):
            raise ValueError("worktree no longer matches the completed package")
        git(worktree, "merge-base", "--is-ancestor", base, commit)

        status = git(worktree, "status", "--porcelain", "--untracked-files=normal", "--ignored")
        entries = git(worktree, "ls-files", "-v", "-z").split(b"\0")
        if status or any(entry[:1].upper() == b"S" or entry[:1].islower() for entry in entries):
            raise ValueError("worktree contains local work or hidden index entries")
        git(project, "worktree", "remove", worktree)


if __name__ == "__main__":
    try:
        reconcile(*sys.argv[1:])
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Deferred cleanup skipped: {error}")
