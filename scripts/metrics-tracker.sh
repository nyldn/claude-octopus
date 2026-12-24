#!/usr/bin/env bash
# Metrics Tracker for Claude Octopus v8.3.0
# Tracks resource usage (tokens, duration, costs) for multi-AI operations
# Supports native Task tool metrics from Claude Code v2.1.30+ (token_count, tool_uses, duration_ms)

# Load shared tariffs before defining the metrics-session handlers. Loading
# cost.sh later would replace record_agent_complete with its usage-ledger writer.
if ! declare -f get_model_pricing >/dev/null 2>&1; then
    _octo_metrics_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    source "${_octo_metrics_script_dir}/lib/models.sh"
    WORKSPACE_DIR="${WORKSPACE_DIR:-${METRICS_BASE:-${HOME}/.claude-octopus}}" \
        source "${_octo_metrics_script_dir}/lib/cost.sh"
fi

# Get metrics base directory (evaluate dynamically to support testing)
get_metrics_base() {
    echo "${METRICS_BASE:-${WORKSPACE_DIR:-${HOME}/.claude-octopus}}"
}

# Initialize metrics tracking for session
init_metrics_tracking() {
    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"
    local metrics_dir="${base}/metrics-history"

    mkdir -p "$metrics_dir"

    cat > "$metrics_file" << 'EOF'
{
  "session_id": "",
  "started_at": "",
  "phases": [],
  "totals": {
    "duration_seconds": 0,
    "estimated_tokens": 0,
    "native_tokens": 0,
    "tool_uses": 0,
    "estimated_cost_usd": 0,
    "agent_calls": 0,
    "native_metrics_available": false
  }
}
EOF

    # Set session ID and host session ID (separate namespaces)
    local session_id="${SESSION_ID:-$(date +%Y%m%d-%H%M%S)}"
    local host_session_id="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}"
    local started_at
    started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    jq --arg sid "$session_id" --arg hsid "$host_session_id" --arg started "$started_at" \
        '.session_id = $sid | .started_at = $started | if ($hsid | length) > 0 then .host_session_id = $hsid else . end' \
        "$metrics_file" > "${metrics_file}.tmp" && mv "${metrics_file}.tmp" "$metrics_file"
}

# Record agent call start
record_agent_start() {
    local agent_type="$1"
    local model="$2"
    local prompt="$3"
    local phase="${4:-unknown}"

    local agent_id
    agent_id="${agent_type}-$(date +%s)-$$"
    local start_time
    start_time=$(date +%s)

    # Estimate input tokens (rough: 4 chars per token)
    local prompt_length=${#prompt}
    local estimated_input_tokens=$((prompt_length / 4))

    # Store start time for duration tracking
    local base
    base=$(get_metrics_base)
    printf '%s|%s\n' "$start_time" "$estimated_input_tokens" > "${base}/.agent-start-${agent_id}"

    echo "$agent_id"
}

# Record agent call completion
# Args: agent_id agent_type model output [phase] [native_token_count]
#       [native_tool_uses] [native_duration_ms] [native_input_tokens]
#       [native_output_tokens]
record_agent_complete() {
    local agent_id="$1"
    local agent_type="$2"
    local model="$3"
    local output="$4"
    local phase="${5:-unknown}"
    local native_token_count="${6:-}"
    local native_tool_uses="${7:-}"
    local native_duration_ms="${8:-}"
    local native_input_tokens="${9:-}"
    local native_output_tokens="${10:-}"

    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"
    local start_file="${base}/.agent-start-${agent_id}"

    if [[ ! -f "$start_file" ]]; then
        # log "WARN" "No start time found for agent $agent_id"
        return 1
    fi

    local start_record start_time estimated_input_tokens
    start_record=$(cat "$start_file")
    start_time="${start_record%%|*}"
    if [[ "$start_record" == *"|"* ]]; then
        estimated_input_tokens="${start_record#*|}"
    else
        estimated_input_tokens=100
    fi
    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - start_time))

    # Use native metrics from Task tool (v2.1.30+) when available, fall back to estimates
    local has_native=false
    local token_count=0
    local tool_use_count=0

    if [[ -n "$native_token_count" && "$native_token_count" =~ ^[0-9]+$ ]]; then
        has_native=true
        token_count=$native_token_count
        tool_use_count=${native_tool_uses:-0}
        # Prefer native duration if available (convert ms to seconds)
        if [[ -n "$native_duration_ms" && "$native_duration_ms" =~ ^[0-9]+$ ]]; then
            duration=$(( native_duration_ms / 1000 ))
        fi
    fi

    # Estimate tokens as fallback (rough: 4 chars per token)
    local output_length=${#output}
    local estimated_output_tokens=$((output_length / 4))
    local estimated_total_tokens=$((estimated_input_tokens + estimated_output_tokens))

    # Use native token count for cost if available, otherwise use estimate
    local cost_basis_tokens=$estimated_total_tokens
    if [[ "$has_native" == "true" ]]; then
        cost_basis_tokens=$token_count
    fi

    local input_tokens="$estimated_input_tokens" output_tokens="$estimated_output_tokens"
    if [[ "$has_native" == "true" ]]; then
        if [[ "$native_input_tokens" =~ ^[0-9]+$ && "$native_output_tokens" =~ ^[0-9]+$ ]] &&
           (( native_input_tokens + native_output_tokens == cost_basis_tokens )); then
            input_tokens="$native_input_tokens"
            output_tokens="$native_output_tokens"
        elif [[ "$native_input_tokens" =~ ^[0-9]+$ ]] && (( native_input_tokens <= cost_basis_tokens )); then
            input_tokens="$native_input_tokens"
            output_tokens=$((cost_basis_tokens - input_tokens))
        elif [[ "$native_output_tokens" =~ ^[0-9]+$ ]] && (( native_output_tokens <= cost_basis_tokens )); then
            output_tokens="$native_output_tokens"
            input_tokens=$((cost_basis_tokens - output_tokens))
        else
            if (( input_tokens > cost_basis_tokens )); then input_tokens="$cost_basis_tokens"; fi
            output_tokens=$((cost_basis_tokens - input_tokens))
        fi
    fi
    local pricing input_price output_price
    if declare -f get_model_pricing >/dev/null 2>&1; then
        pricing="$(get_model_pricing "$model" "$agent_type" "$input_tokens")"
        input_price="${pricing%%:*}"
        output_price="${pricing##*:}"
    else
        input_price="$(get_model_cost "$model")"
        output_price="$input_price"
    fi
    local estimated_cost
    estimated_cost=$(awk -v tin="$input_tokens" -v tout="$output_tokens" -v pin="$input_price" -v pout="$output_price" \
        'BEGIN {printf "%.4f", (tin * pin + tout * pout) / 1000000}')

    # Record in metrics file
    if command -v jq &> /dev/null; then
        local native_fields=""
        if [[ "$has_native" == "true" ]]; then
            native_fields=", \"native_token_count\": $token_count, \"native_tool_uses\": $tool_use_count, \"metrics_source\": \"native\""
        else
            native_fields=", \"metrics_source\": \"estimated\""
        fi

        local phase_entry
        phase_entry=$(cat <<EOF
{
  "agent": "$agent_type",
  "model": "$model",
  "phase": "$phase",
  "duration_seconds": $duration,
  "estimated_tokens": $estimated_total_tokens,
  "estimated_cost_usd": $estimated_cost,
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  $native_fields
}
EOF
)

        local native_update=""
        if [[ "$has_native" == "true" ]]; then
            native_update="| .totals.native_tokens += $token_count | .totals.tool_uses += $tool_use_count | .totals.native_metrics_available = true"
        fi

        jq ".phases += [$phase_entry] |
            .totals.duration_seconds += $duration |
            .totals.estimated_tokens += $estimated_total_tokens |
            .totals.estimated_cost_usd += $estimated_cost |
            .totals.agent_calls += 1 $native_update" \
            "$metrics_file" > "${metrics_file}.tmp" && mv "${metrics_file}.tmp" "$metrics_file"
    fi

    # Cleanup start file
    rm -f "$start_file"
}

