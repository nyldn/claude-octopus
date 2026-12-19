#!/bin/bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# Claude Octopus Scheduler - Security Gate Hook (v8.15.0)
# PreToolUse hook active when OCTOPUS_JOB_ID is set.
# Blocks tools not in the job's allowed list and restricts filesystem access.
# Returns Claude Code PreToolUse hookSpecificOutput JSON with permissionDecision: "deny".

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Only active during scheduled job execution
if [[ -z "${OCTOPUS_JOB_ID:-}" ]]; then
    : # pass-through — current hook schema treats silence as continue
    exit 0
fi

_sched_deny() {
    local reason="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg reason "$reason" \
            '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$reason}}'
    else
        local esc="$reason"
        esc="${esc//\\/\\\\}"
        esc="${esc//\"/\\\"}"
        esc="${esc//$'\n'/\\n}"
        esc="${esc//$'\r'/\\r}"
        esc="${esc//$'\t'/\\t}"
        printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$esc"
    fi
    exit 0
}

# Validate job ID strictly before building JOB_FILE (fail-closed on traversal or malformed IDs)
if [[ ! "$OCTOPUS_JOB_ID" =~ ^[A-Za-z0-9._-]+$ ]] || [[ "$OCTOPUS_JOB_ID" == "." || "$OCTOPUS_JOB_ID" == ".." || "$OCTOPUS_JOB_ID" == *".."* ]]; then
    _sched_deny "Scheduler security gate: invalid job ID: ${OCTOPUS_JOB_ID}"
fi

# Read tool input from stdin
if command -v timeout &>/dev/null; then
    INPUT=$(timeout 3 cat 2>/dev/null || true)
else
    INPUT=$(cat 2>/dev/null || true)
fi
[[ -z "$INPUT" ]] && INPUT='{}'

SCHEDULER_DIR="${HOME}/.claude-octopus/scheduler"
JOB_FILE="${SCHEDULER_DIR}/jobs/${OCTOPUS_JOB_ID}.json"

# If job file not found, deny fail-closed
if [[ ! -f "$JOB_FILE" ]]; then
    _sched_deny "Scheduler security gate: job file not found for ${OCTOPUS_JOB_ID}"
fi

# Portable SHA-256 helper for verifying job definition integrity against runner digest
_sched_sha256() {
    local target="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$target" 2>/dev/null | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$target" 2>/dev/null | awk '{print $1}'
    elif command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$target" 2>/dev/null
    else
        return 1
    fi
}

# Verify job definition file has not been modified since runner launch
if [[ -n "${OCTOPUS_JOB_FILE_SHA256:-}" ]]; then
    if [[ ! "${OCTOPUS_JOB_FILE_SHA256}" =~ ^[0-9a-fA-F]{64}$ ]]; then
        _sched_deny "Scheduler security gate: invalid OCTOPUS_JOB_FILE_SHA256 format"
    fi
    CURRENT_JOB_SHA256=$(_sched_sha256 "$JOB_FILE" 2>/dev/null || true)
    if [[ -z "$CURRENT_JOB_SHA256" ]] || \
       [[ "$(printf '%s' "$CURRENT_JOB_SHA256" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$OCTOPUS_JOB_FILE_SHA256" | tr '[:upper:]' '[:lower:]')" ]]; then
        _sched_deny "Scheduler security gate: job definition file integrity check failed (SHA-256 mismatch)"
    fi
fi

# Require jq for structured policy parsing (fail-closed if unavailable)
if ! command -v jq >/dev/null 2>&1; then
    _sched_deny "Scheduler security gate: jq is required to enforce scheduled job policy"
fi

if ! jq -e 'type == "object"' "$JOB_FILE" >/dev/null 2>&1; then
    _sched_deny "Scheduler security gate: invalid job definition for ${OCTOPUS_JOB_ID}"
fi

# Get workspace and tool info
WORKSPACE=$(jq -r '.execution.workspace // ""' "$JOB_FILE" 2>/dev/null || true)
TOOL_NAME=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_name | type) == "string" then .tool_name else "" end' 2>/dev/null || true)
INPUT_CWD=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.cwd | type) == "string" then .cwd else "" end' 2>/dev/null || true)

