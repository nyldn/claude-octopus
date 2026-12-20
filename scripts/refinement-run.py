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


def _reject_constant(value):
    """Reject non-standard JSON constants (NaN, Infinity, -Infinity)."""
    raise ValueError(f"invalid JSON constant: {value}")


def parse_json(text):
    """Strictly parse JSON, rejecting duplicate keys and non-finite constants."""
    return json.loads(text, object_pairs_hook=_unique_object, parse_constant=_reject_constant)


def is_exact_int(value):
    return type(value) is int


def is_finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def is_exact_bool(value):
    return type(value) is bool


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
    changed = state["stop_reason"] != reason
    state["stop_reason"] = reason
    if reason == PROVIDER_FAILURE_REASON and state.get("terminal_failure") is not True:
        state["terminal_failure"] = True
        changed = True
    correction = state.get("correction")
    if correction:
        retained = dict(copy.deepcopy(correction["best"]), target_met=False)
        changed = changed or not correction.get("incomplete") or state["best"] != retained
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


def _validate_best(best, correction_active=False):
    if best is None:
        return
    require(isinstance(best, dict), "malformed best state")
    require(is_exact_int(best.get("round")) and best["round"] >= 0, "malformed best round")
    require(is_finite_number(best.get("score")), "malformed best score")
    require(is_exact_bool(best.get("target_met")), "malformed best target_met")
    require(isinstance(best.get("artifact"), str) and bool(best["artifact"]), "malformed best artifact")
    require(isinstance(best.get("artifact_sha256"), str) and bool(best["artifact_sha256"]), "malformed best artifact hash")
    require(isinstance(best.get("rubric_sha256"), str) and bool(best["rubric_sha256"]), "malformed best rubric hash")
    if correction_active:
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
    require(is_exact_int(pending.get("round")) and pending["round"] >= 0, "malformed pending round number")
    require(isinstance(pending.get("pair_id"), str) and bool(pending["pair_id"]), "malformed pending pair_id")
    require(pending.get("phase") in ("editing", "prepared", "judging"), "malformed pending phase")
    if "baseline" in pending:
        require(is_exact_bool(pending["baseline"]), "malformed pending baseline flag")
    if "refused_pairs" in pending:
        rp = pending["refused_pairs"]
        require(isinstance(rp, list) and all(isinstance(p, str) and bool(p) for p in rp),
                "malformed pending refused_pairs")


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


def _validate_reservation(res, max_budget_version):
    require(isinstance(res, dict), "malformed reservation entry")
    require(isinstance(res.get("reservation_id"), str) and bool(res["reservation_id"]), "malformed reservation_id")
    require(isinstance(res.get("pair_id"), str) and res["pair_id"] == res["reservation_id"], "malformed reservation pair_id")
    require(res.get("kind") in ("pair", "external"), "malformed reservation kind")
    require(is_exact_int(res.get("calls")), "malformed reservation calls")
    if res["kind"] == "pair":
        require(res["calls"] == 2, "pair reservation must consume exactly 2 calls")
    else:
        require(res["calls"] >= 1, "external reservation must consume at least 1 call")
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
        best.get("round") != row.get("round")
        or best.get("score") != row.get("score")
        or best.get("artifact_sha256") != row.get("artifact_sha256")
        or best.get("rubric_sha256") != row.get("rubric_sha256")
    ):
        return False
    if "blocker_count" in best and row.get("blocker_count") is not None and best["blocker_count"] != row["blocker_count"]:
        return False
    if "blocker_counts" in best and row.get("blocker_counts") is not None and best["blocker_counts"] != row["blocker_counts"]:
        return False
    if "criterion_failures" in best and "criterion_failures" in row and best["criterion_failures"] != row["criterion_failures"]:
        return False
    if "score_exact" in best and row.get("score_exact") is not None and best["score_exact"] != row["score_exact"]:
        return False
    if "strict_target_eligible" in best and "strict_target_eligible" in row and best["strict_target_eligible"] != row["strict_target_eligible"]:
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
        if new_row == old_row:
            continue
        if (
            can_promote
            and old_row.get("round") == curr["best"].get("round")
            and old_row.get("target_met") is False
            and new_row == dict(old_row, target_met=True)
        ):
            promoted_count += 1
            continue
        return False
    return promoted_count <= 1