# Get model input pricing per million tokens for standalone legacy use.
get_model_cost() {
    local model="$1"
    if declare -f octo_model_canonical_id >/dev/null 2>&1; then
        model="$(octo_model_canonical_id "$model")" || return 1
    fi

    case "$model" in
        # Claude models (input cost, simplified)
        claude-opus-5-6|claude-opus-5-5) echo "4.00" ;;
        claude-opus-5)          echo "5.00" ;;
        claude-opus-5-fast)     echo "10.00" ;;
        claude-fable-5-2)       echo "8.00" ;;
        claude-fable-5|claude-fable-5-1) echo "10.00" ;;
        claude-opus-4.8|claude-opus-4.7|claude-opus-4.6|claude-opus-4-8|claude-opus-4-7|claude-opus-4-6) echo "5.00" ;;
        claude-opus-4-5|claude-opus-4.5|claude-opus-4-5-*) echo "5.00" ;;    # legacy
        claude-sonnet-5|claude-sonnet-5-5|claude-sonnet-5-6) echo "2.00" ;;
        claude-sonnet-4.6|claude-sonnet-4.5|claude-sonnet-4-6|claude-sonnet-4-5) echo "3.00" ;;
        claude-sonnet-4)        echo "3.00" ;;
        claude-haiku-5-5)       echo "0.10" ;;    # base rate; request tariff is in model-pricing.tsv
        claude-haiku-*)         echo "0.25" ;;

        # OpenAI/Codex models (rough estimates)
        gpt-6.3-astra|gpt-6.2-astra) echo "8.00" ;;
        gpt-6-astra)            echo "10.00" ;;
        gpt-6.2-sol|gpt-6.1-sol|gpt-6-sol) echo "2.00" ;;
        gpt-6.1-terra)          echo "1.00" ;;
        gpt-6-luna)             echo "0.10" ;;
        gpt-5.6|gpt-5.6-sol)    echo "5.00" ;;
        gpt-5.6-terra)          echo "2.00" ;;
        gpt-5.6-luna)           echo "0.20" ;;
        gpt-5.3-codex)          echo "4.00" ;;
        gpt-5*)                 echo "3.00" ;;
        gpt-4*)                 echo "3.00" ;;

        # Gemini models (rough estimates)
        gemini-2.0-pro*)        echo "2.50" ;;
        gemini-2.0-flash*)      echo "0.30" ;;
        gemini-3-pro*)          echo "3.00" ;;
        gemini-3-flash*)        echo "0.25" ;;

        # Default
        *)                      echo "1.00" ;;
    esac
}

# Display phase metrics
display_phase_metrics() {
    local phase="$1"
    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"

    if [[ ! -f "$metrics_file" ]] || ! command -v jq &> /dev/null; then
        return 0
    fi

    # Get metrics for this phase
    local phase_data
    phase_data=$(jq ".phases[] | select(.phase == \"$phase\")" "$metrics_file")
    if [[ -z "$phase_data" ]]; then
        return 0
    fi

    local total_duration total_tokens total_cost agent_count native_tokens tool_uses has_any_native
    total_duration=$(echo "$phase_data" | jq -s 'map(.duration_seconds) | add')
    total_tokens=$(echo "$phase_data" | jq -s 'map(.estimated_tokens) | add')
    total_cost=$(echo "$phase_data" | jq -s 'map(.estimated_cost_usd) | add')
    agent_count=$(echo "$phase_data" | jq -s 'length')
    native_tokens=$(echo "$phase_data" | jq -s 'map(.native_token_count // 0) | add')
    tool_uses=$(echo "$phase_data" | jq -s 'map(.native_tool_uses // 0) | add')
    has_any_native=$(echo "$phase_data" | jq -s 'any(.metrics_source == "native")')

    echo ""
    echo "📊 Phase Metrics ($phase):"
    echo "  ⏱️  Duration: ${total_duration}s"
    if [[ "$has_any_native" == "true" ]]; then
        echo "  📝 Tokens: ${native_tokens} (native) / ${total_tokens} (est.)"
        echo "  🔧 Tool Uses: ${tool_uses}"
    else
        echo "  📝 Est. Tokens: ${total_tokens}"
    fi
    echo "  💰 Est. Cost: \$${total_cost}"
    echo "  🤖 Agents: ${agent_count}"
}

# Display session totals
display_session_metrics() {
    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"
    local metrics_dir="${base}/metrics-history"

    if [[ ! -f "$metrics_file" ]] || ! command -v jq &> /dev/null; then
        return 0
    fi

    local totals duration tokens cost calls native_tokens tool_uses has_native
    totals=$(jq '.totals' "$metrics_file")
    duration=$(echo "$totals" | jq -r '.duration_seconds')
    tokens=$(echo "$totals" | jq -r '.estimated_tokens')
    cost=$(echo "$totals" | jq -r '.estimated_cost_usd')
    calls=$(echo "$totals" | jq -r '.agent_calls')

    native_tokens=$(echo "$totals" | jq -r '.native_tokens // 0')
    tool_uses=$(echo "$totals" | jq -r '.tool_uses // 0')
    has_native=$(echo "$totals" | jq -r '.native_metrics_available // false')

    echo ""
    echo "═══════════════════════════════════════════"
    echo "📊 Session Totals"
    echo "═══════════════════════════════════════════"
    echo "  ⏱️  Total Duration: ${duration}s ($(awk "BEGIN {printf \"%.1f\", $duration/60}")m)"
    if [[ "$has_native" == "true" ]]; then
        echo "  📝 Tokens: ${native_tokens} (native) / ${tokens} (est.)"
        echo "  🔧 Tool Uses: ${tool_uses}"
    else
        echo "  📝 Est. Tokens: ${tokens}"
    fi
    echo "  💰 Est. Cost: \$${cost}"
    echo "  🤖 Agent Calls: ${calls}"
    echo "═══════════════════════════════════════════"

    # Save to history
    local history_file
    history_file="${metrics_dir}/session-$(date +%Y%m%d-%H%M%S).json"
    cp "$metrics_file" "$history_file"
}

