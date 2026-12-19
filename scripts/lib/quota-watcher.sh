#!/usr/bin/env bash
# Shared quota fast-fail watcher for provider CLIs that retry for a long time
# after quota exhaustion instead of exiting promptly.

# Terminal-only quota/auth errors — the provider CLI cannot recover from these on its own.
# Excludes RetryableQuotaError and "Attempt N failed" retry log lines, which the Gemini CLI
# emits during its own backoff/retry cycle. Matching those caused premature SIGTERM before the
# CLI's retry landed, silently dropping reviewer roles (exit 143, empty output). (issue #516)
# Overridable via env var so operators can narrow the pattern without patching. (issue #536)
# Added signatures (oco-004 follow-up), both observed live and neither previously
# matched, so the seats kept reporting `available` and kept being dispatched into
# an immediate failure:
#   "Individual quota reached"  — agy/Antigravity, account-wide (not per-model);
#                                 carries a "Resets in NNNhNNm" window.
#   "IneligibleTierError"       — gemini-cli after Google sunset Gemini Code
#                                 Assist free-tier OAuth. Permanent for that
#                                 auth mode, not a transient quota window.
#   "ERROR: You've hit your usage limit" — codex CLI on a ChatGPT plan whose
#                                 usage window is spent, account-wide; it names a
#                                 "try again at" time. Anchored to the CLI's own
#                                 error line so a transcript that greps a file
#                                 quoting the message does not match.
#   "You've hit your session limit · resets 7:10pm" — claude CLI on a plan whose
#                                 session window is spent; printed alone on stdout.
#                                 Accepted only as a complete failed CLI stdout
#                                 status, after the process exits.
OCTOPUS_QUOTA_PATTERN=${OCTOPUS_QUOTA_PATTERN:-'QUOTA_EXHAUSTED|TerminalQuotaError|exhausted your capacity|insufficient_quota|HTTP 401|Individual quota reached|IneligibleTierError|^ERROR: You.ve hit your usage limit'}

# Session-scoped "this provider is quota/auth-dead" cache (oco-cbb). When a
# terminal quota/auth error is seen at dispatch, the provider is marked here so
# preflight (check-providers.sh) and is_agent_available skip it for the rest of
# the run instead of re-dispatching into the same failure + timeout.
octo_quota_dead_file() {
    printf '%s\n' "${WORKSPACE_DIR:-$HOME/.claude-octopus}/state/.provider-quota-dead"
}

# Per-provider expiry metadata, kept in a sidecar so the main marker file stays a
# plain list of provider names (its on-disk format is depended on by callers and
# tests that grep it directly).
# Format: one "provider<TAB>marked_at_epoch<TAB>ttl_seconds" line per provider.
# ttl_seconds of 0 means "never expires". A value of "default" uses the
# configured default at read time, but starts its window at this row's time.
octo_quota_dead_meta_file() {
    printf '%s\n' "$(octo_quota_dead_file).meta"
}

# Serialize all writers to the compatibility marker and expiry sidecar.
_octo_quota_with_lock() (
    local f="$1" meta="$1.meta" operation="$2" provider="$3" unlock_cmd
    [[ -d "${f%/*}" ]] || return 0
    if ! declare -F _octo_event_lock >/dev/null; then
        # shellcheck source=/dev/null
        source "${BASH_SOURCE[0]%/*}/events.sh" || return 1
    fi
    if ! _octo_event_lock "$meta"; then
        printf 'Quota cache %s failed for %s: could not acquire the cache lock\n' "$operation" "$provider" >&2
        return 1
    fi
    # Bash 3.2 can unwind function locals before running an EXIT trap.
    printf -v unlock_cmd '_octo_event_unlock %q' "$meta"
    # shellcheck disable=SC2064
    trap "$unlock_cmd" EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    case "$operation" in
        mark|mark-after-exit)
            _octo_quota_mark_persisted "$provider" "${4:-}" "$f" "$meta" "$operation" "${5:-}"
            ;;
        clear) _octo_quota_clear_persisted "$provider" "$f" "$meta" ;;
    esac
)

