#!/usr/bin/env bash
# Loop self-regulation helpers for Claude Octopus.
# Provides sliding-window pattern/cycle detection, cumulative configurable
# WTF-likelihood scoring, idempotent 2-strike diagnostic-retry-to-halt
# evaluation, and hard iteration cap.
# Pure Bash 3.2 + POSIX awk (no declare -A, no mapfile/readarray, no Python/jq).
# Source-safe: defines functions and default variables only.

if [[ "${_OCTO_LOOP_REGULATION_LOADED:-}" == "true" ]]; then
    return 0
fi
_OCTO_LOOP_REGULATION_LOADED="true"

# Bounds: config values saturate at 10000 (HARD_CAP clamps to 50); runtime
# counters/scores saturate at 10^9 (safe for 32-bit and 64-bit integer
# arithmetic without zero-reset).
_OCTO_LOOP_MAX_CONFIG_VAL=10000
_OCTO_LOOP_MAX_HARD_CAP=50
_OCTO_LOOP_MAX_SCORE=1000000000

# Default configuration values (populated/reset by octo_loop_reg_load_config)
OCTO_LOOP_WINDOW_SIZE=10
OCTO_LOOP_HARD_CAP=50
OCTO_LOOP_WTF_THRESHOLD=20
OCTO_LOOP_WEIGHT_REVERT=15
OCTO_LOOP_WEIGHT_UNRELATED_FILE=20
OCTO_LOOP_WEIGHT_WIDE_FIX=5
OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD=3
OCTO_LOOP_WEIGHT_OVER_FIX_CAP=1
OCTO_LOOP_FIX_CAP_THRESHOLD=15
OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY=10