# Display provider breakdown
display_provider_breakdown() {
    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"

    if [[ ! -f "$metrics_file" ]] || ! command -v jq &> /dev/null; then
        return 0
    fi

    echo ""
    echo "Provider Breakdown:"

    # Codex
    local codex_data
    codex_data=$(jq '.phases[] | select(.agent | startswith("codex"))' "$metrics_file")
    if [[ -n "$codex_data" ]]; then
        local codex_tokens codex_cost
        codex_tokens=$(echo "$codex_data" | jq -s 'map(.estimated_tokens) | add // 0')
        codex_cost=$(echo "$codex_data" | jq -s 'map(.estimated_cost_usd) | add // 0')
        echo "  🔴 Codex:  ${codex_tokens} tokens (\$${codex_cost})"
    fi

    # Gemini
    local gemini_data
    gemini_data=$(jq '.phases[] | select(.agent | startswith("gemini"))' "$metrics_file")
    if [[ -n "$gemini_data" ]]; then
        local gemini_tokens gemini_cost
        gemini_tokens=$(echo "$gemini_data" | jq -s 'map(.estimated_tokens) | add // 0')
        gemini_cost=$(echo "$gemini_data" | jq -s 'map(.estimated_cost_usd) | add // 0')
        echo "  🟡 Gemini: ${gemini_tokens} tokens (\$${gemini_cost})"
    fi

    # Claude (if any)
    local claude_data
    claude_data=$(jq '.phases[] | select(.agent | startswith("claude"))' "$metrics_file")
    if [[ -n "$claude_data" ]]; then
        local claude_tokens claude_cost
        claude_tokens=$(echo "$claude_data" | jq -s 'map(.estimated_tokens) | add // 0')
        claude_cost=$(echo "$claude_data" | jq -s 'map(.estimated_cost_usd) | add // 0')
        echo "  🔵 Claude: ${claude_tokens} tokens (\$${claude_cost})"
    fi
}

# Record completion for agents by reading their result files
record_agents_batch_complete() {
    local phase="$1"
    local task_group="$2"

    local base
    base=$(get_metrics_base)

    # Read metrics mapping file
    local metrics_map="${base}/.metrics-map"
    if [[ ! -f "$metrics_map" ]]; then
        return 0
    fi

    # Process each result file
    for result in "$RESULTS_DIR"/${phase}-${task_group}-*.md; do
        [[ ! -f "$result" ]] && continue

        # Extract task ID from filename (e.g., probe-123-0.md -> 123-0)
        local filename
        filename=$(basename "$result" .md)
        local task_id="${filename#${phase}-${task_group}-}"

        # Look up metrics_id and agent info
        local metrics_line
        metrics_line=$(grep "^${task_group}-${task_id}:" "$metrics_map" 2>/dev/null || true)
        if [[ -z "$metrics_line" ]]; then
            continue
        fi

        # Parse: task_id:metrics_id:agent_type:model
        local metrics_id agent_type model
        IFS=':' read -r _ metrics_id agent_type model <<< "$metrics_line"

        # Read output
        local output
        output=$(cat "$result" 2>/dev/null || echo "")

        # v8.6.0: Extract native metrics from result file
        local native_tokens="" native_tools="" native_duration=""
        local native_input_tokens="" native_output_tokens=""
        local native_cached_input_tokens="" native_cache_write_tokens="" native_reasoning_tokens=""
        if declare -f parse_task_metrics &>/dev/null; then
            parse_task_metrics "$output"
            native_tokens="$_PARSED_TOKENS"
            native_tools="$_PARSED_TOOL_USES"
            native_duration="$_PARSED_DURATION_MS"
            native_input_tokens="$_PARSED_INPUT_TOKENS"
            native_output_tokens="$_PARSED_OUTPUT_TOKENS"
            native_cached_input_tokens="${_PARSED_CACHED_INPUT_TOKENS:-}"
            native_cache_write_tokens="${_PARSED_CACHE_WRITE_TOKENS:-}"
            native_reasoning_tokens="${_PARSED_REASONING_TOKENS:-}"
        fi

        # Record completion
        record_agent_complete "$metrics_id" "$agent_type" "$model" "$output" "$phase" \
            "$native_tokens" "$native_tools" "$native_duration" \
            "$native_input_tokens" "$native_output_tokens" \
            "$native_cached_input_tokens" "$native_cache_write_tokens" "$native_reasoning_tokens"

        # Remove from map
        sed -i.bak "/^${task_group}-${task_id}:/d" "$metrics_map" 2>/dev/null || true
    done
}

# Display per-phase cost breakdown table (v8.6.0, enhanced v8.8.0 with speed column)
# Reads metrics-session.json and renders a table grouped by phase and provider
display_per_phase_cost_table() {
    local base
    base=$(get_metrics_base)
    local metrics_file="${base}/metrics-session.json"

    if [[ ! -f "$metrics_file" ]] || ! command -v jq &>/dev/null; then
        return 0
    fi

    # Check if there are any phase entries
    local phase_count
    phase_count=$(jq '.phases | length' "$metrics_file" 2>/dev/null || echo "0")
    if [[ "$phase_count" == "0" ]]; then
        return 0
    fi

    # v8.8: Check if any entries have speed data for column display
    local has_speed
    has_speed=$(jq '[.phases[] | select(.speed != null and .speed != "")] | length > 0' "$metrics_file" 2>/dev/null || echo "false")

    echo ""
    echo "Per-Phase Cost Breakdown:"
    if [[ "$has_speed" == "true" ]]; then
        echo "┌──────────┬──────────────┬────────────┬──────────┬──────────┬──────────┐"
        echo "│ Phase    │ Provider     │ Tokens     │ Cost     │ Duration │ Mode     │"
        echo "├──────────┼──────────────┼────────────┼──────────┼──────────┼──────────┤"
    else
        echo "┌──────────┬──────────────┬────────────┬──────────┬──────────┐"
        echo "│ Phase    │ Provider     │ Tokens     │ Cost     │ Duration │"
        echo "├──────────┼──────────────┼────────────┼──────────┼──────────┤"
    fi

    local has_native=false
    local has_fast=false

    # Iterate unique phases and providers
    jq -r '.phases[] | "\(.phase)\t\(.agent)\t\(.estimated_tokens // 0)\t\(.estimated_cost_usd // 0)\t\(.duration_seconds // 0)\t\(.has_native_metrics // false)\t\(.speed // "")"' \
        "$metrics_file" 2>/dev/null | while IFS=$'\t' read -r phase agent tokens cost duration native speed; do

        # Determine provider emoji
        local provider_label
        case "$agent" in
            codex*) provider_label="🔴 codex" ;;
            gemini*) provider_label="🟡 gemini" ;;
            agy*|antigravity) provider_label="🧭 agy" ;;
            claude*) provider_label="🔵 claude" ;;
            *) provider_label="   $agent" ;;
        esac

        # Format native indicator
        local token_display="$tokens"
        if [[ "$native" == "true" ]]; then
            token_display="${tokens}*"
            has_native=true
        fi

        # Format duration
        local dur_display="${duration}s"

        # Format cost
        local cost_display
        cost_display=$(printf '$%.3f' "$cost" 2>/dev/null || echo "\$$cost")

        # v8.8: Format speed mode indicator
        local speed_display=""
        if [[ "$speed" == "fast" ]]; then
            speed_display="⚡ fast"
            has_fast=true
        elif [[ "$speed" == "standard" ]]; then
            speed_display="  std"
        fi

        if [[ "$has_speed" == "true" ]]; then
            printf "│ %-8s │ %-12s │ %10s │ %8s │ %8s │ %-8s │\n" \
                "$phase" "$provider_label" "$token_display" "$cost_display" "$dur_display" "$speed_display"
        else
            printf "│ %-8s │ %-12s │ %10s │ %8s │ %8s │\n" \
                "$phase" "$provider_label" "$token_display" "$cost_display" "$dur_display"
        fi
    done

    if [[ "$has_speed" == "true" ]]; then
        echo "└──────────┴──────────────┴────────────┴──────────┴──────────┴──────────┘"
    else
        echo "└──────────┴──────────────┴────────────┴──────────┴──────────┘"
    fi

    local notes=()
    if [[ "$has_native" == "true" ]]; then
        notes+=("* = native metrics (from Task tool)")
    fi
    if [[ "$has_fast" == "true" ]]; then
        notes+=("⚡ = fast mode (2x standard on Opus 5; legacy 4.6 fast remains 6x)")
    fi
    for note in "${notes[@]}"; do
        echo "  $note"
    done
}