# A numeric timestamp replaces the provider's row. An empty timestamp only
# removes it. Callers hold the quota lock across this read and publication.
_octo_quota_replace_meta() {
    local meta="$1" provider="$2" now="${3:-}" ttl="${4:-}" tmp
    [[ ! -d "$meta" ]] || return 1
    tmp="$(mktemp "${meta}.XXXXXX")" || return 1
    if { [[ ! -f "$meta" ]] || LC_ALL=C awk -F '\t' -v provider="$provider" '$1 != provider' "$meta"; } > "$tmp" &&
       { [[ -z "$now" ]] || printf '%s\t%s\t%s\n' "$provider" "$now" "$ttl" >> "$tmp"; } &&
       mv "$tmp" "$meta"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

_octo_quota_meta_row() {
    local meta="$1" provider="$2"
    [[ -f "$meta" ]] || return 0
    LC_ALL=C awk -F '\t' -v provider="$provider" '$1 == provider { row = $0 } END { print row }' "$meta"
}

# Only providers whose last expiry write failed have an override. Keep the
# compatibility marker's mtime available for unrelated legacy records.
_octo_quota_effective_row() {
    local meta="$1" provider="$2" row
    if [[ -f "$meta.fallback" ]]; then
        row="$(_octo_quota_meta_row "$meta.fallback" "$provider")" || row=""
        if [[ -n "$row" ]]; then
            printf '%s\n' "$row"
            return 0
        fi
    fi
    _octo_quota_meta_row "$meta" "$provider"
}

_octo_quota_clear_fallback() {
    local fallback="$1.fallback" provider="$2" row
    [[ -f "$fallback" ]] || return 0
    if row="$(_octo_quota_meta_row "$fallback" "$provider")"; then
        [[ -n "$row" ]] || return 0
        _octo_quota_replace_meta "$fallback" "$provider" && return 0
    fi
    printf 'Quota cache cleanup failed for %s: could not remove fallback expiry\n' "$provider" >&2
    return 1
}

# octo_quota_mark_dead <provider> [ttl_seconds]
# ttl_seconds: omit for the OCTOPUS_QUOTA_DEAD_TTL default, 0 for permanent, or a
# provider-supplied window (e.g. agy's "Resets in 156h13m").
octo_quota_mark_dead() {
    _octo_quota_mark "$1" "${2:-}" mark
}

_octo_quota_mark() {
    local provider="$1" ttl="$2" operation="$3" f
    [[ -n "$provider" ]] || return 0
    f="$(octo_quota_dead_file)"
    mkdir -p "${f%/*}" || return 1
    _octo_quota_with_lock "$f" "$operation" "$provider" "$ttl" "${4:-}"
}

_octo_quota_mark_persisted() {
    local provider="$1" ttl="$2" f="$3" meta="$4" operation="$5" now="${6:-}" row expiry=0 meta_status=0
    if [[ "$operation" == mark-after-exit ]] && octo_quota_is_dead "$provider"; then
        [[ -n "$ttl" ]] || return 0
        row="$(_octo_quota_effective_row "$meta" "$provider")" || row=""
        # A parsed post-exit reset can refine a default or legacy mark, but
        # repeated handling of the same exit must not extend a known window.
        if [[ "${row##*$'\t'}" =~ ^[0-9]+$ ]]; then
            return 0
        fi
    fi
    if [[ ! "$ttl" =~ ^[0-9]+$ ]]; then
        row="$(_octo_quota_effective_row "$meta" "$provider")" || row=""
        # Hintless diagnostics cannot shorten a known active reset window.
        if [[ "${row##*$'\t'}" =~ ^[0-9]+$ ]]; then
            _octo_quota_meta_expired "$provider" || expiry=$?
            if [[ "$expiry" == 1 ]]; then
                _octo_quota_add_membership "$f" "$provider"
                return $?
            fi
        fi
        ttl=default
    fi
    [[ -n "$now" ]] || now="$(date +%s)" || return 1
    [[ "$now" =~ ^[0-9]+$ ]] || return 1
    if _octo_quota_replace_meta "$meta" "$provider" "$now" "$ttl"; then
        _octo_quota_clear_fallback "$meta" "$provider" || meta_status=1
    else
        printf 'Quota cache mark failed for %s: could not update expiry metadata\n' "$provider" >&2
        if ! _octo_quota_replace_meta "$meta.fallback" "$provider" "$now" default; then
            printf 'Quota cache mark failed for %s: could not record fallback expiry\n' "$provider" >&2
        fi
        meta_status=1
    fi
    _octo_quota_add_membership "$f" "$provider" || return 1
    return "$meta_status"
}

_octo_quota_add_membership() {
    local f="$1" provider="$2" tmp
    if [[ ! -f "$f" ]]; then
        printf '%s\n' "$provider" > "$f"
        return $?
    fi
    grep -qxF -- "$provider" "$f" && return 0
    tmp="$(mktemp "${f}.XXXXXX")" || return 1
    # Older records can still depend on the shared mtime. Preserve it when
    # changing membership so an unrelated failure cannot renew their window.
    if { cat "$f" && printf '%s\n' "$provider"; } > "$tmp" &&
       touch -r "$f" "$tmp" && mv "$tmp" "$f"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

# Providers that failed a check in this process for a reason that says nothing
# about the next run: an unknown error, a timeout, a sandbox denial. They stay
# excluded for the rest of this run (#840) but are never written to the cache,
# so a later preflight checks them again (sail-cruisey #2905).
_OCTO_QUOTA_RUN_DEAD="${_OCTO_QUOTA_RUN_DEAD:- }"
# The subset whose failure is unexplained (not a timeout): a pass cached in this
# run would let a later run skip the check that should see them again.
_OCTO_QUOTA_RUN_RECHECK="${_OCTO_QUOTA_RUN_RECHECK:- }"

# octo_quota_mark_failed_this_run <provider> [recheck|no-recheck]
octo_quota_mark_failed_this_run() {
    local provider="$1" recheck="${2:-recheck}"
    [[ -n "$provider" ]] || return 0
    [[ "$_OCTO_QUOTA_RUN_DEAD" == *" ${provider} "* ]] || _OCTO_QUOTA_RUN_DEAD+="${provider} "
    if [[ "$recheck" == recheck && "$_OCTO_QUOTA_RUN_RECHECK" != *" ${provider} "* ]]; then
        _OCTO_QUOTA_RUN_RECHECK+="${provider} "
    fi
    return 0
}

octo_quota_failed_this_run() {
    [[ -n "${1:-}" && "${_OCTO_QUOTA_RUN_DEAD:- }" == *" ${1} "* ]]
}

# True when a provider failed this run for an unexplained reason. A pass cached
# now would let a later run skip the check that should see it again.
octo_quota_needs_recheck() {
    [[ -n "${_OCTO_QUOTA_RUN_RECHECK// /}" ]]
}

# A check that ran inside a Codex or Claude Code sandbox can fail for reasons the
# sandbox imposes (keychain, network, files outside the workspace), so its
# failures are not cached as the provider's own.
octo_quota_in_sandbox() {
    [[ -n "${CODEX_SANDBOX:-}" || -n "${SANDBOX_RUNTIME:-}" ]]
}

# octo_quota_dead_marked_at <provider> — epoch seconds when the provider was
# cached as dead, from its own metadata line. Prints nothing for a mark without
# one: the marker file's mtime is shared, so it may date another provider.
octo_quota_dead_marked_at() {
    local provider="$1" meta line marked
    meta="$(octo_quota_dead_meta_file)"
    line="$(_octo_quota_effective_row "$meta" "$provider")" || return 0
    marked="$(printf '%s\n' "$line" | cut -f2)"
    [[ "$marked" =~ ^[0-9]+$ ]] && printf '%s\n' "$marked"
    return 0
}

# octo_quota_clear_dead <provider>
# A successful health probe is stronger evidence than a cached failure. Remove
# both the compatibility marker and any per-provider expiry metadata so a
# recovered provider becomes selectable immediately after its smoke test.
octo_quota_clear_dead() {
    local provider="$1"
    [[ -n "$provider" ]] || return 0
    _OCTO_QUOTA_RUN_DEAD="${_OCTO_QUOTA_RUN_DEAD// ${provider} / }"
    _OCTO_QUOTA_RUN_RECHECK="${_OCTO_QUOTA_RUN_RECHECK// ${provider} / }"

    _octo_quota_with_lock "$(octo_quota_dead_file)" clear "$provider"
}

_octo_quota_clear_persisted() {
    local provider="$1" f="$2" meta="$3" tmp status=0
    if [[ -f "$f" ]]; then
        tmp="$(mktemp "${f}.XXXXXX")" || return 1
        if ! { grep -vxF -- "$provider" "$f" > "$tmp" || [[ "$?" == 1 ]]; } ||
           ! touch -r "$f" "$tmp" || ! mv "$tmp" "$f"; then
            rm -f "$tmp"
            return 1
        fi
    fi

    if [[ -f "$meta" ]]; then
        _octo_quota_replace_meta "$meta" "$provider" || status=1
    fi
    _octo_quota_clear_fallback "$meta" "$provider" || status=1
    return "$status"
}

# _octo_quota_meta_expired <provider> — 0 when a recorded per-provider window has
# elapsed, 1 when it is still in force, 2 when no metadata exists (caller falls
# back to the file-mtime default).
_octo_quota_meta_expired() {
    local provider="$1" meta line marked ttl now
    meta="$(octo_quota_dead_meta_file)"
    line="$(_octo_quota_effective_row "$meta" "$provider")" || return 2
    [[ -n "$line" ]] || return 2
    marked="$(printf '%s\n' "$line" | cut -f2)"
    ttl="$(printf '%s\n' "$line" | cut -f3)"
    [[ "$marked" =~ ^[0-9]+$ ]] || return 2
    if [[ "$ttl" == default ]]; then
        ttl="$OCTOPUS_QUOTA_DEAD_TTL"
        [[ "$ttl" =~ ^[0-9]+$ ]] || return 1
    fi
    [[ "$ttl" =~ ^[0-9]+$ ]] || return 2
    # ttl 0 = permanent (e.g. gemini's IneligibleTierError, which is not a quota
    # window at all but the sunset of an auth mode).
    (( ttl == 0 )) && return 1
    now="$(date +%s 2>/dev/null)"
    [[ "$now" =~ ^[0-9]+$ ]] || return 1
    (( now - marked > ttl ))
}

# How long a quota-dead mark stays in force, in seconds. The marker was
# described as "session-scoped" but nothing ever cleared it, so a mark was in
# practice permanent — a provider that hit one transient quota window stayed
# suppressed until someone deleted the file by hand. That was survivable while
# only four providers consulted the marker; now that check-providers.sh applies
# it to every provider, a stale mark would silently retire a working seat.
# Expire on the file's mtime (coarse but portable, and it keeps the on-disk
# format as bare provider names, which existing tests and files depend on).
# New marks carry their own timestamp. The file mtime is only a fallback for
# records written before per-provider timestamps were available.
OCTOPUS_QUOTA_DEAD_TTL=${OCTOPUS_QUOTA_DEAD_TTL:-3600}

# Portable mtime-in-epoch-seconds. Probe the GNU form FIRST and validate that
# the result is actually a number: on Linux `stat -f` is --file-system, so
# `stat -f %m` does not fail there — it succeeds and prints the mount point.
# Probing BSD-style first therefore yields "/" on Linux, which silently defeats
# any numeric comparison built on it. Echoes nothing if neither form works.
_octo_quota_file_mtime() {
    local f="$1" v
    v="$(stat -c %Y "$f" 2>/dev/null)" || v=""
    [[ "$v" =~ ^[0-9]+$ ]] || v="$(stat -f %m "$f" 2>/dev/null)" || v=""
    [[ "$v" =~ ^[0-9]+$ ]] && printf '%s\n' "$v"
}

octo_quota_is_dead() {
    local provider="$1"
    [[ -n "$provider" ]] || return 1
    [[ "${_OCTO_QUOTA_RUN_DEAD:- }" == *" ${provider} "* ]] && return 0
    local f
    f="$(octo_quota_dead_file)"
    [[ -f "$f" ]] || return 1

    # Per-provider window first. The single global TTL below is wrong for both
    # signatures that motivated this cache: gemini's IneligibleTierError is
    # permanent for that auth mode, and agy's window is ~156h, so a 1h default
    # expired it roughly 156 times before the quota actually reset — putting a
    # known-dead seat straight back into dispatch.
    _octo_quota_meta_expired "$provider"
    case $? in
        0) return 1 ;;   # recorded window elapsed
        1) grep -qxF "$provider" "$f" 2>/dev/null; return $? ;;   # still in force
    esac

    # No metadata (marked by an older version, or a signature with no known
    # window): fall back to the coarse file-mtime default.
    if [[ "$OCTOPUS_QUOTA_DEAD_TTL" =~ ^[0-9]+$ ]] && (( OCTOPUS_QUOTA_DEAD_TTL > 0 )); then
        local mtime now
        mtime="$(_octo_quota_file_mtime "$f")"
        now="$(date +%s 2>/dev/null)"
        if [[ "$mtime" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]] \
           && (( now - mtime > OCTOPUS_QUOTA_DEAD_TTL )); then
            return 1
        fi
    fi

    grep -qxF "$provider" "$f" 2>/dev/null
}