# Single portable byte-safe, UTF-8-validating JSON string encoder shared across
# all JSON emitters (identical behavior across GNU awk, BSD awk, and mawk under
# LC_ALL=C). Valid UTF-8 sequences are preserved verbatim (C1 controls U+0080..
# U+009F are escaped as \u00xx); invalid high bytes and control characters are
# escaped as \u00xx so emitted JSON always passes strict UTF-8 parsers.
_OCTO_LOOP_REG_AWK_JSON_LIB='
function octo_json_init(    i) {
    for (i = 1; i < 256; i++) {
        _octo_ord[sprintf("%c", i)] = i
    }
    for (i = 1; i < 32; i++) {
        _octo_jctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
    }
    _octo_jctrl[sprintf("%c", 8)]   = "\\b"
    _octo_jctrl[sprintf("%c", 9)]   = "\\t"
    _octo_jctrl[sprintf("%c", 10)]  = "\\n"
    _octo_jctrl[sprintf("%c", 12)]  = "\\f"
    _octo_jctrl[sprintf("%c", 13)]  = "\\r"
    _octo_jctrl[sprintf("%c", 127)] = "\\u007f"
}
function octo_json_byte(c) {
    return (c in _octo_ord) ? _octo_ord[c] : 0
}
function octo_json_str(s,    i, n, ch, b1, b2, b3, b4, out) {
    out = "\""
    n = length(s)
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        b1 = octo_json_byte(ch)
        if (ch == "\\") {
            out = out "\\\\"
        } else if (ch == "\"") {
            out = out "\\\""
        } else if (ch in _octo_jctrl) {
            out = out _octo_jctrl[ch]
        } else if (b1 == 0) {
            out = out "\\u0000"
        } else if (b1 < 128) {
            out = out ch
        } else if (b1 >= 194 && b1 <= 223 && i + 1 <= n) {
            b2 = octo_json_byte(substr(s, i + 1, 1))
            if (b2 >= 128 && b2 <= 191) {
                if (b1 == 194 && b2 <= 159) {
                    out = out sprintf("\\u%04x", b2)
                } else {
                    out = out substr(s, i, 2)
                }
                i += 1
            } else {
                out = out sprintf("\\u%04x", b1)
            }
        } else if (b1 >= 224 && b1 <= 239 && i + 2 <= n) {
            b2 = octo_json_byte(substr(s, i + 1, 1))
            b3 = octo_json_byte(substr(s, i + 2, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191 &&
                !(b1 == 224 && b2 < 160) && !(b1 == 237 && b2 >= 160)) {
                out = out substr(s, i, 3)
                i += 2
            } else {
                out = out sprintf("\\u%04x", b1)
            }
        } else if (b1 >= 240 && b1 <= 244 && i + 3 <= n) {
            b2 = octo_json_byte(substr(s, i + 1, 1))
            b3 = octo_json_byte(substr(s, i + 2, 1))
            b4 = octo_json_byte(substr(s, i + 3, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191 && b4 >= 128 && b4 <= 191 &&
                !(b1 == 240 && b2 < 144) && !(b1 == 244 && b2 > 143)) {
                out = out substr(s, i, 4)
                i += 3
            } else {
                out = out sprintf("\\u%04x", b1)
            }
        } else {
            out = out sprintf("\\u%04x", b1)
        }
    }
    return out "\""
}
'

# Single portable escape/control stripper shared across text, file, and metric
# normalization: strips complete OSC, CSI, UTF-8 C1 controls (including C1 CSI
# and C1 OSC), and remaining ASCII control bytes.
_OCTO_LOOP_REG_AWK_NORM_LIB='
function octo_norm_strip(raw) {
    gsub(/\033\][^\007\033]*(\007|\033\\)/, "", raw)
    gsub(/\302\235[^\007\033]*(\007|\033\\)/, "", raw)
    gsub(/\033\[[0-9:;<=>?]*[@-~]/, "", raw)
    gsub(/\302\233[0-9:;<=>?]+[@-~]/, "", raw)
    gsub(/\302[\200-\237]/, "", raw)
    gsub(/[\r\n\t]+/, " ", raw)
    gsub(/[\001-\037\177]/, "", raw)
    return raw
}
'

_octo_loop_reg_reset_defaults() {
    OCTO_LOOP_WINDOW_SIZE=10
    OCTO_LOOP_HARD_CAP=50
    OCTO_LOOP_WTF_THRESHOLD=20
    OCTO_LOOP_WEIGHT_REVERT=15
    OCTO_LOOP_WEIGHT_UNRELATED_FILE=20
    OCTO_LOOP_WEIGHT_WIDE_FIX=5
    OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD=3
    OCTO_LOOP_WEIGHT_OVER_FIX_CAP=1
    OCTO_LOOP_FIX_CAP_THRESHOLD=15
    OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY=10
}

# Parses a config file non-negative integer and bounds it to <= 10000.
# Returns non-zero if the input is not a valid unsigned integer.
_octo_loop_reg_parse_config_uint() {
    local raw="${1:-}"
    local LC_ALL=C
    local trimmed num

    if [[ ! "$raw" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    trimmed="${raw#"${raw%%[!0]*}"}"
    if [[ -z "$trimmed" ]]; then
        printf '0\n'
        return 0
    fi

    if [[ "${#trimmed}" -gt 5 ]]; then
        printf '%d\n' "$_OCTO_LOOP_MAX_CONFIG_VAL"
    else
        num="$((10#$trimmed))"
        if [[ "$num" -gt "$_OCTO_LOOP_MAX_CONFIG_VAL" ]]; then
            printf '%d\n' "$_OCTO_LOOP_MAX_CONFIG_VAL"
        else
            printf '%d\n' "$num"
        fi
    fi
}

# Validates/saturates a computed score (separate from config bounds).
# Preserves valid computed scores up to _OCTO_LOOP_MAX_SCORE (1000000000) and
# saturates larger valid integers instead of resetting them to 0.
_octo_loop_reg_parse_score() {
    local raw="${1:-0}"
    local LC_ALL=C
    local trimmed

    if [[ ! "$raw" =~ ^[0-9]+$ ]]; then
        printf '0\n'
        return 0
    fi

    trimmed="${raw#"${raw%%[!0]*}"}"
    if [[ -z "$trimmed" ]]; then
        printf '0\n'
    elif [[ "${#trimmed}" -ge 10 ]]; then
        printf '%d\n' "$_OCTO_LOOP_MAX_SCORE"
    else
        printf '%d\n' "$((10#$trimmed))"
    fi
}

# Parses runtime unsigned integers/booleans, saturating huge valid integers at
# _OCTO_LOOP_MAX_SCORE rather than overflowing or resetting to 0.
_octo_loop_reg_to_uint() {
    local raw="${1:-0}"
    local LC_ALL=C
    local trimmed

    case "$raw" in
        true|TRUE|yes|YES)
            printf '1\n'
            return 0
            ;;
        false|FALSE|no|NO|'')
            printf '0\n'
            return 0
            ;;
    esac

    if [[ ! "$raw" =~ ^[0-9]+$ ]]; then
        printf '0\n'
        return 0
    fi

    trimmed="${raw#"${raw%%[!0]*}"}"
    if [[ -z "$trimmed" ]]; then
        printf '0\n'
    elif [[ "${#trimmed}" -ge 10 ]]; then
        printf '%d\n' "$_OCTO_LOOP_MAX_SCORE"
    else
        printf '%d\n' "$((10#$trimmed))"
    fi
}

_octo_loop_reg_sat_mul() {
    local a="${1:-0}"
    local b="${2:-0}"
    local cap="$_OCTO_LOOP_MAX_SCORE"

    if [[ "$a" -le 0 || "$b" -le 0 ]]; then
        printf '0\n'
        return 0
    fi
    if [[ "$a" -ge "$cap" || "$b" -ge "$cap" ]] || (( a > cap / b )); then
        printf '%d\n' "$cap"
    else
        printf '%d\n' "$((a * b))"
    fi
}

_octo_loop_reg_sat_add() {
    local a="${1:-0}"
    local b="${2:-0}"
    local cap="$_OCTO_LOOP_MAX_SCORE"

    if [[ "$a" -ge "$cap" || "$b" -ge "$cap" ]] || (( a > cap - b )); then
        printf '%d\n' "$cap"
    else
        printf '%d\n' "$((a + b))"
    fi
}

_octo_loop_reg_validate_state_path() {
    local state_file="${1:-}"
    if [[ -z "$state_file" ]]; then
        printf 'ERROR: loop regulation requires a state_file path\n' >&2
        return 1
    fi
    if [[ -L "$state_file" ]]; then
        printf 'ERROR: refusing symlink state_file: %s\n' "$state_file" >&2
        return 1
    fi
    if [[ -e "$state_file" && ! -f "$state_file" ]]; then
        printf 'ERROR: state_file is not a regular file: %s\n' "$state_file" >&2
        return 1
    fi
    return 0
}

_octo_loop_reg_mktemp_for() {
    local state_file="$1"
    local parent_dir
    parent_dir="$(dirname "$state_file")"
    if [[ ! -d "$parent_dir" ]]; then
        mkdir -p "$parent_dir" || return 1
    fi
    mktemp "${parent_dir}/.octo-loop-reg.XXXXXX"
}

_octo_loop_reg_json_escape() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk "${_OCTO_LOOP_REG_AWK_JSON_LIB}"'BEGIN {
        octo_json_init()
        printf "%s", octo_json_str(ENVIRON["_OCTO_LR_RAW"])
    }'
}

