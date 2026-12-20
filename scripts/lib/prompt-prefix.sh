#!/usr/bin/env bash
# Claude Octopus - Cache-Aligned Prompt Prefix Stabilization
# Builds prompts with a byte-stable static prefix ahead of variable per-call
# context so provider prompt caches maximize prefix hits across invocations.
# Bash 3.2 compatible (no associative arrays, no mapfile, no GNU-only flags).

[[ -n "${_OCTO_PROMPT_PREFIX_LOADED:-}" ]] && return 0
_OCTO_PROMPT_PREFIX_LOADED=1

OCTO_PROMPT_CONTEXT_DELIMITER="## Current Context"

# Portable SHA-256 helper reading stdin and printing lowercase hex digest.
_octo_prompt_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 | awk '{print $NF}'
    else
        return 1
    fi
}

# Format a single named section ("key=content").
# Keys starting with '#' are emitted verbatim as headings; "_raw" emits content
# verbatim without an added heading; other keys are emitted as "### <key>".
_octo_prompt_format_section() {
    local key="$1"
    local val="$2"
    case "$key" in
        _raw)
            printf '%s' "$val"
            ;;
        '#'*)
            printf '%s\n%s' "$key" "$val"
            ;;
        *)
            printf '### %s\n%s' "$key" "$val"
            ;;
    esac
}

# Emit named key=content sections in deterministic LC_ALL=C sorted order.
# Usage: octo_prompt_sort_sections "key1=content1" "key2=content2" ...
# Sections without '=' or with empty key/content are omitted.
octo_prompt_sort_sections() {
    local -a keys=()
    local -a vals=()
    local arg key val idx=0

    for arg in "$@"; do
        case "$arg" in
            *=*) ;;
            *) continue ;;
        esac
        key="${arg%%=*}"
        val="${arg#*=}"
        [[ -n "$key" && -n "$val" ]] || continue
        keys[idx]="$key"
        vals[idx]="$val"
        idx=$((idx + 1))
    done

    [[ "$idx" -eq 0 ]] && return 0

    local tab sorted_indices
    tab="$(printf '\t')"
    sorted_indices="$(
        local i=0 safe_key
        while [[ $i -lt $idx ]]; do
            safe_key="$(printf '%s' "${keys[$i]}" | tr '\t\n\r' '   ')"
            printf '%s\t%06d\n' "$safe_key" "$i"
            i=$((i + 1))
        done | LC_ALL=C sort -t "$tab" -k1,1 -k2,2n | awk -F '\t' '{print $2 + 0}'
    )"

    local first=1 sidx
    while IFS= read -r sidx; do
        [[ -n "$sidx" ]] || continue
        if [[ "$first" -eq 0 ]]; then
            printf '\n\n---\n\n'
        fi
        first=0
        _octo_prompt_format_section "${keys[$sidx]}" "${vals[$sidx]}"
    done <<EOF
$sorted_indices
EOF
}

