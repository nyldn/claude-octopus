#!/usr/bin/env python3
"""Persist refinement admission and decisions. No provider calls or source edits."""
import argparse
from contextlib import contextmanager
import copy
from decimal import Decimal
from fractions import Fraction
import hashlib
import importlib.util
import json
import math
from pathlib import Path
import os
import re
import sys
import time


PROVIDER_FAILURE_REASON = "required provider failure or cancellation"

STRUCTURED_NON_STOP_EVENTS = frozenset({
    "initialized",
    "legacy-migrated",
    "budget-extended",
    "round-begun",
    "candidate-prepared",
    "pair-reserved",
    "external-call-reserved",
    "pair refused before launch",
    "guard failure",
    "unchanged candidate",
    "baseline retained",
    "accepted",
    "rejected",
})

ALLOWED_PENDING_KEYS = frozenset({
    "round",
    "pair_id",
    "phase",
    "baseline",
    "candidate",
    "candidate_hash",
    "guards",
    "rubric_hash",
    "purpose",
    "refused_pairs",
    "last_refusal",
    "score_report",
})

ALLOWED_RESERVATION_KEYS = frozenset({
    "reservation_id",
    "pair_id",
    "kind",
    "calls",
    "budget_version",
    "deadline",
    "max_calls",
    "candidate_sha256",
    "rubric_sha256",
    "prompt_sha256",
    "legacy",
})


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def require(condition, message):
    """Reject invalid evidence or transitions before persisting state."""
    if not condition:
        raise ValueError(message)


def _unique_object(pairs):
    """Reject duplicate JSON keys rather than silently replacing a value."""
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _parse_finite_float(value):
    """Reject non-finite JSON floats such as 1e999 or -1e999."""
    parsed = float(value)
    require(math.isfinite(parsed), f"non-finite JSON number: {value}")
    return parsed


def _reject_constant(value):
    """Reject non-standard JSON constants (NaN, Infinity, -Infinity)."""
    raise ValueError(f"invalid JSON constant: {value}")


def parse_json(text):
    """Strictly parse JSON, rejecting duplicate keys and non-finite numbers/constants."""
    return json.loads(
        text,
        object_pairs_hook=_unique_object,
        parse_float=_parse_finite_float,
        parse_constant=_reject_constant,
    )


def _exact_equal(a, b):
    """Compare JSON-compatible structures with strict type sensitivity (1 != 1.0, 0 != False)."""
    if type(a) is not type(b):
        return False
    if isinstance(a, dict):
        return a.keys() == b.keys() and all(_exact_equal(a[k], b[k]) for k in a)
    if isinstance(a, (list, tuple)):
        return len(a) == len(b) and all(_exact_equal(x, y) for x, y in zip(a, b))
    return a == b


def is_exact_int(value):
    return type(value) is int


def is_finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def is_exact_bool(value):
    return type(value) is bool


def read_jsonl(path, error_msg="malformed JSONL ledger"):
    """Read and strictly parse every line of a JSONL file."""
    raw = Path(path).read_bytes()
    if not raw:
        return []
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError(error_msg) from None
    body = text[:-1] if text.endswith("\n") else text
    require(bool(body), error_msg)
    raw_lines = body.split("\n")
    require(all(bool(line.strip()) for line in raw_lines), error_msg)
    return [parse_json(line) for line in raw_lines]


def append_jsonl(path, payload):
    """Verify existing JSONL integrity, repair a missing trailing newline, and fsync one row."""
    path = Path(path)
    serialized = json.dumps(payload, allow_nan=False)
    parse_json(serialized)
    needs_leading_newline = False
    if path.exists():
        existing = path.read_bytes()
        if existing:
            try:
                text = existing.decode("utf-8")
            except UnicodeDecodeError:
                raise ValueError(f"malformed JSONL file before append: {path.name}") from None
            body = text[:-1] if text.endswith("\n") else text
            require(bool(body), f"malformed JSONL file before append: {path.name}")
            raw_lines = body.split("\n")
            require(all(bool(line.strip()) for line in raw_lines),
                    f"malformed JSONL file before append: {path.name}")
            for line in raw_lines:
                parse_json(line)
            needs_leading_newline = not existing.endswith(b"\n")
    prefix = "\n" if needs_leading_newline else ""
    with path.open("ab") as stream:
        stream.write((prefix + serialized + "\n").encode("utf-8"))
        stream.flush()
        os.fsync(stream.fileno())


def parse_exact_score(value):
    """Parse an exact rational score string or finite number into a Fraction."""
    if isinstance(value, str):
        require(re.fullmatch(r"-?\d+(?:/[1-9]\d*)?", value), "malformed exact score")
        return Fraction(value)
    require(is_finite_number(value), "malformed score")
    return Fraction(Decimal(str(value)))


def stalls_limit_monotonic(old_limit, new_limit):
    """Enforce monotonic stall limit: 0 (disabled) is more permissive than any N > 0."""
    if old_limit == 0:
        return new_limit == 0
    return new_limit == 0 or new_limit >= old_limit


def is_stall_stop(reason):
    return isinstance(reason, str) and reason.endswith("-round stall")


def is_terminal_failure(state):
    return state.get("terminal_failure") is True or state.get("stop_reason") == PROVIDER_FAILURE_REASON


def is_refused_pending(state):
    """Return True when pending is an already-reconciled refused-before-launch round."""
    pending = state.get("pending")
    return bool(
        isinstance(pending, dict)
        and pending.get("phase") == "prepared"
        and pending.get("refused_pairs")
        and pending.get("pair_id") in pending["refused_pairs"]
    )


def required_scoring_calls(state, correcting_original=False):
    """Return remaining judge call capacity that must stay reserved."""
    pending = state.get("pending")
    correction = state.get("correction")
    if correcting_original or (
        isinstance(pending, dict)
        and pending.get("phase") != "judging"
        and pending.get("purpose") == "correction-original"
    ):
        return 4
    if isinstance(correction, dict) and not correction.get("incomplete"):
        if correction.get("phase") == "original":
            distinct_best = correction["best"]["artifact_sha256"] != state["original_sha256"]
            if distinct_best:
                return 2 if (isinstance(pending, dict) and pending.get("phase") == "judging") else 4
            return 0 if (isinstance(pending, dict) and pending.get("phase") == "judging") else 2
        if correction.get("phase") == "best":
            return 0 if (isinstance(pending, dict) and pending.get("phase") == "judging") else 2
    if isinstance(pending, dict) and pending.get("phase") == "judging":
        return 0
    return 2


def apply_stop(state, reason):
    """Preserve the first stop reason and restore the best saved before recalibration."""
    reason = state["stop_reason"] or reason
    if reason is None:
        return False
    changed = not _exact_equal(state["stop_reason"], reason)
    state["stop_reason"] = reason
    if reason == PROVIDER_FAILURE_REASON and state.get("terminal_failure") is not True:
        state["terminal_failure"] = True
        changed = True
    correction = state.get("correction")
    if correction:
        retained = dict(copy.deepcopy(correction["best"]), target_met=False)
        changed = changed or not correction.get("incomplete") or not _exact_equal(state["best"], retained)
        correction["incomplete"] = True
        state["best"] = retained
    return changed