octo_quota_session_limit_line() {
    local file="$1" format="${2:-raw}"
    # A terminal status before stderr is emitted only after stdout validation.
    # Never interpret markers inside stderr or quoted stdout as writer metadata.
    LC_ALL=C awk -v format="$format" '
        BEGIN { body = format != "capture" }
        !body {
            if (!header && /^== /) { header = 1; next }
            if ($0 == "-- terminal stdout status --") { body = 1; terminal = 1; next }
            invalid = 1; exit 1
        }
        terminal && ($0 == "-- stderr --" || $0 == "-- stdout tail (stderr was empty) --") { trailing = 1; next }
        trailing { next }
        NF { count++; line = $0 }
        END {
            if (!invalid && body && count == 1 &&
                line ~ /^You.ve hit your session limit([[:space:]]|$)/) print line
            else exit 1
        }
    ' "$file" 2>/dev/null
}

quota_watcher_match_line() {
    local temp_err="$1"
    local temp_out="$2"
    local _matches

    # Exclude lines that contain "Retrying after" — those are provider-internal
    # retry progress messages (e.g. Gemini burst-throttle 429s) that contain
    # "exhausted your capacity" but recover on their own. Matching them as
    # terminal errors caused SIGTERM mid-retry, dropping reviewer roles with
    # exit 143 and empty output. (issue #536)
    for f in "$temp_err" "$temp_out"; do
        _matches=$(grep -E "$OCTOPUS_QUOTA_PATTERN" "$f" 2>/dev/null | grep -vE "Retrying after") || true
        if [[ -n "$_matches" ]]; then
            printf '%s\n' "$_matches" | tail -n 1
            return 0
        fi
    done
    # A model may quote this status while it is still producing its answer.
    # Only completed stdout can establish that the CLI printed it alone.
    if [[ "${3:-terminal}" != stream ]]; then
        octo_quota_session_limit_line "$temp_out" && return 0
    fi
    return 1
}

