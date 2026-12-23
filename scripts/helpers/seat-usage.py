#!/usr/bin/env python3
"""Turn a council seat's machine-readable CLI output back into its answer text
and append the seat's token usage and cost to a JSONL ledger.

Usage: seat-usage.py KIND OUTPUT_FILE LEDGER LABEL MODEL INPUT_PRICE OUTPUT_PRICE
                     [CACHE_READ_RATIO CACHE_WRITE_RATIO
                      [LONG_INPUT LONG_INPUT_PRICE LONG_OUTPUT_PRICE]]

KIND is "claude" (`claude --print --output-format json`) or "codex"
(`codex exec --json`). OUTPUT_FILE is rewritten in place with the answer text,
or left untouched when it does not parse, so a seat never loses its answer to
accounting. LABEL is "phase|persona". Prices are USD per million tokens and
price codex usage; claude reports its own total_cost_usd. The cache ratios
multiply the input price and default to 0.1 and 1.
A codex request with more than LONG_INPUT input tokens costs the LONG prices.
Codex reports one total per turn, so a turn above LONG_INPUT is recorded at the
base rate, with cost_source "estimated-list-price-minimum".

Usage: seat-usage.py settle LEDGER

Print the ledger, with exact costs where the Codex session file has the size of
every request in the turn. Exits nonzero, printing nothing, if that takes over
five seconds. The council runs this once the seats have answered.

Stdout reports "provider-error" for a Claude result marked as failed.

Input tokens exclude cache reads and writes. Reasoning tokens are part of
output tokens.
"""
import glob
import json
import math
import os
import re
import stat
import subprocess
import sys
import time


def num(value):
    return value if type(value) is int and value >= 0 else 0


def parse_claude(raw):
    doc = json.loads(raw)
    if not isinstance(doc, dict) or doc.get("type") != "result":
        raise ValueError("not a claude result object")
    text = doc.get("result")
    is_error = doc.get("is_error") is True
    if not isinstance(text, str) or (is_error and not text):
        if not is_error:
            raise ValueError("claude result has no text")
        errors = doc.get("errors")
        text = "\n".join(error for error in errors if isinstance(error, str)) if isinstance(errors, list) else ""
        if not text:
            subtype = doc.get("subtype")
            text = "Claude returned an error without a message"
            if isinstance(subtype, str) and subtype:
                text += f" ({subtype})"
            text += "."
    usage = doc.get("usage") if isinstance(doc.get("usage"), dict) else {}
    models = doc.get("modelUsage") if isinstance(doc.get("modelUsage"), dict) else {}
    if models:
        # modelUsage covers every model the session used (including subagents);
        # top-level usage can omit them.
        rows = [m for m in models.values() if isinstance(m, dict)]
        tokens = {
            "input_tokens": sum(num(m.get("inputTokens")) for m in rows),
            "cache_read_tokens": sum(num(m.get("cacheReadInputTokens")) for m in rows),
            "cache_write_tokens": sum(num(m.get("cacheCreationInputTokens")) for m in rows),
            "output_tokens": sum(num(m.get("outputTokens")) for m in rows),
        }
    else:
        tokens = {
            "input_tokens": num(usage.get("input_tokens")),
            "cache_read_tokens": num(usage.get("cache_read_input_tokens")),
            "cache_write_tokens": num(usage.get("cache_creation_input_tokens")),
            "output_tokens": num(usage.get("output_tokens")),
        }
    cost = doc.get("total_cost_usd")
    tokens["cost_usd"] = round(float(cost), 6) if isinstance(cost, (int, float)) else None
    tokens["cost_source"] = "claude-cli" if tokens["cost_usd"] is not None else None
    tokens["reported_model"] = ",".join(sorted(models)) or None
    return text, tokens, is_error


COUNTS = {"input": "input_tokens", "read": "cached_input_tokens",
          "write": "cache_write_input_tokens", "output": "output_tokens"}


def counts(usage):
    return {name: num(usage.get(key)) for name, key in COUNTS.items()}