def scoring():
    """Load the scorer beside this controller, independent of project imports."""
    spec = importlib.util.spec_from_file_location("refinement_score", Path(__file__).with_name("refinement-score.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def failure_keys(result):
    """Return sorted unique provider:criterion keys for minimum failures."""
    return sorted({f"{f['provider']}:{f['id']}" for f in result["criterion_failures"]})


def blocker_counts_from_result(result):
    """Extract per-provider blocker counts from a score result."""
    if isinstance(result.get("blocker_counts"), dict):
        counts = result["blocker_counts"]
        require(
            all(isinstance(k, str) and bool(k) and is_exact_int(v) and v >= 0 for k, v in counts.items()),
            "malformed blocker_counts in score result",
        )
        return dict(counts)
    counts = {}
    for judge in result.get("judges", []):
        if isinstance(judge, dict) and isinstance(judge.get("provider"), str) and judge["provider"]:
            counts[judge["provider"]] = 0
    for blocker in result.get("blockers", []):
        provider = blocker["provider"]
        counts[provider] = counts.get(provider, 0) + 1
    return counts


@contextmanager
def locked(run, wait=0.0):
    """Serialize admission and journal changes with the pair dispatch lock."""
    lock = run / ".dispatch-lock"
    give_up = time.time() + wait
    while True:
        try:
            lock.mkdir()
            break
        except FileExistsError:
            if time.time() >= give_up:
                raise
            time.sleep(0.1)
    try:
        yield
    finally:
        lock.rmdir()


def _validate_best(best, correction_active=False, allow_legacy_provisional=False):
    if best is None:
        return
    require(isinstance(best, dict), "malformed best state")
    require(is_exact_int(best.get("round")) and best["round"] >= 0, "malformed best round")
    require(is_finite_number(best.get("score")), "malformed best score")
    require(is_exact_bool(best.get("target_met")), "malformed best target_met")
    require(isinstance(best.get("artifact"), str) and bool(best["artifact"]), "malformed best artifact")
    require(isinstance(best.get("artifact_sha256"), str) and bool(best["artifact_sha256"]), "malformed best artifact hash")
    require(isinstance(best.get("rubric_sha256"), str) and bool(best["rubric_sha256"]), "malformed best rubric hash")
    if correction_active and not allow_legacy_provisional:
        require(best["target_met"] is False, "provisional correction best cannot expose target_met=true")
    if "score_exact" in best and best["score_exact"] is not None:
        exact = parse_exact_score(best["score_exact"])
        require(float(round(exact, 6)) == best["score"], "best score_exact mismatches score")
    if "blocker_count" in best:
        require(is_exact_int(best["blocker_count"]) and best["blocker_count"] >= 0, "malformed best blocker_count")
    if "blocker_counts" in best:
        bc = best["blocker_counts"]
        require(
            isinstance(bc, dict)
            and all(isinstance(k, str) and bool(k) and is_exact_int(v) and v >= 0 for k, v in bc.items()),
            "malformed best blocker_counts",
        )
        if "blocker_count" in best:
            require(sum(bc.values()) == best["blocker_count"], "best blocker_counts sum mismatches blocker_count")
    if "criterion_failures" in best:
        cf = best["criterion_failures"]
        require(isinstance(cf, list) and all(isinstance(k, str) and bool(k) for k in cf),
                "malformed best criterion_failures")
    if "strict_target_eligible" in best:
        require(is_exact_bool(best["strict_target_eligible"]), "malformed best strict_target_eligible")


def _validate_pending(pending):
    if pending is None:
        return
    require(isinstance(pending, dict), "malformed pending round")
    require(set(pending.keys()) <= ALLOWED_PENDING_KEYS, "unexpected keys in pending round")
    require(is_exact_int(pending.get("round")) and pending["round"] >= 0, "malformed pending round number")
    require(isinstance(pending.get("pair_id"), str) and bool(re.fullmatch(r"[A-Za-z0-9_-]+", pending["pair_id"])),
            "malformed pending pair_id")
    require(pending.get("phase") in ("editing", "prepared", "judging"), "malformed pending phase")
    if "baseline" in pending:
        require(is_exact_bool(pending["baseline"]), "malformed pending baseline flag")
    if "purpose" in pending:
        require(pending["purpose"] in ("ordinary", "correction-original", "correction-best"),
                "malformed pending purpose")
    for field in ("candidate", "candidate_hash", "guards", "rubric_hash", "score_report"):
        if field in pending and pending[field] is not None:
            require(isinstance(pending[field], str) and bool(pending[field]), f"malformed pending {field}")
    if "last_refusal" in pending:
        lr = pending["last_refusal"]
        require(isinstance(lr, str) and bool(lr.strip()) and len(lr) <= 2000, "malformed pending last_refusal")
    if "refused_pairs" in pending:
        rp = pending["refused_pairs"]
        require(
            isinstance(rp, list)
            and all(isinstance(p, str) and bool(re.fullmatch(r"[A-Za-z0-9_-]+", p)) for p in rp),
            "malformed pending refused_pairs",
        )


def _validate_round_row(row):
    require(isinstance(row, dict), "malformed round row")
    require(is_exact_int(row.get("round")) and row["round"] >= 0, "malformed round number")
    require(isinstance(row.get("pair_id"), str) and bool(row["pair_id"]), "malformed round pair_id")
    require(isinstance(row.get("decision"), str) and bool(row["decision"].strip()), "malformed round decision")
    require(is_exact_bool(row.get("accepted")), "malformed round accepted flag")
    require(is_exact_bool(row.get("target_met")), "malformed round target_met flag")
    require(is_exact_int(row.get("calls_consumed")) and row["calls_consumed"] >= 0, "malformed round calls_consumed")
    if row.get("score") is not None:
        require(is_finite_number(row["score"]), "malformed round score")
    if row.get("score_exact") is not None:
        exact = parse_exact_score(row["score_exact"])
        require(row.get("score") is not None and float(round(exact, 6)) == row["score"],
                "round score_exact mismatches score")
    if row.get("blocker_count") is not None:
        require(is_exact_int(row["blocker_count"]) and row["blocker_count"] >= 0, "malformed round blocker_count")
    if row.get("blocker_counts") is not None:
        bc = row["blocker_counts"]
        require(
            isinstance(bc, dict)
            and all(isinstance(k, str) and bool(k) and is_exact_int(v) and v >= 0 for k, v in bc.items()),
            "malformed round blocker_counts",
        )
        if row.get("blocker_count") is not None:
            require(sum(bc.values()) == row["blocker_count"], "round blocker_counts sum mismatches blocker_count")
    if "strict_target_eligible" in row:
        require(is_exact_bool(row["strict_target_eligible"]), "malformed round strict_target_eligible")


def _validate_correction(correction):
    if correction is None:
        return
    require(isinstance(correction, dict), "malformed correction state")
    require(correction.get("phase") in ("original", "best"), "malformed correction phase")
    require(isinstance(correction.get("rubric_hash"), str) and bool(correction["rubric_hash"]),
            "malformed correction rubric_hash")
    _validate_best(correction.get("best"), correction_active=False)
    require(correction.get("best") is not None, "malformed correction best")
    if "incomplete" in correction:
        require(is_exact_bool(correction["incomplete"]), "malformed correction incomplete flag")
    if "original_target_met" in correction:
        require(is_exact_bool(correction["original_target_met"]), "malformed correction original_target_met")


def _validate_reservation(res, max_budget_version, allow_legacy=False):
    require(isinstance(res, dict), "malformed reservation entry")
    require(set(res.keys()) <= ALLOWED_RESERVATION_KEYS, "unexpected keys in reservation entry")
    require(isinstance(res.get("reservation_id"), str) and bool(re.fullmatch(r"[A-Za-z0-9_-]+", res["reservation_id"])),
            "malformed reservation_id")
    require(isinstance(res.get("pair_id"), str) and res["pair_id"] == res["reservation_id"],
            "malformed reservation pair_id")
    require(res.get("kind") in ("pair", "external"), "malformed reservation kind")
    require(is_exact_int(res.get("calls")), "malformed reservation calls")
    if "legacy" in res:
        require(allow_legacy and res["legacy"] is True, "invalid legacy marker in reservation entry")
    if res["kind"] == "pair":
        require(res["calls"] == 2, "pair reservation must consume exactly 2 calls")
        require(isinstance(res.get("candidate_sha256"), str) and bool(res["candidate_sha256"]),
                "pair reservation missing candidate_sha256")
        require(isinstance(res.get("rubric_sha256"), str) and bool(res["rubric_sha256"]),
                "pair reservation missing rubric_sha256")
        if "prompt_sha256" in res:
            require(isinstance(res["prompt_sha256"], str) and bool(res["prompt_sha256"]),
                    "malformed pair reservation prompt_sha256")
    else:
        require(res["calls"] >= 1, "external reservation must consume at least 1 call")
        require(
            "candidate_sha256" not in res and "rubric_sha256" not in res and "prompt_sha256" not in res,
            "external reservation cannot carry pair hash metadata",
        )
    require(
        is_exact_int(res.get("budget_version")) and 0 <= res["budget_version"] <= max_budget_version,
        "malformed reservation budget_version",
    )
    require(is_finite_number(res.get("deadline")), "malformed reservation deadline")
    require(is_exact_int(res.get("max_calls")) and res["max_calls"] > 0, "malformed reservation max_calls")


def _best_matches_row(best, row):
    """Verify a newly retained best matches the scored round row that produced it."""
    if not isinstance(best, dict):
        return False
    if (
        not _exact_equal(best.get("round"), row.get("round"))
        or not _exact_equal(best.get("score"), row.get("score"))
        or not _exact_equal(best.get("artifact_sha256"), row.get("artifact_sha256"))
        or not _exact_equal(best.get("rubric_sha256"), row.get("rubric_sha256"))
    ):
        return False
    if "blocker_count" in best and row.get("blocker_count") is not None and not _exact_equal(best["blocker_count"], row["blocker_count"]):
        return False
    if "blocker_counts" in best and row.get("blocker_counts") is not None and not _exact_equal(best["blocker_counts"], row["blocker_counts"]):
        return False
    if "criterion_failures" in best and "criterion_failures" in row and not _exact_equal(best["criterion_failures"], row["criterion_failures"]):
        return False
    if "score_exact" in best and row.get("score_exact") is not None and not _exact_equal(best["score_exact"], row["score_exact"]):
        return False
    if "strict_target_eligible" in best and "strict_target_eligible" in row and not _exact_equal(best["strict_target_eligible"], row["strict_target_eligible"]):
        return False
    return True


def _rounds_prefix_valid(prev, curr):
    """Verify rounds is append-only (allowing only correction-best target_met promotion)."""
    prev_rounds = prev["rounds"]
    curr_rounds = curr["rounds"]
    if len(curr_rounds) not in (len(prev_rounds), len(prev_rounds) + 1):
        return False
    can_promote = bool(
        prev.get("correction")
        and prev["correction"].get("phase") == "best"
        and curr.get("correction") is None
        and curr.get("stop_reason") == "target reached"
        and isinstance(curr.get("best"), dict)
    )
    promoted_count = 0
    for old_row, new_row in zip(prev_rounds, curr_rounds):
        if _exact_equal(new_row, old_row):
            continue
        if (
            can_promote
            and _exact_equal(old_row.get("round"), curr["best"].get("round"))
            and old_row.get("target_met") is False
            and _exact_equal(new_row, dict(old_row, target_met=True))
        ):
            promoted_count += 1
            continue
        return False
    return promoted_count <= 1


def _validate_record_shape(record, index, init_state, has_reservations, version_limits, allow_legacy_res=False):
    """Validate one journal record's schema, exact field types, limits, and invariants."""
    require(isinstance(record, dict), "malformed iteration sequence")
    event = record.get("event")
    state = record.get("state")
    require(
        is_exact_int(record.get("sequence"))
        and record["sequence"] == index
        and is_finite_number(record.get("time"))
        and isinstance(event, str)
        and bool(event.strip())
        and isinstance(state, dict)
        and is_exact_int(state.get("schema_version"))
        and state["schema_version"] == 1,
        "malformed iteration sequence",
    )
    for field in ("seats", "original_sha256", "started_at", "rubric_path"):
        require(_exact_equal(state.get(field), init_state.get(field)), "run limits or original changed")
    require(is_finite_number(state.get("started_at")), "run limits or original changed")
    require(isinstance(state.get("seats"), list) and len(state["seats"]) == 2, "run limits or original changed")
    require(isinstance(state.get("original_sha256"), str) and bool(state["original_sha256"]),
            "run limits or original changed")
    require(isinstance(state.get("rubric_path"), str) and bool(state["rubric_path"]),
            "run limits or original changed")

    deadline = state.get("deadline")
    max_calls = state.get("max_calls")
    max_rounds = state.get("max_rounds")
    if "max_stalls" in state:
        require(is_exact_int(state["max_stalls"]) and 0 <= state["max_stalls"] <= 20,
                "run limits or original changed")
    max_stalls = state.get("max_stalls", 2)
    require(
        is_finite_number(deadline)
        and is_exact_int(max_calls)
        and max_calls > 0
        and is_exact_int(max_rounds)
        and 1 <= max_rounds <= 50
        and is_exact_int(max_stalls)
        and 0 <= max_stalls <= 20,
        "run limits or original changed",
    )
    require(is_exact_int(state.get("next_round")) and state["next_round"] >= 0, "malformed iteration sequence")
    require(is_exact_int(state.get("stalls")) and state["stalls"] >= 0, "malformed iteration sequence")
    require(isinstance(state.get("rounds"), list), "malformed iteration sequence")
    for row in state["rounds"]:
        _validate_round_row(row)
    stop = state.get("stop_reason")
    require(stop is None or (isinstance(stop, str) and bool(stop.strip())), "malformed iteration sequence")
    if "terminal_failure" in state:
        require(is_exact_bool(state["terminal_failure"]), "malformed iteration sequence")
    if "extensions" in state:
        require(isinstance(state["extensions"], list), "malformed iteration sequence")
    if "refused_pairs" in state:
        rp = state["refused_pairs"]
        require(isinstance(rp, list) and all(isinstance(p, str) and bool(p) for p in rp),
                "malformed iteration sequence")
    _validate_pending(state.get("pending"))
    _validate_correction(state.get("correction"))

    allow_legacy_provisional = bool(
        not has_reservations
        and isinstance(state.get("correction"), dict)
        and state["correction"].get("phase") == "best"
        and not state["correction"].get("incomplete")
    )
    _validate_best(
        state.get("best"),
        correction_active=state.get("correction") is not None,
        allow_legacy_provisional=allow_legacy_provisional,
    )

    # Enforce both directions of target_met <-> "target reached".
    if stop == "target reached":
        require(
            isinstance(state.get("best"), dict)
            and state["best"].get("target_met") is True
            and state.get("correction") is None
            and state["best"].get("strict_target_eligible", True) is True,
            "target reached stop requires verified target_met best and no active correction",
        )
    if isinstance(state.get("best"), dict) and state["best"].get("target_met") is True:
        if not allow_legacy_provisional:
            require(
                stop == "target reached"
                and state.get("correction") is None
                and state["best"].get("strict_target_eligible", True) is True,
                "target_met=true requires strict target eligibility and target reached stop",
            )

    exts = state.get("extensions", [])
    if has_reservations:
        require(isinstance(state.get("reservations"), list), "malformed reservation ledger in journal")
        require(is_exact_int(state.get("calls_consumed")) and state["calls_consumed"] >= 0,
                "malformed calls_consumed in journal")
        seen_res_ids = set()
        for res in state["reservations"]:
            _validate_reservation(res, len(exts), allow_legacy=allow_legacy_res)
            require(res["reservation_id"] not in seen_res_ids, "duplicate reservation_id in journal")
            seen_res_ids.add(res["reservation_id"])
            require(
                res["budget_version"] < len(version_limits)
                and _exact_equal((res["deadline"], res["max_calls"]), version_limits[res["budget_version"]]),
                "reservation limits mismatch authorized budget version",
            )
        require(state["calls_consumed"] == sum(r["calls"] for r in state["reservations"]),
                "journal calls_consumed mismatches reservations")
        require(state["calls_consumed"] <= max_calls, "journal calls_consumed exceeds max_calls")
    else:
        require("reservations" not in state and "calls_consumed" not in state,
                "inconsistent reservation ledger in journal")


def _validate_initialized_record(record):
    """Validate record 0 ('initialized') and return (has_reservations, version_limits)."""
    require(isinstance(record, dict) and record.get("event") == "initialized",
            "unmanaged or malformed iteration ledger")
    init_state = record.get("state")
    require(isinstance(init_state, dict), "malformed iteration sequence")
    has_reservations = "reservations" in init_state
    deadline = init_state.get("deadline")
    max_calls = init_state.get("max_calls")
    version_limits = [(deadline, max_calls)]
    _validate_record_shape(record, 0, init_state, has_reservations, version_limits, allow_legacy_res=False)
    exts = init_state.get("extensions", [])
    require(
        init_state["rounds"] == []
        and init_state["best"] is None
        and init_state["pending"] is None
        and init_state["next_round"] == 0
        and init_state["stalls"] == 0
        and init_state["stop_reason"] is None
        and init_state.get("terminal_failure", False) is False
        and init_state.get("correction") is None
        and exts == []
        and init_state.get("refused_pairs", []) == [],
        "malformed initialized state",
    )
    if has_reservations:
        require(init_state["reservations"] == [] and init_state["calls_consumed"] == 0,
                "malformed initialized reservation state")
    return has_reservations, version_limits


def _in_legacy_reconciliation_batch(records):
    """Return True when records ends at legacy-migrated or its contiguous legacy reservation batch."""
    if not records:
        return False
    for rec in reversed(records):
        ev = rec.get("event")
        state = rec.get("state")
        if ev == "legacy-migrated" and isinstance(state, dict) and "reservations" in state:
            return True
        if ev in ("pair-reserved", "external-call-reserved") and isinstance(state, dict):
            res = state.get("reservations")
            if isinstance(res, list) and res and res[-1].get("legacy") is True:
                continue
        return False
    return False


def _is_legacy_stop_record(prev, state, event):
    """Return True iff (prev -> state) is a pre-v12.1 stop record whose event equals stop_reason."""
    if prev is None or "reservations" in prev or "reservations" in state:
        return False
    if not (isinstance(state.get("stop_reason"), str) and _exact_equal(state.get("stop_reason"), event)):
        return False
    if (
        (prev["stop_reason"] is None or _exact_equal(prev["stop_reason"], event))
        and _exact_equal(state.get("rounds"), prev["rounds"])
        and _exact_equal(state.get("pending"), prev["pending"])
    ):
        return True
    return bool(
        prev["stop_reason"] is None
        and prev["pending"] is not None
        and state.get("pending") is None
        and isinstance(state.get("rounds"), list)
        and len(state["rounds"]) == len(prev["rounds"]) + 1
        and isinstance(state["rounds"][-1], dict)
        and state["rounds"][-1].get("score") is None
        and _exact_equal(state["rounds"][-1].get("decision"), event)
    )


def _validate_transition(prev_record, record, index, init_state, version_limits,
                         has_reservations, migrated, prior_records=None,
                         in_legacy_batch=False):
    """Validate a single (prev_record -> record) journal transition.

    Returns (next_has_reservations, next_migrated, appended_limit_or_None, next_in_legacy_batch).
    """
    require(isinstance(record, dict), "malformed iteration sequence")
    event = record.get("event")
    state = record.get("state")
    require(isinstance(event, str) and bool(event.strip()) and isinstance(state, dict),
            "malformed iteration sequence")

    prev = prev_record["state"]
    prev_stalls_limit = prev.get("max_stalls", 2)
    prev_exts = prev.get("extensions", [])
    prev_refused = prev.get("refused_pairs", [])
    prev_tf = is_terminal_failure(prev)

    is_legacy_stop_record = (not has_reservations) and _is_legacy_stop_record(prev, state, event)
    is_real_migration = event == "legacy-migrated" and not is_legacy_stop_record
    is_real_extension = event == "budget-extended" and not is_legacy_stop_record

    next_has_reservations = True if is_real_migration else has_reservations
    next_migrated = True if is_real_migration else migrated
    prospective_limits = (
        version_limits + [(state.get("deadline"), state.get("max_calls"))]
        if is_real_extension
        else version_limits
    )
    _validate_record_shape(
        record, index, init_state, next_has_reservations, prospective_limits, allow_legacy_res=next_migrated
    )

    deadline = state["deadline"]
    max_calls = state["max_calls"]
    max_rounds = state["max_rounds"]
    max_stalls = state.get("max_stalls", 2)
    exts = state.get("extensions", [])
    curr_refused = state.get("refused_pairs", [])

    # Terminal failure and incomplete correction flags are strictly sticky.
    if prev.get("terminal_failure") is True:
        require(state.get("terminal_failure") is True, "cannot clear terminal_failure")
    prev_corr = prev.get("correction")
    if isinstance(prev_corr, dict) and prev_corr.get("incomplete") is True:
        require(_exact_equal(state.get("correction"), prev_corr),
                "incomplete correction state is sticky and cannot be cleared or altered")

    # Terminal states ("target reached" or terminal provider failure) are immutable.
    if prev["stop_reason"] == "target reached" or prev_tf:
        require(not is_real_extension and not is_real_migration,
                "terminal refinement state cannot be extended or migrated")
        is_stop_ev = (
            event == "stopped"
            or is_legacy_stop_record
            or (not has_reservations and event not in STRUCTURED_NON_STOP_EVENTS)
        )
        require(is_stop_ev, "terminal refinement state only permits idempotent stop records")
        require(
            _exact_equal(state["stop_reason"], prev["stop_reason"])
            and _exact_equal(deadline, prev["deadline"])
            and _exact_equal(max_calls, prev["max_calls"])
            and _exact_equal(max_rounds, prev["max_rounds"])
            and _exact_equal(max_stalls, prev_stalls_limit)
            and _exact_equal(exts, prev_exts)
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["pending"], prev["pending"])
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(curr_refused, prev_refused),
            "terminal refinement state cannot be reopened or altered",
        )
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "terminal refinement state cannot alter reservations",
            )
        return has_reservations, migrated, None, False

    # Append-only checks across all non-terminal transitions.
    require(_rounds_prefix_valid(prev, state), "rounds history cannot be rewritten")
    require(
        len(curr_refused) >= len(prev_refused)
        and _exact_equal(curr_refused[:len(prev_refused)], prev_refused),
        "refused_pairs history cannot be rewritten",
    )
    if has_reservations:
        prev_res = prev["reservations"]
        curr_res = state["reservations"]
        require(
            len(curr_res) >= len(prev_res)
            and _exact_equal(curr_res[:len(prev_res)], prev_res),
            "reservations history cannot be rewritten",
        )
        require(state["calls_consumed"] >= prev["calls_consumed"], "calls_consumed cannot decrease")

    if is_real_migration:
        require(not has_reservations and not migrated,
                "legacy-migrated is only allowed once on an unmigrated legacy ledger")
        require("reservations" not in prev and "calls_consumed" not in prev,
                "legacy-migrated requires unmigrated prior state")
        require(
            _exact_equal(deadline, prev["deadline"])
            and _exact_equal(max_calls, prev["max_calls"])
            and _exact_equal(max_rounds, prev["max_rounds"])
            and _exact_equal(max_stalls, prev_stalls_limit)
            and _exact_equal(exts, prev_exts)
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and _exact_equal(state["pending"], prev["pending"])
            and _exact_equal(state["stop_reason"], prev["stop_reason"])
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev_tf),
            "legacy-migrated cannot alter historical run evidence, limits, or state",
        )
        legacy_provisional = bool(
            isinstance(prev.get("correction"), dict)
            and prev["correction"].get("phase") == "best"
            and not prev["correction"].get("incomplete")
            and isinstance(prev.get("best"), dict)
            and prev["best"].get("target_met") is True
        )
        if legacy_provisional:
            expected_best = dict(prev["best"], target_met=False)
            expected_corr = dict(prev["correction"], original_target_met=True)
        else:
            expected_best = prev.get("best")
            expected_corr = prev.get("correction")
        require(_exact_equal(state.get("best"), expected_best), "legacy-migrated altered best unexpectedly")
        require(_exact_equal(state.get("correction"), expected_corr),
                "legacy-migrated altered correction unexpectedly")

        # Validate bound reservations against all historical journal evidence.
        res_list = state["reservations"]
        prev_bv = 0
        for res in res_list:
            require(res.get("legacy") is True, "legacy-migrated reservations must carry legacy marker")
            require(res["budget_version"] >= prev_bv, "legacy-migrated reservation budget_version regressed")
            prev_bv = res["budget_version"]
        res_by_id = {r["pair_id"]: r for r in res_list}
        max_round_spent = max((r.get("calls_consumed", 0) for r in prev["rounds"]), default=0)
        require(state["calls_consumed"] >= max_round_spent,
                "legacy-migrated calls_consumed is below historical round spend")
        if prior_records is not None:
            num_ext_events = 0
            for idx, prior in enumerate(prior_records):
                pe = prior["event"]
                ps = prior["state"]
                prev_ps = prior_records[idx - 1]["state"] if idx > 0 else None
                if _is_legacy_stop_record(prev_ps, ps, pe):
                    continue
                if pe == "pair-reserved":
                    pp = ps["pending"]
                    res = res_by_id.get(pp["pair_id"])
                    require(
                        res is not None
                        and res["kind"] == "pair"
                        and res["calls"] == 2
                        and _exact_equal(res["candidate_sha256"], pp.get("candidate_hash"))
                        and _exact_equal(res["rubric_sha256"], pp.get("rubric_hash")),
                        "legacy-migrated missing or mismatched prior pair reservation",
                    )
                elif pe == "external-call-reserved":
                    num_ext_events += 1
            ext_count = sum(1 for r in res_list if r["kind"] == "external")
            require(ext_count >= num_ext_events,
                    "legacy-migrated missing prior external call reservation")
        for row in prev["rounds"]:
            if row.get("score") is not None or row.get("score_report") is not None:
                res = res_by_id.get(row["pair_id"])
                require(res is not None and res["kind"] == "pair" and res["calls"] == 2,
                        "legacy-migrated missing scored round reservation")
                if row.get("artifact_sha256") is not None:
                    require(_exact_equal(res["candidate_sha256"], row["artifact_sha256"]),
                            "legacy-migrated scored round candidate hash mismatch")
                if row.get("rubric_sha256") is not None:
                    require(_exact_equal(res["rubric_sha256"], row["rubric_sha256"]),
                            "legacy-migrated scored round rubric hash mismatch")
        for rid in prev_refused:
            res = res_by_id.get(rid)
            require(res is not None and res["kind"] == "pair" and res["calls"] == 2,
                    "legacy-migrated missing refused pair reservation")
        if isinstance(prev.get("pending"), dict) and prev["pending"].get("phase") == "judging":
            pp = prev["pending"]
            res = res_by_id.get(pp["pair_id"])
            require(
                res is not None
                and res["kind"] == "pair"
                and res["calls"] == 2
                and _exact_equal(res["candidate_sha256"], pp.get("candidate_hash"))
                and _exact_equal(res["rubric_sha256"], pp.get("rubric_hash")),
                "legacy-migrated missing active judging reservation",
            )
        return True, True, None, True

    if is_real_extension:
        require(
            prev["pending"] is None or is_refused_pending(prev),
            "run limits or original changed",
        )
        require(
            prev["stop_reason"] not in ("target reached", PROVIDER_FAILURE_REASON)
            and not prev_tf
            and not (prev.get("correction") and prev["correction"].get("incomplete")),
            "run limits or original changed",
        )
        require(
            not (
                prev.get("correction") is None
                and isinstance(prev.get("best"), dict)
                and prev["best"].get("strict_target_eligible") is True
            ),
            "run limits or original changed",
        )
        require(
            deadline >= prev["deadline"]
            and max_calls >= prev["max_calls"]
            and max_rounds >= prev["max_rounds"]
            and stalls_limit_monotonic(prev_stalls_limit, max_stalls),
            "run limits or original changed",
        )
        require(len(exts) == len(prev_exts) + 1 and _exact_equal(exts[:-1], prev_exts),
                "malformed budget extension record")
        new_ext = exts[-1]
        require(isinstance(new_ext, dict), "malformed budget extension record")
        ext_reason = new_ext.get("reason")
        require(isinstance(ext_reason, str) and bool(ext_reason.strip()) and len(ext_reason) <= 2000,
                "malformed budget extension reason")
        require(is_finite_number(new_ext.get("at")) and new_ext["at"] >= init_state["started_at"],
                "malformed budget extension timestamp")
        ext_prev = new_ext.get("previous")
        ext_upd = new_ext.get("updated")
        require(isinstance(ext_prev, dict) and isinstance(ext_upd, dict),
                "malformed budget extension limits")
        require(
            is_finite_number(ext_prev.get("deadline"))
            and _exact_equal(ext_prev["deadline"], prev["deadline"])
            and is_exact_int(ext_prev.get("max_calls"))
            and _exact_equal(ext_prev["max_calls"], prev["max_calls"])
            and is_exact_int(ext_prev.get("max_rounds"))
            and _exact_equal(ext_prev["max_rounds"], prev["max_rounds"])
            and is_exact_int(ext_prev.get("max_stalls"))
            and _exact_equal(ext_prev["max_stalls"], prev_stalls_limit)
            and is_exact_int(ext_prev.get("stalls"))
            and _exact_equal(ext_prev["stalls"], prev["stalls"]),
            "budget extension previous limits mismatch journal",
        )
        ext_prev_stop = ext_prev.get("stop_reason")
        require(ext_prev_stop is None or isinstance(ext_prev_stop, str),
                "malformed budget extension previous stop_reason")
        expected_prev_stop = stop_reason(prev, now=new_ext["at"])
        require(_exact_equal(ext_prev_stop, expected_prev_stop),
                "budget extension previous stop_reason mismatch")
        require(
            not (prev.get("correction") and (prev["correction"].get("incomplete") or expected_prev_stop is not None)),
            "run limits or original changed",
        )
        require(
            is_finite_number(ext_upd.get("deadline"))
            and _exact_equal(ext_upd["deadline"], deadline)
            and new_ext["at"] < deadline
            and is_exact_int(ext_upd.get("max_calls"))
            and _exact_equal(ext_upd["max_calls"], max_calls)
            and is_exact_int(ext_upd.get("max_rounds"))
            and _exact_equal(ext_upd["max_rounds"], max_rounds)
            and is_exact_int(ext_upd.get("max_stalls"))
            and _exact_equal(ext_upd["max_stalls"], max_stalls),
            "budget extension updated limits mismatch journal",
        )
        limits_changed = (
            deadline != prev["deadline"]
            or max_calls != prev["max_calls"]
            or max_rounds != prev["max_rounds"]
            or max_stalls != prev_stalls_limit
        )
        require(limits_changed or ext_prev_stop is not None,
                "budget extension must change a limit or reopen a soft stop")
        if prev["pending"] is None:
            require(prev["next_round"] <= max_rounds, "budget extension lacks round capacity")
        require(
            _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["pending"], prev["pending"])
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False))
            and state["stop_reason"] is None,
            "budget extension cannot alter run evidence or state",
        )
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "budget extension cannot alter reservations",
            )
            require(
                state["calls_consumed"] + required_scoring_calls(prev) <= max_calls,
                "budget extension lacks required scoring call capacity",
            )
        reopening_stall = is_stall_stop(ext_prev_stop)
        stalls_limit_changed = max_stalls != prev_stalls_limit
        expected_stalls = 0 if (reopening_stall or stalls_limit_changed) else prev["stalls"]
        require(_exact_equal(state["stalls"], expected_stalls), "budget extension altered stalls unexpectedly")
        require(max_stalls == 0 or state["stalls"] < max_stalls,
                "budget extension stalls still at or above max_stalls")
        return has_reservations, migrated, (deadline, max_calls), False

    # All non-budget-extended events must preserve limits and extension history,
    # and cannot clear or change an existing stop_reason.
    require(
        _exact_equal(deadline, prev["deadline"])
        and _exact_equal(max_calls, prev["max_calls"])
        and _exact_equal(max_rounds, prev["max_rounds"])
        and _exact_equal(max_stalls, prev_stalls_limit)
        and _exact_equal(exts, prev_exts),
        "run limits or original changed",
    )
    if prev["stop_reason"] is not None:
        require(_exact_equal(state["stop_reason"], prev["stop_reason"]),
                "non-extension event cannot clear or change stop_reason")
    if state["stop_reason"] == "target reached" and prev["stop_reason"] != "target reached":
        require(event in ("baseline retained", "accepted", "rejected") and not is_legacy_stop_record,
                "only verified scoring events can record target reached")

    next_in_legacy_batch = False

    if is_legacy_stop_record or event == "stopped" or (not has_reservations and event not in STRUCTURED_NON_STOP_EVENTS):
        require(state["stop_reason"] is not None, f"unrecognized non-stop event: {event}")
        require(state["stop_reason"] != "target reached",
                "stop event cannot transition run to target reached")
        if state["stop_reason"] == PROVIDER_FAILURE_REASON and has_reservations:
            require(state.get("terminal_failure") is True,
                    "provider failure stop must record terminal_failure=true")
        require(
            _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(curr_refused, prev_refused),
            "invalid stop transition",
        )
        if prev["pending"] is not None and state["pending"] is None:
            require(len(state["rounds"]) == len(prev["rounds"]) + 1, "invalid stop close transition")
            new_row = state["rounds"][-1]
            require(
                _exact_equal(new_row["decision"], state["stop_reason"])
                and _exact_equal(new_row["round"], prev["pending"]["round"])
                and _exact_equal(new_row["pair_id"], prev["pending"]["pair_id"])
                and new_row["accepted"] is False
                and new_row["score"] is None
                and new_row["target_met"] is False,
                "malformed stop close round row",
            )
            is_corr_best = prev["pending"].get("purpose") == "correction-best"
            is_base_pending = prev["best"] is None or prev["pending"].get("round") == 0
            expected_stalls = prev["stalls"] if (is_corr_best or is_base_pending) else prev["stalls"] + 1
            require(_exact_equal(state["stalls"], expected_stalls), "stop close altered stalls unexpectedly")
        else:
            require(
                _exact_equal(state["pending"], prev["pending"])
                and _exact_equal(state["rounds"], prev["rounds"])
                and _exact_equal(state["stalls"], prev["stalls"]),
                "invalid stop transition",
            )
        if prev_corr is not None:
            expected_correction = dict(prev_corr, incomplete=True)
            expected_best = dict(prev_corr["best"], target_met=False)
        else:
            expected_correction = None
            expected_best = prev.get("best")
        require(_exact_equal(state.get("correction"), expected_correction), "stop event cannot alter correction")
        require(_exact_equal(state.get("best"), expected_best), "stop event cannot alter retained best")
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "stop event cannot alter reservations",
            )

    elif event == "round-begun":
        require(
            prev["pending"] is None
            and prev["stop_reason"] is None
            and state["pending"] is not None
            and _exact_equal(state["next_round"], prev["next_round"] + 1)
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and state["stop_reason"] is None
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            "invalid round-begun transition",
        )
        p = state["pending"]
        pid = p["pair_id"]
        require(
            p["phase"] == "editing"
            and _exact_equal(p["round"], prev["next_round"])
            and pid not in prev_refused
            and not any(r["pair_id"] == pid for r in prev["rounds"])
            and (not has_reservations or not any(r["pair_id"] == pid for r in prev["reservations"])),
            "invalid round-begun pending state",
        )
        expected_pending = {"round": prev["next_round"], "pair_id": pid, "phase": "editing"}
        if "baseline" in p or has_reservations:
            expected_pending["baseline"] = prev["best"] is None
        require(_exact_equal(p, expected_pending), "invalid round-begun pending fields")
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "round-begun cannot alter reservations",
            )

    elif event == "candidate-prepared":
        require(
            prev["pending"] is not None
            and prev["pending"]["phase"] == "editing"
            and prev["stop_reason"] is None
            and state["pending"] is not None
            and state["pending"]["phase"] == "prepared"
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and state["stop_reason"] is None
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            "invalid candidate-prepared transition",
        )
        pp = prev["pending"]
        cp = state["pending"]
        purpose = cp.get("purpose")
        require(
            purpose in ("ordinary", "correction-original", "correction-best")
            and isinstance(cp.get("candidate"), str) and bool(cp["candidate"])
            and isinstance(cp.get("candidate_hash"), str) and bool(cp["candidate_hash"])
            and isinstance(cp.get("guards"), str) and bool(cp["guards"])
            and isinstance(cp.get("rubric_hash"), str) and bool(cp["rubric_hash"]),
            "malformed candidate-prepared pending fields",
        )
        expected_pending = dict(
            pp,
            phase="prepared",
            purpose=purpose,
            candidate=cp["candidate"],
            candidate_hash=cp["candidate_hash"],
            guards=cp["guards"],
            rubric_hash=cp["rubric_hash"],
        )
        if "baseline" in pp:
            require(pp["baseline"] is (prev["best"] is None), "pending baseline mismatches run history")
            expected_pending["baseline"] = pp["baseline"]
        elif "baseline" in cp or has_reservations:
            expected_pending["baseline"] = prev["best"] is None
        require(_exact_equal(cp, expected_pending), "candidate-prepared altered unexpected pending fields")
        if prev["best"] is None:
            require(
                _exact_equal(cp["candidate_hash"], init_state["original_sha256"])
                and purpose == "ordinary",
                "initial baseline preparation must assess the original candidate",
            )
        if purpose == "correction-original":
            require(
                prev.get("correction") is None
                and prev["best"] is not None
                and _exact_equal(cp["candidate_hash"], init_state["original_sha256"]),
                "correction-original preparation requires retained best and original candidate",
            )
        elif purpose == "correction-best":
            require(
                isinstance(prev.get("correction"), dict)
                and prev["correction"].get("phase") == "best"
                and _exact_equal(cp["candidate_hash"], prev["correction"]["best"]["artifact_sha256"])
                and _exact_equal(cp["rubric_hash"], prev["correction"]["rubric_hash"]),
                "correction-best preparation must match retained best and corrected rubric",
            )
        else:
            require(prev.get("correction") is None, "ordinary preparation forbidden during active correction")
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "candidate-prepared cannot alter reservations",
            )

    elif event == "pair-reserved":
        require(
            prev["pending"] is not None
            and prev["pending"]["phase"] == "prepared"
            and prev["stop_reason"] is None
            and state["pending"] is not None
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and state["stop_reason"] is None
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            "invalid pair-reserved transition",
        )
        pp = prev["pending"]
        cp = state["pending"]
        expected_pending = dict(pp, phase="judging")
        if is_refused_pending(prev) and cp["pair_id"] != pp["pair_id"]:
            new_pid = cp["pair_id"]
            require(
                new_pid not in prev_refused
                and new_pid not in pp.get("refused_pairs", [])
                and not any(r["pair_id"] == new_pid for r in prev["rounds"])
                and (not has_reservations or not any(r["pair_id"] == new_pid for r in prev["reservations"])),
                "invalid redispatch pair_id on pair-reserved",
            )
            expected_pending["pair_id"] = new_pid
        require(_exact_equal(cp, expected_pending), "pair-reserved altered unexpected pending fields")
        if pp.get("purpose") == "correction-original":
            expected_corr = {
                "phase": "original",
                "best": prev["best"],
                "rubric_hash": pp["rubric_hash"],
            }
            prev_corr_ok = (
                prev.get("correction") is None
                or (is_refused_pending(prev) and _exact_equal(prev.get("correction"), expected_corr))
            )
            require(
                prev_corr_ok
                and prev.get("best") is not None
                and _exact_equal(state.get("correction"), expected_corr),
                "invalid correction initialization on pair-reserved",
            )
        else:
            require(_exact_equal(state.get("correction"), prev.get("correction")),
                    "pair-reserved cannot initialize or alter correction on non-correction pair")
        if has_reservations:
            require(len(state["reservations"]) == len(prev["reservations"]) + 1,
                    "pair-reserved must append one reservation")
            added = state["reservations"][-1]
            allow_legacy_recovery = in_legacy_batch
            require(
                added["kind"] == "pair"
                and added["calls"] == 2
                and ("legacy" not in added or (allow_legacy_recovery and added["legacy"] is True))
                and _exact_equal(added["pair_id"], cp["pair_id"])
                and _exact_equal(added["reservation_id"], cp["pair_id"])
                and _exact_equal(added["candidate_sha256"], cp["candidate_hash"])
                and _exact_equal(added["rubric_sha256"], cp["rubric_hash"])
                and _exact_equal(added["budget_version"], len(exts))
                and _exact_equal(added["deadline"], deadline)
                and _exact_equal(added["max_calls"], max_calls),
                "invalid pair reservation record in journal",
            )
            needed = required_scoring_calls(prev, correcting_original=(pp.get("purpose") == "correction-original"))
            require(prev["calls_consumed"] + needed <= max_calls,
                    "pair-reserved exceeds available scoring call capacity")
            next_in_legacy_batch = bool(allow_legacy_recovery and added.get("legacy") is True)

    elif event == "external-call-reserved":
        require(
            prev["stop_reason"] is None
            and _exact_equal(state["pending"], prev["pending"])
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and state["stop_reason"] is None
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            "invalid external-call-reserved transition",
        )
        if has_reservations:
            require(len(state["reservations"]) == len(prev["reservations"]) + 1,
                    "external-call-reserved must append one reservation")
            added = state["reservations"][-1]
            allow_legacy_recovery = in_legacy_batch
            require(
                added["kind"] == "external"
                and added["calls"] >= 1
                and ("legacy" not in added or (allow_legacy_recovery and added["legacy"] is True))
                and added["pair_id"] not in prev_refused
                and not any(r["pair_id"] == added["pair_id"] for r in prev["rounds"])
                and not (prev["pending"] and prev["pending"]["pair_id"] == added["pair_id"])
                and _exact_equal(added["budget_version"], len(exts))
                and _exact_equal(added["deadline"], deadline)
                and _exact_equal(added["max_calls"], max_calls),
                "invalid external reservation record in journal",
            )
            require(
                prev["calls_consumed"] + added["calls"] + required_scoring_calls(prev) <= max_calls,
                "external-call-reserved spends reserved scoring capacity",
            )
            next_in_legacy_batch = bool(allow_legacy_recovery and added.get("legacy") is True)

    elif event == "pair refused before launch":
        require(
            prev["pending"] is not None
            and prev["pending"]["phase"] == "judging"
            and prev["stop_reason"] is None
            and state["pending"] is not None
            and _exact_equal(curr_refused, prev_refused + [prev["pending"]["pair_id"]])
            and _exact_equal(state["next_round"], prev["next_round"])
            and _exact_equal(state["rounds"], prev["rounds"])
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"])
            and state["stop_reason"] is None
            and _exact_equal(state.get("correction"), prev.get("correction"))
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            "invalid pair-refused transition",
        )
        last_refusal = state["pending"].get("last_refusal")
        require(isinstance(last_refusal, str) and bool(last_refusal.strip()) and len(last_refusal) <= 2000,
                "malformed last_refusal on pair-refused")
        expected_pending = dict(
            prev["pending"],
            phase="prepared",
            refused_pairs=prev["pending"].get("refused_pairs", []) + [prev["pending"]["pair_id"]],
            last_refusal=last_refusal,
        )
        require(_exact_equal(state["pending"], expected_pending), "pair-refused altered unexpected pending fields")
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                "pair-refused cannot alter reservations",
            )

    elif event in ("guard failure", "unchanged candidate"):
        require(
            prev["pending"] is not None
            and prev["pending"]["phase"] == "editing"
            and prev["stop_reason"] is None
            and prev.get("correction") is None
            and prev["best"] is not None
            and state["pending"] is None
            and state.get("correction") is None
            and _exact_equal(state["next_round"], prev["next_round"])
            and len(state["rounds"]) == len(prev["rounds"]) + 1
            and _exact_equal(state["best"], prev["best"])
            and _exact_equal(state["stalls"], prev["stalls"] + 1)
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            f"invalid {event} transition",
        )
        new_row = state["rounds"][-1]
        require(
            new_row["decision"] == event
            and _exact_equal(new_row["round"], prev["pending"]["round"])
            and _exact_equal(new_row["pair_id"], prev["pending"]["pair_id"])
            and new_row["accepted"] is False
            and new_row["score"] is None
            and new_row["target_met"] is False,
            f"malformed {event} round row",
        )
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                f"{event} cannot alter reservations",
            )

    elif event in ("baseline retained", "accepted", "rejected"):
        require(
            prev["pending"] is not None
            and prev["pending"]["phase"] == "judging"
            and state["pending"] is None
            and _exact_equal(state["next_round"], prev["next_round"])
            and len(state["rounds"]) == len(prev["rounds"]) + 1
            and _exact_equal(curr_refused, prev_refused)
            and _exact_equal(state.get("terminal_failure", False), prev.get("terminal_failure", False)),
            f"invalid {event} transition",
        )
        pp = prev["pending"]
        new_row = state["rounds"][-1]
        require(
            new_row["decision"] == event
            and _exact_equal(new_row["round"], pp["round"])
            and _exact_equal(new_row["pair_id"], pp["pair_id"])
            and new_row["accepted"] is (event == "accepted")
            and new_row["score"] is not None,
            f"malformed {event} round row",
        )
        if state.get("correction") is not None:
            require(new_row["target_met"] is False, "provisional correction round cannot expose target_met=true")

        is_initial_baseline = prev["best"] is None
        is_corr_orig = isinstance(prev_corr, dict) and prev_corr.get("phase") == "original"
        is_corr_best = isinstance(prev_corr, dict) and prev_corr.get("phase") == "best"
        if event == "baseline retained":
            require(is_initial_baseline or is_corr_orig,
                    "baseline retained requires missing best or correction-original")
            require(_exact_equal(pp.get("candidate_hash"), init_state["original_sha256"]),
                    "baseline retained must assess the original candidate")
            if is_corr_orig:
                require(pp.get("purpose") == "correction-original",
                        "correction-original baseline must have correction-original purpose")
        else:
            require(not is_initial_baseline and not is_corr_orig,
                    "initial baseline or correction-original must record baseline retained")

        # Validate exact correction state transitions.
        rolled_back = False
        curr_corr = state.get("correction")
        if prev_corr is None:
            require(curr_corr is None, f"{event} cannot invent correction state")
        elif is_corr_orig:
            rollback_orig = dict(prev_corr, incomplete=True)
            rollback_best_legacy = dict(prev_corr, phase="best", incomplete=True)
            if (
                state["stop_reason"] is not None
                and isinstance(curr_corr, dict)
                and curr_corr.get("incomplete") is True
                and (
                    _exact_equal(curr_corr, rollback_orig)
                    or (not has_reservations and _exact_equal(curr_corr, rollback_best_legacy))
                )
            ):
                require(_exact_equal(state["best"], dict(prev_corr["best"], target_met=False)),
                        "correction-original rollback must restore previous best")
                rolled_back = True
            elif prev_corr["best"]["artifact_sha256"] == init_state["original_sha256"]:
                require(curr_corr is None, "same-bytes rubric correction must clear correction")
            else:
                expected_corr = dict(prev_corr, phase="best")
                if has_reservations or (isinstance(curr_corr, dict) and "original_target_met" in curr_corr):
                    otm = curr_corr.get("original_target_met") if isinstance(curr_corr, dict) else None
                    require(is_exact_bool(otm), "correction original->best requires boolean original_target_met")
                    if "strict_target_eligible" in new_row and new_row["strict_target_eligible"] is False:
                        require(otm is False, "original_target_met cannot be true without strict target eligibility")
                    expected_corr["original_target_met"] = otm
                require(_exact_equal(curr_corr, expected_corr),
                        "invalid correction original->best transition")
        elif is_corr_best:
            require(pp.get("purpose") == "correction-best",
                    "correction phase best requires correction-best pending purpose")
            if (
                state["stop_reason"] is not None
                and isinstance(curr_corr, dict)
                and curr_corr.get("incomplete") is True
            ):
                require(
                    _exact_equal(curr_corr, dict(prev_corr, incomplete=True))
                    and _exact_equal(state["best"], dict(prev_corr["best"], target_met=False)),
                    "invalid correction-best rollback",
                )
                rolled_back = True
            else:
                require(curr_corr is None, "completed correction-best must clear correction")

        if event == "baseline retained":
            require(_exact_equal(state["stalls"], prev["stalls"]), "baseline retained cannot alter stalls")
        elif event == "accepted":
            expected_stalls = prev["stalls"] if is_corr_best else 0
            require(_exact_equal(state["stalls"], expected_stalls), "accepted transition altered stalls unexpectedly")
        else:
            expected_stalls = prev["stalls"] if is_corr_best else prev["stalls"] + 1
            require(_exact_equal(state["stalls"], expected_stalls), "rejected transition altered stalls unexpectedly")

        if event in ("baseline retained", "accepted"):
            require(_best_matches_row(state["best"], new_row) or rolled_back,
                    f"best state mismatch on {event}")
            if (
                not rolled_back
                and state.get("correction") is None
                and isinstance(state.get("best"), dict)
                and state["best"].get("target_met") is True
            ):
                require(new_row["target_met"] is True,
                        f"{event} cannot set best.target_met=true while round target_met is false")
        else:
            promoted_new = bool(
                is_corr_best
                and curr_corr is None
                and state["stop_reason"] == "target reached"
                and prev_corr.get("original_target_met") is True
                and prev["best"] is not None
                and _exact_equal(state["best"], dict(prev["best"], target_met=True))
            )
            promoted_legacy = bool(
                not has_reservations
                and is_corr_best
                and curr_corr is None
                and state["stop_reason"] == "target reached"
                and isinstance(prev.get("best"), dict)
                and prev["best"].get("target_met") is True
                and _exact_equal(state["best"], prev["best"])
            )
            require(_exact_equal(state["best"], prev["best"]) or rolled_back or promoted_new or promoted_legacy,
                    "rejected event cannot alter retained best")
        if has_reservations:
            require(
                _exact_equal(state["reservations"], prev["reservations"])
                and _exact_equal(state["calls_consumed"], prev["calls_consumed"]),
                f"{event} cannot alter reservations",
            )

    else:
        raise ValueError(f"unrecognized journal event: {event}")

    return next_has_reservations, next_migrated, None, next_in_legacy_batch