quota_watcher_has_match() {
    quota_watcher_match_line "$1" "$2" "${3:-terminal}" >/dev/null
}

octo_quota_reset_hint() {
    local line="$1" hint=""
    local try_again='[Tt]ry again (at|in) ([A-Za-z0-9:, ]+)'
    local resets='[Rr]esets in ([0-9][0-9dhms]*)'
    if [[ "$line" =~ $try_again ]]; then
        hint="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
    elif [[ "$line" =~ $resets ]]; then
        hint="in ${BASH_REMATCH[1]}"
    fi
    hint="${hint%"${hint##*[! ,]}"}"
    [[ -z "$hint" ]] || printf '%s\n' "${hint:0:60}"
}

# octo_quota_reset_ttl <error line> [now_epoch]
# Seconds until the window named by octo_quota_reset_hint ends, plus a 60 s
# margin, for octo_quota_mark_dead. Prints nothing when no window parses, so
# the mark falls back to OCTOPUS_QUOTA_DEAD_TTL. An absolute time is local
# wall-clock time, as codex prints it; a bare clock time already past rolls
# to the next day.
octo_quota_reset_ttl() {
    local hint secs=""
    hint="$(octo_quota_reset_hint "${1:-}")"
    case "$hint" in
        "in "*) secs="$(_octo_quota_duration_seconds "${hint#in }")" ;;
        "at "*)
            secs="$(
                [[ -z "${TZ+x}" ]] || export TZ
                _octo_quota_seconds_until "${hint#at }" "${2:-}"
            )"
            ;;
    esac
    # Keep legitimate weekly and monthly windows without letting arbitrary
    # output pin a provider out of routing for longer than a month.
    if [[ "$secs" =~ ^[0-9]+$ ]] && (( secs <= 31 * 86400 )); then
        printf '%s\n' "$(( secs + 60 ))"
    fi
    return 0
}