def _journal_records(run):
    """Validate iteration ledger invariants and return records plus per-version limits."""
    path = run / "iterations.jsonl"
    require(path.is_file(), "initialize a managed refinement run before dispatch; legacy evidence stays unchanged")
    raw_lines = path.read_text().splitlines()
    require(bool(raw_lines) and all(bool(line.strip()) for line in raw_lines), "unmanaged or malformed iteration ledger")
    records = [parse_json(line) for line in raw_lines]
    require(isinstance(records[0], dict) and records[0].get("event") == "initialized",
            "unmanaged or malformed iteration ledger")
    init_state = records[0].get("state")
    require(isinstance(init_state, dict), "malformed iteration sequence")
    has_reservations = "reservations" in init_state
    version_limits = []

    for index, record in enumerate(records):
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
            require(state.get(field) == init_state.get(field), "run limits or original changed")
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
        _validate_best(state.get("best"), correction_active=state.get("correction") is not None)

        exts = state.get("extensions", [])
        if has_reservations:
            require(isinstance(state.get("reservations"), list), "malformed reservation ledger in journal")
            require(is_exact_int(state.get("calls_consumed")) and state["calls_consumed"] >= 0,
                    "malformed calls_consumed in journal")
            seen_res_ids = set()
            for res in state["reservations"]:
                _validate_reservation(res, len(exts))
                require(res["reservation_id"] not in seen_res_ids, "duplicate reservation_id in journal")
                seen_res_ids.add(res["reservation_id"])
            require(state["calls_consumed"] == sum(r["calls"] for r in state["reservations"]),
                    "journal calls_consumed mismatches reservations")
            require(state["calls_consumed"] <= max_calls, "journal calls_consumed exceeds max_calls")
        else:
            require("reservations" not in state, "inconsistent reservation ledger in journal")

        if index == 0:
            require(
                state["rounds"] == []
                and state["best"] is None
                and state["pending"] is None
                and state["next_round"] == 0
                and state["stalls"] == 0
                and state["stop_reason"] is None
                and state.get("terminal_failure", False) is False
                and state.get("correction") is None
                and exts == []
                and state.get("refused_pairs", []) == [],
                "malformed initialized state",
            )
            if has_reservations:
                require(state["reservations"] == [] and state["calls_consumed"] == 0,
                        "malformed initialized reservation state")
            version_limits.append((deadline, max_calls))
            continue

        prev = records[index - 1]["state"]
        prev_stalls_limit = prev.get("max_stalls", 2)
        prev_exts = prev.get("extensions", [])
        prev_refused = prev.get("refused_pairs", [])
        curr_refused = state.get("refused_pairs", [])
        prev_tf = is_terminal_failure(prev)

        # Terminal failure is strictly monotonic and sticky.
        if prev.get("terminal_failure") is True:
            require(state.get("terminal_failure") is True, "cannot clear terminal_failure")
        if prev["stop_reason"] == "target reached" or prev_tf:
            require(event != "budget-extended", "run limits or original changed")
            require(
                state["stop_reason"] == prev["stop_reason"]
                and deadline == prev["deadline"]
                and max_calls == prev["max_calls"]
                and max_rounds == prev["max_rounds"]
                and max_stalls == prev_stalls_limit
                and exts == prev_exts
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["pending"] == prev["pending"]
                and state["next_round"] == prev["next_round"]
                and state["stalls"] == prev["stalls"]
                and state.get("correction") == prev.get("correction")
                and curr_refused == prev_refused,
                "terminal refinement state cannot be reopened or altered",
            )
            if has_reservations:
                require(
                    state["reservations"] == prev["reservations"]
                    and state["calls_consumed"] == prev["calls_consumed"],
                    "terminal refinement state cannot alter reservations",
                )
            continue

        # Append-only checks across all transitions.
        require(_rounds_prefix_valid(prev, state), "rounds history cannot be rewritten")
        require(curr_refused[:len(prev_refused)] == prev_refused, "refused_pairs history cannot be rewritten")
        if has_reservations:
            prev_res = prev["reservations"]
            curr_res = state["reservations"]
            require(curr_res[:len(prev_res)] == prev_res, "reservations history cannot be rewritten")
            require(state["calls_consumed"] >= prev["calls_consumed"], "calls_consumed cannot decrease")

        if event == "budget-extended":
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
            require(len(exts) == len(prev_exts) + 1 and exts[:-1] == prev_exts,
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
                and ext_prev["deadline"] == prev["deadline"]
                and is_exact_int(ext_prev.get("max_calls"))
                and ext_prev["max_calls"] == prev["max_calls"]
                and is_exact_int(ext_prev.get("max_rounds"))
                and ext_prev["max_rounds"] == prev["max_rounds"]
                and is_exact_int(ext_prev.get("max_stalls"))
                and ext_prev["max_stalls"] == prev_stalls_limit
                and is_exact_int(ext_prev.get("stalls"))
                and ext_prev["stalls"] == prev["stalls"],
                "budget extension previous limits mismatch journal",
            )
            ext_prev_stop = ext_prev.get("stop_reason")
            require(ext_prev_stop is None or isinstance(ext_prev_stop, str),
                    "malformed budget extension previous stop_reason")
            expected_prev_stop = stop_reason(prev, now=new_ext["at"])
            require(ext_prev_stop == expected_prev_stop,
                    "budget extension previous stop_reason mismatch")
            require(
                not (prev.get("correction") and (prev["correction"].get("incomplete") or expected_prev_stop is not None)),
                "run limits or original changed",
            )
            require(
                is_finite_number(ext_upd.get("deadline"))
                and ext_upd["deadline"] == deadline
                and new_ext["at"] < deadline
                and is_exact_int(ext_upd.get("max_calls"))
                and ext_upd["max_calls"] == max_calls
                and is_exact_int(ext_upd.get("max_rounds"))
                and ext_upd["max_rounds"] == max_rounds
                and is_exact_int(ext_upd.get("max_stalls"))
                and ext_upd["max_stalls"] == max_stalls,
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
                state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["next_round"] == prev["next_round"]
                and state["pending"] == prev["pending"]
                and state.get("correction") == prev.get("correction")
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False)
                and state["stop_reason"] is None,
                "budget extension cannot alter run evidence or state",
            )
            if has_reservations:
                require(
                    state["reservations"] == prev["reservations"]
                    and state["calls_consumed"] == prev["calls_consumed"],
                    "budget extension cannot alter reservations",
                )
                require(
                    state["calls_consumed"] + required_scoring_calls(prev) <= max_calls,
                    "budget extension lacks required scoring call capacity",
                )
            reopening_stall = is_stall_stop(ext_prev_stop)
            stalls_limit_changed = max_stalls != prev_stalls_limit
            expected_stalls = 0 if (reopening_stall or stalls_limit_changed) else prev["stalls"]
            require(state["stalls"] == expected_stalls, "budget extension altered stalls unexpectedly")
            require(max_stalls == 0 or state["stalls"] < max_stalls,
                    "budget extension stalls still at or above max_stalls")
            version_limits.append((deadline, max_calls))
            continue

        # All non-budget-extended events must preserve limits and extension history,
        # and cannot clear an existing stop_reason.
        require(
            deadline == prev["deadline"]
            and max_calls == prev["max_calls"]
            and max_rounds == prev["max_rounds"]
            and max_stalls == prev_stalls_limit
            and exts == prev_exts,
            "run limits or original changed",
        )
        if prev["stop_reason"] is not None:
            require(state["stop_reason"] == prev["stop_reason"],
                    "non-extension event cannot clear or change stop_reason")

        if event == "round-begun":
            require(
                prev["pending"] is None
                and prev["stop_reason"] is None
                and state["pending"] is not None
                and state["pending"]["phase"] == "editing"
                and state["pending"]["round"] == prev["next_round"]
                and state["next_round"] == prev["next_round"] + 1
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"]
                and state["stop_reason"] is None
                and state.get("correction") == prev.get("correction")
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                "invalid round-begun transition",
            )
            if has_reservations:
                require(state["reservations"] == prev["reservations"], "round-begun cannot alter reservations")

        elif event == "candidate-prepared":
            require(
                prev["pending"] is not None
                and prev["pending"]["phase"] == "editing"
                and prev["stop_reason"] is None
                and state["pending"] is not None
                and state["pending"]["phase"] == "prepared"
                and state["pending"]["round"] == prev["pending"]["round"]
                and state["pending"]["pair_id"] == prev["pending"]["pair_id"]
                and state["next_round"] == prev["next_round"]
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"]
                and state["stop_reason"] is None
                and state.get("correction") == prev.get("correction")
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                "invalid candidate-prepared transition",
            )
            if has_reservations:
                require(state["reservations"] == prev["reservations"], "candidate-prepared cannot alter reservations")

        elif event == "pair-reserved":
            require(
                prev["pending"] is not None
                and prev["pending"]["phase"] == "prepared"
                and prev["stop_reason"] is None
                and state["pending"] is not None
                and state["pending"]["phase"] == "judging"
                and state["pending"]["round"] == prev["pending"]["round"]
                and state["next_round"] == prev["next_round"]
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"]
                and state["stop_reason"] is None
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                "invalid pair-reserved transition",
            )
            if state.get("correction") != prev.get("correction"):
                require(
                    prev.get("correction") is None
                    and isinstance(state.get("correction"), dict)
                    and state["correction"].get("phase") == "original"
                    and state["correction"].get("best") == prev["best"],
                    "invalid correction initialization on pair-reserved",
                )
            if has_reservations:
                require(len(state["reservations"]) == len(prev["reservations"]) + 1,
                        "pair-reserved must append one reservation")
                added = state["reservations"][-1]
                require(
                    added["kind"] == "pair"
                    and added["calls"] == 2
                    and added["pair_id"] == state["pending"]["pair_id"]
                    and added["budget_version"] == len(exts)
                    and added["deadline"] == deadline
                    and added["max_calls"] == max_calls,
                    "invalid pair reservation record in journal",
                )

        elif event == "external-call-reserved":
            require(
                prev["stop_reason"] is None
                and state["pending"] == prev["pending"]
                and state["next_round"] == prev["next_round"]
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"]
                and state["stop_reason"] is None
                and state.get("correction") == prev.get("correction")
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                "invalid external-call-reserved transition",
            )
            if has_reservations:
                require(len(state["reservations"]) == len(prev["reservations"]) + 1,
                        "external-call-reserved must append one reservation")
                added = state["reservations"][-1]
                require(
                    added["kind"] == "external"
                    and added["calls"] >= 1
                    and added["budget_version"] == len(exts)
                    and added["deadline"] == deadline
                    and added["max_calls"] == max_calls,
                    "invalid external reservation record in journal",
                )

        elif event == "pair refused before launch":
            require(
                prev["pending"] is not None
                and prev["pending"]["phase"] == "judging"
                and prev["stop_reason"] is None
                and state["pending"] is not None
                and state["pending"]["phase"] == "prepared"
                and state["pending"]["round"] == prev["pending"]["round"]
                and state["pending"]["pair_id"] == prev["pending"]["pair_id"]
                and curr_refused == prev_refused + [prev["pending"]["pair_id"]]
                and state["next_round"] == prev["next_round"]
                and state["rounds"] == prev["rounds"]
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"]
                and state["stop_reason"] is None
                and state.get("correction") == prev.get("correction")
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                "invalid pair-refused transition",
            )
            if has_reservations:
                require(state["reservations"] == prev["reservations"], "pair-refused cannot alter reservations")

        elif event in ("guard failure", "unchanged candidate"):
            require(
                prev["pending"] is not None
                and prev["pending"]["phase"] == "editing"
                and state["pending"] is None
                and state["next_round"] == prev["next_round"]
                and len(state["rounds"]) == len(prev["rounds"]) + 1
                and state["best"] == prev["best"]
                and state["stalls"] == prev["stalls"] + 1
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                f"invalid {event} transition",
            )
            new_row = state["rounds"][-1]
            require(
                new_row["decision"] == event
                and new_row["round"] == prev["pending"]["round"]
                and new_row["pair_id"] == prev["pending"]["pair_id"]
                and new_row["accepted"] is False
                and new_row["score"] is None
                and new_row["target_met"] is False,
                f"malformed {event} round row",
            )
            if has_reservations:
                require(state["reservations"] == prev["reservations"], f"{event} cannot alter reservations")

        elif event in ("baseline retained", "accepted", "rejected"):
            require(
                prev["pending"] is not None
                and prev["pending"]["phase"] == "judging"
                and state["pending"] is None
                and state["next_round"] == prev["next_round"]
                and len(state["rounds"]) == len(prev["rounds"]) + 1
                and curr_refused == prev_refused
                and state.get("terminal_failure", False) == prev.get("terminal_failure", False),
                f"invalid {event} transition",
            )
            new_row = state["rounds"][-1]
            require(
                new_row["decision"] == event
                and new_row["round"] == prev["pending"]["round"]
                and new_row["pair_id"] == prev["pending"]["pair_id"]
                and new_row["accepted"] == (event == "accepted")
                and new_row["score"] is not None,
                f"malformed {event} round row",
            )
            if state.get("correction") is not None:
                require(new_row["target_met"] is False, "provisional correction round cannot expose target_met=true")
            if isinstance(state.get("best"), dict) and state["best"].get("target_met") is True:
                require(
                    state["stop_reason"] == "target reached"
                    and state["best"].get("strict_target_eligible", True) is True,
                    "target_met=true requires strict target eligibility and target reached stop",
                )
            is_corr_best = prev["pending"].get("purpose") == "correction-best"
            is_base_pending = bool(prev["pending"].get("baseline")) or prev["pending"]["round"] == 0
            if event == "baseline retained":
                require(state["stalls"] == prev["stalls"], "baseline retained cannot alter stalls")
            elif event == "accepted":
                expected_stalls = prev["stalls"] if is_corr_best else 0
                require(state["stalls"] == expected_stalls, "accepted transition altered stalls unexpectedly")
            else:
                expected_stalls = prev["stalls"] if (is_corr_best or is_base_pending) else prev["stalls"] + 1
                require(state["stalls"] == expected_stalls, "rejected transition altered stalls unexpectedly")
            rolled_back = (
                prev.get("correction") is not None
                and isinstance(state.get("correction"), dict)
                and state["correction"].get("incomplete") is True
                and state["best"] == dict(prev["correction"]["best"], target_met=False)
            )
            if event in ("baseline retained", "accepted"):
                require(_best_matches_row(state["best"], new_row) or rolled_back,
                        f"best state mismatch on {event}")
            else:
                promoted = (
                    prev.get("correction") is not None
                    and prev["correction"].get("phase") == "best"
                    and state.get("correction") is None
                    and state["stop_reason"] == "target reached"
                    and prev["best"] is not None
                    and state["best"] == dict(prev["best"], target_met=True)
                )
                require(state["best"] == prev["best"] or rolled_back or promoted,
                        "rejected event cannot alter retained best")
            if has_reservations:
                require(state["reservations"] == prev["reservations"], f"{event} cannot alter reservations")

        else:
            # Stop event ("stopped" or recorded stop-reason string from stop/abort/reconcile).
            require(state["stop_reason"] is not None, f"unrecognized non-stop event: {event}")
            require(
                state["next_round"] == prev["next_round"]
                and curr_refused == prev_refused,
                "invalid stop transition",
            )
            if prev["pending"] is not None and state["pending"] is None:
                require(len(state["rounds"]) == len(prev["rounds"]) + 1, "invalid stop close transition")
                new_row = state["rounds"][-1]
                require(
                    new_row["decision"] == state["stop_reason"]
                    and new_row["round"] == prev["pending"]["round"]
                    and new_row["pair_id"] == prev["pending"]["pair_id"]
                    and new_row["accepted"] is False
                    and new_row["score"] is None
                    and new_row["target_met"] is False,
                    "malformed stop close round row",
                )
                is_corr_best = prev["pending"].get("purpose") == "correction-best"
                is_base_pending = bool(prev["pending"].get("baseline")) or prev["pending"]["round"] == 0
                expected_stalls = prev["stalls"] if (is_corr_best or is_base_pending) else prev["stalls"] + 1
                require(state["stalls"] == expected_stalls, "stop close altered stalls unexpectedly")
            else:
                require(
                    state["pending"] == prev["pending"]
                    and state["rounds"] == prev["rounds"]
                    and state["stalls"] == prev["stalls"],
                    "invalid stop transition",
                )
            rolled_back = (
                prev.get("correction") is not None
                and isinstance(state.get("correction"), dict)
                and state["correction"].get("incomplete") is True
                and state["best"] == dict(prev["correction"]["best"], target_met=False)
            )
            require(state["best"] == prev["best"] or rolled_back, "stop event cannot alter retained best")
            if has_reservations:
                require(state["reservations"] == prev["reservations"], "stop event cannot alter reservations")

    return records, version_limits