def _journal_records(run):
    """Validate iteration ledger invariants and return records plus per-version limits."""
    path = run / "iterations.jsonl"
    require(path.is_file(), "initialize a managed refinement run before dispatch; legacy evidence stays unchanged")
    records = read_jsonl(path, "unmanaged or malformed iteration ledger")
    require(bool(records), "unmanaged or malformed iteration ledger")
    has_reservations, version_limits = _validate_initialized_record(records[0])
    init_state = records[0]["state"]
    migrated = False
    in_legacy_batch = False
    for index in range(1, len(records)):
        has_reservations, migrated, appended, in_legacy_batch = _validate_transition(
            records[index - 1],
            records[index],
            index,
            init_state,
            version_limits,
            has_reservations,
            migrated,
            prior_records=records[:index],
            in_legacy_batch=in_legacy_batch,
        )
        if appended is not None:
            version_limits.append(appended)
    return records, version_limits


def _entry_kind(entry):
    if "kind" in entry:
        require(entry["kind"] in ("pair", "external"), "call ledger differs from the frozen run limits")
        return entry["kind"]
    return "pair" if entry.get("hashes") else "external"


def _validate_trailing_entries(state, committed_entries, trailing, authorized_limits,
                               allow_legacy_format=False):
    """Validate uncommitted trailing calls.jsonl rows under full admission invariants."""
    if not trailing:
        return
    require(
        state["stop_reason"] is None and not is_terminal_failure(state),
        "call ledger differs from the frozen run limits",
    )
    max_stalls = state.get("max_stalls", 2)
    require(
        not (max_stalls > 0 and state["stalls"] >= max_stalls),
        "call ledger differs from the frozen run limits",
    )
    require(
        not (state["pending"] is None and state["next_round"] > state["max_rounds"]),
        "call ledger differs from the frozen run limits",
    )
    active_bv = len(state.get("extensions", []))
    active_limits = (state["deadline"], state["max_calls"])
    sim_state = copy.deepcopy(state)
    sim_spent = sum(e["calls"] for e in committed_entries)
    refused = set(sim_state.get("refused_pairs", []))
    scored_rubrics = [
        e["hashes"]["rubric"]
        for e in committed_entries
        if _entry_kind(e) == "pair" and e["pair_id"] not in refused and e.get("hashes", {}).get("rubric")
    ]
    pending_pair_seen = False

    legacy_format_active = allow_legacy_format
    for entry in trailing:
        pair_id = entry["pair_id"]
        require(re.fullmatch(r"[A-Za-z0-9_-]+", pair_id), "call ledger differs from the frozen run limits")
        has_v2_fields = "reservation_id" in entry and "kind" in entry and "budget_version" in entry
        if legacy_format_active and not has_v2_fields:
            entry_res_id = entry.get("reservation_id", pair_id)
            kind = _entry_kind(entry)
            bv = entry.get("budget_version", active_bv)
        else:
            legacy_format_active = False
            require(
                has_v2_fields,
                "call ledger differs from the frozen run limits",
            )
            entry_res_id = entry["reservation_id"]
            kind = entry["kind"]
            bv = entry["budget_version"]
        require(
            _exact_equal(entry_res_id, pair_id)
            and kind in ("pair", "external")
            and is_exact_int(bv)
            and bv == active_bv
            and _exact_equal((entry["deadline"], entry["max_calls"]), active_limits),
            "call ledger differs from the frozen run limits",
        )
        if kind == "external":
            pending = sim_state.get("pending")
            require(
                not (isinstance(pending, dict) and pending.get("pair_id") == pair_id)
                and pair_id not in refused
                and not any(r["pair_id"] == pair_id for r in sim_state.get("rounds", [])),
                "call ledger differs from the frozen run limits",
            )
            needed = required_scoring_calls(sim_state)
            require(
                sim_spent + entry["calls"] + needed <= sim_state["max_calls"],
                "trailing external call would spend reserved scoring capacity",
            )
            sim_spent += entry["calls"]
        else:
            require(not pending_pair_seen, "call ledger differs from the frozen run limits")
            require(entry["calls"] == 2, "call ledger differs from the frozen run limits")
            pending = sim_state.get("pending")
            require(isinstance(pending, dict) and pending.get("phase") == "prepared",
                    "call ledger differs from the frozen run limits")
            if pair_id == pending["pair_id"]:
                require(
                    pair_id not in refused and pair_id not in pending.get("refused_pairs", []),
                    "call ledger differs from the frozen run limits",
                )
            else:
                require(
                    is_refused_pending(sim_state)
                    and pair_id not in refused
                    and pair_id not in pending.get("refused_pairs", [])
                    and not any(r["pair_id"] == pair_id for r in sim_state.get("rounds", [])),
                    "call ledger differs from the frozen run limits",
                )
            hashes = entry.get("hashes")
            require(
                isinstance(hashes, dict)
                and _exact_equal(hashes.get("candidate"), pending.get("candidate_hash"))
                and _exact_equal(hashes.get("rubric"), pending.get("rubric_hash")),
                "call ledger differs from the frozen run limits",
            )
            if "seats" in entry:
                require(_exact_equal(entry["seats"], sim_state["seats"]),
                        "call ledger differs from the frozen run limits")
            is_corr_orig = pending.get("purpose") == "correction-original"
            has_corr_marker = bool(entry.get("rubric_correction"))
            require(has_corr_marker == is_corr_orig,
                    "trailing pair rubric_correction does not match prepared purpose")
            if is_corr_orig:
                rc = entry["rubric_correction"]
                expected_corr = {
                    "phase": "original",
                    "best": sim_state.get("best"),
                    "rubric_hash": pending.get("rubric_hash"),
                }
                corr_ok = (
                    sim_state.get("correction") is None
                    or (is_refused_pending(sim_state) and _exact_equal(sim_state.get("correction"), expected_corr))
                )
                require(
                    corr_ok
                    and sim_state.get("best") is not None
                    and _exact_equal(pending.get("candidate_hash"), sim_state["original_sha256"])
                    and isinstance(rc, dict)
                    and bool(scored_rubrics)
                    and _exact_equal(rc.get("previous_sha256"), scored_rubrics[-1])
                    and _exact_equal(rc.get("new_sha256"), pending.get("rubric_hash"))
                    and rc["new_sha256"] != rc["previous_sha256"]
                    and isinstance(rc.get("reason"), str)
                    and bool(rc["reason"].strip())
                    and len(rc["reason"]) <= 2000,
                    "malformed trailing rubric correction metadata",
                )
            elif scored_rubrics:
                require(
                    _exact_equal(hashes["rubric"], scored_rubrics[-1]),
                    "trailing pair cannot change rubric without explicit correction",
                )
            needed = required_scoring_calls(sim_state, correcting_original=is_corr_orig)
            require(
                sim_spent + needed <= sim_state["max_calls"],
                "trailing pair exceeds available scoring call capacity",
            )
            sim_spent += 2
            pending["pair_id"] = pair_id
            pending["phase"] = "judging"
            if is_corr_orig:
                sim_state["correction"] = dict(
                    phase="original",
                    best=copy.deepcopy(sim_state["best"]),
                    rubric_hash=hashes["rubric"],
                )
            scored_rubrics.append(hashes["rubric"])
            pending_pair_seen = True