# Anchor a parsed reset and the corresponding cache row to the same clock
# observation. Taking the timestamp after getting the lock extends the window.
octo_quota_mark_diagnostic() {
    local provider="$1" line="$2" operation="${3:-mark}" observed ttl
    [[ -n "$provider" ]] || return 0
    observed="$(date +%s)" || return 1
    [[ "$observed" =~ ^[0-9]+$ ]] || return 1
    ttl="$(octo_quota_reset_ttl "$line" "$observed")"
    [[ -n "$ttl" ]] || observed=""
    _octo_quota_mark "$provider" "$ttl" "$operation" "$observed"
}

_octo_quota_duration_seconds() {
    local rest="${1:-}" total=0 n matched=false
    local re='^[[:space:],]*(and[[:space:]]+)?([0-9]{1,6})[[:space:]]*(days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)([^A-Za-z]|$)'
    while [[ "$rest" =~ $re ]]; do
        n=$(( 10#${BASH_REMATCH[2]} ))
        case "${BASH_REMATCH[3]}" in
            d|day|days) total=$(( total + n * 86400 )) ;;
            h|hr|hrs|hour|hours) total=$(( total + n * 3600 )) ;;
            m|min|mins|minute|minutes) total=$(( total + n * 60 )) ;;
            *) total=$(( total + n )) ;;
        esac
        matched=true
        rest="${rest:$(( ${#BASH_REMATCH[0]} - ${#BASH_REMATCH[4]} ))}"
    done
    [[ "$matched" == true ]] && printf '%s\n' "$total"
    return 0
}

