#!/usr/bin/env bash
# Claude Octopus Statusline — 3-tier adaptive display
# ═══════════════════════════════════════════════════════════════════════════════
#
# Tier 1: Node.js 16+ HUD (octopus-hud.mjs) — smart columns, OAuth API,
#          agent tracking, Tailwind colors, configurable layout
# Tier 2: Bash + jq — formatted statusline with context bar, cost, phase
# Tier 3: Pure bash (grep/cut) — zero external deps, minimal display
#
# Claude Code cancels in-flight statusline scripts on new updates, so
# timeout guards are unnecessary here (unlike hooks which need them).
# See: https://code.claude.com/docs/en/statusline

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


# Read stdin — Claude Code always closes the pipe, no timeout needed
input=$(cat 2>/dev/null || true)
[[ -z "$input" ]] && input='{}'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HUD_MJS="${SCRIPT_DIR}/octopus-hud.mjs"

# Remote web sessions do not need the full terminal HUD or OAuth/keychain probes.
if [[ "${CLAUDE_CODE_REMOTE:-}" == "true" || "${OCTOPUS_REMOTE_SESSION:-false}" == "true" ]]; then
    case "${OCTOPUS_REMOTE_STATUSLINE:-minimal}" in
        off) exit 0 ;;
        full) ;;
        *)
            PCT=$(printf '%s' "$input" | grep -o '"used_percentage"[[:space:]]*:[[:space:]]*[0-9.]*' | head -1 | grep -o '[0-9.]*$' || true)
            [[ -z "$PCT" ]] && PCT=0
            PCT=${PCT%%.*}
            echo "[Octopus] remote ${PCT}% context"
            exit 0
            ;;
    esac
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TIER 1: Node.js HUD — requires Node 16+ (for node: protocol imports)
# ═══════════════════════════════════════════════════════════════════════════════

if command -v node &>/dev/null && [[ -f "$HUD_MJS" ]]; then
    # Check Node version >= 16 (node: protocol imports require it)
    NODE_MAJOR=$(node -e 'console.log(process.versions.node.split(".")[0])' 2>/dev/null) || NODE_MAJOR=0
    if [[ "$NODE_MAJOR" -ge 16 ]]; then
        output=$(echo "$input" | node "$HUD_MJS" 2>/dev/null) || output=""
        if [[ -n "$output" ]]; then
            echo "$output"
            exit 0
        fi
    fi
    # Fall through to Tier 2/3 if Node too old or HUD returned empty
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TIER 2: Bash + jq — formatted statusline with colors and context bar
# ═══════════════════════════════════════════════════════════════════════════════

