#!/usr/bin/env bash
# Formal multi-model consensus scoring helpers for Claude Octopus.
# Pure Bash 3.2 + awk (no declare -A, no bc dependency).
# Source-safe: defines functions only.

_octo_consensus_sanitize_int() {
    local val="${1:-0}"
    case "$val" in
        ''|*[!0-9]*) printf '0\n' ;;
        *) printf '%d\n' "$((10#$val))" ;;
    esac
}

_octo_consensus_sanitize_float() {
    local val="${1:-0}"
    awk -v raw="$val" 'BEGIN {
        if (raw ~ /^[0-9]+([.][0-9]+)?$/) {
            v = raw + 0.0
            if (v < 0.0) v = 0.0
            if (v > 1.0) v = 1.0
            printf "%.4f\n", v
        } else {
            printf "0.0000\n"
        }
    }'
}

_octo_consensus_sanitize_threshold() {
    local val="${1:-75}"
    awk -v raw="$val" 'BEGIN {
        if (raw ~ /^[0-9]+([.][0-9]+)?$/) {
            v = raw + 0.0
            if (v < 0.0) v = 0.0
            if (v > 100.0) v = 100.0
            if (v == int(v)) printf "%d\n", int(v)
            else printf "%.2f\n", v
        } else {
            printf "75\n"
        }
    }'
}

# Usage: octo_consensus_agreement_ratio <agreeing> <total>
# Prints agreeing / total clamped to [0.0000, 1.0000]. Returns 0.0000 when total <= 0.
octo_consensus_agreement_ratio() {
    local agreeing total
    agreeing="$(_octo_consensus_sanitize_int "${1:-0}")"
    total="$(_octo_consensus_sanitize_int "${2:-0}")"

    if [[ "$total" -le 0 ]]; then
        printf '0.0000\n'
        return 0
    fi
    if [[ "$agreeing" -gt "$total" ]]; then
        agreeing="$total"
    fi

    awk -v a="$agreeing" -v t="$total" 'BEGIN { printf "%.4f\n", a / t }'
}

# Usage: octo_consensus_level <agreeing> <total>
# Levels:
#   unverified         when total <= 1
#   confirmed          when total >= 2 and agreeing * 2 >= total
#   needs-verification when total >= 2 and agreeing * 2 < total
octo_consensus_level() {
    local agreeing total
    agreeing="$(_octo_consensus_sanitize_int "${1:-0}")"
    total="$(_octo_consensus_sanitize_int "${2:-0}")"

    if [[ "$total" -le 1 ]]; then
        printf 'unverified\n'
        return 0
    fi
    if [[ "$agreeing" -gt "$total" ]]; then
        agreeing="$total"
    fi
    if [[ $((agreeing * 2)) -ge "$total" ]]; then
        printf 'confirmed\n'
    else
        printf 'needs-verification\n'
    fi
}

# Usage: octo_consensus_score <agreeing> <total> <max_confidence>
# Computes consensus_score = agreement_ratio * max_confidence (4 decimal places).
octo_consensus_score() {
    local agreeing total max_conf
    agreeing="$(_octo_consensus_sanitize_int "${1:-0}")"
    total="$(_octo_consensus_sanitize_int "${2:-0}")"
    max_conf="$(_octo_consensus_sanitize_float "${3:-0}")"

    if [[ "$total" -le 0 ]]; then
        printf '0.0000\n'
        return 0
    fi
    if [[ "$agreeing" -gt "$total" ]]; then
        agreeing="$total"
    fi

    awk -v a="$agreeing" -v t="$total" -v c="$max_conf" 'BEGIN { printf "%.4f\n", (a / t) * c }'
}

# Usage: octo_consensus_gate_pass <agreeing> <total> [threshold_pct=75]
# Returns 0 if total > 0 and (agreeing / total) * 100 >= threshold_pct, else 1.
octo_consensus_gate_pass() {
    local agreeing total threshold
    agreeing="$(_octo_consensus_sanitize_int "${1:-0}")"
    total="$(_octo_consensus_sanitize_int "${2:-0}")"
    threshold="$(_octo_consensus_sanitize_threshold "${3:-75}")"

    if [[ "$total" -le 0 ]]; then
        return 1
    fi
    if [[ "$agreeing" -gt "$total" ]]; then
        agreeing="$total"
    fi

    awk -v a="$agreeing" -v t="$total" -v pct="$threshold" 'BEGIN {
        exit !((a * 100.0) + 1e-9 >= (t * pct))
    }'
}

# Usage: octo_consensus_format_json <agreeing> <total> <max_confidence> [threshold_pct=75]
# Emits compact valid JSON describing the formal consensus calculation.
octo_consensus_format_json() {
    local agreeing total max_conf threshold
    agreeing="$(_octo_consensus_sanitize_int "${1:-0}")"
    total="$(_octo_consensus_sanitize_int "${2:-0}")"
    max_conf="$(_octo_consensus_sanitize_float "${3:-0}")"
    threshold="$(_octo_consensus_sanitize_threshold "${4:-75}")"

    if [[ "$total" -gt 0 && "$agreeing" -gt "$total" ]]; then
        agreeing="$total"
    fi

    local ratio level score gate_passed="false"
    ratio="$(octo_consensus_agreement_ratio "$agreeing" "$total")"
    level="$(octo_consensus_level "$agreeing" "$total")"
    score="$(octo_consensus_score "$agreeing" "$total" "$max_conf")"
    if octo_consensus_gate_pass "$agreeing" "$total" "$threshold"; then
        gate_passed="true"
    fi

    printf '{"agreeing":%d,"total":%d,"agreement_ratio":%s,"consensus_level":"%s","max_confidence":%s,"consensus_score":%s,"threshold_pct":%s,"gate_passed":%s}\n' \
        "$agreeing" "$total" "$ratio" "$level" "$max_conf" "$score" "$threshold" "$gate_passed"
}