# Enforce .security.allowed_tools when present and non-empty; otherwise enforce
# an explicit safe default tool set (fail-closed on unknown/network/delegation tools).
ALLOWED_TOOLS_COUNT=$(jq -r 'if (.security.allowed_tools | type) == "array" then (.security.allowed_tools | length) else 0 end' "$JOB_FILE" 2>/dev/null || echo 0)
if [[ "$ALLOWED_TOOLS_COUNT" -gt 0 ]]; then
    if [[ -z "$TOOL_NAME" ]] || ! jq -e --arg tool "$TOOL_NAME" '.security.allowed_tools | any(. == $tool)' "$JOB_FILE" >/dev/null 2>&1; then
        _sched_deny "Scheduler security gate: tool '${TOOL_NAME:-unknown}' is not in job allowed_tools"
    fi
else
    case "$TOOL_NAME" in
        Read|Write|Edit|apply_patch|Bash|Grep|Glob|NotebookEdit) ;;
        *)
            _sched_deny "Scheduler security gate: tool '${TOOL_NAME:-unknown}' is not in default allowed_tools"
            ;;
    esac
fi

# Portable symlink-safe canonicalization (handles non-existent leaf paths for Write)
_sched_canonicalize() {
    local target="$1"
    local base="${2:-}"
    if [[ "$target" != /* && -n "$base" ]]; then
        target="${base%/}/${target}"
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$target" 2>/dev/null && return 0
    fi
    if realpath -m "$target" 2>/dev/null; then
        return 0
    fi
    if realpath "$target" 2>/dev/null; then
        return 0
    fi
    local cur="$target" tail=""
    while [[ ! -e "$cur" && "$cur" != "/" && "$cur" == */* ]]; do
        tail="/${cur##*/}${tail}"
        cur="${cur%/*}"
        [[ -z "$cur" ]] && cur="/"
    done
    local resolved_parent=""
    resolved_parent=$(realpath "$cur" 2>/dev/null) || return 1
    printf '%s%s\n' "${resolved_parent%/}" "$tail"
}

# Normalize command string by stripping quotes and backslashes so quote-split
# or backslash-escaped bypasses (e.g. \rm, "rm", --dangerously-skip-permis''sions)
# cannot evade pattern matching.
_sched_normalize_cmd() {
    local cmd="$1"
    cmd="${cmd//\'/}"
    cmd="${cmd//\"/}"
    cmd="${cmd//\\/}"
    printf '%s' "$cmd"
}

# Portable destructive rm check (POSIX ERE using [[:space:]], no GNU \s)
_sched_is_destructive_rm() {
    local cmd="$1"
    local rf_flags='(-[A-Za-z]*[rR][A-Za-z]*f[A-Za-z]*|-[A-Za-z]*f[A-Za-z]*[rR][A-Za-z]*|(-[A-Za-z]*[rR][A-Za-z]*|--recursive)[[:space:]]+([^;&|]*[[:space:]])?(-[A-Za-z]*f[A-Za-z]*|--force)|(-[A-Za-z]*f[A-Za-z]*|--force)[[:space:]]+([^;&|]*[[:space:]])?(-[A-Za-z]*[rR][A-Za-z]*|--recursive))'
    if printf '%s' "$cmd" | grep -cE "(^|[[:space:];&|(\`/])rm[[:space:]]+([^;&|]*[[:space:]])?${rf_flags}[[:space:]]+[^;&|]*(/|~|\\\$HOME|\\\$\\{HOME\\})" >/dev/null; then
        return 0
    fi
    if printf '%s' "$cmd" | grep -cE "(^|[[:space:];&|(\`/])xargs([[:space:]]+[^;&|]*)?[[:space:]/]rm[[:space:]]+([^;&|]*[[:space:]])?${rf_flags}([[:space:];&|)\`]|$)" >/dev/null; then
        return 0
    fi
    return 1
}