if command -v jq &>/dev/null; then
    SESSION_FILE="${HOME}/.claude-octopus/session.json"

    MODEL=$(echo "$input" | jq -r '.model.display_name // "Claude"')
    PCT=$(echo "$input" | jq -r '.context_window.used_percentage // 0' | cut -d. -f1)

    # Context bridge for cross-hook awareness
    _RAW_SESSION_ID=$(echo "$input" | jq -r '.session_id // empty' 2>/dev/null)
    _CALLER_SESSION_ID="${_RAW_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}}"
    _SESSION_ID="${_CALLER_SESSION_ID:-unknown}"
    _BRIDGE="/tmp/octopus-ctx-${_SESSION_ID}.json"
    (umask 0177; printf '{"session_id":"%s","used_pct":%s,"remaining_pct":%s,"ts":%s}\n' \
        "$_SESSION_ID" "$PCT" "$((100-PCT))" "$(date +%s)" \
        > "$_BRIDGE") 2>/dev/null || true

    # Preserve whether input cost was explicitly present & numeric before display fallback to 0
    _RAW_MEASURED_COST=$(printf '%s' "$input" | jq -r '
        if (.cost | type) == "object" and (.cost.total_cost_usd | type) == "number" then (.cost.total_cost_usd | tostring)
        else empty
        end
    ' 2>/dev/null) || _RAW_MEASURED_COST=""
    _COST_RE='^([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$'
    _HAS_MEASURED_COST="false"
    if [[ -n "$_RAW_MEASURED_COST" && "$_RAW_MEASURED_COST" =~ $_COST_RE ]]; then
        _HAS_MEASURED_COST="true"
        COST="$_RAW_MEASURED_COST"
    else
        COST="0"
    fi

    # Worktree branch
    WORKTREE=$(echo "$input" | jq -r '.worktree.branch // empty' 2>/dev/null)

    # Colors
    GREEN='\033[32m'; YELLOW='\033[33m'; RED='\033[31m'
    CYAN='\033[36m'; RESET='\033[0m'

    if [ "$PCT" -ge 90 ]; then BAR_COLOR="$RED"
    elif [ "$PCT" -ge 70 ]; then BAR_COLOR="$YELLOW"
    else BAR_COLOR="$GREEN"; fi

    # Context bar
    BAR_WIDTH=10
    FILLED=$((PCT * BAR_WIDTH / 100))
    EMPTY=$((BAR_WIDTH - FILLED))
    BAR=""
    [ "$FILLED" -gt 0 ] && BAR=$(printf "%${FILLED}s" | tr ' ' '▰')
    [ "$EMPTY" -gt 0 ] && BAR="${BAR}$(printf "%${EMPTY}s" | tr ' ' '▱')"

    WARN_PREFIX=""
    [ "$PCT" -ge 90 ] && WARN_PREFIX="💀 "
    [ "$PCT" -ge 80 ] && [ "$PCT" -lt 90 ] && WARN_PREFIX="⚠️ "

    COST_FMT=$(printf '$%.2f' "$COST")
    COST_DISPLAY="$COST_FMT"
    wt_suffix=""
    [[ -n "$WORKTREE" && "$WORKTREE" != "null" ]] && wt_suffix=" | 🌿 ${WORKTREE}"

    # Parse a strict positive finite budget ceiling (> 0 and < 1e15)
    _sl_parse_positive_ceiling() {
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

    # Check for active, fresh, matching workflow session and optional cost projection (>= 2 completed & > 0 remaining)
    PHASE=""
    if [[ -f "$SESSION_FILE" && -r "$SESSION_FILE" ]]; then
        _SESSION_ACTIVE="true"

        # 1. Freshness: reject sessions expired > 24h (> 86400s, matching hook-activation.sh / band-state.mjs)
        _sl_mtime="" _sl_now=""
        case "${OSTYPE:-}" in
            darwin*|*bsd*) _sl_mtime="$(stat -f '%m' "$SESSION_FILE" 2>/dev/null || true)" ;;
            *) _sl_mtime="$(stat -c '%Y' -- "$SESSION_FILE" 2>/dev/null || true)" ;;
        esac
        printf -v _sl_now '%(%s)T' -1 2>/dev/null || _sl_now=""
        if [[ ! "$_sl_now" =~ ^[0-9]+$ ]]; then
            _sl_now="$(date +%s 2>/dev/null || true)"
        fi
        if [[ "$_sl_mtime" =~ ^[0-9]+$ && "$_sl_now" =~ ^[0-9]+$ ]] && (( _sl_now - _sl_mtime > 86400 )); then
            _SESSION_ACTIVE="false"
        fi

        # 2. Validate JSON object, active phase, running status(es), and matching session_id
        if [[ "$_SESSION_ACTIVE" == "true" ]]; then
            if ! jq -e 'type == "object"' "$SESSION_FILE" >/dev/null 2>&1; then
                _SESSION_ACTIVE="false"
            fi
        fi

        if [[ "$_SESSION_ACTIVE" == "true" ]]; then
            PHASE=$(jq -r '
                ((if (.current_phase | type) == "string" and (.current_phase | length) > 0 then .current_phase
                  elif (.phase | type) == "string" and (.phase | length) > 0 then .phase
                  else "" end) | gsub("^[[:space:]]+|[[:space:]]+$"; ""))
            ' "$SESSION_FILE" 2>/dev/null) || PHASE=""
            _PHASE_LC=$(printf '%s' "$PHASE" | tr '[:upper:]' '[:lower:]')
            case "$_PHASE_LC" in
                ""|complete|completed|finished|done)
                    _SESSION_ACTIVE="false"
                    PHASE=""
                    ;;
            esac
        fi

        if [[ "$_SESSION_ACTIVE" == "true" ]]; then
            # Match octopus-hud.mjs: distinguish completed phase_status (e.g. supervised approval
            # checkpoint after grasp) from terminal/failed workflow status.
            if ! jq -e '
                def clean_status:
                    select(type == "string") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | select(length > 0) | ascii_downcase;
                def is_active_workflow_status:
                    . == "in_progress" or . == "active" or . == "running" or . == "started" or . == "starting" or . == "waiting" or . == "paused" or . == "waiting_approval" or . == "awaiting_approval";
                def is_active_phase_status:
                    is_active_workflow_status or . == "completed" or . == "complete" or . == "warning";
                ([.status, .workflow_status] | map(clean_status) | all(is_active_workflow_status))
                and ([.phase_status] | map(clean_status) | all(is_active_phase_status))
            ' "$SESSION_FILE" >/dev/null 2>&1; then
                _SESSION_ACTIVE="false"
                PHASE=""
            fi
        fi

        if [[ "$_SESSION_ACTIVE" == "true" ]]; then
            _STATE_SESSION_ID=$(jq -r '
                ((if (.host_session_id | type) == "string" and (.host_session_id | gsub("^[[:space:]]+|[[:space:]]+$"; "") | length) > 0 then .host_session_id
                  elif (.session_id | type) == "string" and (.session_id | gsub("^[[:space:]]+|[[:space:]]+$"; "") | length) > 0 then .session_id
                  else "" end) | gsub("^[[:space:]]+|[[:space:]]+$"; ""))
            ' "$SESSION_FILE" 2>/dev/null) || _STATE_SESSION_ID=""
            _CLEAN_CALLER_SID=$(printf '%s' "$_CALLER_SESSION_ID" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
            if [[ -n "$_STATE_SESSION_ID" && "$_STATE_SESSION_ID" != "$_CLEAN_CALLER_SID" ]]; then
                _SESSION_ACTIVE="false"
                PHASE=""
            fi
        fi

        if [[ "$_SESSION_ACTIVE" == "true" ]]; then
            COMPLETED_STEPS=$(jq -r '
                if (.completed_steps | type) == "number" and (.completed_steps | floor) == .completed_steps and .completed_steps >= 0 and .completed_steps < 1e15 then (.completed_steps | floor)
                elif (.completed_phases | type) == "number" and (.completed_phases | floor) == .completed_phases and .completed_phases >= 0 and .completed_phases < 1e15 then (.completed_phases | floor)
                else 0
                end
            ' "$SESSION_FILE" 2>/dev/null) || COMPLETED_STEPS=0
            if [[ "$COMPLETED_STEPS" =~ ^[0-9]+$ ]]; then
                COMPLETED_STEPS="${COMPLETED_STEPS#"${COMPLETED_STEPS%%[!0]*}"}"
                COMPLETED_STEPS="${COMPLETED_STEPS:-0}"
            fi
            if [[ "$COMPLETED_STEPS" =~ ^[0-9]+$ ]] && (( ${#COMPLETED_STEPS} <= 15 )) && (( 10#$COMPLETED_STEPS >= 2 )); then
                REMAINING_STEPS=$(jq -r --argjson c "$COMPLETED_STEPS" '
                    if (.remaining_steps | type) == "number" and (.remaining_steps | floor) == .remaining_steps and .remaining_steps >= 0 and .remaining_steps < 1e15 then (.remaining_steps | floor)
                    elif (.remaining_phases | type) == "number" and (.remaining_phases | floor) == .remaining_phases and .remaining_phases >= 0 and .remaining_phases < 1e15 then (.remaining_phases | floor)
                    elif (.total_steps | type) == "number" and (.total_steps | floor) == .total_steps and .total_steps >= 0 and .total_steps < 1e15 then (if .total_steps > $c then ((.total_steps - $c) | floor) else 0 end)
                    elif (.total_phases | type) == "number" and (.total_phases | floor) == .total_phases and .total_phases >= 0 and .total_phases < 1e15 then (if .total_phases > $c then ((.total_phases - $c) | floor) else 0 end)
                    else 0
                    end
                ' "$SESSION_FILE" 2>/dev/null) || REMAINING_STEPS=0
                if [[ "$REMAINING_STEPS" =~ ^[0-9]+$ ]]; then
                    REMAINING_STEPS="${REMAINING_STEPS#"${REMAINING_STEPS%%[!0]*}"}"
                    REMAINING_STEPS="${REMAINING_STEPS:-0}"
                fi
                if [[ "$_HAS_MEASURED_COST" == "true" && "$REMAINING_STEPS" =~ ^[0-9]+$ ]] && (( ${#REMAINING_STEPS} <= 15 )) && (( 10#$REMAINING_STEPS > 0 )) && [[ "$COST" =~ $_COST_RE ]]; then
                    # Unified budget ceiling precedence:
                    # OCTOPUS_BUDGET_CEILING > OCTO_BUDGET_CEILING > OCTOPUS_MAX_COST_USD > session/metrics file
                    METRICS_FILE="${HOME}/.claude-octopus/metrics-session.json"
                    BUDGET_CEILING=""
                    for _cand in "${OCTOPUS_BUDGET_CEILING:-}" "${OCTO_BUDGET_CEILING:-}" "${OCTOPUS_MAX_COST_USD:-}"; do
                        if [[ -n "$_cand" ]] && BUDGET_CEILING=$(_sl_parse_positive_ceiling "$_cand"); then
                            break
                        fi
                        BUDGET_CEILING=""
                    done
                    if [[ -z "$BUDGET_CEILING" ]]; then
                        for _bfile in "$SESSION_FILE" "$METRICS_FILE"; do
                            [[ -f "$_bfile" ]] || continue
                            while IFS= read -r _cand; do
                                if [[ -n "$_cand" ]] && BUDGET_CEILING=$(_sl_parse_positive_ceiling "$_cand"); then
                                    break 2
                                fi
                                BUDGET_CEILING=""
                            done < <(jq -r '
                                select(type == "object")
                                | [.budget_ceiling, .budget_usd, .budget]
                                | map(select(
                                    (type == "number") or
                                    (type == "string" and (contains("\n") | not) and (contains("\r") | not) and test("^([0-9]+(\\.[0-9]+)?|\\.[0-9]+)([eE][+-]?[0-9]+)?$"))
                                ))
                                | .[] | tostring
                            ' "$_bfile" 2>/dev/null || true)
                        done
                    fi
                    PROJ_LINE=$(LC_ALL=C awk \
                        -v spent="$COST" \
                        -v completed="$COMPLETED_STEPS" \
                        -v remaining="$REMAINING_STEPS" \
                        -v ceiling="$BUDGET_CEILING" \
                        'function ok_num(v) { return (v == v && (v - v) == 0 && v >= 0 && v < 1e15) }
                        BEGIN {
                            s = spent + 0
                            if (!ok_num(s)) exit 0
                            c_steps = completed + 0
                            r_steps = remaining + 0
                            if (!ok_num(c_steps) || c_steps < 2 || !ok_num(r_steps) || r_steps <= 0) exit 0
                            avg = s / c_steps
                            rem = avg * r_steps
                            tot = s + rem
                            if (!ok_num(avg) || !ok_num(rem) || !ok_num(tot)) exit 0
                            out = sprintf("Spent: $%.2f | Est. remaining: $%.2f", s, rem)
                            if (ceiling != "") {
                                b = ceiling + 0
                                if (ok_num(b) && b > 0 && (sprintf("%.6f", tot) + 0) > (sprintf("%.6f", b) + 0)) {
                                    out = out sprintf(" | ⚠️ Est. $%.2f > $%.2f budget", tot, b)
                                }
                            }
                            print out
                        }' 2>/dev/null) || PROJ_LINE=""
                    [[ -n "$PROJ_LINE" ]] && COST_DISPLAY="$PROJ_LINE"
                fi
            fi
        fi
    fi

    if [[ -n "$PHASE" && "$PHASE" != "null" ]]; then
        PHASE_EMOJI="🐙"
        case "$PHASE" in
            probe) PHASE_EMOJI="🔍" ;; grasp) PHASE_EMOJI="🎯" ;;
            tangle) PHASE_EMOJI="🛠️" ;; ink) PHASE_EMOJI="✅" ;;
        esac
        echo -e "${CYAN}[🐙 Octopus]${RESET} ${PHASE_EMOJI} ${PHASE} | ${WARN_PREFIX}${BAR_COLOR}${BAR}${RESET} ${PCT}% | ${YELLOW}${COST_DISPLAY}${RESET}${wt_suffix}"
    else
        echo -e "${CYAN}[🐙 Octopus]${RESET} ${WARN_PREFIX}${BAR_COLOR}${BAR}${RESET} ${PCT}% | ${YELLOW}${COST_DISPLAY}${RESET}${wt_suffix}"
    fi
    exit 0
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TIER 3: Pure bash — zero external deps (no jq, no node, no python)
# Uses grep/cut to extract JSON fields. Fragile but works everywhere.
# ═══════════════════════════════════════════════════════════════════════════════

# Extract fields with grep/cut (handles simple JSON, not nested arrays)
_json_val() {
    echo "$input" | grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | cut -d'"' -f4
}
_json_num() {
    echo "$input" | grep -o "\"$1\"[[:space:]]*:[[:space:]]*[0-9.]*" | head -1 | grep -o '[0-9.]*$'
}

MODEL=$(_json_val "display_name")
[[ -z "$MODEL" ]] && MODEL="Claude"
PCT=$(_json_num "used_percentage")
[[ -z "$PCT" ]] && PCT=0
PCT=${PCT%%.*}  # truncate decimal

echo "[🐙 Octopus] ${PCT}% context"