# Extract only the stable prefix portion strictly before "## Current Context".
# Accepts prompt as $1, or reads from stdin when called with no arguments.
octo_prompt_extract_prefix() {
    local input
    if [[ $# -gt 0 ]]; then
        input="$1"
    else
        input="$(cat)"
    fi

    printf '%s' "$input" | awk -v delim="$OCTO_PROMPT_CONTEXT_DELIMITER" '
        found { next }
        $0 == delim { found = 1; next }
        { lines[++n] = $0 }
        END {
            if (found) {
                while (n > 0 && lines[n] == "") n--
                if (n > 0 && lines[n] == "---") {
                    n--
                    while (n > 0 && lines[n] == "") n--
                }
            }
            for (i = 1; i <= n; i++) {
                if (i > 1) printf "\n"
                printf "%s", lines[i]
            }
        }
    '
}

# Compute a deterministic SHA-256 hex fingerprint of ONLY the stable prefix
# portion before "## Current Context".
# Accepts prompt as $1, or reads from stdin when called with no arguments.
octo_prompt_prefix_fingerprint() {
    if [[ $# -gt 0 ]]; then
        octo_prompt_extract_prefix "$1" | _octo_prompt_sha256
    else
        octo_prompt_extract_prefix | _octo_prompt_sha256
    fi
}

# Build a cache-aligned prompt with two clearly delimited sections:
#   1. Stable prefix (top — byte-identical across calls for the same persona/skill/contract):
#      pre-assembled prefix, persona definition, skill/role instructions, static guidelines,
#      and deterministically sorted static context sections.
#   2. Variable suffix ("## Current Context" at the end):
#      per-call task payload, timestamp, session ID, run ID, provider status, and
#      ephemeral per-call context sections.
#
# Usage:
#   octo_prompt_build_cache_aligned \
#     [--prefix TEXT] \
#     [--persona TEXT] \
#     [--instructions TEXT | --skill TEXT] \
#     [--guidelines TEXT] \
#     [--static-section "key=content"]... \
#     [--task TEXT] \
#     [--timestamp TEXT] \
#     [--session-id TEXT] \
#     [--run-id TEXT] \
#     [--provider-status TEXT] \
#     [--dynamic-section "key=content"]... \
#     [--suffix TEXT]
octo_prompt_build_cache_aligned() {
    local prefix="" persona="" instructions="" guidelines=""
    local task="" timestamp="" session_id="" run_id="" provider_status="" suffix=""
    local -a static_sections=()
    local -a dynamic_sections=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --prefix)
                [[ $# -ge 2 ]] || return 1
                prefix="$2"; shift 2 ;;
            --persona)
                [[ $# -ge 2 ]] || return 1
                persona="$2"; shift 2 ;;
            --instructions|--skill)
                [[ $# -ge 2 ]] || return 1
                instructions="$2"; shift 2 ;;
            --guidelines)
                [[ $# -ge 2 ]] || return 1
                guidelines="$2"; shift 2 ;;
            --static-section)
                [[ $# -ge 2 ]] || return 1
                static_sections+=("$2"); shift 2 ;;
            --task)
                [[ $# -ge 2 ]] || return 1
                task="$2"; shift 2 ;;
            --timestamp)
                [[ $# -ge 2 ]] || return 1
                timestamp="$2"; shift 2 ;;
            --session-id)
                [[ $# -ge 2 ]] || return 1
                session_id="$2"; shift 2 ;;
            --run-id)
                [[ $# -ge 2 ]] || return 1
                run_id="$2"; shift 2 ;;
            --provider-status)
                [[ $# -ge 2 ]] || return 1
                provider_status="$2"; shift 2 ;;
            --dynamic-section)
                [[ $# -ge 2 ]] || return 1
                dynamic_sections+=("$2"); shift 2 ;;
            --suffix)
                [[ $# -ge 2 ]] || return 1
                suffix="$2"; shift 2 ;;
            *)
                printf 'octo_prompt_build_cache_aligned: unknown option: %s\n' "$1" >&2
                return 1 ;;
        esac
    done

    # ── 1. Assemble Stable Prefix ─────────────────────────────────────────────
    local stable_block="" part=""
    local sorted_static=""
    if [[ ${#static_sections[@]} -gt 0 ]]; then
        sorted_static="$(octo_prompt_sort_sections "${static_sections[@]}")"
    fi

    for part in "$prefix" "$persona" "$instructions" "$guidelines" "$sorted_static"; do
        [[ -n "$part" ]] || continue
        if [[ -n "$stable_block" ]]; then
            stable_block="${stable_block}"$'\n\n---\n\n'"${part}"
        else
            stable_block="$part"
        fi
    done

    # ── 2. Assemble Variable Suffix (## Current Context) ──────────────────────
    local meta_block=""
    if [[ -n "$timestamp" ]]; then
        meta_block="${meta_block}- Timestamp: ${timestamp}"$'\n'
    fi
    if [[ -n "$session_id" ]]; then
        meta_block="${meta_block}- Session ID: ${session_id}"$'\n'
    fi
    if [[ -n "$run_id" ]]; then
        meta_block="${meta_block}- Run ID: ${run_id}"$'\n'
    fi
    if [[ -n "$provider_status" ]]; then
        meta_block="${meta_block}- Provider Status: ${provider_status}"$'\n'
    fi
    # Trim trailing newline from metadata block
    meta_block="${meta_block%$'\n'}"

    local dyn_body="" sec key val formatted
    if [[ ${#dynamic_sections[@]} -gt 0 ]]; then
        for sec in "${dynamic_sections[@]}"; do
            case "$sec" in
                *=*) ;;
                *) continue ;;
            esac
            key="${sec%%=*}"
            val="${sec#*=}"
            [[ -n "$key" && -n "$val" ]] || continue
            formatted="$(_octo_prompt_format_section "$key" "$val")"
            if [[ -n "$dyn_body" ]]; then
                dyn_body="${dyn_body}"$'\n\n---\n\n'"${formatted}"
            else
                dyn_body="$formatted"
            fi
        done
    fi
    if [[ -n "$suffix" ]]; then
        if [[ -n "$dyn_body" ]]; then
            dyn_body="${dyn_body}"$'\n\n---\n\n'"${suffix}"
        else
            dyn_body="$suffix"
        fi
    fi

    local context_body=""
    if [[ -n "$task" ]]; then
        context_body="**Task:**"$'\n'"${task}"
    fi
    if [[ -n "$meta_block" ]]; then
        if [[ -n "$context_body" ]]; then
            context_body="${context_body}"$'\n\n'"${meta_block}"
        else
            context_body="$meta_block"
        fi
    fi
    if [[ -n "$dyn_body" ]]; then
        if [[ -n "$context_body" ]]; then
            context_body="${context_body}"$'\n\n---\n\n'"${dyn_body}"
        else
            context_body="$dyn_body"
        fi
    fi

    if [[ -z "$context_body" ]]; then
        printf '%s' "$stable_block"
        return 0
    fi

    if [[ -n "$stable_block" ]]; then
        printf '%s\n\n---\n\n%s\n\n%s' "$stable_block" "$OCTO_PROMPT_CONTEXT_DELIMITER" "$context_body"
    else
        printf '%s\n\n%s' "$OCTO_PROMPT_CONTEXT_DELIMITER" "$context_body"
    fi
}

# Strip a trailing "**Task:**" marker line (and its immediately preceding blank
# lines and optional "---" divider) from a static prefix produced by apply_persona
# when called with an empty task. Pure Bash (no forks, no pipes).
octo_prompt_strip_trailing_task_marker() {
    local text="${1:-}"
    local nl=$'\n'

    while [[ "$text" == *"$nl" ]]; do
        text="${text%"$nl"}"
    done

    if [[ "$text" == "**Task:**" ]]; then
        return 0
    elif [[ "$text" == *"${nl}**Task:**" ]]; then
        text="${text%"${nl}**Task:**"}"
        while [[ "$text" == *"$nl" ]]; do
            text="${text%"$nl"}"
        done
        if [[ "$text" == "---" ]]; then
            return 0
        elif [[ "$text" == *"${nl}---" ]]; then
            text="${text%"${nl}---"}"
            while [[ "$text" == *"$nl" ]]; do
                text="${text%"$nl"}"
            done
        fi
    fi

    printf '%s' "$text"
}

# Re-stabilize an already-assembled persona+task prompt (such as apply_persona
# output) so the static prefix sits strictly before "## Current Context",
# followed by "**Task:**", dynamic runtime metadata, and ephemeral context sections.
# Markerless raw task content (no "**Task:**" line) is classified strictly as
# dynamic (placed after "## Current Context"), never as static prefix.
# Usage: octo_prompt_stabilize_assembled <assembled_prompt> <timestamp> <session_id> <run_id> <provider_status> [dyn_section ...]
octo_prompt_stabilize_assembled() {
    local assembled="${1:-}"
    local ts="${2:-}"
    local sess="${3:-}"
    local run_id="${4:-}"
    local prov_status="${5:-}"
    if [[ $# -ge 5 ]]; then
        shift 5
    else
        shift $#
    fi

    # Pure Bash line-marker check (avoids early-exiting pipe SIGPIPE under pipefail)
    local nl=$'\n'
    local has_task_marker=0
    case "${nl}${assembled}${nl}" in
        *"${nl}**Task:**${nl}"*)
            has_task_marker=1
            ;;
    esac

    local -a build_args=()
    if [[ "$has_task_marker" -eq 1 ]]; then
        local pre_part task_part
        # Drain stdin to EOF (no early exit) so large payloads never trigger SIGPIPE
        pre_part="$(printf '%s' "$assembled" | awk '
            found { next }
            $0 == "**Task:**" { found = 1; next }
            { lines[++n] = $0 }
            END {
                if (found) {
                    while (n > 0 && lines[n] == "") n--
                    if (n > 0 && lines[n] == "---") {
                        n--
                        while (n > 0 && lines[n] == "") n--
                    }
                }
                for (i = 1; i <= n; i++) {
                    if (i > 1) printf "\n"
                    printf "%s", lines[i]
                }
            }
        ')"
        task_part="$(printf '%s' "$assembled" | awk '
            found {
                if (emitted) printf "\n"
                printf "%s", $0
                emitted = 1
                next
            }
            $0 == "**Task:**" { found = 1 }
        ')"
        [[ -n "$pre_part" ]] && build_args+=(--prefix "$pre_part")
        [[ -n "$task_part" ]] && build_args+=(--task "$task_part")
    else
        # Markerless raw content is dynamic task payload, never static prefix
        [[ -n "$assembled" ]] && build_args+=(--task "$assembled")
    fi

    [[ -n "$ts" ]] && build_args+=(--timestamp "$ts")
    [[ -n "$sess" ]] && build_args+=(--session-id "$sess")
    [[ -n "$run_id" ]] && build_args+=(--run-id "$run_id")
    [[ -n "$prov_status" ]] && build_args+=(--provider-status "$prov_status")

    local dyn_sec
    for dyn_sec in "$@"; do
        [[ -n "$dyn_sec" ]] || continue
        build_args+=(--dynamic-section "$dyn_sec")
    done

    octo_prompt_build_cache_aligned ${build_args[@]+"${build_args[@]}"}
}
