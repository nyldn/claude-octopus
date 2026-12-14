#!/usr/bin/env python3
"""Seal a split once and bind each external Factory evaluation to its checkout."""

import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

INPUTS = ("spec.md", "nqs-scores.json", "scenarios-all.md", "scenarios-visible.md", "scenarios-holdout.md")
SCENARIO = re.compile(r"^### Scenario ([1-9][0-9]*):", re.M)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    require(stat.S_ISREG(path.lstat().st_mode), "Expected a regular Factory file")
    data = path.read_bytes()
    require(data.strip() and b"\0" not in data, "Empty or invalid Factory input")
    return data


def write(path, data):
    # Publish a complete document once. Do not overwrite another stage result.
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent) as handle:
        json.dump(data, handle, ensure_ascii=False, allow_nan=False, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
        os.link(handle.name, path)


def git(*args):
    return subprocess.check_output(["git", "-c", "core.fsmonitor=false", *args], timeout=30)


def checkout(base, head):
    for revision in (base, head):
        require(re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", revision), "Expected full commit IDs")
    require(git("rev-parse", "HEAD").decode().strip() == head, "Unexpected checkout HEAD")
    git("merge-base", "--is-ancestor", base, head)
    index = git("ls-files", "--stage", "-z")
    entries = index.split(b"\0")[:-1]
    require(all(not entry.startswith(b"160000 ") for entry in entries),
            "Supervised Factory cannot fingerprint submodule checkouts")
    flags = git("ls-files", "-v", "-z").split(b"\0")
    require(all(not entry or entry.startswith(b"H ") for entry in flags),
            "Supervised Factory requires a fully visible, resolved Git index")
    diff_options = ("--no-ext-diff", "--no-textconv", "--no-relative", "--no-color")
    changes = git("diff", *diff_options, "--name-only", "--no-renames", "-z", base, "--").decode().split("\0")
    untracked = git("ls-files", "--others", "--exclude-standard", "-z").decode().split("\0")
    # Git normalizes tracked contents before diffing. Tests read the actual
    # bytes on disk. Include the index separately to bind staged changes.
    fingerprint = hashlib.sha256(head.encode() + b"\0" + hashlib.sha256(index).digest())
    tracked = {entry.split(b"\t", 1)[1].decode() for entry in entries}
    for name in sorted(tracked.union(untracked) - {""}):
        path = Path(name)
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            if name in tracked:
                continue  # Unstaged deletion. The index still records the path.
            raise
        fingerprint.update(name.encode() + b"\0" + str(mode).encode() + b"\0")
        if stat.S_ISLNK(mode):
            content = hashlib.sha256(os.fsencode(os.readlink(path)))
        else:
            require(stat.S_ISREG(mode), "Unsupported checkout entry")
            content = hashlib.sha256()
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as handle:
                require(stat.S_ISREG(os.fstat(handle.fileno()).st_mode), "Unsupported checkout entry")
                for chunk in iter(lambda: handle.read(65536), b""):
                    content.update(chunk)
        fingerprint.update(content.digest())
    return {"root": str(Path.cwd()), "base": base, "head": head, "fingerprint": fingerprint.hexdigest(),
            "changedFiles": sorted(set(changes + untracked) - {""})}


def scenario_keys(raw):
    # Two generators may propose the same scenario under different numbers.
    # Do not expose a withheld case through a copy in the visible partition.
    keys = set()
    for block in SCENARIO.split(raw.decode())[2::2]:
        lines = [line for line in block.splitlines()
                 if line.strip() != "## Additional Scenarios (Cross-Provider)"
                 and not re.fullmatch(r"\s*</?external-cli-output(?:\s[^>]*)?>\s*", line)]
        keys.add(" ".join(" ".join(lines).lower().split()))
    return keys


def seal(out, target, quality):
    session = json.loads(read(out / "session.json"))
    nqs = json.loads(read(out / "nqs-scores.json"))
    require(session["satisfaction_target"] == float(target) and session["max_retries"] == 0,
            "Factory parameters changed during preparation")
    require(quality == f"{nqs['composite']}|{nqs['verdict']}" and nqs["verdict"] in ("PASS", "WARN"),
            "Factory admission changed during preparation")
    files = {name: read(out / name) for name in INPUTS}
    all_ids, visible, holdout = (SCENARIO.findall(files[name].decode()) for name in INPUTS[2:])
    require(visible and holdout and sorted(visible + holdout) == sorted(all_ids)
            and all_ids == [str(i + 1) for i in range(len(all_ids))]
            and len(all_ids) == len(re.findall(rb"^### Scenario", files["scenarios-all.md"], re.M)),
            "Expected a complete partition of unique scenario IDs")
    require(scenario_keys(files["scenarios-visible.md"]).isdisjoint(scenario_keys(files["scenarios-holdout.md"])),
            "A withheld scenario also appears in the visible partition")
    write(out / "preparation.json", {
        "schemaVersion": 1, "stage": "prepared", "target": float(target), "quality": nqs["verdict"],
        "holdoutRatio": session["holdout_ratio"], "visibleIds": visible, "holdoutIds": holdout,
        "hashes": {name: digest(data) for name, data in files.items()},
    })


def checked_inputs(source, expected, copy_to=None):
    raw = read(source / "preparation.json")
    require(digest(raw) == expected, "Factory preparation digest mismatch")
    manifest = json.loads(raw)
    require(manifest["schemaVersion"] == 1 and manifest["stage"] == "prepared", "Unknown Factory contract")
    for name in INPUTS:
        data = read(source / name)
        require(digest(data) == manifest["hashes"][name], "Changed Factory input: " + name)
        if copy_to:
            with (copy_to / name).open("xb") as handle:
                handle.write(data)
    if copy_to:
        with (copy_to / "preparation.json").open("xb") as handle:
            handle.write(raw)
    return manifest


def cases(out, expected):
    text = read(out / "holdout-results.md").decode()
    headings = list(SCENARIO.finditer(text))
    results = []
    for index, match in enumerate(headings):
        end = headings[index + 1].start() if index + 1 < len(headings) else len(text)
        block = text[match.end():end]
        verdicts = re.findall(r"^[ \t*-]*verdict\**[ \t]*:[ \t*]*(pass|partial|fail)[ \t*]*$", block, re.I | re.M)
        evidence = re.findall(r"^[ \t*-]*evidence\**[ \t]*:[ \t*]*(.+)$", block, re.I | re.M)
        require(len(verdicts) == 1 and len(evidence) == 1 and evidence[0].strip(" \t*"),
                "Each scenario requires one verdict and one evidence line")
        results.append({"id": match[1], "verdict": verdicts[0].upper(), "evidence": evidence[0].strip()})
    require(sorted(case["id"] for case in results) == sorted(expected), "Holdout IDs differ from preparation")
    return results


def main(operation, location, *args):
    if operation == "inspect":
        print(json.dumps(checkout(location, *args)))
        return
    if operation == "evidence":
        # A text adapter cannot inspect the checkout. Never silently omit
        # untracked changes or send their contents without a Git add.
        base = json.loads(location)["base"] if location.startswith("{") else location
        require(re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", base), "Missing implementation base")
        # Autonomous Factory writes private inputs and results inside the checkout.
        exclude_runs = ":(exclude).octo/factory/"
        require(not git("ls-files", "--others", "--exclude-standard", "-z", "--", exclude_runs),
                "Stage new files before using a text-only evaluator")
        options = ("--no-ext-diff", "--no-textconv", "--no-relative", "--no-color", "--no-renames")
        patch = git("diff", *options, "--binary", base, "--", exclude_runs)
        require(patch and len(patch) < 65536 and b"\0" not in patch and b"\nGIT binary patch\n" not in patch,
                "Text-only evaluation requires a nonempty text diff below 64 KiB")
        print(patch.decode())
        return
    out = Path(location).absolute()
    if operation == "new":
        root = Path.cwd()
        require(root == Path(git("rev-parse", "--show-toplevel").decode().rstrip("\n")).resolve(),
                "Run from the root of the supplied checkout")
        require(root != out.resolve() and root not in out.resolve().parents, "Store Factory evidence outside the checkout")
        out.mkdir(mode=0o700)
        print(out.resolve())
    elif operation == "seal":
        seal(out, *args)
    elif operation == "open":
        source, expected, base, head = args
        prepared = Path(source).resolve()
        require(prepared != Path.cwd() and Path.cwd() not in prepared.parents,
                "Store the preparation outside the implementation checkout")
        manifest = checked_inputs(prepared, expected, out)
        write(out / "session.json", {"run_id": out.name, "status": "initialized", "max_retries": 0,
                                     "started_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                                     "satisfaction_target": manifest["target"], "holdout_ratio": manifest["holdoutRatio"]})
        context = json.dumps(checkout(base, head), ensure_ascii=False)
        require(len(context.encode()) < 65536, "Checkout manifest exceeds supervised context limit")
        print(context)
    elif operation in ("check", "finish"):
        expected, context = args
        manifest = checked_inputs(out, expected)
        snapshot = json.loads(context)
        require(checkout(snapshot["base"], snapshot["head"]) == snapshot, "Checkout changed during evaluation")
        results = cases(out, manifest["holdoutIds"])
        if operation == "finish":
            scores = json.loads(read(out / "satisfaction-scores.json"))
            rate = sum({"PASS": 1, "PARTIAL": 0.5, "FAIL": 0}[item["verdict"]] for item in results) / len(results)
            require(abs(rate - scores["holdout_pass_rate"]) < 1e-12 and scores["satisfaction_target"] == manifest["target"],
                    "Scorecard does not match the held-out evidence")
            write(out / "evaluation.json", {"schemaVersion": 1, "stage": "evaluated", "preparationSha256": expected,
                                            "checkout": snapshot, "holdouts": results, "scores": scores})
    else:
        raise ValueError("Invalid Factory stage operation")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        sys.exit(f"Factory stage failed: {error}")
