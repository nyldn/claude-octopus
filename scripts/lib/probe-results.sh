#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/result-file.sh"


# An empty directory is a normal recovery case, not a failed pipeline. Bash
# handles spaces/newlines in filenames and requires no ls/head subprocesses.
octopus_latest_probe_file() {
    local directory="$1" pattern="$2" candidate newest=""
    for candidate in "$directory"/$pattern; do
        [[ -f "$candidate" ]] || continue
        if [[ -z "$newest" || "$candidate" -nt "$newest" ]]; then
            newest="$candidate"
        fi
    done
    [[ -z "$newest" ]] || printf '%s\n' "$newest"
    return 0
}
# Probe result helpers shared by workflow analysis and synthesis.

if ! type run_contract_output_file_eligible >/dev/null 2>&1; then
    _octo_probe_contract_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/run-contract.sh"
    [[ -f "$_octo_probe_contract_lib" ]] && source "$_octo_probe_contract_lib"
fi

probe_result_output_chars() {
    local file="$1"
    [[ -f "$file" ]] || { echo 0; return 0; }

    local output frame_rc=0
    output=$(octo_result_framed_sections "$file" output) || frame_rc=$?
    if [[ "$frame_rc" -eq 0 ]]; then
        LC_ALL=C printf '%s' "$output" | wc -c | tr -d '[:space:]'
        return 0
    fi
    [[ "$frame_rc" -eq 2 ]] || { echo 0; return 0; }

    awk '
        BEGIN { in_output = 0; chars = 0 }
        /^## Output[[:space:]]*$/ { in_output = 1; next }
        /^## Status:/ { in_output = 0; next }
        in_output {
            if ($0 ~ /^```[[:space:]]*$/) next
            if ($0 ~ /^[[:space:]]*$/) next
            chars += length($0)
        }
        END { print chars + 0 }
    ' "$file" 2>/dev/null || echo 0
}

probe_result_file_status() {
    local file="$1"
    [[ -f "$file" ]] || { echo "failed:missing-file"; return 0; }

    if type run_contract_output_file_eligible >/dev/null 2>&1; then
        local contract_rc=0
        run_contract_output_file_eligible "$file" >/dev/null 2>&1 || contract_rc=$?
        if [[ "$contract_rc" -eq 2 && -n "${OCTO_RESEARCH_LEGACY_FALLBACK_ID:-}" &&
              "$OCTO_RESEARCH_LEGACY_FALLBACK_ID" != "$(octo_run_contract_id)" ]]; then
            contract_rc=0
            OCTOPUS_RUN_ID="$OCTO_RESEARCH_LEGACY_FALLBACK_ID" \
                run_contract_output_file_eligible "$file" >/dev/null 2>&1 || contract_rc=$?
        fi
        if [[ "$contract_rc" -eq 1 ]]; then
            echo "failed:contract-ineligible"
            return 0
        elif [[ "$contract_rc" -eq 3 ]]; then
            echo "failed:contract-evaluation-error"
            return 0
        fi
    fi

    local output_chars status_line frame_rc=0
    status_line=$(octo_result_launcher_status "$file" 2>/dev/null || true)
    if [[ -z "$status_line" ]]; then
        octo_result_framed_sections "$file" status >/dev/null 2>&1 || frame_rc=$?
        if [[ "$frame_rc" -ne 2 ]]; then
            echo "failed:incomplete-framed-result"
            return 0
        fi
    fi
    output_chars="$(probe_result_output_chars "$file")"
    output_chars="${output_chars:-0}"
    [[ "$output_chars" =~ ^[0-9]+$ ]] || output_chars=0

    if [[ "$status_line" == "## Status: SUCCESS"* ]]; then
        if [[ "$output_chars" -gt 0 ]]; then
            echo "success:"
        else
            echo "failed:empty-output"
        fi
    elif [[ "$status_line" == "## Status: STALLED" || "$status_line" == "## Status: STALLED "* ]]; then
        echo "failed:stalled"
    elif [[ "$status_line" == "## Status: TIMEOUT (RESEARCH PROBE)" ]]; then
        echo "timeout:research-probe"
    elif [[ "$status_line" == "## Status: TIMEOUT"* ]]; then
        if [[ "$output_chars" -gt 0 ]]; then
            echo "timeout:partial-output"
        else
            echo "failed:timeout-empty"
        fi
    elif [[ "$status_line" == "## Status: FAILED"* ]]; then
        # A recorded provider rejection is terminal even with partial output.
        # Read the launcher status, never a signature in the prompt or answer.
        if [[ "$status_line" == "## Status: FAILED (Prompt rejected by provider (oversize))" ]]; then
            echo "failed:provider-rejected"
        elif [[ "$status_line" == "## Status: FAILED (RESEARCH PROBE:"* ]]; then
            echo "failed:research-probe"
        elif [[ "$output_chars" -gt 0 ]]; then
            echo "degraded:failed-with-output"
        else
            echo "failed:provider-failed"
        fi
    elif [[ "$output_chars" -gt 0 ]]; then
        echo "degraded:missing-status"
    else
        echo "failed:empty-output"
    fi
}

probe_result_file_is_usable() {
    local classification
    classification="$(probe_result_file_status "$1")"

    case "$classification" in
        success:*|degraded:*|timeout:partial-output) return 0 ;;
        *) return 1 ;;
    esac
}