def calls(run, state, authorized_limits=None, records=None):
    """Validate recorded spending against the authoritative journal and budget history."""
    path = run / "calls.jsonl"
    if path.exists():
        entries = read_jsonl(path, "call ledger differs from the frozen run limits")
    else:
        entries = []
    if authorized_limits is None:
        if (run / "iterations.jsonl").is_file():
            records, authorized_limits = _journal_records(run)
        else:
            authorized_limits = [(state["deadline"], state["max_calls"])]
    require(
        authorized_limits
        and _exact_equal(authorized_limits[-1], (state["deadline"], state["max_calls"]))
        and len(authorized_limits) == len(state.get("extensions", [])) + 1,
        "call ledger differs from the frozen run limits",
    )

    seen_ids = set()
    for entry in entries:
        require(isinstance(entry, dict), "call ledger differs from the frozen run limits")
        pair_id = entry.get("pair_id")
        require(isinstance(pair_id, str) and bool(pair_id), "call ledger differs from the frozen run limits")
        require(pair_id not in seen_ids, "call ledger differs from the frozen run limits: duplicate pair_id")
        seen_ids.add(pair_id)
        require(is_exact_int(entry.get("calls")) and entry["calls"] > 0,
                "call ledger differs from the frozen run limits")
        require(
            is_finite_number(entry.get("deadline"))
            and is_exact_int(entry.get("max_calls"))
            and entry["max_calls"] > 0,
            "call ledger differs from the frozen run limits",
        )
        kind = _entry_kind(entry)
        if kind == "pair":
            require(entry["calls"] == 2, "call ledger differs from the frozen run limits")
            hashes = entry.get("hashes")
            require(
                isinstance(hashes, dict)
                and isinstance(hashes.get("candidate"), str) and bool(hashes["candidate"])
                and isinstance(hashes.get("rubric"), str) and bool(hashes["rubric"]),
                "call ledger differs from the frozen run limits",
            )
        if "reservation_id" in entry:
            require(
                isinstance(entry["reservation_id"], str) and entry["reservation_id"] == pair_id,
                "call ledger differs from the frozen run limits",
            )
        if "budget_version" in entry:
            bv = entry["budget_version"]
            require(is_exact_int(bv) and 0 <= bv < len(authorized_limits),
                    "call ledger differs from the frozen run limits")
            require(_exact_equal((entry["deadline"], entry["max_calls"]), authorized_limits[bv]),
                    "call ledger differs from the frozen run limits")

    if "reservations" in state:
        reservations = state["reservations"]
        require(len(entries) >= len(reservations),
                "call ledger differs from committed reservations: missing or truncated entries")
        for idx, res in enumerate(reservations):
            entry = entries[idx]
            if res.get("legacy") is True:
                entry_res_id = entry.get("reservation_id", entry.get("pair_id"))
                entry_kind = _entry_kind(entry)
                entry_bv = entry["budget_version"] if "budget_version" in entry else res["budget_version"]
            else:
                require(
                    "reservation_id" in entry and "kind" in entry and "budget_version" in entry,
                    "call ledger differs from committed reservations",
                )
                entry_res_id = entry["reservation_id"]
                entry_kind = entry["kind"]
                entry_bv = entry["budget_version"]
            require(
                _exact_equal(entry_res_id, res["reservation_id"])
                and _exact_equal(entry.get("pair_id"), res["pair_id"])
                and _exact_equal(entry_kind, res["kind"])
                and is_exact_int(entry.get("calls"))
                and _exact_equal(entry["calls"], res["calls"])
                and is_exact_int(entry_bv)
                and _exact_equal(entry_bv, res["budget_version"])
                and _exact_equal(entry["deadline"], res["deadline"])
                and _exact_equal(entry["max_calls"], res["max_calls"])
                and _exact_equal(authorized_limits[res["budget_version"]], (res["deadline"], res["max_calls"])),
                "call ledger differs from the frozen run limits",
            )
            if res["kind"] == "pair":
                hashes = entry.get("hashes")
                require(
                    isinstance(hashes, dict)
                    and _exact_equal(hashes.get("candidate"), res["candidate_sha256"])
                    and _exact_equal(hashes.get("rubric"), res["rubric_sha256"]),
                    "call ledger pair hashes differ from committed reservation",
                )
                if "prompt_sha256" in res:
                    require(
                        _exact_equal(hashes.get("prompt"), res["prompt_sha256"]),
                        "call ledger prompt hash differs from committed reservation",
                    )
        trailing = entries[len(reservations):]
        if trailing:
            allow_legacy_trailing = _in_legacy_reconciliation_batch(records)
            _validate_trailing_entries(
                state,
                entries[:len(reservations)],
                trailing,
                authorized_limits,
                allow_legacy_format=allow_legacy_trailing,
            )
    else:
        pos = 0
        for entry in entries:
            pair = (entry["deadline"], entry["max_calls"])
            while pos < len(authorized_limits) and not _exact_equal(authorized_limits[pos], pair):
                pos += 1
            require(pos < len(authorized_limits), "call ledger differs from the frozen run limits")
        require(sum(e["calls"] for e in entries) <= state["max_calls"],
                "call ledger differs from the frozen run limits")
        if records is not None:
            entry_by_id_check = {e["pair_id"]: e for e in entries}
            num_ext_events = 0
            for idx, rec in enumerate(records):
                prev_rs = records[idx - 1]["state"] if idx > 0 else None
                if _is_legacy_stop_record(prev_rs, rec["state"], rec["event"]):
                    continue
                if rec["event"] == "pair-reserved":
                    pp = rec["state"]["pending"]
                    entry = entry_by_id_check.get(pp["pair_id"])
                    require(
                        entry is not None
                        and _entry_kind(entry) == "pair"
                        and entry["calls"] == 2
                        and _exact_equal(entry["hashes"].get("candidate"), pp.get("candidate_hash"))
                        and _exact_equal(entry["hashes"].get("rubric"), pp.get("rubric_hash")),
                        "call ledger differs from the frozen run limits",
                    )
                elif rec["event"] == "external-call-reserved":
                    num_ext_events += 1
            ext_entries_count = sum(1 for e in entries if _entry_kind(e) == "external")
            require(ext_entries_count >= num_ext_events,
                    "call ledger differs from the frozen run limits")

    total_calls = sum(e["calls"] for e in entries)
    max_round_spent = max((r.get("calls_consumed", 0) for r in state.get("rounds", [])), default=0)
    require(total_calls >= max_round_spent, "call ledger differs from the frozen run limits")
    if max_round_spent > 0 or len(state.get("reservations", [])) > 0:
        require(path.is_file(), "call ledger differs from the frozen run limits")

    entry_by_id = {e["pair_id"]: e for e in entries}
    for row in state.get("rounds", []):
        pair_id = row.get("pair_id")
        has_manifest = (
            isinstance(pair_id, str)
            and bool(re.fullmatch(r"[A-Za-z0-9_-]+", pair_id))
            and (run / pair_id / "manifest.json").is_file()
        )
        if row.get("score") is not None or row.get("score_report") is not None or has_manifest:
            entry = entry_by_id.get(pair_id)
            require(entry is not None and entry["calls"] == 2,
                    "call ledger differs from the frozen run limits")
    for refused_id in state.get("refused_pairs", []):
        entry = entry_by_id.get(refused_id)
        require(entry is not None and entry["calls"] == 2,
                "call ledger differs from the frozen run limits")
    pending = state.get("pending")
    if isinstance(pending, dict) and pending.get("phase") == "judging":
        entry = entry_by_id.get(pending["pair_id"])
        require(entry is not None and entry["calls"] == 2,
                "call ledger differs from the frozen run limits")

    return entries