def exact_counts(usage):
    """Return the counts, or raise ValueError if one that is present is not a count."""
    if any(type(usage[key]) is not int or usage[key] < 0 for key in COUNTS.values() if key in usage):
        raise ValueError("invalid token count")
    return counts(usage)


def add(rows):
    return {name: sum(row[name] for row in rows) for name in COUNTS}


def codex_requests(thread_id):
    """Return the usage of each model request in a Codex session file."""
    if not isinstance(thread_id, str) or not re.fullmatch(r"[0-9A-Za-z-]+", thread_id):
        return []
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    paths = glob.glob(os.path.join(glob.escape(home), "sessions", "*", "*", "*", f"rollout-*-{thread_id}.jsonl"))
    if len(paths) != 1:
        return []
    requests, previous = [], counts({})
    try:
        # Never wait on a pipe.
        descriptor = os.open(paths[0], os.O_RDONLY | os.O_NONBLOCK)
        with os.fdopen(descriptor, encoding="utf-8", errors="replace") as handle:
            if not stat.S_ISREG(os.fstat(descriptor).st_mode):
                return []
            for line in handle:
                if '"token_count"' not in line:
                    continue
                payload = json.loads(line).get("payload") or {}
                info = payload.get("info") if payload.get("type") == "token_count" else None
                if not info:
                    continue
                total, request = exact_counts(info["total_token_usage"]), exact_counts(info["last_token_usage"])
                # Codex repeats an event when only its rate limits changed.
                if total == previous:
                    continue
                if add([previous, request]) != total or request["read"] + request["write"] > request["input"]:
                    return []
                previous = total
                requests.append(request)
    except Exception:  # Accounting must never cost the seat its answer.
        return []
    return requests


def charge(used, input_price, output_price, read_ratio, write_ratio):
    """Price one request or turn. Reasoning tokens are already in the output count."""
    fresh = max(used["input"] - used["read"] - used["write"], 0)
    return ((fresh + used["read"] * read_ratio + used["write"] * write_ratio) * input_price
            + used["output"] * output_price) / 1_000_000


def settle_row(row):
    """Add the long-request surcharge to a record whose session explains its turn."""
    session = row.pop("session")
    requests = codex_requests(session["thread_id"])
    if not requests or add(requests) != session["usage"]:
        return
    ratios = session["ratios"]
    long_usage = add([request for request in requests if request["input"] > session["long_input"]])
    row["cost_usd"] = round(charge(session["usage"], *session["prices"], *ratios)
                            + charge(long_usage, *session["long_prices"], *ratios)
                            - charge(long_usage, *session["prices"], *ratios), 6)
    row["cost_source"] = "estimated-list-price"


def settle_worker(ledger):
    with open(ledger, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            try:
                row = json.loads(line)
                if isinstance(row, dict) and "session" in row:
                    settle_row(row)
                    line = json.dumps(row, sort_keys=True) + "\n"
            except (ValueError, KeyError, TypeError, RecursionError):
                pass
            sys.stdout.write(line)
    return 0


def settle(ledger):
    """Print the ledger with settled costs, or fail within seconds on stalled storage."""
    # A process stuck in storage cannot be reaped, so leave it behind.
    worker = subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), "settle-worker", ledger],
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        output, _ = worker.communicate(timeout=5)
    except subprocess.TimeoutExpired:
        worker.kill()
        return 1
    if worker.returncode == 0:
        sys.stdout.buffer.write(output)
    return worker.returncode