def calls(run, state, authorized_limits=None):
    """Validate recorded spending against the authoritative journal and budget history."""
    path = run / "calls.jsonl"
    if path.exists():
        raw_lines = path.read_text().splitlines()
        require(all(bool(line.strip()) for line in raw_lines), "call ledger differs from the frozen run limits")
        entries = [parse_json(line) for line in raw_lines]
    else:
        entries = []
    if authorized_limits is None:
        if (run / "iterations.jsonl").is_file():
            _, authorized_limits = _journal_records(run)
        else:
            authorized_limits = [(state["deadline"], state["max_calls"])]
    require(
        authorized_limits
        and authorized_limits[-1] == (state["deadline"], state["max_calls"])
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
        if "kind" in entry:
            require(entry["kind"] in ("pair", "external"), "call ledger differs from the frozen run limits")
            kind = entry["kind"]
        else:
            kind = "pair" if entry.get("hashes") else "external"
        if kind == "pair":
            require(entry["calls"] == 2, "call ledger differs from the frozen run limits")
        if "reservation_id" in entry:
            require(
                isinstance(entry["reservation_id"], str) and entry["reservation_id"] == pair_id,
                "call ledger differs from the frozen run limits",
            )
        if "budget_version" in entry:
            bv = entry["budget_version"]
            require(is_exact_int(bv) and 0 <= bv < len(authorized_limits),
                    "call ledger differs from the frozen run limits")
            require((entry["deadline"], entry["max_calls"]) == authorized_limits[bv],
                    "call ledger differs from the frozen run limits")

    if "reservations" in state:
        reservations = state["reservations"]
        require(len(entries) >= len(reservations),
                "call ledger differs from committed reservations: missing or truncated entries")
        for idx, res in enumerate(reservations):
            entry = entries[idx]
            require(
                entry.get("reservation_id") == res["reservation_id"]
                and entry.get("pair_id") == res["pair_id"]
                and entry.get("kind") == res["kind"]
                and is_exact_int(entry.get("calls"))
                and entry["calls"] == res["calls"]
                and is_exact_int(entry.get("budget_version"))
                and entry["budget_version"] == res["budget_version"]
                and entry["deadline"] == res["deadline"]
                and entry["max_calls"] == res["max_calls"]
                and authorized_limits[res["budget_version"]] == (res["deadline"], res["max_calls"]),
                "call ledger differs from the frozen run limits",
            )
        trailing = entries[len(reservations):]
        if trailing:
            require(state["stop_reason"] is None, "call ledger differs from the frozen run limits")
            active_bv = len(state.get("extensions", []))
            active_limits = (state["deadline"], state["max_calls"])
            pending_pair_seen = False
            for entry in trailing:
                require(
                    entry.get("reservation_id") == entry.get("pair_id")
                    and entry.get("kind") in ("pair", "external")
                    and is_exact_int(entry.get("budget_version"))
                    and entry["budget_version"] == active_bv
                    and (entry["deadline"], entry["max_calls"]) == active_limits,
                    "call ledger differs from the frozen run limits",
                )
                if entry["kind"] == "pair":
                    require(not pending_pair_seen, "call ledger differs from the frozen run limits")
                    pending = state.get("pending")
                    require(isinstance(pending, dict) and pending.get("phase") == "prepared",
                            "call ledger differs from the frozen run limits")
                    matches_pair = (
                        entry["pair_id"] == pending["pair_id"]
                        or (bool(pending.get("refused_pairs")) and pending["pair_id"] in pending["refused_pairs"])
                    )
                    hashes = entry.get("hashes")
                    require(
                        matches_pair
                        and isinstance(hashes, dict)
                        and hashes.get("candidate") == pending.get("candidate_hash")
                        and hashes.get("rubric") == pending.get("rubric_hash"),
                        "call ledger differs from the frozen run limits",
                    )
                    pending_pair_seen = True
            require(sum(e["calls"] for e in entries) <= state["max_calls"],
                    "call ledger differs from the frozen run limits")
    else:
        pos = 0
        for entry in entries:
            pair = (entry["deadline"], entry["max_calls"])
            while pos < len(authorized_limits) and authorized_limits[pos] != pair:
                pos += 1
            require(pos < len(authorized_limits), "call ledger differs from the frozen run limits")
        require(sum(e["calls"] for e in entries) <= state["max_calls"],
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
                row.get("round") == best.get("round")
                and row.get("artifact_sha256") == best.get("artifact_sha256")
                and row.get("rubric_sha256") == best.get("rubric_sha256")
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
        and report.get("artifact_sha256") == best.get("artifact_sha256")
        and report.get("rubric_sha256") == best.get("rubric_sha256")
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
        # For legacy runs whose score.json predated score_exact, re-evaluate from frozen
        # validated assessment bytes if available, otherwise fall back to stored score.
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


def has_failed_manifest(run, state):
    """Return True if any known pair manifest in this run recorded a terminal failure."""
    pair_ids = set()
    pending = state.get("pending")
    if isinstance(pending, dict) and pending.get("pair_id"):
        pair_ids.add(pending["pair_id"])
    for row in state.get("rounds", []):
        if row.get("pair_id"):
            pair_ids.add(row["pair_id"])
    for res in state.get("reservations", []):
        if res.get("kind") == "pair" and res.get("pair_id"):
            pair_ids.add(res["pair_id"])
    for entry in calls(run, state):
        if (entry.get("kind") == "pair" or entry.get("hashes")) and entry.get("pair_id"):
            pair_ids.add(entry["pair_id"])
    for pair_id in pair_ids:
        if not re.fullmatch(r"[A-Za-z0-9_-]+", pair_id):
            continue
        manifest_path = run / pair_id / "manifest.json"
        if not manifest_path.is_file():
            continue
        try:
            manifest = parse_json(manifest_path.read_text())
        except (OSError, ValueError):
            return True
        if isinstance(manifest, dict) and manifest.get("state") == "failed":
            return True
    return False


def load(run):
    """Rebuild managed state from the journal and verify the preserved original."""
    records, version_limits = _journal_records(run)
    state = records[-1]["state"]
    require(digest(run / "original.snapshot") == state["original_sha256"], "preserved original changed")
    calls(run, state, version_limits)
    if state.get("best") is not None:
        report = load_best_score_report(run, state, strict=True)
        if report is not None:
            best = state["best"]
            require(best["score"] == report["score"], "retained best score differs from saved score report")
            if best.get("score_exact") is not None and report.get("score_exact") is not None:
                require(
                    parse_exact_score(best["score_exact"]) == parse_exact_score(report["score_exact"]),
                    "retained best exact score differs from saved score report",
                )
            if "blocker_count" in best:
                require(best["blocker_count"] == len(report["blockers"]),
                        "retained best blocker count differs from saved score report")
            if "blocker_counts" in best:
                require(best["blocker_counts"] == blocker_counts_from_result(report),
                        "retained best blocker counts differ from saved score report")
            if "criterion_failures" in best:
                require(best["criterion_failures"] == failure_keys(report),
                        "retained best criterion failures differ from saved score report")
            if "strict_target_eligible" in best:
                require(best["strict_target_eligible"] == bool(report["target_met"]),
                        "retained best target eligibility differs from saved score report")
    return state


def write_trajectory(run, state):
    """Replace the derived round view without changing the authoritative journal."""
    temporary = run / "trajectory.json.tmp"
    temporary.write_text(json.dumps(state["rounds"], indent=2, allow_nan=False) + "\n")
    temporary.replace(run / "trajectory.json")


def persist(run, state, event):
    """Fsync one state transition before refreshing its derived trajectory."""
    path = run / "iterations.jsonl"
    sequence = len(path.read_text().splitlines()) if path.exists() else 0
    record = dict(event=event, sequence=sequence, time=time.time(), state=state)
    with path.open("a") as stream:
        stream.write(json.dumps(record, allow_nan=False) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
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


def reconcile_reservations(run, state):
    """Commit any valid trailing calls.jsonl rows interrupted before journal persistence."""
    if "reservations" not in state:
        return state
    entries = calls(run, state)
    committed = len(state["reservations"])
    if len(entries) <= committed:
        return state
    for entry in entries[committed:]:
        reservation = dict(
            reservation_id=entry["reservation_id"],
            pair_id=entry["pair_id"],
            kind=entry["kind"],
            calls=entry["calls"],
            budget_version=entry["budget_version"],
            deadline=entry["deadline"],
            max_calls=entry["max_calls"],
        )
        state["reservations"].append(reservation)
        state["calls_consumed"] = state.get("calls_consumed", 0) + entry["calls"]
        if entry["kind"] == "pair":
            state["pending"]["pair_id"] = entry["pair_id"]
            state["pending"]["phase"] = "judging"
            if entry.get("rubric_correction"):
                state["correction"] = dict(
                    phase="original",
                    best=copy.deepcopy(state["best"]),
                    rubric_hash=entry["hashes"]["rubric"],
                )
            persist(run, state, "pair-reserved")
        else:
            persist(run, state, "external-call-reserved")
    return state


def reconcile_manifest(run, state):
    """Finish a failed or refused pair whose manifest was saved before journaling."""
    pending = state.get("pending")
    if not isinstance(pending, dict) or pending.get("phase") != "judging":
        return state
    manifest_path = run / pending["pair_id"] / "manifest.json"
    if not manifest_path.is_file():
        return state
    try:
        manifest = parse_json(manifest_path.read_text())
    except (OSError, ValueError):
        return state
    if not isinstance(manifest, dict) or manifest.get("pair_id") != pending["pair_id"]:
        return state
    if manifest.get("state") == "failed":
        reason = stop_reason(state) or PROVIDER_FAILURE_REASON
        state["terminal_failure"] = True
        apply_stop(state, reason)
        close(run, state, state["stop_reason"])
    elif manifest.get("state") == "refused" and stop_reason(state) is None:
        reopen(run, state, pending["pair_id"], " ".join(manifest.get("refusals", [])) or "refused before launch")
    return state


def reconcile(run, state):
    """Reconcile interrupted call reservations and pair manifests under the dispatch lock."""
    state = reconcile_reservations(run, state)
    state = reconcile_manifest(run, state)
    return state


def reconcile_refusal(run, state):
    """Backward-compatible alias reconciling interrupted refused and failed manifests."""
    return reconcile(run, state)


def extend(run, state, reason, deadline=None, max_calls=None, max_rounds=None, max_stalls=None):
    """Monotonically extend an open or soft-stopped run without resetting evidence."""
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
    available(state)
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
          promote_correction_target=False):
    """Retain the decision and best candidate without charging correction stalls."""
    now = time.time() if now is None else now
    pending = state["pending"]
    expired = now >= state["deadline"]
    strict_met = bool(result and result["target_met"])
    active_correction = bool(state.get("correction"))
    spent = sum(e["calls"] for e in calls(run, state))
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
        elif not baseline and not pending.get("baseline") and pending["round"] > 0:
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
    persist(run, state, decision)
    return state


def prepare(run, state, candidate, guards, rubric=None):
    """Validate captured bytes before freezing a candidate and guard evidence."""
    available(state)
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
    is_baseline = pending["round"] == 0 or pending.get("baseline") is True or state["best"] is None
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
        pending["baseline"] = True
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
    state = reconcile(run, state)
    available(state)
    require(
        is_finite_number(deadline)
        and is_exact_int(budget)
        and deadline == state["deadline"]
        and budget == state["max_calls"]
        and seats == state["seats"],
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
        state["correction"] = dict(
            phase="original",
            best=copy.deepcopy(state["best"]),
            rubric_hash=manifest["hashes"]["rubric"],
        )
    if "reservations" in state:
        pair_id = manifest.get("pair_id") or state["pending"]["pair_id"]
        reservation = dict(
            reservation_id=manifest.get("reservation_id", pair_id),
            pair_id=pair_id,
            kind="pair",
            calls=2,
            budget_version=len(state.get("extensions", [])),
            deadline=state["deadline"],
            max_calls=state["max_calls"],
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
        state = reconcile_reservations(run, state)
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
                close(run, state, state["stop_reason"])
            else:
                persist(run, state, state["stop_reason"])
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
        state = reconcile_reservations(run, state)
        if state.get("terminal_failure") is True and state["pending"] is None:
            return state
        reason_to_record = stop_reason(state) or reason
        state["terminal_failure"] = True
        apply_stop(state, reason_to_record)
        if state["pending"]:
            close(run, state, state["stop_reason"])
        else:
            persist(run, state, reason)
        return state


def record(run, state, assessment):
    """Validate both judges against frozen inputs before retaining a decision."""
    pending = state["pending"]
    require(pending and pending["phase"] == "judging", "no completed pair is awaiting assessment")
    pair = run / pending["pair_id"]
    manifest = parse_json((pair / "manifest.json").read_text())
    require(manifest["state"] == "raw-results" and manifest["exit_codes"] == [0, 0],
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
    baseline = (
        pending["round"] == 0
        or bool(pending.get("baseline"))
        or best is None
        or bool(manifest.get("rubric_correction"))
    )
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
    elif manifest.get("rubric_correction"):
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
            state = reconcile(run, state)
            if args.command == "begin":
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
            elif args.command == "status":
                write_trajectory(run, state)
            elif args.command == "stop":
                require(bool(args.reason.strip()), "stop reason is required")
                apply_stop(state, stop_reason(state) or args.reason)
                if state["pending"]:
                    close(run, state, state["stop_reason"])
                else:
                    persist(run, state, "stopped")
            elif args.command == "reserve":
                available(state)
                entries = calls(run, state)
                require(
                    re.fullmatch(r"[A-Za-z0-9_-]+", args.call_id)
                    and is_exact_int(args.count)
                    and args.count > 0
                    and not (state["pending"] and state["pending"]["pair_id"] == args.call_id)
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
                with (run / "calls.jsonl").open("a") as stream:
                    stream.write(json.dumps(entry, allow_nan=False) + "\n")
                    stream.flush()
                    os.fsync(stream.fileno())
                if "reservations" in state:
                    state["reservations"].append(dict(entry))
                    state["calls_consumed"] = state.get("calls_consumed", 0) + args.count
                persist(run, state, "external-call-reserved")
        if apply_stop(state, stop_reason(state)):
            persist(run, state, "stopped")
        print(json.dumps(state, allow_nan=False))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, TypeError, KeyError, OSError) as error:
        print(f"ERROR: refinement run: {error}", file=sys.stderr)
        sys.exit(1)