def _resolve_best_report_path(run, state):
    best = state.get("best")
    if not isinstance(best, dict):
        return None
    report_path = best.get("score_report")
    if not report_path:
        for row in reversed(state.get("rounds", [])):
            if (
                _exact_equal(row.get("round"), best.get("round"))
                and _exact_equal(row.get("artifact_sha256"), best.get("artifact_sha256"))
                and _exact_equal(row.get("rubric_sha256"), best.get("rubric_sha256"))
                and row.get("score_report")
            ):
                report_path = row["score_report"]
                break
    if not isinstance(report_path, str) or not report_path:
        return None
    resolved_run = run.resolve()
    resolved_report = Path(report_path).resolve()
    try:
        resolved_report.relative_to(resolved_run)
    except ValueError:
        return None
    return resolved_report


def load_best_score_report(run, state, strict=False):
    """Load and validate the saved score report for state['best'] when present."""
    best = state.get("best")
    if not isinstance(best, dict):
        return None
    resolved_report = _resolve_best_report_path(run, state)
    if resolved_report is None or not resolved_report.is_file():
        return None
    try:
        report = parse_json(resolved_report.read_text())
    except (OSError, ValueError):
        if strict:
            raise ValueError("saved score report for retained best is malformed") from None
        return None
    valid = (
        isinstance(report, dict)
        and report.get("valid") is True
        and _exact_equal(report.get("artifact_sha256"), best.get("artifact_sha256"))
        and _exact_equal(report.get("rubric_sha256"), best.get("rubric_sha256"))
    )
    if not valid:
        if strict:
            raise ValueError("saved score report differs from retained best hashes")
        return None
    return report


def best_metrics(run, state):
    """Return exact score, per-provider blocker counts, failure keys, and eligibility for best.

    Reconstructs missing legacy fields from the validated saved score report when available,
    otherwise falls back conservatively.
    """
    best = state["best"]
    report = None
    needed = ("score_exact", "blocker_counts", "blocker_count", "criterion_failures", "strict_target_eligible")
    if any(key not in best or best.get(key) is None for key in needed):
        report = load_best_score_report(run, state)

    if best.get("score_exact") is not None:
        exact = parse_exact_score(best["score_exact"])
    elif report is not None and report.get("score_exact") is not None:
        exact = parse_exact_score(report["score_exact"])
    else:
        exact = None
        resolved_report = _resolve_best_report_path(run, state)
        if resolved_report is not None:
            pair_dir = resolved_report.parent
            assess_path = pair_dir / "validated-assessment.json"
            rubric_path = pair_dir / "rubric"
            cand_path = pair_dir / "candidate"
            if assess_path.is_file() and rubric_path.is_file() and cand_path.is_file():
                try:
                    rb = rubric_path.read_bytes()
                    cb = cand_path.read_bytes()
                    if (
                        hashlib.sha256(rb).hexdigest() == best["rubric_sha256"]
                        and hashlib.sha256(cb).hexdigest() == best["artifact_sha256"]
                    ):
                        engine = scoring()
                        re_eval = engine.evaluate(
                            engine.load_json(rb),
                            engine.load_json(assess_path.read_bytes()),
                            best["rubric_sha256"],
                            best["artifact_sha256"],
                        )
                        exact = parse_exact_score(re_eval["score_exact"])
                        if report is None:
                            report = re_eval
                except (OSError, ValueError, TypeError, KeyError):
                    exact = None
        if exact is None:
            exact = parse_exact_score(best["score"])

    if "criterion_failures" in best:
        prior_failures = set(best["criterion_failures"])
    elif report is not None:
        prior_failures = set(failure_keys(report))
    else:
        prior_failures = set()

    if "blocker_counts" in best:
        prior_blocker_counts = dict(best["blocker_counts"])
        prior_blockers = sum(prior_blocker_counts.values())
    elif report is not None:
        prior_blocker_counts = blocker_counts_from_result(report)
        prior_blockers = sum(prior_blocker_counts.values())
    else:
        prior_blockers = best.get("blocker_count", 0)
        prior_blocker_counts = {"claude": 0, "codex": 0} if prior_blockers == 0 else None

    if "strict_target_eligible" in best:
        prior_strict = bool(best["strict_target_eligible"])
    elif report is not None:
        prior_strict = bool(report.get("target_met"))
    else:
        prior_strict = bool(best.get("target_met", False))

    return exact, prior_failures, prior_blockers, prior_blocker_counts, prior_strict


def best_met_target_late(run, state):
    """Return True when retained best already met target under the current rubric after deadline."""
    best = state.get("best")
    if not isinstance(best, dict) or state.get("correction") or best.get("target_met"):
        return False
    refused = set(state.get("refused_pairs", []))
    scored = [
        e for e in calls(run, state)
        if e.get("pair_id") not in refused and e.get("hashes", {}).get("rubric")
    ]
    if scored and scored[-1]["hashes"]["rubric"] != best.get("rubric_sha256"):
        return False
    if best.get("strict_target_eligible") is True:
        return True
    report = load_best_score_report(run, state)
    return bool(report and report.get("target_met") is True)


