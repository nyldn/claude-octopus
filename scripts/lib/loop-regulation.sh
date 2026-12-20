#!/usr/bin/env bash
# Loop self-regulation helpers for Claude Octopus.
# Provides sliding-window pattern/cycle detection, configurable WTF-likelihood
# scoring, 2-strike diagnostic-retry-to-halt evaluation, and hard iteration cap.
# Pure Bash 3.2 + awk (no declare -A, no mapfile/readarray, no Python/jq).
# Source-safe: defines functions and default variables only.

if [[ "${_OCTO_LOOP_REGULATION_LOADED:-}" == "true" ]]; then
    return 0
fi
_OCTO_LOOP_REGULATION_LOADED="true"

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

_octo_loop_reg_to_uint() {
    local raw="${1:-0}"
    local LC_ALL=C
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
    if [[ "$raw" =~ ^[0-9]+$ ]] && [[ "${#raw}" -le 9 ]]; then
        printf '%d\n' "$((10#$raw))"
    else
        printf '0\n'
    fi
}

_octo_loop_reg_json_escape() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk 'BEGIN {
        s = ENVIRON["_OCTO_LR_RAW"]
        gsub(/\\/, "\\\\", s)
        gsub(/"/, "\\\"", s)
        gsub(/\r/, "\\r", s)
        gsub(/\n/, "\\n", s)
        gsub(/\t/, "\\t", s)
        printf "\"%s\"", s
    }'
}

# Usage: octo_loop_reg_load_config [config_file]
# Safely parses known numeric key=value pairs without sourcing or executing the file.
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

        if [[ ! "$val" =~ ^[0-9]+$ ]] || [[ "${#val}" -gt 9 ]]; then
            continue
        fi
        num="$((10#$val))"

        case "$key" in
            WINDOW_SIZE)
                if [[ "$num" -ge 1 ]]; then OCTO_LOOP_WINDOW_SIZE="$num"; fi
                ;;
            HARD_CAP)
                if [[ "$num" -ge 1 ]]; then OCTO_LOOP_HARD_CAP="$num"; fi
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
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk 'BEGIN {
        raw = ENVIRON["_OCTO_LR_RAW"]
        gsub(/[\r\n\t]+/, " ", raw)
        gsub(/[[:space:]]+/, " ", raw)
        sub(/^ /, "", raw)
        sub(/ $/, "", raw)
        printf "%s\n", raw
    }'
}