_octo_quota_seconds_until() {
    local spec="${1:-}" now="${2:-}" month="" day=0 year=0 hour minute ampm
    local local_date clock target next_target delta
    local re_date='^([A-Z][a-z]{2})[a-z]* ([0-9]{1,2})(st|nd|rd|th)?, ([0-9]{4}) (.+)$'
    local re_time='^([0-9]{1,2})(:([0-9]{2}))?[[:space:]]*([AaPp][Mm])?$'
    if [[ "$spec" =~ $re_date ]]; then
        case "${BASH_REMATCH[1]}" in
            Jan) month=1 ;; Feb) month=2 ;; Mar) month=3 ;; Apr) month=4 ;;
            May) month=5 ;; Jun) month=6 ;; Jul) month=7 ;; Aug) month=8 ;;
            Sep) month=9 ;; Oct) month=10 ;; Nov) month=11 ;; Dec) month=12 ;;
            *) return 0 ;;
        esac
        day=$(( 10#${BASH_REMATCH[2]} ))
        year=$(( 10#${BASH_REMATCH[4]} ))
        spec="${BASH_REMATCH[5]}"
        (( day >= 1 && day <= 31 )) || return 0
    fi
    [[ "$spec" =~ $re_time ]] || return 0
    hour=$(( 10#${BASH_REMATCH[1]} ))
    minute=$(( 10#${BASH_REMATCH[3]:-0} ))
    ampm="${BASH_REMATCH[4]:-}"
    (( minute <= 59 )) || return 0
    if [[ -n "$ampm" ]]; then
        (( hour >= 1 && hour <= 12 )) || return 0
        (( hour == 12 )) && hour=0
        [[ "$ampm" == [Pp][Mm] ]] && hour=$(( hour + 12 ))
    else
        [[ -n "${BASH_REMATCH[2]:-}" ]] || return 0
        (( hour <= 23 )) || return 0
    fi

    [[ "$now" =~ ^[0-9]+$ ]] || now="$(date +%s 2>/dev/null)"
    [[ "$now" =~ ^[0-9]+$ ]] || return 0
    printf -v clock '%02d:%02d:00' "$hour" "$minute"
    if [[ -n "$month" ]]; then
        printf -v local_date '%04d-%02d-%02d' "$year" "$month" "$day"
    else
        local_date="$(date -d "@$now" '+%F' 2>/dev/null)" ||
            local_date="$(date -r "$now" '+%F' 2>/dev/null)" || return 0
    fi
    target="$(_octo_quota_local_epoch "$local_date $clock")" || return 0
    if [[ -z "$month" ]]; then
        next_target="$(_octo_quota_next_local_epoch "$local_date $clock" "$now" "$target" 2>/dev/null)" || next_target=""
        if [[ "$next_target" =~ ^-?[0-9]+$ ]]; then
            target="$next_target"
        fi
    fi
    delta=$(( target - now ))
    # The reset time names a whole minute, so any second in it is current.
    if (( delta <= -60 )); then
        [[ -z "$month" ]] || return 0
        local_date="$(date -d "$local_date +1 day" '+%F' 2>/dev/null)" ||
            local_date="$(date -r "$now" -v+1d '+%F' 2>/dev/null)" || return 0
        target="$(_octo_quota_local_epoch "$local_date $clock")" || return 0
        delta=$(( target - now ))
    fi

    (( delta < 0 )) && delta=0
    printf '%s\n' "$delta"
}

# A bare clock time may occur twice when local clocks go backward. Check both
# daylight-saving states and keep only epochs that round-trip to the same time.
_octo_quota_next_local_epoch() {
    python3 -I - "$1" "$2" "$3" <<'PY'
import sys
import time

wall = time.strptime(sys.argv[1], "%Y-%m-%d %H:%M:%S")
now, fallback = map(int, sys.argv[2:])
candidates = {fallback}
for is_dst in (0, 1):
    try:
        candidate = int(time.mktime((*wall[:8], is_dst)))
        if time.localtime(candidate)[:6] == wall[:6]:
            candidates.add(candidate)
    except (OverflowError, OSError, ValueError):
        continue

# A reset names a minute, so a timestamp within that minute is still current.
print(min((candidate for candidate in candidates if candidate + 60 > now), default=fallback))
PY
}

# Translate local date and time with GNU or BSD date. The round trip rejects
# normalized dates and local times skipped by daylight-saving transitions.
_octo_quota_local_epoch() {
    local spec="$1" parsed epoch
    parsed="$(date -d "$spec" '+%s %F %T' 2>/dev/null)" ||
        parsed="$(date -j -f '%Y-%m-%d %H:%M:%S' "$spec" '+%s %F %T' 2>/dev/null)" || return 1
    epoch="${parsed%% *}"
    [[ "$epoch" =~ ^-?[0-9]+$ && "${parsed#* }" == "$spec" ]] || return 1
    printf '%s\n' "$epoch"
}

start_quota_watcher() {
    local target_pid="$1"
    local temp_err="$2"
    local temp_out="$3"
    local kill_callback="$4"
    local warning_message="${5:-Quota exhaustion detected - fast-failing}"
    local provider="${6:-}"   # optional: marked quota-dead for the session on match
    local fired_file="${7:-}"
    local target_identity="${8:-}" # registration snapshot for identity-bound callbacks

    : > "$temp_err"
    : > "$temp_out"
    if [[ -n "$fired_file" ]]; then
        rm -f "${fired_file}.stop" || return 1
        rm -f "$fired_file"
    fi

    (
        _consecutive=0
        _kill_attempts=0
        local quota_line
        while kill -0 "$target_pid" 2>/dev/null; do
            sleep 2
            if [[ $_kill_attempts -gt 0 ]] || quota_line="$(quota_watcher_match_line "$temp_err" "$temp_out" stream)"; then
                _consecutive=$((_consecutive + 1))
                # Require the pattern to persist across two polls (~4 s) before killing.
                # This lets provider CLIs with their own backoff (e.g. Gemini free-tier
                # burst 429s) complete their retry before we act on the first match.
                if [[ $_consecutive -ge 2 ]]; then
                    if [[ $_kill_attempts -eq 0 ]]; then
                        # Diagnostic persistence must not prevent the terminal stop.
                        if [[ -n "$fired_file" ]]; then
                            # Keep stop attribution independent of optional diagnostics.
                            : > "${fired_file}.stop" 2>/dev/null || true
                            printf '%s\n' "$quota_line" 2>/dev/null > "$fired_file" || true
                        fi
                        log "WARN" "$warning_message"
                        octo_quota_mark_diagnostic "$provider" "$quota_line" || true
                    fi
                    _kill_attempts=$((_kill_attempts + 1))
                    if "$kill_callback" "$target_pid" "$target_identity"; then
                        break
                    fi
                    if [[ $_kill_attempts -ge 5 ]]; then
                        log "ERROR" "Quota cleanup refused after 5 attempts; provider may still be running" 2>/dev/null || true
                        break
                    fi
                fi
            else
                _consecutive=0
            fi
        done
    ) >/dev/null &
    echo "$!"
}

stop_quota_watcher() {
    local watcher_pid="${1:-}"
    [[ -n "$watcher_pid" ]] || return 0

    kill "$watcher_pid" 2>/dev/null || true
    wait "$watcher_pid" 2>/dev/null || true
}

# The watcher only acts while the provider is alive and after two polls, so a
# CLI that prints a terminal quota error and exits at once (codex does) was
# never marked and every later seat was dispatched into the same failure.
# After a failed exit no provider backoff can still land, so one match is
# terminal.
quota_watcher_mark_after_exit() {
    local exit_code="$1" temp_err="$2" temp_out="$3" provider="${4:-}"
    [[ -n "$provider" && "$exit_code" =~ ^[0-9]+$ && "$exit_code" -ne 0 ]] || return 0
    local line
    line="$(quota_watcher_match_line "$temp_err" "$temp_out")" || return 0
    log "WARN" "[$provider] quota/terminal error in output after exit $exit_code"
    octo_quota_mark_diagnostic "$provider" "$line" mark-after-exit
}

# octo_provider_probe <provider>
# Opt-in proactive health check for API-key providers (perplexity, openrouter,
# orcarouter, litellm).
# Only called when OCTOPUS_PREFLIGHT_PROBE=1. Result is session-cached via the
# existing quota-dead marker file, so check-providers.sh octo_quota_is_dead
# reads it without any extra wiring.
#
# Return codes: 0 alive or unknown (fail open), 1 quota or auth signal, 2 a
# definitive auth rejection (currently LiteLLM 401). Nonzero results mark the
# provider dead for the session. Network errors and inconclusive responses
# leave dispatch eligible.
_octo_quota_curl_bearer_config() {
    local token="$1"
    token="${token//$'\r'/}"
    token="${token//$'\n'/}"
    token="${token//\\/\\\\}"
    token="${token//\"/\\\"}"
    printf 'header = "Authorization: Bearer %s"\n' "$token"
}

octo_provider_probe() {
    local provider="$1"
    [[ -n "$provider" ]] || return 0

    # Skip if already known dead (cached from earlier this session).
    octo_quota_is_dead "$provider" && return 1

    local http_code=""
    local curl_exit=0

    case "$provider" in
        perplexity)
            [[ -n "${PERPLEXITY_API_KEY:-}" ]] || return 0
            # Minimal POST to the Agent API: one output token and no tool calls
            # (so no billed web search) to validate the key cheaply.
            http_code=$(curl -s -o /dev/null -w "%{http_code}" \
                --max-time 10 \
                -X POST "https://api.perplexity.ai/v1/agent" \
                --config - \
                -H "Content-Type: application/json" \
                -d '{"effort":"fast","input":"hi","max_output_tokens":1,"max_tool_calls":0}' \
                <<< "$(_octo_quota_curl_bearer_config "${PERPLEXITY_API_KEY}")" \
                2>/dev/null) || curl_exit=$?
            ;;
        openrouter)
            [[ -n "${OPENROUTER_API_KEY:-}" ]] || return 0
            # GET /api/v1/auth/key returns 200 with key metadata or 401 on bad key.
            http_code=$(curl -s -o /dev/null -w "%{http_code}" \
                --max-time 10 \
                -X GET "https://openrouter.ai/api/v1/auth/key" \
                --config - \
                <<< "$(_octo_quota_curl_bearer_config "${OPENROUTER_API_KEY}")" \
                2>/dev/null) || curl_exit=$?
            ;;
        orcarouter)
            [[ -n "${ORCAROUTER_API_KEY:-}" ]] || return 0
            # GET /v1/models returns 200 with model list or 401 on bad key.
            http_code=$(curl -s -o /dev/null -w "%{http_code}" \
                --max-time 10 \
                -X GET "https://api.orcarouter.ai/v1/models" \
                --config - \
                <<< "$(_octo_quota_curl_bearer_config "${ORCAROUTER_API_KEY}")" \
                2>/dev/null) || curl_exit=$?
            ;;
        litellm)
            [[ -n "${LITELLM_API_KEY:-}" ]] || return 0
            # The proxy is self-hosted, so its URL is configuration. Load the
            # shared validator when this file is sourced on its own.
            if ! declare -f octo_litellm_base_url >/dev/null 2>&1; then
                source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/litellm.sh" 2>/dev/null || return 0
            fi
            local litellm_base_url
            litellm_base_url="$(octo_litellm_base_url)" || return 0
            # A 403 on model listing is inconclusive: LiteLLM can restrict
            # routes separately and still allow chat completions.
            http_code=$(curl -s -o /dev/null -w "%{http_code}" \
                --max-time 10 \
                -X GET "${litellm_base_url}/models" \
                --config - \
                <<< "$(_octo_quota_curl_bearer_config "${LITELLM_API_KEY}")" \
                2>/dev/null) || curl_exit=$?
            ;;
        *)
            # Unknown provider: no probe defined, fail open.
            return 0
            ;;
    esac

    # Network failure (curl_exit != 0) or no response: fail open.
    if [[ $curl_exit -ne 0 || -z "$http_code" ]]; then
        return 0
    fi

    if [[ "$provider" == litellm && "$http_code" == 401 ]]; then
        octo_quota_mark_dead "$provider"
        return 2
    fi

    # Definitive auth/quota failure: mark dead and return 1.
    case "$http_code" in
        401|402)
            octo_quota_mark_dead "$provider"
            return 1
            ;;
        429)
            # Rate limit: not necessarily dead, but a transient quota issue.
            # Mark dead so this session skips the provider (same as reactive path).
            octo_quota_mark_dead "$provider"
            return 1
            ;;
    esac

    # 200/other: alive (or unknown state — fail open).
    return 0
}