def _all_manifest_pair_ids(run, state, entries=None):
    """Collect every known pair ID and any subdirectory carrying manifest.json under run."""
    pair_ids = set()
    pending = state.get("pending")
    if isinstance(pending, dict) and pending.get("pair_id"):
        pair_ids.add(pending["pair_id"])
    for row in state.get("rounds", []):
        if row.get("pair_id"):
            pair_ids.add(row["pair_id"])
    for rid in state.get("refused_pairs", []):
        if rid:
            pair_ids.add(rid)
    for res in state.get("reservations", []):
        if res.get("kind") == "pair" and res.get("pair_id"):
            pair_ids.add(res["pair_id"])
    if entries is None:
        entries = calls(run, state)
    for entry in entries:
        if _entry_kind(entry) == "pair" and entry.get("pair_id"):
            pair_ids.add(entry["pair_id"])
    try:
        for child in run.iterdir():
            if child.name in (".dispatch-lock", "candidates") or not child.is_dir():
                continue
            if (child / "manifest.json").is_file() and re.fullmatch(r"[A-Za-z0-9_-]+", child.name):
                pair_ids.add(child.name)
    except OSError:
        pass
    return sorted(pid for pid in pair_ids if isinstance(pid, str) and re.fullmatch(r"[A-Za-z0-9_-]+", pid))


def _launched_pair_ids(state, entries):
    """Return ordered unique pair IDs that reserved judge calls."""
    seen = set()
    ordered = []
    for res in state.get("reservations", []):
        if res.get("kind") == "pair" and res.get("pair_id") and res["pair_id"] not in seen:
            seen.add(res["pair_id"])
            ordered.append(res["pair_id"])
    for entry in entries:
        if _entry_kind(entry) == "pair" and entry.get("pair_id") and entry["pair_id"] not in seen:
            seen.add(entry["pair_id"])
            ordered.append(entry["pair_id"])
    return ordered


def _inspect_manifest(run, pair_id):
    """Classify one pair's manifest.json into missing/corrupt/failed/refused/raw-results/unresolved."""
    manifest_path = run / pair_id / "manifest.json"
    if not manifest_path.is_file():
        return "missing", None
    try:
        manifest = parse_json(manifest_path.read_text())
    except (OSError, ValueError):
        return "corrupt", None
    if not isinstance(manifest, dict) or manifest.get("pair_id") != pair_id:
        return "corrupt", None
    mstate = manifest.get("state")
    if mstate == "failed":
        return "failed", manifest
    if mstate == "refused":
        return "refused", manifest
    if mstate == "raw-results":
        if _exact_equal(manifest.get("exit_codes"), [0, 0]):
            return "raw-results", manifest
        return "failed", manifest
    return "unresolved", manifest


def has_failed_manifest(run, state, entries=None):
    """Return True if any known or on-disk pair manifest recorded a terminal failure or corruption."""
    for pair_id in _all_manifest_pair_ids(run, state, entries=entries):
        status, _ = _inspect_manifest(run, pair_id)
        if status in ("failed", "corrupt"):
            return True
    return False


def unresolved_launched_pairs(run, state, entries=None):
    """Return launched pair IDs whose manifests have not reached a finalized terminal outcome."""
    if entries is None:
        entries = calls(run, state)
    pending = state.get("pending")
    active_judging_id = (
        pending["pair_id"]
        if isinstance(pending, dict) and pending.get("phase") == "judging"
        else None
    )
    recorded_ids = {row.get("pair_id") for row in state.get("rounds", [])}
    refused_ids = set(state.get("refused_pairs", []))
    unresolved = []
    for pair_id in _launched_pair_ids(state, entries):
        status, _ = _inspect_manifest(run, pair_id)
        if status in ("missing", "unresolved", "failed", "corrupt"):
            unresolved.append(pair_id)
        elif status == "raw-results":
            if pair_id != active_judging_id and pair_id not in recorded_ids:
                unresolved.append(pair_id)
        elif status == "refused":
            if pair_id not in refused_ids and pair_id not in recorded_ids:
                unresolved.append(pair_id)
    return unresolved


def _suppress_legacy_provisional(state):
    """Suppress provisional best.target_met=True on in-progress legacy mid-correction states."""
    if (
        "reservations" not in state
        and isinstance(state.get("correction"), dict)
        and state["correction"].get("phase") == "best"
        and not state["correction"].get("incomplete")
        and isinstance(state.get("best"), dict)
        and state["best"].get("target_met") is True
    ):
        state = copy.deepcopy(state)
        state["best"]["target_met"] = False
    return state


def load(run):
    """Rebuild managed state from the journal and verify the preserved original."""
    records, version_limits = _journal_records(run)
    state = records[-1]["state"]
    require(digest(run / "original.snapshot") == state["original_sha256"], "preserved original changed")
    calls(run, state, version_limits, records=records)
    if state.get("best") is not None:
        report = load_best_score_report(run, state, strict=True)
        if report is not None:
            best = state["best"]
            require(_exact_equal(best["score"], report["score"]),
                    "retained best score differs from saved score report")
            if best.get("score_exact") is not None and report.get("score_exact") is not None:
                require(
                    parse_exact_score(best["score_exact"]) == parse_exact_score(report["score_exact"]),
                    "retained best exact score differs from saved score report",
                )
            if "blocker_count" in best:
                require(_exact_equal(best["blocker_count"], len(report["blockers"])),
                        "retained best blocker count differs from saved score report")
            if "blocker_counts" in best:
                require(_exact_equal(best["blocker_counts"], blocker_counts_from_result(report)),
                        "retained best blocker counts differ from saved score report")
            if "criterion_failures" in best:
                require(_exact_equal(best["criterion_failures"], failure_keys(report)),
                        "retained best criterion failures differ from saved score report")
            if "strict_target_eligible" in best:
                require(_exact_equal(best["strict_target_eligible"], bool(report["target_met"])),
                        "retained best target eligibility differs from saved score report")
    return _suppress_legacy_provisional(state)


def write_trajectory(run, state):
    """Replace the derived round view without changing the authoritative journal."""
    temporary = run / "trajectory.json.tmp"
    temporary.write_text(json.dumps(state["rounds"], indent=2, allow_nan=False) + "\n")
    temporary.replace(run / "trajectory.json")


def persist(run, state, event):
    """Validate a prospective transition in memory, fsync to journal, then refresh trajectory."""
    path = run / "iterations.jsonl"
    if path.exists():
        existing_records, version_limits = _journal_records(run)
        sequence = len(existing_records)
        record = dict(event=event, sequence=sequence, time=time.time(), state=state)
        prospective = parse_json(json.dumps(record, allow_nan=False))
        has_reservations = "reservations" in existing_records[-1]["state"]
        migrated = any(
            r["event"] == "legacy-migrated" and "reservations" in r["state"]
            for r in existing_records
        )
        in_legacy_batch = _in_legacy_reconciliation_batch(existing_records)
        _validate_transition(
            existing_records[-1],
            prospective,
            sequence,
            existing_records[0]["state"],
            version_limits,
            has_reservations,
            migrated,
            prior_records=existing_records,
            in_legacy_batch=in_legacy_batch,
        )
    else:
        record = dict(event=event, sequence=0, time=time.time(), state=state)
        prospective = parse_json(json.dumps(record, allow_nan=False))
        _validate_initialized_record(prospective)
    append_jsonl(path, prospective)
    # The journal is authoritative. Status rebuilds a lost derived view.
    write_trajectory(run, state)


def validate_rubric(data):
    """Apply scorer schema checks without consuming a judge call."""
    engine = scoring()
    dummy = {"artifact_sha256": "schema", "judges": [], "guards": []}
    for provider in ("claude", "codex"):
        dummy["judges"].append(dict(
            provider=provider, model=provider, effort="high",
            rubric_sha256="schema", artifact_sha256="schema",
            criteria=[dict(id=c["id"], score=0, evidence="schema check")
                      for c in data["criteria"]], blockers=[]))
    dummy["guards"] = [dict(id=g["id"], status="unverified", evidence="schema check")
                       for g in data["guards"]]
    engine.evaluate(data, dummy, "schema", "schema")


def stop_reason(state, now=None):
    """Evaluate persisted and current stop conditions without changing state."""
    if state["stop_reason"]:
        return state["stop_reason"]
    if state.get("terminal_failure") is True:
        return PROVIDER_FAILURE_REASON
    now = time.time() if now is None else now
    if now >= state["deadline"]:
        return "elapsed time limit"
    max_stalls = state.get("max_stalls", 2)
    if max_stalls > 0 and state["stalls"] >= max_stalls:
        return "two-round stall" if max_stalls == 2 else f"{max_stalls}-round stall"
    if state["pending"] is None and state["next_round"] > state["max_rounds"]:
        return "improvement round limit"
    return None


def available(state):
    require(stop_reason(state) is None, "refinement stopped: " + str(stop_reason(state)))


def snapshot(path, data, resume=False):
    """Retain read-only evidence; interrupted retries must reproduce its bytes."""
    if path.exists():
        require(resume and path.read_bytes() == data, "snapshot already exists with different or uncommitted inputs")
        return
    path.write_bytes(data)
    path.chmod(0o400)


def initialize(run, original, rubric, deadline, max_calls, max_rounds, seats, max_stalls=3):
    """Freeze a new run's inputs and limits while refusing existing evidence."""
    require(not (run / "iterations.jsonl").exists() and not (run / "calls.jsonl").exists(),
            "existing run evidence cannot be reinitialized or assigned a new budget")
    require(is_finite_number(deadline) and deadline > time.time(), "future finite deadline required")
    require(is_exact_int(max_calls) and max_calls > 0 and is_exact_int(max_rounds) and 1 <= max_rounds <= 50,
            "invalid refinement call or round limit")
    require(is_exact_int(max_stalls) and 0 <= max_stalls <= 20, "invalid refinement stall limit")
    for seat, pattern in zip(seats, (r"claude(?:-opus|-sonnet|-opus-fast)?:[^\s:]+", r"codex(?:-standard|-max|-mini|-general|-spark|-reasoning|-large-context)?:[^\s:]+")):
        require(re.fullmatch(pattern, seat["provider"]) and seat["effort"] in ("low", "medium", "high", "xhigh", "max"),
                "explicit supported Claude and Codex model pins and efforts required")
    engine = scoring()
    original_bytes = Path(original).read_bytes()
    rb = Path(rubric).read_bytes()
    data = engine.load_json(rb)
    validate_rubric(data)
    snapshot(run / "original.snapshot", original_bytes)
    snapshot(run / "rubric.snapshot", rb)
    state = dict(
        schema_version=1,
        started_at=time.time(),
        deadline=float(deadline),
        max_calls=max_calls,
        max_rounds=max_rounds,
        max_stalls=max_stalls,
        seats=seats,
        original_sha256=hashlib.sha256(original_bytes).hexdigest(),
        rubric_path=str(Path(rubric).resolve()),
        next_round=0,
        pending=None,
        rounds=[],
        best=None,
        stalls=0,
        stop_reason=None,
        terminal_failure=False,
        correction=None,
        reservations=[],
        calls_consumed=0,
        extensions=[],
    )
    persist(run, state, "initialized")
    return state


def _make_pair_reservation(pair_id, budget_version, deadline, max_calls, hashes,
                           reservation_id=None, legacy=False):
    res = dict(
        reservation_id=reservation_id or pair_id,
        pair_id=pair_id,
        kind="pair",
        calls=2,
        budget_version=budget_version,
        deadline=deadline,
        max_calls=max_calls,
        candidate_sha256=hashes["candidate"],
        rubric_sha256=hashes["rubric"],
    )
    if isinstance(hashes.get("prompt"), str) and hashes["prompt"]:
        res["prompt_sha256"] = hashes["prompt"]
    if legacy:
        res["legacy"] = True
    return res


def _split_legacy_calls(records, state, entries):
    """Split validated legacy calls.jsonl rows into committed history vs trailing uncommitted."""
    reserved_pair_ids = {
        rec["state"]["pending"]["pair_id"]
        for idx, rec in enumerate(records)
        if rec["event"] == "pair-reserved"
        and not _is_legacy_stop_record(
            records[idx - 1]["state"] if idx > 0 else None, rec["state"], rec["event"]
        )
    }
    num_ext_events = sum(
        1
        for idx, rec in enumerate(records)
        if rec["event"] == "external-call-reserved"
        and not _is_legacy_stop_record(
            records[idx - 1]["state"] if idx > 0 else None, rec["state"], rec["event"]
        )
    )
    uncommitted_pair_indices = [
        idx for idx, entry in enumerate(entries)
        if _entry_kind(entry) == "pair" and entry["pair_id"] not in reserved_pair_ids
    ]
    if uncommitted_pair_indices:
        require(
            len(uncommitted_pair_indices) == 1 and uncommitted_pair_indices[0] == len(entries) - 1,
            "legacy calls.jsonl contains unexpected uncommitted pair entries",
        )
        return entries[:-1], entries[-1:]

    ext_count = sum(1 for e in entries if _entry_kind(e) == "external")
    excess_ext = ext_count - num_ext_events
    if (
        excess_ext > 0
        and state["stop_reason"] is None
        and all(_entry_kind(e) == "external" for e in entries[-excess_ext:])
    ):
        max_round_spent = max((r.get("calls_consumed", 0) for r in state.get("rounds", [])), default=0)
        if sum(e["calls"] for e in entries[:-excess_ext]) >= max_round_spent:
            return entries[:-excess_ext], entries[-excess_ext:]
    return entries, []


def migrate_legacy(run, state):
    """Bind a legacy run's historical calls.jsonl into immutable journaled reservations."""
    if "reservations" in state:
        return state
    records, version_limits = _journal_records(run)
    raw_state = copy.deepcopy(records[-1]["state"])
    if "reservations" in raw_state:
        return raw_state
    require(
        raw_state["stop_reason"] != "target reached" and not is_terminal_failure(raw_state),
        "cannot migrate a terminal refinement run",
    )
    entries = calls(run, raw_state, version_limits, records=records)
    committed, _ = _split_legacy_calls(records, raw_state, entries)

    reservations = []
    pos = 0
    for entry in committed:
        pair_limits = (entry["deadline"], entry["max_calls"])
        if "budget_version" in entry:
            bv = entry["budget_version"]
            require(bv >= pos and _exact_equal(version_limits[bv], pair_limits),
                    "legacy call ledger budget_version mismatch")
            pos = bv
        else:
            while pos < len(version_limits) and not _exact_equal(version_limits[pos], pair_limits):
                pos += 1
            require(pos < len(version_limits), "legacy call ledger differs from authorized limits")
            bv = pos
        kind = _entry_kind(entry)
        res_id = entry.get("reservation_id", entry["pair_id"])
        if kind == "pair":
            reservations.append(_make_pair_reservation(
                entry["pair_id"], bv, entry["deadline"], entry["max_calls"], entry["hashes"],
                reservation_id=res_id, legacy=True,
            ))
        else:
            reservations.append(dict(
                reservation_id=res_id,
                pair_id=entry["pair_id"],
                kind="external",
                calls=entry["calls"],
                budget_version=bv,
                deadline=entry["deadline"],
                max_calls=entry["max_calls"],
                legacy=True,
            ))

    raw_state["reservations"] = reservations
    raw_state["calls_consumed"] = sum(r["calls"] for r in reservations)
    raw_state.setdefault("max_stalls", 2)
    raw_state.setdefault("terminal_failure", is_terminal_failure(raw_state))
    raw_state.setdefault("extensions", [])
    if (
        isinstance(raw_state.get("correction"), dict)
        and raw_state["correction"].get("phase") == "best"
        and not raw_state["correction"].get("incomplete")
        and isinstance(raw_state.get("best"), dict)
        and raw_state["best"].get("target_met") is True
    ):
        raw_state["best"] = dict(raw_state["best"], target_met=False)
        raw_state["correction"] = dict(raw_state["correction"], original_target_met=True)

    persist(run, raw_state, "legacy-migrated")
    return raw_state


def ensure_migrated(run, state):
    """Migrate an open or soft-stopped legacy run before any mutating or spending operation."""
    if "reservations" in state:
        return state
    if state["stop_reason"] == "target reached" or is_terminal_failure(state):
        return state
    return migrate_legacy(run, state)


