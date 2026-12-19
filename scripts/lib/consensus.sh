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
    LC_ALL=C awk -v raw="$val" 'BEGIN {
        if (raw ~ /^[0-9]+([.][0-9]+)?$/) {
            v = raw + 0.0
            if (v < 0.0) v = 0.0
            if (v > 1.0) v = 1.0
            printf "%.4f\n", int(v * 10000 + 0.5) / 10000
        } else {
            printf "0.0000\n"
        }
    }'
}

_octo_consensus_sanitize_threshold() {
    local val="${1:-75}"
    LC_ALL=C awk -v raw="$val" 'BEGIN {
        if (raw ~ /^[0-9]+([.][0-9]+)?$/) {
            v = raw + 0.0
            if (v < 0.0) { printf "0\n"; exit }
            if (v > 100.0) { printf "100\n"; exit }
            if (index(raw, ".") > 0) {
                split(raw, parts, ".")
                ip = parts[1] + 0
                fp = parts[2]
                sub(/0+$/, "", fp)
                if (fp == "") printf "%d\n", ip
                else printf "%d.%s\n", ip, fp
            } else {
                printf "%d\n", raw + 0
            }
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

    LC_ALL=C awk -v a="$agreeing" -v t="$total" 'BEGIN { printf "%.4f\n", int((a / t) * 10000 + 0.5) / 10000 }'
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
# Computes consensus_score = (agreeing / total) * max_confidence (4 decimal places, round-half-up).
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

    LC_ALL=C awk -v a="$agreeing" -v t="$total" -v c="$max_conf" 'BEGIN { printf "%.4f\n", int(((a / t) * c) * 10000 + 0.5) / 10000 }'
}

# Usage: octo_consensus_gate_pass <agreeing> <total> [threshold_pct=75]
# Returns 0 if total > 0 and agreeing * 100 >= total * threshold_pct (exact integer math), else 1.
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

    case "$threshold" in
        *.*)
            LC_ALL=C awk -v a="$agreeing" -v t="$total" -v raw="$threshold" 'BEGIN {
                split(raw, parts, ".")
                scale = 1
                for (i = 0; i < length(parts[2]); i++) scale *= 10
                scaled_pct = (parts[1] + 0) * scale + (parts[2] + 0)
                exit !((a * 100 * scale) >= (t * scaled_pct))
            }'
            ;;
        *)
            [[ $((agreeing * 100)) -ge $((total * threshold)) ]]
            ;;
    esac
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
