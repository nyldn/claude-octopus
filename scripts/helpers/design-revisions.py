#!/usr/bin/env python3
"""Read design revision heads or validate and publish a staged legacy store."""
import argparse
from contextlib import contextmanager
from io import BytesIO
import json
import os
from pathlib import Path
import re
import stat
import sys


@contextmanager
def open_design(design):
    info = design.lstat()
    if not stat.S_ISREG(info.st_mode) or "\n" in design.name:
        raise ValueError("invalid design file")
    flags = os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_NOFOLLOW", 0)
    with os.fdopen(os.open(design, flags), "rb") as document:
        opened = os.fstat(document.fileno())
        if not stat.S_ISREG(opened.st_mode) or not os.path.samestat(info, opened):
            raise ValueError("design file changed before it could be read")
        yield document, opened


def branch_identity(branch, symbolic_ref=None):
    if symbolic_ref is not None and (not branch or symbolic_ref != f"refs/heads/{branch}"):
        raise ValueError("symbolic ref does not match the recorded branch")
    if not branch:
        return None
    try:
        branch.encode("utf-8")
    except UnicodeEncodeError as error:
        raise ValueError("Git branch name is not valid UTF-8") from error
    # Older records cannot tell an abbreviated ref or a fallback label from
    # these literal branch names. Keep their history separate.
    if branch.startswith(("heads/", "refs/heads/")) or branch in ("no-branch", "HEAD"):
        return branch, symbolic_ref
    return branch, None


def read_frontmatter(document):
    fields = {}
    if document.readline().rstrip(b"\r\n") != b"---":
        raise ValueError("missing frontmatter")
    for raw_line in document:
        line = raw_line.decode("utf-8").rstrip("\r\n")
        if line == "---":
            return fields.get("supersedes", ""), branch_identity(
                fields.get("branch"), fields.get("branch_ref"),
            )
        key, separator, value = line.partition(":")
        if not separator or key not in ("supersedes", "branch", "branch_ref"):
            continue
        if key in fields:
            raise ValueError(f"multiple {key} fields")
        # Remove ASCII field padding without normalizing Git branch names.
        value = value.strip(" \t")
        if key == "supersedes" and value.startswith('"') and value.endswith('"'):
            value = json.loads(value)
        fields[key] = value
    raise ValueError("unclosed frontmatter")


def design_identity(info):
    return f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}"


def read_metadata(design):
    # Read only frontmatter so an unreadable body cannot hide revision links.
    with open_design(design) as (document, info):
        if info.st_size == 0 and re.search(
            r"-design-[0-9]{8}-[0-9]{6}-[0-9]+-[0-9]+\.md\Z", design.name
        ):
            raise ValueError(
                "empty file from a possible interrupted UI design save; pause design writes "
                "and, if confirmed abandoned, move this file out of the design store before retrying"
            )
        predecessor, branch = read_frontmatter(document)
        if design_identity(os.fstat(document.fileno())) != design_identity(info):
            raise ValueError("design file changed while reading its metadata")
    return predecessor, branch, info


def read_designs(root):
    """Read the whole design store before selecting any revision."""
    designs, predecessors, branches = [], {}, {}
    try:
        candidates = sorted(path for path in root.iterdir() if path.match("*-design-*.md"))
    except FileNotFoundError:
        candidates = []
    except OSError:
        sys.exit(f"Revision chain selection incomplete: cannot list {str(root)!r}")

    incomplete = False
    for design in candidates:
        try:
            predecessors[design.name], branches[design.name], info = read_metadata(design)
            designs.append((info.st_mtime_ns, design.name, info))
        except (OSError, ValueError) as error:
            print(f"Incomplete: cannot read design metadata for {design.name!r}: {error}", file=sys.stderr)
            incomplete = True

    if incomplete:
        sys.exit("Revision chain selection incomplete; no designs compared.")

    return designs, predecessors, branches


def read_chains(root):
    """Read and validate revision links before selecting or publishing designs."""
    designs, predecessors, branches = read_designs(root)
    validate_links(predecessors, branches, predecessors)
    return designs, predecessors


def validate_links(predecessors, branches, starting_revisions):
    # Cache the nearest named branch in each validated suffix. A revision
    # without branch metadata must not break the check across that suffix.
    nearest_named = {"": None}
    for name in starting_revisions:
        revision = name
        chain = []
        seen = set()
        while revision not in nearest_named:
            if revision in seen:
                sys.exit(f"Revision chain selection incomplete: cycle at {revision!r}.")
            if revision not in predecessors:
                sys.exit(f"Revision chain selection incomplete: missing predecessor {revision!r} in the chain for {name!r}.")
            chain.append(revision)
            seen.add(revision)
            revision = predecessors[revision]

        named = nearest_named[revision]
        for revision in reversed(chain):
            if branches[revision]:
                if named is not None and branches[revision] != branches[named]:
                    sys.exit(f"Revision chain selection incomplete: {revision!r} and {named!r} name different branches.")
                named = revision
            nearest_named[revision] = named
    return nearest_named