def reconcile_reservations(run, state):
    """Commit any valid trailing calls.jsonl rows interrupted before journal persistence."""
    if "reservations" not in state:
        return state
    records, version_limits = _journal_records(run)
    entries = calls(run, state, version_limits, records=records)
    committed = len(state["reservations"])
    if len(entries) <= committed:
        return state
    active_bv = len(state.get("extensions", []))
    legacy_batch_active = _in_legacy_reconciliation_batch(records)
    for entry in entries[committed:]:
        kind = _entry_kind(entry)
        res_id = entry.get("reservation_id", entry["pair_id"])
        bv = entry.get("budget_version", active_bv)
        has_v2_fields = "reservation_id" in entry and "kind" in entry and "budget_version" in entry
        is_legacy_entry = legacy_batch_active and not has_v2_fields
        if not is_legacy_entry:
            legacy_batch_active = False
        if kind == "pair":
            reservation = _make_pair_reservation(
                entry["pair_id"], bv, entry["deadline"], entry["max_calls"], entry["hashes"],
                reservation_id=res_id, legacy=is_legacy_entry,
            )
        else:
            reservation = dict(
                reservation_id=res_id,
                pair_id=entry["pair_id"],
                kind="external",
                calls=entry["calls"],
                budget_version=bv,
                deadline=entry["deadline"],
                max_calls=entry["max_calls"],
            )
            if is_legacy_entry:
                reservation["legacy"] = True
        state["reservations"].append(reservation)
        state["calls_consumed"] = state.get("calls_consumed", 0) + entry["calls"]
        if kind == "pair":
            state["pending"]["pair_id"] = entry["pair_id"]
            state["pending"]["phase"] = "judging"
            if state["pending"].get("purpose") == "correction-original" and entry.get("rubric_correction"):
                state["correction"] = dict(
                    phase="original",
                    best=copy.deepcopy(state["best"]),
                    rubric_hash=entry["hashes"]["rubric"],
                )
            persist(run, state, "pair-reserved")
        else:
            persist(run, state, "external-call-reserved")
    return state


def reconcile_manifests(run, state, migrate_on_write=True):
    """Reconcile ALL historical pair manifests; record terminal failure or reopen refused pairs."""
    entries = calls(run, state)
    if has_failed_manifest(run, state, entries=entries):
        if state["stop_reason"] == "target reached":
            raise ValueError("failed or corrupted pair manifest conflicts with target reached state")
        if state.get("terminal_failure") is not True or state.get("pending") is not None:
            if migrate_on_write and "reservations" not in state:
                state = ensure_migrated(run, state)
            reason = stop_reason(state) or PROVIDER_FAILURE_REASON
            state["terminal_failure"] = True
            apply_stop(state, reason)
            if state["pending"] is not None:
                close(run, state, state["stop_reason"], event="stopped")
            else:
                persist(run, state, "stopped")
        return state

    pending = state.get("pending")
    if isinstance(pending, dict) and pending.get("phase") == "judging" and stop_reason(state) is None:
        status, manifest = _inspect_manifest(run, pending["pair_id"])
        if status == "refused":
            if migrate_on_write and "reservations" not in state:
                state = ensure_migrated(run, state)
            reopen(run, state, pending["pair_id"],
                   " ".join(manifest.get("refusals", [])) or "refused before launch")
    return state


def reconcile_manifest(run, state):
    """Backward-compatible alias reconciling all pair manifests."""
    return reconcile_manifests(run, state)


def reconcile(run, state, migrate_on_write=True):
    """Reconcile interrupted call reservations and all pair manifests under the dispatch lock."""
    if "reservations" not in state and migrate_on_write:
        if state["stop_reason"] != "target reached" and not is_terminal_failure(state):
            records, version_limits = _journal_records(run)
            entries = calls(run, state, version_limits, records=records)
            _, trailing = _split_legacy_calls(records, state, entries)
            if trailing:
                state = migrate_legacy(run, state)
    state = reconcile_reservations(run, state)
    state = reconcile_manifests(run, state, migrate_on_write=migrate_on_write)
    return state


def reconcile_refusal(run, state):
    """Backward-compatible alias reconciling interrupted refused and failed manifests."""
    return reconcile(run, state)


def _require_no_unresolved_pairs(run, state):
    unresolved = unresolved_launched_pairs(run, state)
    require(
        not unresolved,
        f"unresolved launched pair(s) awaiting finalization: {', '.join(unresolved)}",
    )


def extend(run, state, reason, deadline=None, max_calls=None, max_rounds=None, max_stalls=None):
    """Monotonically extend an open or soft-stopped run without resetting evidence."""
    state = ensure_migrated(run, state)
    state = reconcile(run, state)
    require(isinstance(reason, str) and bool(reason.strip()) and len(reason) <= 2000,
            "extension reason is required and must be at most 2000 characters")
    now = time.time()
    live_stop = stop_reason(state, now=now)
    require(not is_terminal_failure(state) and not has_failed_manifest(run, state),
            "cannot extend a run stopped by provider failure or cancellation")
    require(state["stop_reason"] != "target reached" and live_stop != "target reached",
            "target already reached; cannot extend a completed run")
    require(not (state.get("correction") and (state["correction"].get("incomplete") or live_stop is not None)),
            "cannot extend a run after an incomplete rubric correction")
    require(state["pending"] is None or is_refused_pending(state),
            "close the pending round before extending the run")
    _require_no_unresolved_pairs(run, state)
    require(
        not best_met_target_late(run, state),
        "best candidate already met target under the current rubric after the deadline; "
        "report the best candidate as late instead of extending",
    )
    cur_deadline = state["deadline"]
    cur_max_calls = state["max_calls"]
    cur_max_rounds = state["max_rounds"]
    cur_max_stalls = state.get("max_stalls", 2)
    if deadline is not None:
        require(is_finite_number(deadline) and deadline >= cur_deadline and deadline > now,
                "extended deadline must be finite, in the future, and not earlier than current deadline")
        new_deadline = float(deadline)
    else:
        new_deadline = cur_deadline
    if max_calls is not None:
        require(is_exact_int(max_calls) and max_calls >= cur_max_calls,
                "extended max_calls must be at least the current limit")
        new_max_calls = max_calls
    else:
        new_max_calls = cur_max_calls
    if max_rounds is not None:
        require(is_exact_int(max_rounds) and cur_max_rounds <= max_rounds <= 50,
                "extended max_rounds must be between the current limit and 50")
        new_max_rounds = max_rounds
    else:
        new_max_rounds = cur_max_rounds
    if max_stalls is not None:
        require(is_exact_int(max_stalls) and 0 <= max_stalls <= 20,
                "extended max_stalls must be in 0..20")
        require(stalls_limit_monotonic(cur_max_stalls, max_stalls),
                "extended max_stalls cannot tighten the current stall limit")
        new_max_stalls = max_stalls
    else:
        new_max_stalls = cur_max_stalls
    changed = (
        new_deadline != cur_deadline
        or new_max_calls != cur_max_calls
        or new_max_rounds != cur_max_rounds
        or new_max_stalls != cur_max_stalls
    )
    require(changed or live_stop is not None,
            "extension must change a limit or reopen a stopped run")
    calls_consumed = sum(e["calls"] for e in calls(run, state))
    needed_calls = required_scoring_calls(state)
    require(new_deadline > now, "extended deadline must be in the future")
    if state["pending"] is None:
        require(state["next_round"] <= new_max_rounds,
                "extended max_rounds must leave capacity for another round")
    needed_label = "two" if needed_calls == 2 else str(needed_calls)
    require(calls_consumed + needed_calls <= new_max_calls,
            f"extended max_calls must leave capacity for at least {needed_label} scoring calls")
    reopening_stall = is_stall_stop(live_stop)
    stalls_limit_changed = new_max_stalls != cur_max_stalls
    new_stalls = 0 if (reopening_stall or stalls_limit_changed) else state["stalls"]
    require(new_max_stalls == 0 or new_stalls < new_max_stalls,
            "extended max_stalls must exceed current stall count")
    previous = dict(
        deadline=cur_deadline,
        max_calls=cur_max_calls,
        max_rounds=cur_max_rounds,
        max_stalls=cur_max_stalls,
        stop_reason=live_stop,
        stalls=state["stalls"],
    )
    state["deadline"] = new_deadline
    state["max_calls"] = new_max_calls
    state["max_rounds"] = new_max_rounds
    state["max_stalls"] = new_max_stalls
    state["stop_reason"] = None
    state["stalls"] = new_stalls
    state.setdefault("extensions", []).append(dict(
        at=now,
        reason=reason.strip(),
        previous=previous,
        updated=dict(
            deadline=new_deadline,
            max_calls=new_max_calls,
            max_rounds=new_max_rounds,
            max_stalls=new_max_stalls,
        ),
    ))
    persist(run, state, "budget-extended")
    return state


def begin(run, state, pair):
    """Open one editing round only when both judge calls still fit."""
    state = ensure_migrated(run, state)
    state = reconcile(run, state)
    available(state)
    _require_no_unresolved_pairs(run, state)
    require(state["pending"] is None, "close the pending round before starting another")
    require(re.fullmatch(r"[A-Za-z0-9_-]+", pair), "safe unique pair ID required")
    require(
        not any(r["pair_id"] == pair for r in state["rounds"])
        and not any(e["pair_id"] == pair for e in calls(run, state))
        and pair not in state.get("refused_pairs", [])
        and not (run / pair).exists(),
        "pair ID already used",
    )
    require(
        sum(e["calls"] for e in calls(run, state)) + required_scoring_calls(state) <= state["max_calls"],
        "reserve two scoring calls before an improvement",
    )
    state["pending"] = dict(round=state["next_round"], pair_id=pair, phase="editing",
                            baseline=(state["best"] is None))
    state["next_round"] += 1
    persist(run, state, "round-begun")
    return state


def close(run, state, decision, result=None, accepted=False, baseline=False, now=None,
          promote_correction_target=False, event=None):
    """Retain the decision and best candidate without charging correction stalls."""
    now = time.time() if now is None else now
    pending = state["pending"]
    expired = now >= state["deadline"]
    strict_met = bool(result and result["target_met"])
    active_correction = bool(state.get("correction"))
    spent = sum(e["calls"] for e in calls(run, state))
    prior_best_missing = state["best"] is None
    row = dict(
        round=pending["round"],
        pair_id=pending["pair_id"],
        decision=decision,
        accepted=accepted,
        score=result["score"] if result else None,
        score_exact=result.get("score_exact") if result else None,
        blocker_count=len(result["blockers"]) if result else None,
        blocker_counts=blocker_counts_from_result(result) if result else None,
        criterion_failures=failure_keys(result) if result else [],
        strict_target_eligible=strict_met if result else False,
        target_met=bool(strict_met and (accepted or baseline) and not active_correction and not expired),
        judges=result["judges"] if result else [],
        artifact_sha256=pending.get("candidate_hash"),
        rubric_sha256=pending.get("rubric_hash"),
        score_report=pending.get("score_report"),
        calls_consumed=spent,
        elapsed_seconds=now - state["started_at"],
    )
    state["rounds"].append(row)
    correction_incomplete = bool(state.get("correction") and state["correction"].get("incomplete"))
    if (baseline or accepted) and not correction_incomplete:
        state["best"] = dict(
            round=pending["round"],
            score=result["score"],
            score_exact=result.get("score_exact"),
            artifact=pending["candidate"],
            artifact_sha256=pending["candidate_hash"],
            rubric_sha256=pending["rubric_hash"],
            score_report=pending.get("score_report"),
            blocker_count=len(result["blockers"]),
            blocker_counts=blocker_counts_from_result(result),
            criterion_failures=failure_keys(result),
            strict_target_eligible=strict_met,
            target_met=bool(strict_met and not active_correction and not expired),
        )
    elif promote_correction_target and not active_correction and not expired and state["best"]:
        state["best"]["target_met"] = True
    if pending.get("purpose") != "correction-best":
        if accepted:
            state["stalls"] = 0
        elif not baseline and not prior_best_missing and pending["round"] > 0:
            state["stalls"] += 1
    if expired:
        apply_stop(state, "elapsed time limit")
        if state["best"]:
            state["best"]["target_met"] = False
    if not state.get("correction") and state["best"] and state["best"].get("target_met"):
        apply_stop(state, "target reached")
        for prior in state["rounds"]:
            if prior["round"] == state["best"]["round"]:
                prior["target_met"] = True
    state["pending"] = None
    apply_stop(state, stop_reason(state, now=now))
    persist(run, state, decision if event is None else event)
    return state


def prepare(run, state, candidate, guards, rubric=None):
    """Validate captured bytes before freezing a candidate and guard evidence."""
    state = ensure_migrated(run, state)
    state = reconcile(run, state)
    available(state)
    _require_no_unresolved_pairs(run, state)
    pending = state["pending"]
    require(pending and pending["phase"] == "editing", "begin one round before preparing its candidate")
    rubric = Path(rubric or state["rubric_path"])
    candidate_bytes = Path(candidate).read_bytes()
    guard_bytes = Path(guards).read_bytes()
    rubric_bytes = rubric.read_bytes()
    engine = scoring()
    parsed = engine.load_json(rubric_bytes)
    validate_rubric(parsed)
    rows = engine.load_json(guard_bytes)
    require(
        isinstance(rows, list)
        and len(rows) == len(parsed["guards"])
        and {g["id"] for g in rows} == {g["id"] for g in parsed["guards"]}
        and all(
            g.get("status") in ("pass", "fail", "unverified")
            and isinstance(g.get("evidence"), str)
            and g["evidence"].strip()
            for g in rows
        ),
        "complete guard results and evidence required",
    )
    candidate_hash = hashlib.sha256(candidate_bytes).hexdigest()
    rubric_hash = hashlib.sha256(rubric_bytes).hexdigest()
    refused = set(state.get("refused_pairs", []))
    scored = [
        e for e in calls(run, state)
        if e.get("pair_id") not in refused and e.get("hashes", {}).get("rubric")
    ]
    correction = state.get("correction")
    is_baseline = state["best"] is None
    correcting_original = bool(
        scored
        and state["best"] is not None
        and not correction
        and candidate_hash == state["original_sha256"]
        and rubric_hash != scored[-1]["hashes"]["rubric"]
    )
    correcting_best = bool(correction and correction["phase"] == "best")
    if correcting_best:
        require(
            candidate_hash == correction["best"]["artifact_sha256"] and rubric_hash == correction["rubric_hash"],
            "rescore the retained best under the corrected rubric before another candidate",
        )
    if correcting_original:
        needed = required_scoring_calls(state, correcting_original=True)
        require(
            state["next_round"] <= state["max_rounds"]
            and sum(e["calls"] for e in calls(run, state)) + needed <= state["max_calls"],
            "rubric correction needs capacity for both rescores",
        )
    if is_baseline:
        require(candidate_hash == state["original_sha256"], "baseline must assess the original")
    pending["baseline"] = is_baseline
    historical = is_baseline or correcting_original or correcting_best
    pending["purpose"] = (
        "correction-original" if correcting_original
        else "correction-best" if correcting_best
        else "ordinary"
    )
    directory = run / "candidates" / pending["pair_id"]
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    require({p.name for p in directory.iterdir()} <= {"candidate", "guards", "rubric"},
            "unexpected files in pending snapshot")
    for name, data in (("candidate", candidate_bytes), ("guards", guard_bytes), ("rubric", rubric_bytes)):
        snapshot(directory / name, data, resume=True)
    pending.update(
        phase="prepared",
        candidate=str(directory / "candidate"),
        candidate_hash=candidate_hash,
        guards=str(directory / "guards"),
        rubric_hash=rubric_hash,
    )
    if not historical and any(g["status"] != "pass" for g in rows):
        return close(run, state, "guard failure")
    elif not historical and any(
        r.get("score") is not None
        and r["artifact_sha256"] == pending["candidate_hash"]
        and r["rubric_sha256"] == pending["rubric_hash"]
        for r in state["rounds"]
    ):
        return close(run, state, "unchanged candidate")
    persist(run, state, "candidate-prepared")
    return state