# Usage: octo_loop_reg_load_config [config_file]
# Safely parses known numeric key=value pairs (bounded <= 10000; HARD_CAP <= 50)
# without sourcing or executing the file.
octo_loop_reg_load_config() {
    local cfg_file="${1:-${OCTOPUS_LOOP_CONFIG:-${HOME}/.claude-octopus/loop-config.conf}}"
    local LC_ALL=C
    local line key val num

    _octo_loop_reg_reset_defaults

    if [[ -z "$cfg_file" || ! -f "$cfg_file" || ! -r "$cfg_file" ]]; then
        return 0
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac

        key="${line%%=*}"
        val="${line#*=}"
        val="${val%%#*}"

        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"

        if ! num="$(_octo_loop_reg_parse_config_uint "$val")"; then
            continue
        fi

        case "$key" in
            WINDOW_SIZE)
                if [[ "$num" -ge 1 ]]; then OCTO_LOOP_WINDOW_SIZE="$num"; fi
                ;;
            HARD_CAP)
                if [[ "$num" -ge 1 ]]; then
                    if [[ "$num" -gt "$_OCTO_LOOP_MAX_HARD_CAP" ]]; then
                        OCTO_LOOP_HARD_CAP="$_OCTO_LOOP_MAX_HARD_CAP"
                    else
                        OCTO_LOOP_HARD_CAP="$num"
                    fi
                fi
                ;;
            WTF_THRESHOLD)
                OCTO_LOOP_WTF_THRESHOLD="$num"
                ;;
            WEIGHT_REVERT|REVERT_PENALTY)
                OCTO_LOOP_WEIGHT_REVERT="$num"
                ;;
            WEIGHT_UNRELATED_FILE|UNRELATED_FILES_PENALTY)
                OCTO_LOOP_WEIGHT_UNRELATED_FILE="$num"
                ;;
            WEIGHT_WIDE_FIX|LARGE_FIX_PENALTY)
                OCTO_LOOP_WEIGHT_WIDE_FIX="$num"
                ;;
            WIDE_FIX_FILE_THRESHOLD)
                OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD="$num"
                ;;
            WEIGHT_OVER_FIX_CAP|AFTER_FIX_15_PENALTY)
                OCTO_LOOP_WEIGHT_OVER_FIX_CAP="$num"
                ;;
            FIX_CAP_THRESHOLD)
                OCTO_LOOP_FIX_CAP_THRESHOLD="$num"
                ;;
            WEIGHT_ALL_LOW_SEVERITY|ALL_LOW_SEVERITY_PENALTY)
                OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY="$num"
                ;;
            *)
                ;;
        esac
    done < "$cfg_file"
}

_octo_loop_reg_normalize_text() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk "${_OCTO_LOOP_REG_AWK_NORM_LIB}"'BEGIN {
        raw = octo_norm_strip(ENVIRON["_OCTO_LR_RAW"])
        gsub(/ +/, " ", raw)
        sub(/^ /, "", raw)
        sub(/ $/, "", raw)
        printf "%s\n", raw
    }'
}

_octo_loop_reg_normalize_files() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk "${_OCTO_LOOP_REG_AWK_NORM_LIB}"'BEGIN {
        raw = octo_norm_strip(ENVIRON["_OCTO_LR_RAW"])
        n = split(raw, parts, ",")
        count = 0
        for (i = 1; i <= n; i++) {
            item = parts[i]
            gsub(/ +/, " ", item)
            sub(/^ /, "", item)
            sub(/ $/, "", item)
            if (item != "" && !(item in seen)) {
                seen[item] = 1
                count++
                items[count] = item
            }
        }
        # Deterministic insertion sort (POSIX awk portable)
        for (i = 2; i <= count; i++) {
            tmp = items[i]
            j = i - 1
            while (j >= 1 && items[j] > tmp) {
                items[j + 1] = items[j]
                j--
            }
            items[j + 1] = tmp
        }
        out = ""
        for (i = 1; i <= count; i++) {
            if (i > 1) out = out ","
            out = out items[i]
        }
        printf "%d\t%s\n", count, out
    }'
}

_octo_loop_reg_escape_pipe() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk 'BEGIN {
        raw = ENVIRON["_OCTO_LR_RAW"]
        gsub(/%/, "%25", raw)
        gsub(/\|/, "%7C", raw)
        printf "%s\n", raw
    }'
}

# Usage: octo_loop_reg_fingerprint <files_csv> <error_sig> <metric_val>
# Computes a deterministic normalized fingerprint from files_csv|error_sig|metric_val.
octo_loop_reg_fingerprint() {
    local files_csv="${1:-}"
    local error_sig="${2:-}"
    local metric_val="${3:-}"
    local files_info files_norm err_norm metric_norm
    local f_esc e_esc m_esc

    files_info="$(_octo_loop_reg_normalize_files "$files_csv")"
    files_norm="${files_info#*$'\t'}"
    err_norm="$(_octo_loop_reg_normalize_text "$error_sig")"
    metric_norm="$(_octo_loop_reg_normalize_text "$metric_val")"

    f_esc="$(_octo_loop_reg_escape_pipe "$files_norm")"
    e_esc="$(_octo_loop_reg_escape_pipe "$err_norm")"
    m_esc="$(_octo_loop_reg_escape_pipe "$metric_norm")"

    printf '%s|%s|%s\n' "$f_esc" "$e_esc" "$m_esc"
}

# Usage: octo_loop_reg_init <state_file>
# Initializes a clean loop self-regulation state file atomically.
octo_loop_reg_init() {
    local state_file="${1:-}"
    local tmp_file

    _octo_loop_reg_validate_state_path "$state_file" || return 1

    tmp_file="$(_octo_loop_reg_mktemp_for "$state_file")" || return 1
    if ! {
        printf '# octo-loop-regulation-state v1\n'
        printf 'META\tstrikes=0\tlast_iteration=0\trecord_count=0\tcum_reverts=0\tcum_unrelated_files=0\tcum_wide_fixes=0\tcum_fix_count=0\tlast_eval_seq=0\tlast_decision=none\tlast_reason=none\n'
    } > "$tmp_file"; then
        rm -f "$tmp_file"
        return 1
    fi
    if [[ -L "$state_file" ]]; then
        rm -f "$tmp_file"
        printf 'ERROR: refusing symlink state_file: %s\n' "$state_file" >&2
        return 1
    fi
    if ! mv -f "$tmp_file" "$state_file"; then
        rm -f "$tmp_file"
        return 1
    fi
}