# Normalize non-negative base-10 integer (< 1e15, Bash 3.2 compatible).
# Strips leading zeros so values like 08/010 never trigger Bash octal parsing or invalid JSON.
_metrics_normalize_nonneg_int() {
    local val="${1:-}"
    local re='^[0-9]+$'
    [[ "$val" =~ $re ]] || return 1
    val="${val#"${val%%[!0]*}"}"
    val="${val:-0}"
    if (( ${#val} > 15 )); then
        return 1
    fi
    printf '%s\n' "$((10#$val))"
}

# Validate non-negative integer (Bash 3.2 compatible)
_metrics_is_nonneg_int() {
    _metrics_normalize_nonneg_int "${1:-}" >/dev/null
}

# Validate non-negative finite decimal/scientific number (< 1e15, Bash 3.2 compatible)
_metrics_is_nonneg_number() {
    local val="${1:-}"
    local re='^([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$'
    [[ "$val" =~ $re ]] || return 1
    LC_ALL=C awk -v x="$val" 'BEGIN {
        v = x + 0
        exit !(v == v && (v - v) == 0 && v >= 0 && v < 1e15)
    }'
}

# Parse a strict positive finite budget ceiling (> 0 and < 1e15, Bash 3.2 compatible)
_metrics_parse_positive_ceiling() {
    local val="${1:-}"
    local re='^([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$'
    [[ "$val" =~ $re ]] || return 1
    LC_ALL=C awk -v x="$val" 'BEGIN {
        v = x + 0
        if (v == v && (v - v) == 0 && v > 0 && v < 1e15) {
            printf "%.15g\n", v
            exit 0
        }
        exit 1
    }'
}

# Project remaining workflow cost from completed work using awk (portable, no bc).
# Usage:
#   metrics_project_remaining_cost \
#     --completed-steps N --remaining-steps M --spent USD \
#     [--budget USD] [--total-steps K] [--metrics-file PATH] [--session-file PATH] [--json]
metrics_project_remaining_cost() {
    local completed_steps="" remaining_steps="" total_steps="" spent="" budget=""
    local metrics_file="" session_file="" json_output="false"
    local has_completed="false" has_remaining="false" has_total="false"
    local has_spent="false" no_spend_source="false" has_budget_flag="false"
    local has_session_file_flag="false" step_source="none"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --completed-steps)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --completed-steps requires a value" >&2
                    return 1
                fi
                completed_steps="$2"
                has_completed="true"
                shift 2
                ;;
            --completed-steps=*)
                completed_steps="${1#*=}"
                has_completed="true"
                shift
                ;;
            --remaining-steps)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --remaining-steps requires a value" >&2
                    return 1
                fi
                remaining_steps="$2"
                has_remaining="true"
                shift 2
                ;;
            --remaining-steps=*)
                remaining_steps="${1#*=}"
                has_remaining="true"
                shift
                ;;
            --total-steps)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --total-steps requires a value" >&2
                    return 1
                fi
                total_steps="$2"
                has_total="true"
                shift 2
                ;;
            --total-steps=*)
                total_steps="${1#*=}"
                has_total="true"
                shift
                ;;
            --spent)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --spent requires a value" >&2
                    return 1
                fi
                spent="$2"
                has_spent="true"
                shift 2
                ;;
            --spent=*)
                spent="${1#*=}"
                has_spent="true"
                shift
                ;;
            --budget)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --budget requires a value" >&2
                    return 1
                fi
                budget="$2"
                has_budget_flag="true"
                shift 2
                ;;
            --budget=*)
                budget="${1#*=}"
                has_budget_flag="true"
                shift
                ;;
            --metrics-file)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --metrics-file requires a value" >&2
                    return 1
                fi
                metrics_file="$2"
                shift 2
                ;;
            --metrics-file=*)
                metrics_file="${1#*=}"
                shift
                ;;
            --session-file)
                if [[ $# -lt 2 ]]; then
                    echo "Error: --session-file requires a value" >&2
                    return 1
                fi
                session_file="$2"
                has_session_file_flag="true"
                shift 2
                ;;
            --session-file=*)
                session_file="${1#*=}"
                has_session_file_flag="true"
                shift
                ;;
            --json)
                json_output="true"
                shift
                ;;
            -h|--help)
                cat <<'EOF'
Usage: metrics-tracker.sh project [options]

Project remaining workflow cost from completed work averages.
Requires at least 2 completed steps and > 0 remaining steps to emit a numeric projection.

Step count resolution precedence:
  1. Explicit --completed-steps flag (step_source: "explicit_completed_steps")
  2. Authoritative completed_steps / completed_phases from readable, matching --session-file
     (step_source: "explicit_completed_steps" / "explicit_completed_phases"); default
     session lookup requires an active, non-terminal session updated within 24h, while
     explicit --session-file is authoritative and skips the default freshness check
  3. Explicit completed_steps / completed_phases in --metrics-file
     (step_source: "explicit_completed_steps" / "explicit_completed_phases")
  4. Fallback to distinct phase names in --metrics-file .phases[]
     (step_source: "distinct_phases_with_finished_agents") — note that .phases[] records
     one row per finished agent, so this fallback reflects phases with at least one
     finished agent and does not guarantee full phase completion.