def admit(run, pair, frozen, deadline, budget, seats, correction=None):
    """Called under the pair helper's dispatch lock before reserving or launching."""
    state = load(run)
    state = ensure_migrated(run, state)
    state = reconcile(run, state)
    require(not is_terminal_failure(state), "refinement stopped: " + PROVIDER_FAILURE_REASON)
    available(state)
    _require_no_unresolved_pairs(run, state)
    require(
        is_finite_number(deadline)
        and is_exact_int(budget)
        and _exact_equal(deadline, state["deadline"])
        and _exact_equal(budget, state["max_calls"])
        and _exact_equal(seats, state["seats"]),
        "dispatch differs from frozen run limits or panel",
    )
    pending = state["pending"]
    # After a refusal before launch, the prepared round is redispatched under
    # a new pair ID. Pair IDs are never reused, so the refused evidence stays.
    redispatch = is_refused_pending(state)
    require(
        pending and pending["phase"] == "prepared" and (pending["pair_id"] == pair or redispatch),
        "prepare and close rounds through refinement-run.py before dispatch",
    )
    if pending["pair_id"] != pair:
        require(
            re.fullmatch(r"[A-Za-z0-9_-]+", pair)
            and pair not in pending["refused_pairs"]
            and pair not in state.get("refused_pairs", [])
            and not any(r["pair_id"] == pair for r in state["rounds"])
            and not any(e["pair_id"] == pair for e in calls(run, state))
            and not (run / pair).exists(),
            "redispatch after a refusal needs a new unused pair ID",
        )
        pending["pair_id"] = pair
    require(bool(correction) == (pending.get("purpose") == "correction-original"),
            "rubric correction must prepare the original candidate explicitly")
    require(frozen["candidate"] == pending["candidate_hash"] and frozen["rubric"] == pending["rubric_hash"],
            "prepared candidate or rubric changed")
    return state


def dispatched(run, state, manifest):
    """Journal the reservation and retain the prior best during recalibration."""
    if manifest.get("rubric_correction"):
        require(state["pending"].get("purpose") == "correction-original",
                "rubric_correction requires prepared correction-original round")
        state["correction"] = dict(
            phase="original",
            best=copy.deepcopy(state["best"]),
            rubric_hash=manifest["hashes"]["rubric"],
        )
    if "reservations" in state:
        pair_id = manifest.get("pair_id") or state["pending"]["pair_id"]
        reservation = _make_pair_reservation(
            pair_id,
            len(state.get("extensions", [])),
            state["deadline"],
            state["max_calls"],
            manifest["hashes"],
            reservation_id=manifest.get("reservation_id", pair_id),
            legacy=False,
        )
        state["reservations"].append(reservation)
        state["calls_consumed"] = state.get("calls_consumed", 0) + 2
    state["pending"]["phase"] = "judging"
    persist(run, state, "pair-reserved")


def refuse(run, pair, reason):
    """Reopen a pair that every failing seat refused before calling its judge model.

    The reserved calls stay spent: the refusal marker is a local file, so it
    must not be able to return budget. The run stays open so the host can fix
    the cause and dispatch the same prepared candidate under a new pair ID.
    Any other state falls back to the ordinary provider-failure stop.
    """
    # Wait briefly: a concurrent status call must not strand the round in judging.
    with locked(run, wait=10):
        state = load(run)
        state = ensure_migrated(run, state)
        state = reconcile_reservations(run, state)
        if has_failed_manifest(run, state):
            reconcile_manifests(run, state)
            return False
        pending = state["pending"]
        # status may already have reopened this pair from its saved manifest,
        # and the host may have redispatched or even recorded the round since.
        # The run-level list survives round closure, so both paths agree.
        if pair in state.get("refused_pairs", []):
            return True
        if stop_reason(state) or not pending or pending["pair_id"] != pair or pending["phase"] != "judging":
            fallback = stop_reason(state) or PROVIDER_FAILURE_REASON
            if fallback == PROVIDER_FAILURE_REASON:
                state["terminal_failure"] = True
            apply_stop(state, fallback)
            if state["pending"]:
                close(run, state, state["stop_reason"], event="stopped")
            else:
                persist(run, state, "stopped")
            return False
        reopen(run, state, pair, reason)
        return True


def reopen(run, state, pair, reason):
    """Journal a refused pair's round back to prepared; the caller holds the lock."""
    pending = state["pending"]
    pending["phase"] = "prepared"
    pending["refused_pairs"] = pending.get("refused_pairs", []) + [pair]
    state["refused_pairs"] = state.get("refused_pairs", []) + [pair]
    pending["last_refusal"] = reason[:2000]
    persist(run, state, "pair refused before launch")


def abort(run, reason):
    """End a failed pair while preserving the run's first stop reason and terminal failure."""
    with locked(run):
        state = load(run)
        state = ensure_migrated(run, state)
        state = reconcile_reservations(run, state)
        if state.get("terminal_failure") is True and state["pending"] is None:
            return state
        reason_to_record = stop_reason(state) or reason
        state["terminal_failure"] = True
        apply_stop(state, reason_to_record)
        if state["pending"]:
            close(run, state, state["stop_reason"], event="stopped")
        else:
            persist(run, state, "stopped")
        return state


def record(run, state, assessment):
    """Validate both judges against frozen inputs before retaining a decision."""
    state = ensure_migrated(run, state)
    state = reconcile(run, state)
    require(not is_terminal_failure(state), "cannot record after terminal provider failure")
    pending = state["pending"]
    require(pending and pending["phase"] == "judging", "no completed pair is awaiting assessment")
    _require_no_unresolved_pairs(run, state)
    pair = run / pending["pair_id"]
    manifest = parse_json((pair / "manifest.json").read_text())
    require(manifest["state"] == "raw-results" and _exact_equal(manifest["exit_codes"], [0, 0]),
            "both required judges must finish successfully")
    candidate_bytes = (pair / "candidate").read_bytes()
    rubric_bytes = (pair / "rubric").read_bytes()
    require(
        hashlib.sha256(candidate_bytes).hexdigest() == pending["candidate_hash"]
        and hashlib.sha256(rubric_bytes).hexdigest() == pending["rubric_hash"],
        "frozen pair inputs changed",
    )
    engine = scoring()
    assessment_bytes = Path(assessment).read_bytes()
    data = engine.load_json(assessment_bytes)
    require(data["guards"] == engine.load_json(Path(pending["guards"]).read_bytes()),
            "assessment guards differ from the prepared evidence")
    for judge, seat in zip(sorted(data["judges"], key=lambda j: j["provider"]), state["seats"]):
        require(
            judge["provider"] == ("claude" if seat["provider"].startswith("claude") else "codex")
            and judge["model"] == seat["provider"].split(":", 1)[1]
            and judge["effort"] == seat["effort"],
            "assessment identity differs from the fixed dispatch",
        )
    result = engine.evaluate(engine.load_json(rubric_bytes), data, pending["rubric_hash"], pending["candidate_hash"])
    # Copy assessments so later host edits cannot rewrite the retained decision.
    snapshot(pair / "validated-assessment.json", assessment_bytes, resume=True)
    report = pair / "score.json"
    report.write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
    pending["score_report"] = str(report)
    now = time.time()
    best = state["best"]
    # Derive baseline eligibility strictly from validated history and original identity,
    # never trusting a standalone pending["baseline"] flag when best is already retained.
    is_initial_baseline = best is None
    is_correction_original = bool(manifest.get("rubric_correction"))
    if is_initial_baseline:
        require(pending["candidate_hash"] == state["original_sha256"],
                "baseline must assess the original")
    if is_correction_original:
        require(
            isinstance(state.get("correction"), dict)
            and state["correction"].get("phase") == "original"
            and pending.get("purpose") == "correction-original"
            and pending["candidate_hash"] == state["original_sha256"],
            "rubric correction must assess the original during active recalibration",
        )
    baseline = is_initial_baseline or is_correction_original
    current_failures = set(failure_keys(result))
    current_blocker_counts = blocker_counts_from_result(result)
    current_blockers = sum(current_blocker_counts.values())
    current_exact = parse_exact_score(result["score_exact"])
    current_strict = bool(result["target_met"])
    accepted = False
    if not baseline and best is not None and best["rubric_sha256"] == pending["rubric_hash"] and now < state["deadline"]:
        prior_exact, prior_failures, prior_blockers, prior_blocker_counts, prior_strict = best_metrics(run, state)
        if prior_blocker_counts is not None:
            providers = set(prior_blocker_counts) | set(current_blocker_counts)
            no_blocker_regression = all(
                current_blocker_counts.get(p, 0) <= prior_blocker_counts.get(p, 0)
                for p in providers
            )
        else:
            no_blocker_regression = current_blockers <= prior_blockers
        no_regression = (
            not result["failed_guards"]
            and not (current_failures - prior_failures)
            and no_blocker_regression
            and not (prior_strict and not current_strict)
        )
        improved = (
            current_exact > prior_exact
            or (
                current_exact == prior_exact
                and (
                    current_blockers < prior_blockers
                    or len(current_failures) < len(prior_failures)
                    or (current_strict and not prior_strict)
                )
            )
        )
        accepted = no_regression and improved

    promote_correction_target = False
    live_stop = stop_reason(state, now=now)
    if state.get("correction") and live_stop:
        apply_stop(state, live_stop)
    elif is_correction_original:
        # The original calibrates the new rubric; success waits for the retained
        # best too. If best is original, this pair already assessed both.
        if state["correction"]["best"]["artifact_sha256"] == state["original_sha256"]:
            state["correction"] = None
        else:
            state["correction"]["phase"] = "best"
            state["correction"]["original_target_met"] = bool(current_strict and now < state["deadline"])
    elif pending.get("purpose") == "correction-best":
        promote_correction_target = bool(state["correction"].get("original_target_met")) and not accepted
        state["correction"] = None

    return close(
        run,
        state,
        "baseline retained" if baseline else "accepted" if accepted else "rejected",
        result,
        accepted,
        baseline,
        now=now,
        promote_correction_target=promote_correction_target,
    )


def main(argv=None):
    """Apply one CLI transition under the run lock and print journal-backed state."""
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    init = sub.add_parser("init")
    init.add_argument("run", type=Path); init.add_argument("original", type=Path); init.add_argument("rubric", type=Path)
    init.add_argument("--deadline", type=float, required=True); init.add_argument("--max-calls", type=int, default=30)
    init.add_argument("--max-rounds", type=int, default=8)
    init.add_argument("--max-stalls", type=int, default=3)
    init.add_argument("--claude", required=True); init.add_argument("--codex", required=True)
    init.add_argument("--claude-effort", default="high"); init.add_argument("--codex-effort", default="high")
    ext = sub.add_parser("extend")
    ext.add_argument("run", type=Path); ext.add_argument("--reason", required=True)
    ext.add_argument("--deadline", type=float); ext.add_argument("--max-calls", type=int)
    ext.add_argument("--max-rounds", type=int); ext.add_argument("--max-stalls", type=int)
    for command in ("begin", "prepare", "record", "status", "reserve", "stop"):
        child = sub.add_parser(command); child.add_argument("run", type=Path)
        if command == "begin": child.add_argument("pair")
        if command == "prepare":
            child.add_argument("candidate", type=Path); child.add_argument("guards", type=Path); child.add_argument("--rubric", type=Path)
        if command == "record": child.add_argument("assessment", type=Path)
        if command == "reserve": child.add_argument("call_id"); child.add_argument("count", type=int)
        if command == "stop": child.add_argument("reason")
    args = parser.parse_args(argv)
    run = args.run.resolve()
    with locked(run):
        if args.command == "init":
            state = initialize(
                run, args.original, args.rubric, args.deadline, args.max_calls, args.max_rounds,
                [dict(provider=args.claude, effort=args.claude_effort), dict(provider=args.codex, effort=args.codex_effort)],
                max_stalls=args.max_stalls,
            )
        else:
            state = load(run)
            if args.command == "status":
                state = reconcile(run, state, migrate_on_write=True)
                write_trajectory(run, state)
            elif args.command == "begin":
                state = begin(run, state, args.pair)
            elif args.command == "prepare":
                state = prepare(run, state, args.candidate, args.guards, args.rubric)
            elif args.command == "record":
                state = record(run, state, args.assessment)
            elif args.command == "extend":
                state = extend(
                    run, state, args.reason, deadline=args.deadline, max_calls=args.max_calls,
                    max_rounds=args.max_rounds, max_stalls=args.max_stalls,
                )
            elif args.command == "stop":
                require(bool(args.reason.strip()), "stop reason is required")
                state = ensure_migrated(run, state)
                state = reconcile(run, state)
                effective_reason = stop_reason(state) or args.reason.strip()
                require(
                    effective_reason != "target reached" or state["stop_reason"] == "target reached",
                    "target reached can only be recorded by verified scoring",
                )
                apply_stop(state, effective_reason)
                if state["pending"]:
                    close(run, state, state["stop_reason"], event="stopped")
                else:
                    persist(run, state, "stopped")
            elif args.command == "reserve":
                state = ensure_migrated(run, state)
                state = reconcile(run, state)
                available(state)
                _require_no_unresolved_pairs(run, state)
                entries = calls(run, state)
                require(
                    re.fullmatch(r"[A-Za-z0-9_-]+", args.call_id)
                    and is_exact_int(args.count)
                    and args.count > 0
                    and not (state["pending"] and state["pending"]["pair_id"] == args.call_id)
                    and args.call_id not in state.get("refused_pairs", [])
                    and not any(e["pair_id"] == args.call_id for e in entries)
                    and not any(r["pair_id"] == args.call_id for r in state["rounds"]),
                    "unique external call ID and positive count required",
                )
                needed = required_scoring_calls(state)
                require(
                    sum(e["calls"] for e in entries) + args.count + needed <= state["max_calls"],
                    "external call would spend reserved scoring capacity",
                )
                entry = dict(
                    reservation_id=args.call_id,
                    pair_id=args.call_id,
                    kind="external",
                    calls=args.count,
                    budget_version=len(state.get("extensions", [])),
                    deadline=state["deadline"],
                    max_calls=state["max_calls"],
                )
                append_jsonl(run / "calls.jsonl", entry)
                if "reservations" in state:
                    state["reservations"].append(dict(entry))
                    state["calls_consumed"] = state.get("calls_consumed", 0) + args.count
                persist(run, state, "external-call-reserved")
        pending_stop = stop_reason(state)
        needs_stop_persist = (
            pending_stop is not None
            and (
                not _exact_equal(state["stop_reason"], pending_stop)
                or (pending_stop == PROVIDER_FAILURE_REASON and state.get("terminal_failure") is not True)
                or (
                    isinstance(state.get("correction"), dict)
                    and (
                        not state["correction"].get("incomplete")
                        or not _exact_equal(state["best"], dict(state["correction"]["best"], target_met=False))
                    )
                )
            )
        )
        if needs_stop_persist:
            state = ensure_migrated(run, state)
            if apply_stop(state, pending_stop):
                persist(run, state, "stopped")
        print(json.dumps(state, allow_nan=False))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, TypeError, KeyError, OSError) as error:
        print(f"ERROR: refinement run: {error}", file=sys.stderr)
        sys.exit(1)