# Usage: octo_loop_reg_detect_pattern <state_file>
# Prints "<pattern>\t<detail>" for the current sliding window.
# Detects ONLY when the latest entry participates in:
#   - repeated_single_state (latest state repeated >=2 consecutively or >=3 in window)
#   - oscillation_cycle_period_2 (A->B->A->B at tail of window)
#   - oscillation_cycle_period_3 (A->B->C->A->B->C at tail of window)
#   - none
octo_loop_reg_detect_pattern() {
    local state_file="${1:-}"

    if [[ -L "$state_file" ]]; then
        printf 'ERROR: refusing symlink state_file: %s\n' "$state_file" >&2
        return 1
    fi
    if [[ -z "$state_file" || ! -f "$state_file" ]]; then
        printf 'none\tno state recorded\n'
        return 0
    fi

    LC_ALL=C awk -F '\t' '
        $1 == "ENTRY" {
            n++
            iters[n] = $2
            fps[n] = $3
            counts[$3]++
        }
        END {
            if (n == 0) {
                printf "none\tno iterations recorded\n"
                exit 0
            }
            # 1. Consecutive repeated single state (>= 2 at tail)
            if (n >= 2 && fps[n] == fps[n - 1]) {
                run = 2
                k = n - 2
                while (k >= 1 && fps[k] == fps[n]) {
                    run++
                    k--
                }
                printf "repeated_single_state\tsame state repeated %d times consecutively (iter %s..%s)\n", run, iters[n - run + 1], iters[n]
                exit 0
            }
            # 2. Period-2 oscillation cycle (A->B->A->B) at tail of window
            if (n >= 4 && fps[n - 3] == fps[n - 1] && fps[n - 2] == fps[n] && fps[n - 1] != fps[n]) {
                printf "oscillation_cycle_period_2\t2-step oscillation cycle A->B->A->B detected (iter %s..%s)\n", iters[n - 3], iters[n]
                exit 0
            }
            # 3. Period-3 oscillation cycle (A->B->C->A->B->C) at tail of window
            if (n >= 6 && fps[n - 5] == fps[n - 2] && fps[n - 4] == fps[n - 1] && fps[n - 3] == fps[n] && !(fps[n - 2] == fps[n - 1] && fps[n - 1] == fps[n])) {
                printf "oscillation_cycle_period_3\t3-step oscillation cycle A->B->C->A->B->C detected (iter %s..%s)\n", iters[n - 5], iters[n]
                exit 0
            }
            # 4. Non-consecutive repeated single state involving the latest entry (>= 3 in window)
            if (counts[fps[n]] >= 3) {
                printf "repeated_single_state\tsame state appeared %d times in sliding window (latest iter %s)\n", counts[fps[n]], iters[n]
                exit 0
            }
            printf "none\tno repeating pattern detected\n"
        }
    ' "$state_file"
}