# Validate every apply_patch target path against WORKSPACE (fail-closed if zero targets parsed)
_sched_check_apply_patch() {
    local patch_body="$1"
    local ws_norm="$2"
    local safe_workspace="${ws_norm}/"
    local target_count=0
    local line raw_path resolved_target

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        raw_path=""
        case "$line" in
            "*** Add File:"*)    raw_path="${line#"*** Add File:"}" ;;
            "*** Update File:"*) raw_path="${line#"*** Update File:"}" ;;
            "*** Delete File:"*) raw_path="${line#"*** Delete File:"}" ;;
            "*** Move to:"*)     raw_path="${line#"*** Move to:"}" ;;
            *) continue ;;
        esac
        raw_path="${raw_path#"${raw_path%%[! $'\t']*}"}"
        if [[ -z "$raw_path" ]]; then
            _sched_deny "Scheduler security gate: apply_patch contains empty target path"
        fi
        resolved_target=$(_sched_canonicalize "$raw_path" "$ws_norm") || \
            _sched_deny "Scheduler security gate: cannot resolve apply_patch target path: ${raw_path}"
        if [[ "$resolved_target" != "$ws_norm" && "$resolved_target" != "${safe_workspace}"* ]]; then
            _sched_deny "Scheduler security gate: apply_patch target outside workspace blocked: ${raw_path}"
        fi
        target_count=$((target_count + 1))
    done <<< "$patch_body"

    if [[ "$target_count" -eq 0 ]]; then
        _sched_deny "Scheduler security gate: apply_patch contained no parseable file targets"
    fi
}

# Block dangerous flags and destructive commands in Bash
if [[ "$TOOL_NAME" == "Bash" ]]; then
    COMMAND=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_input | type) == "object" and (.tool_input.command | type) == "string" then .tool_input.command else "" end' 2>/dev/null || true)
    NORM_COMMAND=$(_sched_normalize_cmd "$COMMAND")

    # Block --dangerously-skip-permissions in any form (including quote/backslash-split)
    if printf '%s' "$NORM_COMMAND" | grep -ciE 'dangerously[[:space:]._-]*skip[[:space:]._-]*permissions' >/dev/null; then
        _sched_deny "Scheduler security gate: --dangerously-skip-permissions is prohibited in scheduled jobs"
    fi

    # Block --permission-mode bypassPermissions in any form (including quote/backslash-split)
    if printf '%s' "$NORM_COMMAND" | grep -ciE 'permission[[:space:]._-]*mode[[:space:]=]+bypass[[:space:]._-]*permissions' >/dev/null; then
        _sched_deny "Scheduler security gate: --permission-mode bypassPermissions is prohibited in scheduled jobs"
    fi

    # Block Bash commands referencing .claude-octopus/scheduler (prevents self-escalation via job file tampering)
    if printf '%s' "$NORM_COMMAND" | grep -ciE '\.claude-octopus/scheduler' >/dev/null; then
        _sched_deny "Scheduler security gate: Bash access to .claude-octopus/scheduler is prohibited in scheduled jobs"
    fi

    # Block destructive rm -rf / rm -fr / rm -r -f / rm --recursive --force (incl. /bin/rm, \rm, "rm", `rm`, xargs rm)
    if _sched_is_destructive_rm "$NORM_COMMAND"; then
        _sched_deny "Scheduler security gate: destructive rm -rf on sensitive path blocked"
    fi
fi