def print_heads(root):
    designs, predecessors = read_chains(root)
    superseded = set(predecessors.values())
    current = [name for _, name, _ in sorted(designs, reverse=True) if name not in superseded]
    for name in current[:10]:
        print(name)
    if len(current) > 10:
        print(f"Drift check skipped {len(current) - 10} older designs", file=sys.stderr)


def print_branch_designs(root, branch, with_identity=False):
    """Print the current branch revision first, followed by recent branch history."""
    designs, predecessors, branches = read_designs(root)
    matches = sorted((design for design in designs if branches[design[1]] == branch), reverse=True)
    if not matches:
        return

    nearest_named = validate_links(predecessors, branches, (name for _, name, _ in matches))
    superseded = {nearest_named[predecessors[name]] for _, name, _ in matches}
    current, info = next((name, info) for _, name, info in matches if name not in superseded)
    recent = [name for _, name, _ in matches if name != current]
    if with_identity:
        print(design_identity(info))
    print("\n".join([current, *recent[:2]]))


def print_history(root, current, branch=None):
    history = []
    previous = "the current checkout"
    while current:
        if current in history:
            sys.exit(f"Revision history incomplete: cycle at {current!r}")
        name = Path(current)
        if name.name != current or not name.match("*-design-*.md") or "\n" in current:
            sys.exit(f"Revision history incomplete: invalid filename {current!r}")
        try:
            predecessor, current_branch, _ = read_metadata(root / name)
        except (OSError, ValueError) as error:
            sys.exit(f"Revision history incomplete: {current!r}: {error}")
        if branch and current_branch and branch != current_branch:
            sys.exit(f"Revision history incomplete: {previous} and {current!r} name different branches")
        history.append(current)
        if current_branch:
            previous, branch = repr(current), current_branch
        current = predecessor
    print("\n".join(history))


def print_design(root, current, branch, identity):
    name = Path(current)
    try:
        if name.name != current or not name.match("*-design-*.md"):
            raise ValueError("invalid design filename")
        design = root / name
        with open_design(design) as (document, info):
            if design_identity(info) != identity:
                raise ValueError("design file changed after revision selection")
            content = document.read()
            if (design_identity(os.fstat(document.fileno())) != identity
                    or design_identity(design.lstat()) != identity):
                raise ValueError("design file changed while reading its context")
        content.decode("utf-8")
        _, saved_branch = read_frontmatter(BytesIO(content))
        if saved_branch != branch:
            raise ValueError(f"design branch {saved_branch!r} does not match {branch!r}")
    except (OSError, ValueError) as error:
        sys.exit(f"Cannot read saved design {current!r}: {error}")
    sys.stdout.buffer.write(content)


def publish(staged, store):
    if staged == store or staged.parent != store.parent:
        sys.exit("Design migration requires a separate staging directory next to the store.")
    try:
        if not stat.S_ISDIR(staged.lstat().st_mode):
            sys.exit("Design migration staging must be a directory.")
        read_chains(staged)
        # POSIX rename can replace an empty directory, but refuses a populated one.
        os.rename(staged, store)
    except OSError as error:
        sys.exit(f"Could not publish staged designs at {store}: {error}. Staging remains at {staged}.")


def main():
    # Print filenames that are not valid UTF-8 byte for byte; most locales reject them by default.
    sys.stdout.reconfigure(errors="surrogateescape")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    operation = parser.add_mutually_exclusive_group()
    operation.add_argument("--publish-to", type=Path)
    operation.add_argument("--history-from")
    operation.add_argument("--branch-designs")
    operation.add_argument("--read-design")
    operation.add_argument("--quote-predecessor", metavar="FILENAME")
    parser.add_argument("--branch")
    parser.add_argument("--symbolic-ref")
    parser.add_argument("--with-identity", action="store_true")
    parser.add_argument("--identity")
    options = parser.parse_args()
    try:
        branch = branch_identity(options.branch_designs or options.branch, options.symbolic_ref)
    except ValueError as error:
        parser.error(str(error))
    if options.quote_predecessor is not None:
        # ASCII escapes preserve leading padding and filesystem bytes that
        # Python represents with surrogate escapes.
        print(json.dumps(options.quote_predecessor, ensure_ascii=True))
    elif options.publish_to is not None:
        publish(options.directory, options.publish_to)
    elif options.history_from is not None:
        print_history(options.directory, options.history_from, branch)
    elif options.branch_designs is not None:
        print_branch_designs(options.directory, branch, options.with_identity)
    elif options.read_design is not None:
        if options.branch is None or options.identity is None:
            parser.error("--read-design requires --branch and --identity")
        print_design(options.directory, options.read_design, branch, options.identity)
    else:
        print_heads(options.directory)


if __name__ == "__main__":
    main()