# Usage: octo_loop_reg_record <state_file> <iteration> <files_csv> <error_sig> <metric_val> [reverts] [unrelated_files] [fix_count] [all_low_sev]
# Records one iteration into the state file, accumulates per-iteration reverts,
# unrelated_files, wide-fix flag, and fix_count in META independently of the
# sliding window, trims entries to WINDOW_SIZE, and prints fingerprint/pattern.
octo_loop_reg_record() {
    local state_file="${1:-}"
    local iteration files_csv error_sig metric_val
    local reverts unrelated_files fix_count all_low_sev
    local files_info file_count files_norm err_norm metric_norm
    local wide_fix_flag f_esc e_esc m_esc fingerprint
    local tmp_file pattern_line pattern pattern_detail

    _octo_loop_reg_validate_state_path "$state_file" || return 1

    octo_loop_reg_load_config

    if [[ ! -f "$state_file" ]]; then
        octo_loop_reg_init "$state_file" || return 1
    fi

    iteration="$(_octo_loop_reg_to_uint "${2:-0}")"
    files_csv="${3:-}"
    error_sig="${4:-}"
    metric_val="${5:-}"
    reverts="$(_octo_loop_reg_to_uint "${6:-0}")"
    unrelated_files="$(_octo_loop_reg_to_uint "${7:-0}")"
    fix_count="$(_octo_loop_reg_to_uint "${8:-0}")"
    all_low_sev="$(_octo_loop_reg_to_uint "${9:-0}")"

    files_info="$(_octo_loop_reg_normalize_files "$files_csv")"
    file_count="${files_info%%$'\t'*}"
    files_norm="${files_info#*$'\t'}"
    err_norm="$(_octo_loop_reg_normalize_text "$error_sig")"
    metric_norm="$(_octo_loop_reg_normalize_text "$metric_val")"

    if [[ "$file_count" -gt "$OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD" ]]; then
        wide_fix_flag=1
    else
        wide_fix_flag=0
    fi

    f_esc="$(_octo_loop_reg_escape_pipe "$files_norm")"
    e_esc="$(_octo_loop_reg_escape_pipe "$err_norm")"
    m_esc="$(_octo_loop_reg_escape_pipe "$metric_norm")"
    fingerprint="${f_esc}|${e_esc}|${m_esc}"

    tmp_file="$(_octo_loop_reg_mktemp_for "$state_file")" || return 1
    if ! _OCTO_LR_FP="$fingerprint" \
        _OCTO_LR_FN="$files_norm" \
        _OCTO_LR_EN="$err_norm" \
        _OCTO_LR_MN="$metric_norm" \
        LC_ALL=C awk -F '\t' \
            -v win="$OCTO_LOOP_WINDOW_SIZE" \
            -v cap="$_OCTO_LOOP_MAX_SCORE" \
            -v iter="$iteration" \
            -v fcnt="$file_count" \
            -v rev="$reverts" \
            -v unrel="$unrelated_files" \
            -v wflag="$wide_fix_flag" \
            -v fixes="$fix_count" \
            -v low="$all_low_sev" '
            function clamp_cap(v) {
                if (v < 0) return 0
                if (v > cap) return cap
                return v
            }
            BEGIN {
                strikes = 0
                record_count = 0
                has_record_count = 0
                cum_reverts = 0
                cum_unrelated = 0
                cum_wide = 0
                cum_fixes = 0
                last_eval_seq = 0
                last_decision = "none"
                last_reason = "none"
            }
            $1 == "META" {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^strikes=[0-9]+$/) { v = $i; sub(/^strikes=/, "", v); strikes = v + 0 }
                    else if ($i ~ /^record_count=[0-9]+$/) { v = $i; sub(/^record_count=/, "", v); record_count = v + 0; has_record_count = 1 }
                    else if ($i ~ /^cum_reverts=[0-9]+$/) { v = $i; sub(/^cum_reverts=/, "", v); cum_reverts = v + 0 }
                    else if ($i ~ /^cum_unrelated_files=[0-9]+$/) { v = $i; sub(/^cum_unrelated_files=/, "", v); cum_unrelated = v + 0 }
                    else if ($i ~ /^cum_wide_fixes=[0-9]+$/) { v = $i; sub(/^cum_wide_fixes=/, "", v); cum_wide = v + 0 }
                    else if ($i ~ /^cum_fix_count=[0-9]+$/) { v = $i; sub(/^cum_fix_count=/, "", v); cum_fixes = v + 0 }
                    else if ($i ~ /^last_eval_seq=[0-9]+$/) { v = $i; sub(/^last_eval_seq=/, "", v); last_eval_seq = v + 0 }
                    else if ($i ~ /^last_decision=[a-z_]+$/) { v = $i; sub(/^last_decision=/, "", v); last_decision = v }
                    else if ($i ~ /^last_reason=[a-z0-9_]+$/) { v = $i; sub(/^last_reason=/, "", v); last_reason = v }
                }
            }
            $1 == "ENTRY" {
                n++
                lines[n] = $0
            }
            END {
                fp = ENVIRON["_OCTO_LR_FP"]
                fn = ENVIRON["_OCTO_LR_FN"]
                en = ENVIRON["_OCTO_LR_EN"]
                mn = ENVIRON["_OCTO_LR_MN"]

                if (!has_record_count) {
                    record_count = n
                }
                record_count = clamp_cap(record_count + 1)
                cum_reverts = clamp_cap(cum_reverts + rev)
                cum_unrelated = clamp_cap(cum_unrelated + unrel)
                cum_wide = clamp_cap(cum_wide + wflag)
                cum_fixes = clamp_cap(cum_fixes + fixes)

                n++
                lines[n] = "ENTRY\t" iter "\t" fp "\t" fcnt "\t" rev "\t" unrel "\t" fixes "\t" low "\t" fn "\t" en "\t" mn
                start = 1
                if (n > win) {
                    start = n - win + 1
                }
                printf "# octo-loop-regulation-state v1\n"
                printf "META\tstrikes=%d\tlast_iteration=%d\trecord_count=%d\tcum_reverts=%d\tcum_unrelated_files=%d\tcum_wide_fixes=%d\tcum_fix_count=%d\tlast_eval_seq=%d\tlast_decision=%s\tlast_reason=%s\n", \
                    strikes, iter, record_count, cum_reverts, cum_unrelated, cum_wide, cum_fixes, last_eval_seq, last_decision, last_reason
                for (i = start; i <= n; i++) {
                    printf "%s\n", lines[i]
                }
            }
        ' "$state_file" > "$tmp_file"; then
        rm -f "$tmp_file"
        return 1
    fi
    if [[ -L "$state_file" ]]; then
        rm -f "$tmp_file"
        printf 'ERROR: refusing symlink state_file: %s\n' "$state_file" >&2
        return 1
    fi
    if ! mv -f "$tmp_file" "$state_file"; then
        rm -f "$tmp_file"
        return 1
    fi

    pattern_line="$(octo_loop_reg_detect_pattern "$state_file")" || return 1
    pattern="${pattern_line%%$'\t'*}"
    pattern_detail="${pattern_line#*$'\t'}"

    printf 'iteration=%d pattern=%s detail=%s fingerprint=%s\n' \
        "$iteration" "$pattern" "$pattern_detail" "$fingerprint"
}