# Validate apply_patch target paths strictly within workspace (fail-closed)
if [[ "$TOOL_NAME" == "apply_patch" ]]; then
    if [[ -z "$WORKSPACE" ]]; then
        _sched_deny "Scheduler security gate: apply_patch requires a configured job workspace"
    fi
    resolved_workspace=$(_sched_canonicalize "$WORKSPACE") || _sched_deny "Scheduler security gate: cannot resolve job workspace"
    ws_norm="${resolved_workspace%/}"
    PATCH_BODY=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_input | type) == "object" then ([.tool_input.command, .tool_input.patch, .tool_input.input] | map(select(type == "string" and length > 0)) | first // "") else "" end' 2>/dev/null || true)
    _sched_check_apply_patch "$PATCH_BODY" "$ws_norm"
fi

# Validate file access is within workspace for Read, Write, Edit, NotebookEdit, Grep, Glob.
# Mutating tools (Write, Edit, NotebookEdit) and search tools (Grep, Glob) are confined strictly
# to WORKSPACE (never ~/.claude-octopus, preventing scheduled job self-escalation).
# Only Read is permitted inside ~/.claude-octopus (still never ~/.claude).
if [[ "$TOOL_NAME" == "Read" || "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "NotebookEdit" || "$TOOL_NAME" == "Grep" || "$TOOL_NAME" == "Glob" ]]; then
    if [[ -n "$WORKSPACE" ]]; then
        case "$TOOL_NAME" in
            NotebookEdit)
                FILE_PATH=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_input | type) == "object" then (.tool_input.notebook_path // .tool_input.file_path // .tool_input.path // "") else "" end' 2>/dev/null || true)
                ;;
            Grep|Glob)
                FILE_PATH=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_input | type) == "object" then (.tool_input.path // "") else "" end' 2>/dev/null || true)
                ;;
            *)
                FILE_PATH=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_input | type) == "object" then (.tool_input.file_path // .tool_input.path // "") else "" end' 2>/dev/null || true)
                ;;
        esac

        if [[ -z "$FILE_PATH" && ( "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "NotebookEdit" ) ]]; then
            _sched_deny "Scheduler security gate: ${TOOL_NAME} missing target file path"
        fi

        if [[ -z "$FILE_PATH" && ( "$TOOL_NAME" == "Grep" || "$TOOL_NAME" == "Glob" ) && -n "$INPUT_CWD" ]]; then
            FILE_PATH="$INPUT_CWD"
        fi

        if [[ -n "$FILE_PATH" ]]; then
            resolved_workspace=$(_sched_canonicalize "$WORKSPACE") || _sched_deny "Scheduler security gate: cannot resolve job workspace"
            resolved_path=$(_sched_canonicalize "$FILE_PATH" "${INPUT_CWD:-$resolved_workspace}") || _sched_deny "Scheduler security gate: cannot resolve file path"

            ws_norm="${resolved_workspace%/}"
            safe_workspace="${ws_norm}/"

            if [[ "$TOOL_NAME" == "Read" ]]; then
                resolved_octopus=$(_sched_canonicalize "${HOME}/.claude-octopus") || resolved_octopus="${HOME}/.claude-octopus"
                octo_norm="${resolved_octopus%/}"
                safe_octopus="${octo_norm}/"
                if [[ "$resolved_path" != "$ws_norm" ]] && \
                   [[ "$resolved_path" != "${safe_workspace}"* ]] && \
                   [[ "$resolved_path" != "$octo_norm" ]] && \
                   [[ "$resolved_path" != "${safe_octopus}"* ]]; then
                    _sched_deny "Scheduler security gate: file access outside workspace blocked: ${FILE_PATH}"
                fi
            else
                if [[ "$resolved_path" != "$ws_norm" ]] && \
                   [[ "$resolved_path" != "${safe_workspace}"* ]]; then
                    _sched_deny "Scheduler security gate: file access outside workspace blocked: ${FILE_PATH}"
                fi
            fi
        fi
    fi
fi

: # pass-through — current hook schema treats silence as continue
exit 0
