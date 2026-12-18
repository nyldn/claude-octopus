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
SCENARIO = re.compile(r"^### Scenario[ \t]+([0-9]+)(?:[ \t]*:[ \t]*|[ \t]+|$)")
SCENARIO_CANDIDATE = re.compile(r"^[ \t]{0,3}###?[ \t]+Scenario(?:[ \t:]|$)")
SUMMARY = re.compile(r"^[ \t]{0,3}##[ \t]+Summary[ \t:#]*$", re.I)
SCENARIO_PARSER = Path(__file__).with_name("factory-scenario-lines.awk")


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
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", errors="backslashreplace",
                                     dir=path.parent) as handle:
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
    changes = os.fsdecode(git("diff", *diff_options, "--name-only", "--no-renames", "-z", base, "--")).split("\0")
    untracked = os.fsdecode(git("ls-files", "--others", "--exclude-standard", "-z")).split("\0")
    # Git normalizes tracked contents before diffing. Tests read the actual
    # bytes on disk. Include the index separately to bind staged changes.
    fingerprint = hashlib.sha256(head.encode() + b"\0" + hashlib.sha256(index).digest())
    tracked = {os.fsdecode(entry.split(b"\t", 1)[1]) for entry in entries}
    for name in sorted(tracked.union(untracked) - {""}):
        path = Path(name)
        try:
            mode = path.lstat().st_mode
        except (FileNotFoundError, NotADirectoryError):
            if name in tracked:
                # A file replacing a parent directory also deletes this path.
                continue
            raise
        fingerprint.update(os.fsencode(name) + b"\0" + str(mode).encode() + b"\0")
        if name in tracked and stat.S_ISDIR(mode):
            # Bind the replacement itself, even when Git lists no children.
            content = hashlib.sha256()
        elif stat.S_ISLNK(mode):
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


def tagged_lines(raw):
    tagged = subprocess.run(
        ["awk", "-v", "mode=tag", "-f", SCENARIO_PARSER],
        input=raw.replace(b"\r\n", b"\n"), stdout=subprocess.PIPE, check=True,
        env={**os.environ, "LC_ALL": "C"}, timeout=30,
    ).stdout.decode()
    for tagged_line in tagged.split("\n")[:-1]:
        example, line = tagged_line.split("\t", 1)
        yield example == "1", line


def scenario_blocks(raw, *, reply=False):
    blocks = {}
    body = None
    heading = re.compile(SCENARIO.pattern, re.I) if reply else SCENARIO
    for example, line in tagged_lines(raw):
        if not example and reply and SUMMARY.fullmatch(line):
            break
        match = heading.match(line) if not example else None
        if match:
            scenario_id = match[1]
            require(scenario_id not in blocks, "Expected unique scenario IDs")
            body = []
            blocks[scenario_id] = (line[match.end():], body)
        elif not example and (line.startswith("### Scenario") or SCENARIO_CANDIDATE.match(line)):
            raise ValueError("Expected a valid scenario heading")
        elif body is not None and (not reply or not example):
            body.append(line)
    return blocks


def scenario_keys(blocks):
    # Ignore generator scaffolding and edge whitespace, retaining case and
    # internal whitespace because literal example inputs can depend on both.
    return {
        (title.rstrip(), "\n".join(
            line for line in body
            if line != "## Additional Scenarios (Cross-Provider)"
            and not re.fullmatch(r"\s*</?external-cli-output(?:\s[^>]*)?>\s*", line)
        ).lstrip("\n \t").rstrip())
        for title, body in blocks.values()
    }


def seal(out, target, quality):
    session = json.loads(read(out / "session.json"))
    nqs = json.loads(read(out / "nqs-scores.json"))
    require(session["satisfaction_target"] == float(target) and session["max_retries"] == 0,
            "Factory parameters changed during preparation")
    require(quality == f"{nqs['composite']}|{nqs['verdict']}" and nqs["verdict"] in ("PASS", "WARN"),
            "Factory admission changed during preparation")
    files = {name: read(out / name) for name in INPUTS}
    combined, visible_blocks, holdout_blocks = (scenario_blocks(files[name]) for name in INPUTS[2:])
    all_ids, visible, holdout = list(combined), list(visible_blocks), list(holdout_blocks)
    require(visible and holdout and sorted(visible + holdout) == sorted(all_ids)
            and all_ids == [str(i + 1) for i in range(len(all_ids))],
            "Expected a complete partition of unique scenario IDs")
    require(scenario_keys(visible_blocks).isdisjoint(scenario_keys(holdout_blocks)),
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


def cases(reply, expected):
    results = []
    for scenario_id, (_, body) in scenario_blocks(reply, reply=True).items():
        block = "\n".join(body)
        verdicts = re.findall(r"^[ \t*-]*verdict\**[ \t]*:[ \t*]*(pass|partial|fail)[ \t*]*$", block, re.I | re.M)
        evidence = re.findall(r"^[ \t*-]*evidence\**[ \t]*:[ \t*]*(.+)$", block, re.I | re.M)
        evidence_text = evidence[0].strip() if len(evidence) == 1 else ""
        require(len(verdicts) == 1 and any(not char.isspace() and char != "*" for char in evidence_text),
                "Each scenario requires one verdict and one evidence line")
        results.append({"id": scenario_id, "verdict": verdicts[0].upper(), "evidence": evidence_text})
    require(sorted(case["id"] for case in results) == sorted(expected), "Holdout IDs differ from preparation")
    return results


def main(operation, location, *args):
    if operation == "inspect":
        print(json.dumps(checkout(location, *args)))
        return
    if operation == "validate-holdout":
        expected = scenario_blocks(read(Path(location)))
        cases(sys.stdin.buffer.read(), expected)
        return
    out = Path(location).absolute()
    if operation == "new":
        root = Path.cwd()
        require(root == Path(os.fsdecode(git("rev-parse", "--show-toplevel")).removesuffix("\n")).resolve(),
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
        # Escape surrogate-escaped filename bytes while retaining ordinary UTF-8.
        encoded_context = context.encode("utf-8", errors="backslashreplace")
        require(len(encoded_context) < 65536, "Checkout manifest exceeds supervised context limit")
        sys.stdout.buffer.write(encoded_context + b"\n")
    elif operation in ("check", "finish"):
        expected, context = args
        manifest = checked_inputs(out, expected)
        snapshot = json.loads(context)
        require(checkout(snapshot["base"], snapshot["head"]) == snapshot, "Checkout changed during evaluation")
        results = cases(read(out / "holdout-results.md"), manifest["holdoutIds"])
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