_octo_loop_reg_normalize_files() {
    _OCTO_LR_RAW="${1:-}" LC_ALL=C awk 'BEGIN {
        raw = ENVIRON["_OCTO_LR_RAW"]
        gsub(/[\r\n\t]+/, " ", raw)
        n = split(raw, parts, ",")
        count = 0
        for (i = 1; i <= n; i++) {
            item = parts[i]
            gsub(/[[:space:]]+/, " ", item)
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
# Initializes a clean loop self-regulation state file.
octo_loop_reg_init() {
    local state_file="${1:-}"
    local parent_dir tmp_file

    if [[ -z "$state_file" ]]; then
        printf 'ERROR: octo_loop_reg_init requires a state_file path\n' >&2
        return 1
    fi

    parent_dir="$(dirname "$state_file")"
    if [[ ! -d "$parent_dir" ]]; then
        mkdir -p "$parent_dir" || return 1
    fi

    tmp_file="${state_file}.tmp.$$"
    {
        printf '# octo-loop-regulation-state v1\n'
        printf 'META\tstrikes=0\tlast_iteration=0\n'
    } > "$tmp_file" || {
        rm -f "$tmp_file"
        return 1
    }
    mv -f "$tmp_file" "$state_file"
}

# Usage: octo_loop_reg_detect_pattern <state_file>
# Prints "<pattern>\t<detail>" for the current sliding window.
# Detects:
#   - repeated_single_state (same fingerprint >=2 consecutively or >=3 in window)
#   - oscillation_cycle_period_2 (A->B->A->B at tail of window)
#   - oscillation_cycle_period_3 (A->B->C->A->B->C at tail of window)
#   - none
octo_loop_reg_detect_pattern() {
    local state_file="${1:-}"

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
            # 4. Non-consecutive repeated single state (>= 3 occurrences in sliding window)
            if (counts[fps[n]] >= 3) {
                printf "repeated_single_state\tsame state appeared %d times in sliding window (latest iter %s)\n", counts[fps[n]], iters[n]
                exit 0
            }
            for (i = n; i >= 1; i--) {
                if (counts[fps[i]] >= 3) {
                    printf "repeated_single_state\trepeated state appeared %d times in sliding window\n", counts[fps[i]]
                    exit 0
                }
            }
            printf "none\tno repeating pattern detected\n"
        }
    ' "$state_file"
}

# Usage: octo_loop_reg_record <state_file> <iteration> <files_csv> <error_sig> <metric_val> [reverts] [unrelated_files] [fix_count] [all_low_sev]
# Records one iteration into the state file, maintains sliding window of WINDOW_SIZE,
# and prints normalized fingerprint and detected pattern.
octo_loop_reg_record() {
    local state_file="${1:-}"
    local iteration files_csv error_sig metric_val
    local reverts unrelated_files fix_count all_low_sev
    local files_info file_count files_norm err_norm metric_norm
    local f_esc e_esc m_esc fingerprint
    local strikes=0 tmp_file pattern_line pattern pattern_detail

    if [[ -z "$state_file" ]]; then
        printf 'ERROR: octo_loop_reg_record requires a state_file path\n' >&2
        return 1
    fi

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

    f_esc="$(_octo_loop_reg_escape_pipe "$files_norm")"
    e_esc="$(_octo_loop_reg_escape_pipe "$err_norm")"
    m_esc="$(_octo_loop_reg_escape_pipe "$metric_norm")"
    fingerprint="${f_esc}|${e_esc}|${m_esc}"

    strikes="$(LC_ALL=C awk -F '\t' '
        $1 == "META" {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^strikes=[0-9]+$/) {
                    sub(/^strikes=/, "", $i)
                    print $i
                    found = 1
                    exit 0
                }
            }
        }
        END { if (!found) print 0 }
    ' "$state_file")"
    strikes="$(_octo_loop_reg_to_uint "$strikes")"

    tmp_file="${state_file}.tmp.$$"
    _OCTO_LR_FP="$fingerprint" \
    _OCTO_LR_FN="$files_norm" \
    _OCTO_LR_EN="$err_norm" \
    _OCTO_LR_MN="$metric_norm" \
    LC_ALL=C awk -F '\t' -v win="$OCTO_LOOP_WINDOW_SIZE" \
        -v strikes="$strikes" \
        -v iter="$iteration" \
        -v fcnt="$file_count" \
        -v rev="$reverts" \
        -v unrel="$unrelated_files" \
        -v fixes="$fix_count" \
        -v low="$all_low_sev" '
        $1 == "ENTRY" {
            n++
            lines[n] = $0
        }
        END {
            fp = ENVIRON["_OCTO_LR_FP"]
            fn = ENVIRON["_OCTO_LR_FN"]
            en = ENVIRON["_OCTO_LR_EN"]
            mn = ENVIRON["_OCTO_LR_MN"]
            n++
            lines[n] = "ENTRY\t" iter "\t" fp "\t" fcnt "\t" rev "\t" unrel "\t" fixes "\t" low "\t" fn "\t" en "\t" mn
            start = 1
            if (n > win) {
                start = n - win + 1
            }
            printf "# octo-loop-regulation-state v1\n"
            printf "META\tstrikes=%d\tlast_iteration=%d\n", strikes, iter
            for (i = start; i <= n; i++) {
                printf "%s\n", lines[i]
            }
        }
    ' "$state_file" > "$tmp_file" || {
        rm -f "$tmp_file"
        return 1
    }
    mv -f "$tmp_file" "$state_file" || return 1

    pattern_line="$(octo_loop_reg_detect_pattern "$state_file")"
    pattern="${pattern_line%%$'\t'*}"
    pattern_detail="${pattern_line#*$'\t'}"

    printf 'iteration=%d pattern=%s detail=%s fingerprint=%s\n' \
        "$iteration" "$pattern" "$pattern_detail" "$fingerprint"
}