# Internal score calculator taking cumulative wide_fix_events count directly.
# Assumes octo_loop_reg_load_config has already populated OCTO_LOOP_* weights.
_octo_loop_reg_compute_score() {
    local reverts unrelated_files wide_fix_events fix_count all_low_sev
    local revert_pts=0 unrelated_pts=0 wide_fix_pts=0 over_cap_pts=0 all_low_pts=0
    local total_score=0
    local breakdown=""

    reverts="$(_octo_loop_reg_to_uint "${1:-0}")"
    unrelated_files="$(_octo_loop_reg_to_uint "${2:-0}")"
    wide_fix_events="$(_octo_loop_reg_to_uint "${3:-0}")"
    fix_count="$(_octo_loop_reg_to_uint "${4:-0}")"
    all_low_sev="$(_octo_loop_reg_to_uint "${5:-0}")"

    if [[ "$reverts" -gt 0 ]]; then
        revert_pts="$(_octo_loop_reg_sat_mul "$reverts" "$OCTO_LOOP_WEIGHT_REVERT")"
        if [[ "$revert_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }reverts:+${revert_pts}"
        fi
    fi

    if [[ "$unrelated_files" -gt 0 ]]; then
        unrelated_pts="$(_octo_loop_reg_sat_mul "$unrelated_files" "$OCTO_LOOP_WEIGHT_UNRELATED_FILE")"
        if [[ "$unrelated_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }unrelated_files:+${unrelated_pts}"
        fi
    fi

    if [[ "$wide_fix_events" -gt 0 ]]; then
        wide_fix_pts="$(_octo_loop_reg_sat_mul "$wide_fix_events" "$OCTO_LOOP_WEIGHT_WIDE_FIX")"
        if [[ "$wide_fix_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }wide_fix:+${wide_fix_pts}"
        fi
    fi

    if [[ "$fix_count" -gt "$OCTO_LOOP_FIX_CAP_THRESHOLD" ]]; then
        over_cap_pts="$(_octo_loop_reg_sat_mul "$((fix_count - OCTO_LOOP_FIX_CAP_THRESHOLD))" "$OCTO_LOOP_WEIGHT_OVER_FIX_CAP")"
        if [[ "$over_cap_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }over_fix_cap:+${over_cap_pts}"
        fi
    fi

    if [[ "$all_low_sev" -gt 0 ]]; then
        all_low_pts="$(_octo_loop_reg_parse_score "$OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY")"
        if [[ "$all_low_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }all_low_severity:+${all_low_pts}"
        fi
    fi

    total_score="$(_octo_loop_reg_sat_add "$total_score" "$revert_pts")"
    total_score="$(_octo_loop_reg_sat_add "$total_score" "$unrelated_pts")"
    total_score="$(_octo_loop_reg_sat_add "$total_score" "$wide_fix_pts")"
    total_score="$(_octo_loop_reg_sat_add "$total_score" "$over_cap_pts")"
    total_score="$(_octo_loop_reg_sat_add "$total_score" "$all_low_pts")"

    if [[ -z "$breakdown" ]]; then
        breakdown="none"
    fi

    printf 'score=%d%% (%s)\n' "$total_score" "$breakdown"
}

# Usage: octo_loop_reg_score <reverts> <unrelated_files> <wide_fix_files_count> <fix_count> <all_low_sev>
# Stateless single-step preview helper: converts a single wide_fix_files_count
# into at most one wide-fix penalty. Use octo_loop_reg_record + octo_loop_reg_evaluate
# for cumulative wide-fix and iteration history scoring.
octo_loop_reg_score() {
    local wide_fix_files_count wide_fix_events=0

    octo_loop_reg_load_config

    wide_fix_files_count="$(_octo_loop_reg_to_uint "${3:-0}")"
    if [[ "$wide_fix_files_count" -gt "$OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD" ]]; then
        wide_fix_events=1
    fi

    _octo_loop_reg_compute_score "${1:-0}" "${2:-0}" "$wide_fix_events" "${4:-0}" "${5:-0}"
}

_octo_loop_reg_update_meta() {
    local state_file="$1"
    local new_strikes="$2"
    local new_eval_seq="$3"
    local new_decision="$4"
    local new_reason="$5"
    local tmp_file

    _octo_loop_reg_validate_state_path "$state_file" || return 1
    tmp_file="$(_octo_loop_reg_mktemp_for "$state_file")" || return 1

    if ! _OCTO_LR_DEC="$new_decision" \
        _OCTO_LR_RSN="$new_reason" \
        LC_ALL=C awk -F '\t' \
            -v s="$new_strikes" \
            -v seq="$new_eval_seq" '
        $1 == "META" {
            li = 0; rc = 0; cr = 0; cu = 0; cw = 0; cf = 0
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^last_iteration=[0-9]+$/) { v = $i; sub(/^last_iteration=/, "", v); li = v + 0 }
                else if ($i ~ /^record_count=[0-9]+$/) { v = $i; sub(/^record_count=/, "", v); rc = v + 0 }
                else if ($i ~ /^cum_reverts=[0-9]+$/) { v = $i; sub(/^cum_reverts=/, "", v); cr = v + 0 }
                else if ($i ~ /^cum_unrelated_files=[0-9]+$/) { v = $i; sub(/^cum_unrelated_files=/, "", v); cu = v + 0 }
                else if ($i ~ /^cum_wide_fixes=[0-9]+$/) { v = $i; sub(/^cum_wide_fixes=/, "", v); cw = v + 0 }
                else if ($i ~ /^cum_fix_count=[0-9]+$/) { v = $i; sub(/^cum_fix_count=/, "", v); cf = v + 0 }
            }
            printf "META\tstrikes=%d\tlast_iteration=%d\trecord_count=%d\tcum_reverts=%d\tcum_unrelated_files=%d\tcum_wide_fixes=%d\tcum_fix_count=%d\tlast_eval_seq=%d\tlast_decision=%s\tlast_reason=%s\n", \
                s, li, rc, cr, cu, cw, cf, seq, ENVIRON["_OCTO_LR_DEC"], ENVIRON["_OCTO_LR_RSN"]
            updated = 1
            next
        }
        { print }
        END {
            if (!updated) {
                printf "META\tstrikes=%d\tlast_iteration=0\trecord_count=%d\tcum_reverts=0\tcum_unrelated_files=0\tcum_wide_fixes=0\tcum_fix_count=0\tlast_eval_seq=%d\tlast_decision=%s\tlast_reason=%s\n", \
                    s, seq, seq, ENVIRON["_OCTO_LR_DEC"], ENVIRON["_OCTO_LR_RSN"]
            }
        }
    ' "$state_file" > "$tmp_file"; then
        rm -f "$tmp_file"
        return 1
    fi
    if [[ -L "$state_file" ]]; then
        rm -f "$tmp_file"
        printf 'ERROR: refusing symlink state_file: %s\n' "$state_file" >&2
        return 1
    fi
    if ! mv -f "$tmp_file" "$state_file"; then
        rm -f "$tmp_file"
        return 1
    fi
}

# Usage: octo_loop_reg_evaluate <state_file> [--json]
# Idempotently evaluates current state against hard cap (max of record_count and
# iteration), sliding-window pattern detection, and cumulative WTF-likelihood
# threshold using the 2-strike decision engine with strike reset on recovery.
octo_loop_reg_evaluate() {
    local state_file=""
    local json_mode="false"
    local arg

    for arg in "$@"; do
        case "$arg" in
            --json) json_mode="true" ;;
            *)
                if [[ -z "$state_file" ]]; then
                    state_file="$arg"
                fi
                ;;
        esac
    done

    _octo_loop_reg_validate_state_path "$state_file" || return 1
    if [[ ! -f "$state_file" ]]; then
        printf 'ERROR: octo_loop_reg_evaluate requires an existing state_file\n' >&2
        return 1
    fi

    octo_loop_reg_load_config

    local meta_line strikes last_iteration record_count window_count
    local cum_reverts cum_unrelated cum_wide cum_fixes latest_all_low
    local last_eval_seq last_decision last_reason
    local effective_iteration
    local pattern_line pattern pattern_detail
    local score_line wtf_score score_breakdown
    local decision reason guidance
    local cached_valid="false" state_changed="false"
    local recent_window_text

    meta_line="$(LC_ALL=C awk -F '\t' '
        BEGIN {
            s = 0; li = 0; rc = 0; has_rc = 0
            cr = 0; cu = 0; cw = 0; cf = 0
            les = 0; ldec = "none"; lrsn = "none"
            e_iter = 0; e_low = 0; n = 0
        }
        $1 == "META" {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^strikes=[0-9]+$/) { v = $i; sub(/^strikes=/, "", v); s = v + 0 }
                else if ($i ~ /^last_iteration=[0-9]+$/) { v = $i; sub(/^last_iteration=/, "", v); li = v + 0 }
                else if ($i ~ /^record_count=[0-9]+$/) { v = $i; sub(/^record_count=/, "", v); rc = v + 0; has_rc = 1 }
                else if ($i ~ /^cum_reverts=[0-9]+$/) { v = $i; sub(/^cum_reverts=/, "", v); cr = v + 0 }
                else if ($i ~ /^cum_unrelated_files=[0-9]+$/) { v = $i; sub(/^cum_unrelated_files=/, "", v); cu = v + 0 }
                else if ($i ~ /^cum_wide_fixes=[0-9]+$/) { v = $i; sub(/^cum_wide_fixes=/, "", v); cw = v + 0 }
                else if ($i ~ /^cum_fix_count=[0-9]+$/) { v = $i; sub(/^cum_fix_count=/, "", v); cf = v + 0 }
                else if ($i ~ /^last_eval_seq=[0-9]+$/) { v = $i; sub(/^last_eval_seq=/, "", v); les = v + 0 }
                else if ($i ~ /^last_decision=[a-z_]+$/) { v = $i; sub(/^last_decision=/, "", v); ldec = v }
                else if ($i ~ /^last_reason=[a-z0-9_]+$/) { v = $i; sub(/^last_reason=/, "", v); lrsn = v }
            }
        }
        $1 == "ENTRY" {
            n++
            e_iter = $2 + 0
            e_low = $8 + 0
        }
        END {
            if (!has_rc) rc = n
            if (li == 0 && e_iter > 0) li = e_iter
            printf "%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s\n", \
                s, li, rc, n, cr, cu, cw, cf, e_low, les, ldec, lrsn
        }
    ' "$state_file")"

    IFS=$'\t' read -r strikes last_iteration record_count window_count \
        cum_reverts cum_unrelated cum_wide cum_fixes latest_all_low \
        last_eval_seq last_decision last_reason <<< "$meta_line"

    strikes="$(_octo_loop_reg_to_uint "$strikes")"
    if [[ "$strikes" -gt 2 ]]; then
        strikes=2
    fi
    last_iteration="$(_octo_loop_reg_to_uint "$last_iteration")"
    record_count="$(_octo_loop_reg_to_uint "$record_count")"
    window_count="$(_octo_loop_reg_to_uint "$window_count")"
    cum_reverts="$(_octo_loop_reg_to_uint "$cum_reverts")"
    cum_unrelated="$(_octo_loop_reg_to_uint "$cum_unrelated")"
    cum_wide="$(_octo_loop_reg_to_uint "$cum_wide")"
    cum_fixes="$(_octo_loop_reg_to_uint "$cum_fixes")"
    latest_all_low="$(_octo_loop_reg_to_uint "$latest_all_low")"
    last_eval_seq="$(_octo_loop_reg_to_uint "$last_eval_seq")"

    if [[ "$record_count" -gt "$last_iteration" ]]; then
        effective_iteration="$record_count"
    else
        effective_iteration="$last_iteration"
    fi

    pattern_line="$(octo_loop_reg_detect_pattern "$state_file")" || return 1
    pattern="${pattern_line%%$'\t'*}"
    pattern_detail="${pattern_line#*$'\t'}"

    score_line="$(_octo_loop_reg_compute_score "$cum_reverts" "$cum_unrelated" "$cum_wide" "$cum_fixes" "$latest_all_low")"
    wtf_score="${score_line#score=}"
    wtf_score="${wtf_score%%%*}"
    wtf_score="$(_octo_loop_reg_parse_score "$wtf_score")"

    score_breakdown="${score_line#*\(}"
    score_breakdown="${score_breakdown%\)}"

    case "$last_decision" in
        continue|diagnostic_retry|halt) cached_valid="true" ;;
    esac

    if [[ "$effective_iteration" -ge "$OCTO_LOOP_HARD_CAP" || ( "$last_decision" == "halt" && "$last_reason" == "hard_cap" ) ]]; then
        decision="halt"
        reason="hard_cap"
        if [[ "$last_eval_seq" -ne "$record_count" || "$last_decision" != "halt" || "$last_reason" != "hard_cap" ]]; then
            state_changed="true"
        fi
    elif [[ "$cached_valid" == "true" && "$last_eval_seq" -eq "$record_count" ]]; then
        decision="$last_decision"
        reason="$last_reason"
        if [[ -z "$reason" || "$reason" == "none" ]]; then
            reason="within_thresholds"
        fi
    elif [[ "$strikes" -ge 2 ]]; then
        strikes=2
        decision="halt"
        if [[ "$pattern" != "none" && "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
            reason="pattern_and_wtf_threshold"
        elif [[ "$pattern" != "none" ]]; then
            reason="$pattern"
        elif [[ "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
            reason="wtf_threshold"
        elif [[ -n "$last_reason" && "$last_reason" != "none" && "$last_reason" != "within_thresholds" ]]; then
            reason="$last_reason"
        else
            reason="max_strikes"
        fi
        state_changed="true"
    elif [[ "$pattern" != "none" || "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
        if [[ "$pattern" != "none" && "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
            reason="pattern_and_wtf_threshold"
        elif [[ "$pattern" != "none" ]]; then
            reason="$pattern"
        else
            reason="wtf_threshold"
        fi

        strikes=$((strikes + 1))
        if [[ "$strikes" -eq 1 ]]; then
            decision="diagnostic_retry"
        else
            strikes=2
            decision="halt"
        fi
        state_changed="true"
    else
        strikes=0
        decision="continue"
        reason="within_thresholds"
        state_changed="true"
    fi

    if [[ "$state_changed" == "true" ]]; then
        _octo_loop_reg_update_meta "$state_file" "$strikes" "$record_count" "$decision" "$reason" || return 1
    fi

    case "$decision" in
        halt)
            if [[ "$reason" == "hard_cap" ]]; then
                guidance="Hard iteration cap (${OCTO_LOOP_HARD_CAP}) reached at iteration ${effective_iteration}. Halt immediately and report progress to the user."
            else
                guidance="Strike ${strikes}/2 (${reason}): repeated regulation trigger detected (${pattern_detail}; ${score_line}). Halting loop with diagnostic report."
            fi
            ;;
        diagnostic_retry)
            guidance="Strike ${strikes}/2 (${reason}): pause normal loop progression, inspect ${pattern} (${pattern_detail}) and ${score_line}, and apply a materially different strategy before retrying."
            ;;
        *)
            guidance="No stuck pattern detected and WTF score (${wtf_score}%) is within threshold (${OCTO_LOOP_WTF_THRESHOLD}%)."
            ;;
    esac

    if [[ "$json_mode" == "true" ]]; then
        _OCTO_LR_DEC="$decision" \
        _OCTO_LR_RSN="$reason" \
        _OCTO_LR_SL="$score_line" \
        _OCTO_LR_SB="$score_breakdown" \
        _OCTO_LR_PAT="$pattern" \
        _OCTO_LR_PD="$pattern_detail" \
        _OCTO_LR_GD="$guidance" \
        LC_ALL=C awk -F '\t' \
            -v iter="$effective_iteration" \
            -v rc="$record_count" \
            -v hcap="$OCTO_LOOP_HARD_CAP" \
            -v st="$strikes" \
            -v ws="$wtf_score" \
            -v wt="$OCTO_LOOP_WTF_THRESHOLD" \
            -v wc="$window_count" \
            -v wsz="$OCTO_LOOP_WINDOW_SIZE" \
            "${_OCTO_LOOP_REG_AWK_JSON_LIB}"'
            BEGIN {
                octo_json_init()
                arr = ""
            }
            $1 == "ENTRY" {
                item = octo_json_str($2 ":" $3)
                if (arr != "") arr = arr ","
                arr = arr item
            }
            END {
                printf "{\"decision\":%s,\"reason\":%s,\"iteration\":%d,\"record_count\":%d,\"hard_cap\":%d,\"strikes\":%d,\"wtf_score\":%d,\"wtf_threshold\":%d,\"score_line\":%s,\"score_breakdown\":%s,\"pattern\":%s,\"pattern_detail\":%s,\"window_count\":%d,\"window_size\":%d,\"guidance\":%s,\"recent_window\":[%s]}\n", \
                    octo_json_str(ENVIRON["_OCTO_LR_DEC"]), \
                    octo_json_str(ENVIRON["_OCTO_LR_RSN"]), \
                    iter, rc, hcap, st, ws, wt, \
                    octo_json_str(ENVIRON["_OCTO_LR_SL"]), \
                    octo_json_str(ENVIRON["_OCTO_LR_SB"]), \
                    octo_json_str(ENVIRON["_OCTO_LR_PAT"]), \
                    octo_json_str(ENVIRON["_OCTO_LR_PD"]), \
                    wc, wsz, \
                    octo_json_str(ENVIRON["_OCTO_LR_GD"]), \
                    arr
            }
        ' "$state_file"
    else
        recent_window_text="$(LC_ALL=C awk -F '\t' '
            $1 == "ENTRY" {
                if (out != "") out = out "; "
                out = out $2 ":" $3
            }
            END {
                if (out == "") out = "empty"
                printf "%s\n", out
            }
        ' "$state_file")"

        printf 'decision=%s\n' "$decision"
        printf 'reason=%s\n' "$reason"
        printf 'iteration=%d/%d\n' "$effective_iteration" "$OCTO_LOOP_HARD_CAP"
        printf 'strikes=%d/2\n' "$strikes"
        printf 'wtf_score=%d%% (threshold=%d%%)\n' "$wtf_score" "$OCTO_LOOP_WTF_THRESHOLD"
        printf 'score_line=%s\n' "$score_line"
        printf 'pattern=%s\n' "$pattern"
        printf 'pattern_detail=%s\n' "$pattern_detail"
        printf 'window=%d/%d\n' "$window_count" "$OCTO_LOOP_WINDOW_SIZE"
        printf 'recent_window=%s\n' "$recent_window_text"
        printf 'guidance=%s\n' "$guidance"
    fi
}