Options:
  --completed-steps N     Number of completed steps/phases (non-negative integer)
  --remaining-steps M     Number of remaining steps/phases (non-negative integer)
  --total-steps K         Total workflow steps (derives remaining if --remaining-steps omitted)
  --spent USD             Total spend so far in USD (non-negative number)
  --budget USD            Optional budget ceiling in USD (overrides OCTOPUS_BUDGET_CEILING / OCTO_BUDGET_CEILING / OCTOPUS_MAX_COST_USD)
  --metrics-file PATH     Read completed steps / spent / optional total from session metrics JSON
  --session-file PATH     Read authoritative step counts and budget ceiling before metrics file; explicit --session-file is authoritative and skips the default 24h freshness and active-status check (defaults to OCTOPUS_SESSION_FILE or ~/.claude-octopus/session.json when --metrics-file is used)
  --json                  Emit structured JSON output (includes step_source metadata)
  -h, --help              Show this help
EOF
                return 0
                ;;
            *)
                echo "Error: unknown option: $1" >&2
                return 1
                ;;
        esac
    done

    local norm_int
    if [[ "$has_completed" == "true" ]]; then
        if ! norm_int=$(_metrics_normalize_nonneg_int "$completed_steps"); then
            echo "Error: --completed-steps must be a non-negative integer (got '${completed_steps}')" >&2
            return 1
        fi
        completed_steps="$norm_int"
        step_source="explicit_completed_steps"
    fi
    if [[ "$has_remaining" == "true" ]]; then
        if ! norm_int=$(_metrics_normalize_nonneg_int "$remaining_steps"); then
            echo "Error: --remaining-steps must be a non-negative integer (got '${remaining_steps}')" >&2
            return 1
        fi
        remaining_steps="$norm_int"
    fi
    if [[ "$has_total" == "true" ]]; then
        if ! norm_int=$(_metrics_normalize_nonneg_int "$total_steps"); then
            echo "Error: --total-steps must be a non-negative integer (got '${total_steps}')" >&2
            return 1
        fi
        total_steps="$norm_int"
    fi

    # Capture one validated session snapshot before identity, counter, and budget reads (prevents TOCTOU swaps)
    local session_snapshot=""
    local session_matches="false"

    # Validate explicit --session-file if provided (read once into session_snapshot)
    if [[ "$has_session_file_flag" == "true" ]]; then
        if [[ ! -f "$session_file" || ! -r "$session_file" ]]; then
            echo "Error: session file not found or unreadable: $session_file" >&2
            return 1
        fi
        if ! command -v jq >/dev/null 2>&1; then
            echo "Error: jq is required to read --session-file" >&2
            return 1
        fi
        session_snapshot="$(cat "$session_file" 2>/dev/null || true)"
        if [[ -z "$session_snapshot" ]] || ! jq -e 'type == "object"' <<<"$session_snapshot" >/dev/null 2>&1; then
            echo "Error: invalid session JSON file: $session_file" >&2
            return 1
        fi
    fi

    # Read defaults from session metrics JSON (and matching session.json) when supplied
    if [[ -n "$metrics_file" ]]; then
        if [[ ! -f "$metrics_file" || ! -r "$metrics_file" ]]; then
            echo "Error: metrics file not found or unreadable: $metrics_file" >&2
            return 1
        fi
        if ! command -v jq >/dev/null 2>&1; then
            echo "Error: jq is required to read --metrics-file" >&2
            return 1
        fi
        if ! jq -e 'type == "object"' "$metrics_file" >/dev/null 2>&1; then
            echo "Error: invalid metrics JSON file: $metrics_file" >&2
            return 1
        fi
    fi

    if [[ -n "$metrics_file" && "$has_session_file_flag" != "true" ]]; then
        local default_session_file="${OCTOPUS_SESSION_FILE:-${HOME}/.claude-octopus/session.json}"
        if [[ -f "$default_session_file" && -r "$default_session_file" ]] && command -v jq >/dev/null 2>&1; then
            local _default_session_active="true"
            # 1. Freshness: reject default sessions expired > 24h (> 86400s, matching octopus-statusline.sh / band-state.mjs)
            local _mt_mtime="" _mt_now=""
            case "${OSTYPE:-}" in
                darwin*|*bsd*) _mt_mtime="$(stat -f '%m' "$default_session_file" 2>/dev/null || true)" ;;
                *) _mt_mtime="$(stat -c '%Y' -- "$default_session_file" 2>/dev/null || true)" ;;
            esac
            if [[ ! "$_mt_mtime" =~ ^[0-9]+$ ]]; then
                _mt_mtime="$(stat -f '%m' "$default_session_file" 2>/dev/null || true)"
            fi
            printf -v _mt_now '%(%s)T' -1 2>/dev/null || _mt_now=""
            if [[ ! "$_mt_now" =~ ^[0-9]+$ ]]; then
                _mt_now="$(date +%s 2>/dev/null || true)"
            fi
            if [[ "$_mt_mtime" =~ ^[0-9]+$ && "$_mt_now" =~ ^[0-9]+$ ]] && (( _mt_now - _mt_mtime > 86400 )); then
                _default_session_active="false"
            fi

            # 2. Capture one snapshot and validate active non-terminal workflow phase and status(es)
            local _candidate_snapshot=""
            if [[ "$_default_session_active" == "true" ]]; then
                _candidate_snapshot="$(cat "$default_session_file" 2>/dev/null || true)"
                if [[ -z "$_candidate_snapshot" ]] || ! jq -e '
                    type == "object"
                    and (
                        ((if (.current_phase | type) == "string" and (.current_phase | length) > 0 then .current_phase
                          elif (.phase | type) == "string" and (.phase | length) > 0 then .phase
                          else "" end) | gsub("^[[:space:]]+|[[:space:]]+$"; "") | ascii_downcase) as $ph
                        | ($ph != "" and $ph != "complete" and $ph != "completed" and $ph != "finished" and $ph != "done")
                    )
                    and (
                        def clean_status:
                            select(type == "string") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | select(length > 0) | ascii_downcase;
                        def is_active_workflow_status:
                            . == "in_progress" or . == "active" or . == "running" or . == "started" or . == "starting" or . == "waiting" or . == "paused" or . == "waiting_approval" or . == "awaiting_approval";
                        def is_active_phase_status:
                            is_active_workflow_status or . == "completed" or . == "complete" or . == "warning";
                        ([.status, .workflow_status] | map(clean_status) | all(is_active_workflow_status))
                        and ([.phase_status] | map(clean_status) | all(is_active_phase_status))
                    )
                ' <<<"$_candidate_snapshot" >/dev/null 2>&1; then
                    _default_session_active="false"
                fi
            fi

            if [[ "$_default_session_active" == "true" ]]; then
                session_file="$default_session_file"
                session_snapshot="$_candidate_snapshot"
            fi
        fi
    fi

    # Validate captured snapshot and compare host_session_id vs session_id within separate namespaces
    if [[ -n "$session_snapshot" ]] && command -v jq >/dev/null 2>&1; then
        if jq -e 'type == "object"' <<<"$session_snapshot" >/dev/null 2>&1; then
            if [[ -n "$metrics_file" ]]; then
                if jq -e \
                    --slurpfile m "$metrics_file" \
                    --arg explicit "$has_session_file_flag" \
                    --arg caller_sid "${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}" '
                    def clean($v):
                        if ($v | type) == "string" then ($v | gsub("^[[:space:]]+|[[:space:]]+$"; "")) else "" end;
                    def is_ts_run_id($id):
                        ($id | test("^[0-9]{8}-[0-9]{6}(-[0-9]+)?$"));
                    (clean(.host_session_id)) as $s_host
                    | (clean(.session_id)) as $s_sid
                    | (clean($m[0].host_session_id)) as $m_host
                    | (clean($m[0].session_id)) as $m_sid
                    | (clean($caller_sid)) as $cs
                    | if ($s_host != "" and $m_host != "") then
                          ($s_host == $m_host)
                      elif ($s_sid != "" and $m_sid != "") then
                          ($s_sid == $m_sid) and ($s_host == "" or $cs == "" or $s_host == $cs)
                      elif ($s_host != "") then
                          if ($m_sid != "" and $s_host == $m_sid) then
                              true
                          elif ($cs != "" and ($m_sid == "" or is_ts_run_id($m_sid))) then
                              ($s_host == $cs)
                          elif ($m_sid == "" and $explicit == "true") then
                              true
                          else
                              false
                          end
                      elif ($s_sid != "" and $m_host != "") then
                          ($s_sid == $m_host)
                      elif $explicit == "true" then
                          true
                      elif ($s_host == "" and $s_sid == "") then
                          true
                      elif ($cs != "") then
                          ($s_sid == $cs)
                      else
                          false
                      end
                ' <<<"$session_snapshot" >/dev/null 2>&1; then
                    session_matches="true"
                fi
            else
                session_matches="true"
            fi
        fi
    fi

    if [[ -n "$metrics_file" || "$session_matches" == "true" ]]; then
        if [[ "$has_completed" != "true" ]]; then
            local step_pair=""
            if [[ "$session_matches" == "true" ]]; then
                step_pair=$(jq -r '
                    if (.completed_steps | type) == "number" then "explicit_completed_steps|\(.completed_steps)"
                    elif (.completed_phases | type) == "number" then "explicit_completed_phases|\(.completed_phases)"
                    else empty
                    end
                ' <<<"$session_snapshot")
            fi
            if [[ -z "$step_pair" && -n "$metrics_file" ]]; then
                step_pair=$(jq -r '
                    if (.completed_steps | type) == "number" then "explicit_completed_steps|\(.completed_steps)"
                    elif (.completed_phases | type) == "number" then "explicit_completed_phases|\(.completed_phases)"
                    elif (.phases | type) == "array" then "distinct_phases_with_finished_agents|\([.phases[] | select(type == "object") | (.phase // .name // .id) | select(. != null and . != "") | tostring | gsub("^[[:space:]]+|[[:space:]]+$"; "") | select(length > 0)] | unique | length)"
                    elif (.totals | type) == "object" and (.totals.agent_calls | type) == "number" then "totals_agent_calls|\(.totals.agent_calls)"
                    else "none|0"
                    end
                ' "$metrics_file")
            fi
            if [[ -n "$step_pair" ]]; then
                step_source="${step_pair%%|*}"
                completed_steps="${step_pair#*|}"
                if ! norm_int=$(_metrics_normalize_nonneg_int "$completed_steps"); then
                    echo "Error: --completed-steps must be a non-negative integer (got '${completed_steps}')" >&2
                    return 1
                fi
                completed_steps="$norm_int"
                has_completed="true"
            fi
        fi

        if [[ "$has_spent" != "true" && -n "$metrics_file" ]]; then
            spent=$(jq -r '
                if (.totals | type) == "object" and (.totals.estimated_cost_usd | type) == "number" then .totals.estimated_cost_usd
                elif (.totals | type) == "object" and (.totals.cost_usd | type) == "number" then .totals.cost_usd
                elif (.total_cost_usd | type) == "number" then .total_cost_usd
                elif (.spent_usd | type) == "number" then .spent_usd
                elif (.cost_usd | type) == "number" then .cost_usd
                elif (.spent | type) == "number" then .spent
                elif (.phases | type) == "array" then (
                    [.phases[] | select(type == "object")
                        | if (.estimated_cost_usd | type) == "number" then .estimated_cost_usd
                          elif (.cost_usd | type) == "number" then .cost_usd
                          elif (.cost | type) == "number" then .cost
                          else empty
                          end
                    ] as $costs
                    | if ($costs | length) > 0 then ($costs | add) else empty end
                )
                else empty
                end
            ' "$metrics_file")
            if [[ -n "$spent" ]]; then
                has_spent="true"
            else
                no_spend_source="true"
            fi
        fi

        if [[ "$has_completed" == "true" && "$has_remaining" != "true" && "$has_total" != "true" ]]; then
            local rem_candidate=""
            if [[ "$session_matches" == "true" ]]; then
                rem_candidate=$(jq -r --argjson c "$completed_steps" '
                    if (.remaining_steps | type) == "number" then .remaining_steps
                    elif (.remaining_phases | type) == "number" then .remaining_phases
                    elif (.total_steps | type) == "number" then (if .total_steps > $c then (.total_steps - $c) else 0 end)
                    elif (.total_phases | type) == "number" then (if .total_phases > $c then (.total_phases - $c) else 0 end)
                    else empty
                    end
                ' <<<"$session_snapshot")
            fi
            if [[ -z "$rem_candidate" && -n "$metrics_file" ]]; then
                rem_candidate=$(jq -r --argjson c "$completed_steps" '
                    if (.remaining_steps | type) == "number" then .remaining_steps
                    elif (.remaining_phases | type) == "number" then .remaining_phases
                    elif (.total_steps | type) == "number" then (if .total_steps > $c then (.total_steps - $c) else 0 end)
                    elif (.total_phases | type) == "number" then (if .total_phases > $c then (.total_phases - $c) else 0 end)
                    else 0
                    end
                ' "$metrics_file")
            fi
            if [[ -n "$rem_candidate" ]]; then
                if ! norm_int=$(_metrics_normalize_nonneg_int "$rem_candidate"); then
                    echo "Error: --remaining-steps must be a non-negative integer (got '${rem_candidate}')" >&2
                    return 1
                fi
                remaining_steps="$norm_int"
                has_remaining="true"
            fi
        fi
    fi

    # Validate required fields
    if [[ "$has_completed" != "true" ]]; then
        echo "Error: --completed-steps is required (or supply --metrics-file)" >&2
        return 1
    fi

    if [[ "$has_remaining" != "true" && "$has_total" == "true" ]]; then
        if (( 10#$total_steps > 10#$completed_steps )); then
            remaining_steps=$(( 10#$total_steps - 10#$completed_steps ))
        else
            remaining_steps=0
        fi
        has_remaining="true"
    fi

    if [[ "$has_remaining" != "true" ]]; then
        echo "Error: --remaining-steps is required (or supply --total-steps / --metrics-file)" >&2
        return 1
    fi

    if [[ "$has_spent" != "true" && "$no_spend_source" != "true" ]]; then
        echo "Error: --spent is required (or supply --metrics-file)" >&2
        return 1
    fi
    if [[ "$has_spent" == "true" ]] && ! _metrics_is_nonneg_number "$spent"; then
        echo "Error: --spent must be a finite non-negative number (got '${spent}')" >&2
        return 1
    fi

    # Unified budget ceiling precedence:
    # explicit --budget > OCTOPUS_BUDGET_CEILING > OCTO_BUDGET_CEILING > OCTOPUS_MAX_COST_USD > session file > metrics file
    # Explicit invalid --budget fails nonzero; invalid ambient env vars are safely ignored.
    local has_budget="false"
    local budget_num="0"
    if [[ "$has_budget_flag" == "true" ]]; then
        if ! _metrics_is_nonneg_number "$budget"; then
            echo "Error: --budget must be a finite non-negative number (got '${budget}')" >&2
            return 1
        fi
        if LC_ALL=C awk -v b="$budget" 'BEGIN { v = b + 0; exit !(v == v && (v - v) == 0 && v > 0 && v < 1e15) }'; then
            has_budget="true"
            budget_num=$(LC_ALL=C awk -v b="$budget" 'BEGIN { printf "%.6f", b + 0 }')
        else
            budget=""
        fi
    else
        local candidate parsed_ceiling=""
        for candidate in "${OCTOPUS_BUDGET_CEILING:-}" "${OCTO_BUDGET_CEILING:-}" "${OCTOPUS_MAX_COST_USD:-}"; do
            if [[ -n "$candidate" ]] && parsed_ceiling=$(_metrics_parse_positive_ceiling "$candidate"); then
                break
            fi
            parsed_ceiling=""
        done
        if [[ -z "$parsed_ceiling" ]] && command -v jq >/dev/null 2>&1; then
            local _budget_jq='
                select(type == "object")
                | [.budget_ceiling, .budget_usd, .budget]
                | map(select(
                    (type == "number") or
                    (type == "string" and (contains("\n") | not) and (contains("\r") | not) and test("^([0-9]+(\\.[0-9]+)?|\\.[0-9]+)([eE][+-]?[0-9]+)?$"))
                ))
                | .[] | tostring
            '
            if [[ "$session_matches" == "true" && -n "$session_snapshot" ]]; then
                while IFS= read -r candidate; do
                    if [[ -n "$candidate" ]] && parsed_ceiling=$(_metrics_parse_positive_ceiling "$candidate"); then
                        break
                    fi
                    parsed_ceiling=""
                done < <(jq -r "$_budget_jq" <<<"$session_snapshot" 2>/dev/null || true)
            fi
            if [[ -z "$parsed_ceiling" && -n "$metrics_file" && -f "$metrics_file" && -r "$metrics_file" ]]; then
                while IFS= read -r candidate; do
                    if [[ -n "$candidate" ]] && parsed_ceiling=$(_metrics_parse_positive_ceiling "$candidate"); then
                        break
                    fi
                    parsed_ceiling=""
                done < <(jq -r "$_budget_jq" "$metrics_file" 2>/dev/null || true)
            fi
        fi
        if [[ -n "$parsed_ceiling" ]]; then
            budget="$parsed_ceiling"
            has_budget="true"
            budget_num=$(LC_ALL=C awk -v b="$budget" 'BEGIN { printf "%.6f", b + 0 }')
        fi
    fi

    # Missing spend source guard: never fabricate $0.00 when --metrics-file has no numeric spend field
    if [[ "$no_spend_source" == "true" ]]; then
        if [[ "$json_output" == "true" ]]; then
            local budget_json="null"
            if [[ "$has_budget" == "true" ]]; then
                budget_json="$budget_num"
            fi
            if command -v jq >/dev/null 2>&1; then
                jq -n \
                    --arg step_source "$step_source" \
                    --argjson completed "$completed_steps" \
                    --argjson remaining "$remaining_steps" \
                    --argjson budget "$budget_json" \
                    '{
                        projection_available: false,
                        reason: "no_spend_source",
                        step_source: $step_source,
                        completed_steps: $completed,
                        remaining_steps: $remaining,
                        spent_usd: null,
                        avg_cost_per_step: null,
                        projected_remaining: null,
                        projected_total: null,
                        budget_ceiling: (if $budget == null then null else (($budget * 1000000 | round) / 1000000) end),
                        budget_warning: false,
                        budget_overage: 0,
                        warning_message: null,
                        hud_text: ""
                    }'
            else
                printf '{"projection_available":false,"reason":"no_spend_source","step_source":"%s","completed_steps":%s,"remaining_steps":%s,"spent_usd":null,"avg_cost_per_step":null,"projected_remaining":null,"projected_total":null,"budget_ceiling":%s,"budget_warning":false,"budget_overage":0,"warning_message":null,"hud_text":""}\n' \
                    "$step_source" "$completed_steps" "$remaining_steps" "$budget_json"
            fi
        fi
        return 0
    fi

    # Minimum sample and remaining-steps guard: require >= 2 completed steps and > 0 remaining steps
    if (( 10#$completed_steps < 2 || 10#$remaining_steps <= 0 )); then
        local reason="insufficient_samples"
        if (( 10#$completed_steps >= 2 && 10#$remaining_steps <= 0 )); then
            reason="no_remaining_steps"
        fi
        local spent_num spent_fmt hud_text
        spent_num=$(LC_ALL=C awk -v s="$spent" 'BEGIN { printf "%.6f", s + 0 }')
        spent_fmt=$(LC_ALL=C awk -v s="$spent" 'BEGIN { printf "%.2f", s + 0 }')
        hud_text="Spent: \$${spent_fmt}"

        if [[ "$json_output" == "true" ]]; then
            local budget_json="null"
            if [[ "$has_budget" == "true" ]]; then
                budget_json="$budget_num"
            fi
            if command -v jq >/dev/null 2>&1; then
                jq -n \
                    --arg reason "$reason" \
                    --arg step_source "$step_source" \
                    --argjson completed "$completed_steps" \
                    --argjson remaining "$remaining_steps" \
                    --argjson spent "$spent_num" \
                    --argjson budget "$budget_json" \
                    --arg hud "$hud_text" \
                    '{
                        projection_available: false,
                        reason: $reason,
                        step_source: $step_source,
                        completed_steps: $completed,
                        remaining_steps: $remaining,
                        spent_usd: (($spent * 1000000 | round) / 1000000),
                        avg_cost_per_step: null,
                        projected_remaining: null,
                        projected_total: null,
                        budget_ceiling: (if $budget == null then null else (($budget * 1000000 | round) / 1000000) end),
                        budget_warning: false,
                        budget_overage: 0,
                        warning_message: null,
                        hud_text: $hud
                    }'
            else
                printf '{"projection_available":false,"reason":"%s","step_source":"%s","completed_steps":%s,"remaining_steps":%s,"spent_usd":%s,"avg_cost_per_step":null,"projected_remaining":null,"projected_total":null,"budget_ceiling":%s,"budget_warning":false,"budget_overage":0,"warning_message":null,"hud_text":"%s"}\n' \
                    "$reason" "$step_source" "$completed_steps" "$remaining_steps" "$spent_num" "$budget_json" "$hud_text"
            fi
        else
            printf '%s\n' "$hud_text"
        fi
        return 0
    fi

    # Compute projection using awk (portable floating-point math, no bc)
    local calc_out
    if ! calc_out=$(LC_ALL=C awk \
        -v spent="$spent" \
        -v completed="$completed_steps" \
        -v remaining="$remaining_steps" \
        -v budget="${budget:-0}" \
        -v has_budget="$has_budget" \
        'function ok_num(v) { return (v == v && (v - v) == 0 && v >= 0 && v < 1e15) }
        BEGIN {
            s = spent + 0
            c = completed + 0
            r = remaining + 0
            b = budget + 0
            if (!ok_num(s) || !ok_num(c) || c < 2 || !ok_num(r) || r <= 0) exit 2
            if (has_budget == "true" && !(ok_num(b) && b > 0)) exit 2
            avg = s / c
            proj_rem = avg * r
            proj_tot = s + proj_rem
            if (!ok_num(avg) || !ok_num(proj_rem) || !ok_num(proj_tot)) exit 2
            warn = 0
            overage = 0
            if (has_budget == "true" && b > 0) {
                if ((sprintf("%.6f", proj_tot) + 0) > (sprintf("%.6f", b) + 0)) {
                    warn = 1
                    overage = proj_tot - b
                    if (!ok_num(overage)) exit 2
                }
            }
            printf "%.6f|%.6f|%.6f|%.6f|%d|%.6f|%.2f|%.2f|%.2f|%.2f|%.2f\n", \
                s, avg, proj_rem, proj_tot, warn, overage, \
                s, proj_rem, proj_tot, b, overage
        }'); then
        echo "Error: computed cost projection is non-finite or out of range" >&2
        return 1
    fi

    local spent_num avg_num rem_num tot_num warn_flag overage_num
    local spent_fmt rem_fmt tot_fmt budget_fmt overage_fmt
    IFS='|' read -r spent_num avg_num rem_num tot_num warn_flag overage_num \
        spent_fmt rem_fmt tot_fmt budget_fmt overage_fmt <<< "$calc_out"

    local budget_warning="false"
    local warning_message=""
    local hud_text="Spent: \$${spent_fmt} | Est. remaining: \$${rem_fmt}"
    if [[ "$warn_flag" == "1" ]]; then
        budget_warning="true"
        warning_message="Budget warning: projected \$${tot_fmt} exceeds \$${budget_fmt} ceiling (+\$${overage_fmt})"
        hud_text="${hud_text} | ⚠️ Est. \$${tot_fmt} > \$${budget_fmt} budget"
    fi

    if [[ "$json_output" == "true" ]]; then
        local budget_json="null"
        if [[ "$has_budget" == "true" ]]; then
            budget_json="$budget_num"
        fi
        if command -v jq >/dev/null 2>&1; then
            jq -n \
                --arg step_source "$step_source" \
                --argjson completed "$completed_steps" \
                --argjson remaining "$remaining_steps" \
                --argjson spent "$spent_num" \
                --argjson avg "$avg_num" \
                --argjson proj_rem "$rem_num" \
                --argjson proj_tot "$tot_num" \
                --argjson budget "$budget_json" \
                --argjson warn "$budget_warning" \
                --argjson overage "$overage_num" \
                --arg warn_msg "$warning_message" \
                --arg hud "$hud_text" \
                '{
                    projection_available: true,
                    reason: null,
                    step_source: $step_source,
                    completed_steps: $completed,
                    remaining_steps: $remaining,
                    spent_usd: (($spent * 1000000 | round) / 1000000),
                    avg_cost_per_step: (($avg * 1000000 | round) / 1000000),
                    projected_remaining: (($proj_rem * 1000000 | round) / 1000000),
                    projected_total: (($proj_tot * 1000000 | round) / 1000000),
                    budget_ceiling: (if $budget == null then null else (($budget * 1000000 | round) / 1000000) end),
                    budget_warning: $warn,
                    budget_overage: (($overage * 1000000 | round) / 1000000),
                    warning_message: (if $warn then $warn_msg else null end),
                    hud_text: $hud
                }'
        else
            local warn_msg_json="null"
            if [[ "$budget_warning" == "true" ]]; then
                warn_msg_json="\"${warning_message}\""
            fi
            printf '{"projection_available":true,"reason":null,"step_source":"%s","completed_steps":%s,"remaining_steps":%s,"spent_usd":%s,"avg_cost_per_step":%s,"projected_remaining":%s,"projected_total":%s,"budget_ceiling":%s,"budget_warning":%s,"budget_overage":%s,"warning_message":%s,"hud_text":"%s"}\n' \
                "$step_source" "$completed_steps" "$remaining_steps" "$spent_num" "$avg_num" \
                "$rem_num" "$tot_num" "$budget_json" "$budget_warning" \
                "$overage_num" "$warn_msg_json" "$hud_text"
        fi
    else
        printf '%s\n' "$hud_text"
    fi
}

# Export functions
# Child Bash writers need the same canonical IDs and request tariffs as the
# sourcing process. Keep the metrics-session writer instead of sourcing cost.sh
# in the child, which would replace it with the usage-ledger implementation.
for _octo_metrics_pricing_function in get_model_pricing octo_effective_model_pricing \
    octo_model_pricing_id octo_model_canonical_id _octo_get_model_catalog_raw _octo_openai_snapshot_base; do
    if declare -f "$_octo_metrics_pricing_function" >/dev/null 2>&1; then
        export -f "${_octo_metrics_pricing_function?}"
    fi
done
unset _octo_metrics_pricing_function
export OCTOPUS_MODEL_PRICING_FILE
export -f get_metrics_base
export -f init_metrics_tracking
export -f record_agent_start
export -f record_agent_complete
export -f record_agents_batch_complete
export -f get_model_cost
export -f display_phase_metrics
export -f display_session_metrics
export -f display_provider_breakdown
export -f display_per_phase_cost_table
export -f _metrics_normalize_nonneg_int
export -f _metrics_is_nonneg_int
export -f _metrics_is_nonneg_number
export -f _metrics_parse_positive_ceiling
export -f metrics_project_remaining_cost

# Direct CLI entrypoint
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    _octo_metrics_cmd="${1:-}"
    case "$_octo_metrics_cmd" in
        project)
            shift
            metrics_project_remaining_cost "$@"
            exit $?
            ;;
        -h|--help)
            cat <<'EOF'
Usage: metrics-tracker.sh <subcommand> [options]

Subcommands:
  project   Project remaining workflow cost from completed work

Run 'metrics-tracker.sh project --help' for details.
EOF
            exit 0
            ;;
        "")
            echo "Usage: metrics-tracker.sh project [options] (use --help for details)" >&2
            exit 1
            ;;
        *)
            echo "Error: unknown subcommand: $_octo_metrics_cmd" >&2
            exit 1
            ;;
    esac
fi