# Usage: octo_loop_reg_score <reverts> <unrelated_files> <wide_fix_files_count> <fix_count> <all_low_sev>
# Computes integer WTF-likelihood percentage and human-readable breakdown using configured weights.
octo_loop_reg_score() {
    local reverts unrelated_files wide_fix_files_count fix_count all_low_sev
    local revert_pts=0 unrelated_pts=0 wide_fix_pts=0 over_cap_pts=0 all_low_pts=0
    local total_score=0
    local breakdown=""

    octo_loop_reg_load_config

    reverts="$(_octo_loop_reg_to_uint "${1:-0}")"
    unrelated_files="$(_octo_loop_reg_to_uint "${2:-0}")"
    wide_fix_files_count="$(_octo_loop_reg_to_uint "${3:-0}")"
    fix_count="$(_octo_loop_reg_to_uint "${4:-0}")"
    all_low_sev="$(_octo_loop_reg_to_uint "${5:-0}")"

    if [[ "$reverts" -gt 0 ]]; then
        revert_pts=$((reverts * OCTO_LOOP_WEIGHT_REVERT))
        if [[ "$revert_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }reverts:+${revert_pts}"
        fi
    fi

    if [[ "$unrelated_files" -gt 0 ]]; then
        unrelated_pts=$((unrelated_files * OCTO_LOOP_WEIGHT_UNRELATED_FILE))
        if [[ "$unrelated_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }unrelated_files:+${unrelated_pts}"
        fi
    fi

    if [[ "$wide_fix_files_count" -gt "$OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD" ]]; then
        wide_fix_pts="$OCTO_LOOP_WEIGHT_WIDE_FIX"
        if [[ "$wide_fix_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }wide_fix:+${wide_fix_pts}"
        fi
    fi

    if [[ "$fix_count" -gt "$OCTO_LOOP_FIX_CAP_THRESHOLD" ]]; then
        over_cap_pts=$(((fix_count - OCTO_LOOP_FIX_CAP_THRESHOLD) * OCTO_LOOP_WEIGHT_OVER_FIX_CAP))
        if [[ "$over_cap_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }over_fix_cap:+${over_cap_pts}"
        fi
    fi

    if [[ "$all_low_sev" -gt 0 ]]; then
        all_low_pts="$OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY"
        if [[ "$all_low_pts" -gt 0 ]]; then
            breakdown="${breakdown:+${breakdown}, }all_low_severity:+${all_low_pts}"
        fi
    fi

    total_score=$((revert_pts + unrelated_pts + wide_fix_pts + over_cap_pts + all_low_pts))

    if [[ -z "$breakdown" ]]; then
        breakdown="none"
    fi

    printf 'score=%d%% (%s)\n' "$total_score" "$breakdown"
}

_octo_loop_reg_update_strikes() {
    local state_file="$1"
    local new_strikes="$2"
    local last_iter="$3"
    local tmp_file="${state_file}.tmp.$$"

    LC_ALL=C awk -F '\t' -v s="$new_strikes" -v iter="$last_iter" '
        $1 == "META" {
            printf "META\tstrikes=%d\tlast_iteration=%d\n", s, iter
            updated = 1
            next
        }
        { print }
        END {
            if (!updated) {
                printf "META\tstrikes=%d\tlast_iteration=%d\n", s, iter
            }
        }
    ' "$state_file" > "$tmp_file" || {
        rm -f "$tmp_file"
        return 1
    }
    mv -f "$tmp_file" "$state_file"
}

# Usage: octo_loop_reg_evaluate <state_file> [--json]
# Evaluates current state against hard cap, sliding-window pattern detection,
# and WTF-likelihood threshold using the 2-strike decision engine.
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

    if [[ -z "$state_file" || ! -f "$state_file" ]]; then
        printf 'ERROR: octo_loop_reg_evaluate requires an existing state_file\n' >&2
        return 1
    fi

    octo_loop_reg_load_config

    local meta_line strikes iteration window_count
    local latest_file_count latest_reverts latest_unrelated latest_fix_count latest_all_low
    local pattern_line pattern pattern_detail
    local score_line wtf_score score_breakdown
    local decision reason guidance
    local recent_window_text recent_window_json

    meta_line="$(LC_ALL=C awk -F '\t' '
        $1 == "META" {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^strikes=[0-9]+$/) { s = $i; sub(/^strikes=/, "", s) }
                if ($i ~ /^last_iteration=[0-9]+$/) { li = $i; sub(/^last_iteration=/, "", li) }
            }
        }
        $1 == "ENTRY" {
            n++
            e_iter = $2
            e_fcnt = $4
            e_rev = $5
            e_unrel = $6
            e_fixes = $7
            e_low = $8
        }
        END {
            if (s == "") s = 0
            if (li == "") li = (e_iter != "" ? e_iter : 0)
            if (e_fcnt == "") e_fcnt = 0
            if (e_rev == "") e_rev = 0
            if (e_unrel == "") e_unrel = 0
            if (e_fixes == "") e_fixes = 0
            if (e_low == "") e_low = 0
            printf "%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", s, li, n + 0, e_fcnt, e_rev, e_unrel, e_fixes, e_low
        }
    ' "$state_file")"

    IFS=$'\t' read -r strikes iteration window_count latest_file_count latest_reverts latest_unrelated latest_fix_count latest_all_low <<< "$meta_line"
    strikes="$(_octo_loop_reg_to_uint "$strikes")"
    iteration="$(_octo_loop_reg_to_uint "$iteration")"
    window_count="$(_octo_loop_reg_to_uint "$window_count")"

    pattern_line="$(octo_loop_reg_detect_pattern "$state_file")"
    pattern="${pattern_line%%$'\t'*}"
    pattern_detail="${pattern_line#*$'\t'}"

    score_line="$(octo_loop_reg_score "$latest_reverts" "$latest_unrelated" "$latest_file_count" "$latest_fix_count" "$latest_all_low")"
    wtf_score="${score_line#score=}"
    wtf_score="${wtf_score%%%*}"
    wtf_score="$(_octo_loop_reg_to_uint "$wtf_score")"

    score_breakdown="${score_line#*\(}"
    score_breakdown="${score_breakdown%\)}"

    if [[ "$iteration" -ge "$OCTO_LOOP_HARD_CAP" ]]; then
        decision="halt"
        reason="hard_cap"
        guidance="Hard iteration cap (${OCTO_LOOP_HARD_CAP}) reached at iteration ${iteration}. Halt immediately and report progress to the user."
    elif [[ "$pattern" != "none" || "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
        if [[ "$pattern" != "none" && "$wtf_score" -gt "$OCTO_LOOP_WTF_THRESHOLD" ]]; then
            reason="pattern_and_wtf_threshold"
        elif [[ "$pattern" != "none" ]]; then
            reason="$pattern"
        else
            reason="wtf_threshold"
        fi

        strikes=$((strikes + 1))
        _octo_loop_reg_update_strikes "$state_file" "$strikes" "$iteration" || return 1

        if [[ "$strikes" -eq 1 ]]; then
            decision="diagnostic_retry"
            guidance="Strike 1/2 (${reason}): pause normal loop progression, inspect ${pattern} (${pattern_detail}) and ${score_line}, and apply a materially different strategy before retrying."
        else
            decision="halt"
            guidance="Strike ${strikes}/2 (${reason}): repeated regulation trigger detected (${pattern_detail}; ${score_line}). Halting loop with diagnostic report."
        fi
    else
        decision="continue"
        reason="within_thresholds"
        guidance="No stuck pattern detected and WTF score (${wtf_score}%) is within threshold (${OCTO_LOOP_WTF_THRESHOLD}%)."
    fi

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

    if [[ "$json_mode" == "true" ]]; then
        recent_window_json="$(LC_ALL=C awk -F '\t' '
            function jesc(s) {
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                gsub(/\r/, "\\r", s)
                gsub(/\n/, "\\n", s)
                gsub(/\t/, "\\t", s)
                return "\"" s "\""
            }
            $1 == "ENTRY" {
                item = jesc($2 ":" $3)
                if (arr != "") arr = arr ","
                arr = arr item
            }
            END {
                printf "[%s]\n", arr
            }
        ' "$state_file")"

        printf '{"decision":%s,"reason":%s,"iteration":%d,"hard_cap":%d,"strikes":%d,"wtf_score":%d,"wtf_threshold":%d,"score_line":%s,"score_breakdown":%s,"pattern":%s,"pattern_detail":%s,"window_count":%d,"window_size":%d,"guidance":%s,"recent_window":%s}\n' \
            "$(_octo_loop_reg_json_escape "$decision")" \
            "$(_octo_loop_reg_json_escape "$reason")" \
            "$iteration" \
            "$OCTO_LOOP_HARD_CAP" \
            "$strikes" \
            "$wtf_score" \
            "$OCTO_LOOP_WTF_THRESHOLD" \
            "$(_octo_loop_reg_json_escape "$score_line")" \
            "$(_octo_loop_reg_json_escape "$score_breakdown")" \
            "$(_octo_loop_reg_json_escape "$pattern")" \
            "$(_octo_loop_reg_json_escape "$pattern_detail")" \
            "$window_count" \
            "$OCTO_LOOP_WINDOW_SIZE" \
            "$(_octo_loop_reg_json_escape "$guidance")" \
            "$recent_window_json"
    else
        printf 'decision=%s\n' "$decision"
        printf 'reason=%s\n' "$reason"
        printf 'iteration=%d/%d\n' "$iteration" "$OCTO_LOOP_HARD_CAP"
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