def parse_codex(raw, input_price, output_price, cache_read_ratio, cache_write_ratio, long_rates=None):
    messages, errors = [], []
    failed_detail = None
    tokens = {"input_tokens": 0, "cache_read_tokens": 0, "cache_write_tokens": 0,
              "output_tokens": 0, "reasoning_tokens": 0}
    turns, turn_usage, thread_id = 0, [], None
    for line in raw.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get("type")
        if kind == "thread.started":
            thread_id = event.get("thread_id")
        elif kind == "item.completed":
            item = event.get("item") or {}
            if item.get("type") == "agent_message" and isinstance(item.get("text"), str):
                messages.append(item["text"])
        elif kind == "turn.completed":
            failed_detail = None
            usage = event.get("usage") or {}
            turns += 1
            turn_usage.append(counts(usage))
            cached = num(usage.get("cached_input_tokens"))
            written = num(usage.get("cache_write_input_tokens"))
            # Codex input_tokens includes cache reads and writes.
            tokens["input_tokens"] += max(num(usage.get("input_tokens")) - cached - written, 0)
            tokens["cache_read_tokens"] += cached
            tokens["cache_write_tokens"] += written
            tokens["output_tokens"] += num(usage.get("output_tokens"))
            tokens["reasoning_tokens"] += num(usage.get("reasoning_output_tokens"))
        elif kind in ("error", "turn.failed"):
            detail = event.get("message") or (event.get("error") or {}).get("message")
            if isinstance(detail, str):
                errors.append(detail)
            if kind == "turn.failed":
                failed_detail = detail if isinstance(detail, str) else ""
    if not messages and not errors and not turns and failed_detail is None:
        raise ValueError("no codex events")
    if failed_detail is not None:
        text = failed_detail or "\n".join(errors) or "Codex turn failed without an error message."
    else:
        text = messages[-1] if messages else "\n".join(errors)
    if turns and input_price is not None and output_price is not None:
        prices, ratios = [input_price, output_price], [cache_read_ratio, cache_write_ratio]
        tokens["cost_usd"] = round(sum(charge(turn, *prices, *ratios) for turn in turn_usage), 6)
        tokens["cost_source"] = "estimated-list-price"
        if long_rates and any(turn["input"] > long_rates[0] for turn in turn_usage):
            tokens["cost_source"] = "estimated-list-price-minimum"
            if turns == 1 and isinstance(thread_id, str):
                # Settled later: nothing here may delay the seat's answer.
                tokens["session"] = {"thread_id": thread_id, "usage": turn_usage[0], "prices": prices, "ratios": ratios,
                                     "long_input": long_rates[0], "long_prices": long_rates[1:]}
    else:
        tokens["cost_usd"] = None
        tokens["cost_source"] = None
    if not turns:
        tokens = {k: None for k in tokens}
    return text, tokens


def price(value):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    return number if math.isfinite(number) and number >= 0 else None


def main(argv):
    if len(argv) == 3 and argv[1] in ("settle", "settle-worker"):
        return (settle if argv[1] == "settle" else settle_worker)(argv[2])
    if len(argv) not in (8, 10, 13):
        print(__doc__, file=sys.stderr)
        return 2
    kind, output_file, ledger, label, model, input_price, output_price = argv[1:8]
    read_ratio, write_ratio = (price(value) for value in argv[8:10] or ("", ""))
    long_rates = [price(value) for value in argv[10:]]
    override = price(os.environ.get("OCTOPUS_CODEX_CACHED_INPUT_RATIO"))
    if override is not None:
        read_ratio = override
    try:
        with open(output_file, encoding="utf-8", errors="replace") as handle:
            raw = handle.read()
    except OSError:
        return 0
    try:
        if kind == "claude":
            text, tokens, is_error = parse_claude(raw)
            if is_error:
                # Keep the provider result distinct from accounting success.
                print("provider-error", flush=True)
        elif kind == "codex":
            text, tokens = parse_codex(raw, price(input_price), price(output_price),
                                       0.1 if read_ratio is None else read_ratio,
                                       1.0 if write_ratio is None else write_ratio,
                                       long_rates if long_rates and None not in long_rates else None)
        else:
            return 2
    except (ValueError, TypeError, AttributeError):
        return 1
    tmp = output_file + ".usage-tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(text if text.endswith("\n") or not text else text + "\n")
    os.replace(tmp, output_file)
    phase, _, persona = label.partition("|")
    record = {"phase": phase or None, "persona": persona or None, "provider": kind,
              "model": model or None, "recorded_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    record.update(tokens)
    if ledger:
        os.makedirs(os.path.dirname(ledger) or ".", exist_ok=True)
        # One short line per write; O_APPEND keeps parallel seats' lines whole.
        with open(ledger, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(record, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
