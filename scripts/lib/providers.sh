#!/usr/bin/env bash
# Claude Octopus — Provider Detection & Version Checking
# ═══════════════════════════════════════════════════════════════════════════════
# Extracted from orchestrate.sh in v9.7.7 monolith decomposition.
# Contains: version_compare, detect_claude_code_version, detect_enterprise_backend,
#           detect_fast_mode, check_provider_health, check_all_providers
# Source-safe: no main execution block.
# ═══════════════════════════════════════════════════════════════════════════════

_providers_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -f _is_cursor_agent_binary >/dev/null 2>&1; then
    source "${_providers_lib_dir}/cursor-agent.sh" 2>/dev/null || true
fi
source "${_providers_lib_dir}/provider-allowlist.sh" 2>/dev/null || true
source "${_providers_lib_dir}/provider-registry.sh" 2>/dev/null || true
source "${_providers_lib_dir}/atlascloud.sh" || return 1
source "${_providers_lib_dir}/cheaperinference.sh" || return 1
source "${_providers_lib_dir}/uberllm.sh" || return 1
source "${_providers_lib_dir}/aiapi-network.sh" || return 1
source "${_providers_lib_dir}/api-route.sh" || return 1
source "${_providers_lib_dir}/litellm.sh" || return 1
source "${_providers_lib_dir}/bounded-probe.sh" 2>/dev/null || true
# Provider detection can run standalone in tests and helper scripts, before the
# main orchestrator reaches its later provider-routing import. Load the shared
# non-interactive credential resolver here so API-backed providers can discover
# keys persisted in ~/.env without depending on caller source order.
if ! declare -f resolve_provider_env >/dev/null 2>&1; then
    source "${_providers_lib_dir}/provider-routing.sh" 2>/dev/null || true
fi
source "${_providers_lib_dir}/auth.sh" 2>/dev/null || true
source "${_providers_lib_dir}/qwen.sh" 2>/dev/null || true
source "${_providers_lib_dir}/openai-compatible.sh" 2>/dev/null || true
if ! declare -f grok_is_available >/dev/null 2>&1 || ! declare -f grok_auth_method >/dev/null 2>&1; then
    source "${_providers_lib_dir}/grok.sh" 2>/dev/null || true
fi
if ! declare -f kimi_is_available >/dev/null 2>&1 || ! declare -f kimi_auth_method >/dev/null 2>&1; then
    source "${_providers_lib_dir}/kimi.sh" 2>/dev/null || true
fi
if ! declare -f copilot_is_available >/dev/null 2>&1; then
    source "${_providers_lib_dir}/copilot.sh" 2>/dev/null || true
fi

: "${SUPPORTS_OPUS_5_5:=false}"
: "${SUPPORTS_SONNET_5_5:=false}"
: "${SUPPORTS_CLAUDE_5_6:=false}"

# Keep the Claude Code --bare authentication check from wedging every Octopus
# command when the CLI is waiting on auth, Keychain, or a broken hook. The
# dedicated runner keeps its termination grace inside the configured total cap
# whether providers.sh is loaded by the orchestrator or sourced on its own.
_octo_bare_auth_probe() (
    unset MISTRAL_API_KEY || return 1
    local probe_timeout term_timeout kill_grace
    read -r probe_timeout term_timeout kill_grace <<< \
        "$(_octo_bare_probe_budget "${OCTOPUS_BARE_PROBE_TIMEOUT:-5}")"

    if _octo_skip_discovery_probes; then
        return 125
    fi

    printf 'x\n' | _octo_run_bare_probe_with_timeout \
        "$probe_timeout" "$term_timeout" "$kill_grace" \
        claude --bare --print --model claude-haiku-4-5-20251001
)

# Version comparison utility
version_compare() {
    local version1="$1"
    local version2="$2"
    local operator="$3"

    # Split versions into components
    IFS='.' read -ra V1 <<< "$version1"
    IFS='.' read -ra V2 <<< "$version2"

    # Compare major.minor.patch
    for i in 0 1 2; do
        local v1_part="${V1[$i]:-0}"
        local v2_part="${V2[$i]:-0}"

        if (( v1_part > v2_part )); then
            [[ "$operator" == ">=" || "$operator" == ">" ]] && return 0
            return 1
        elif (( v1_part < v2_part )); then
            [[ "$operator" == "<=" || "$operator" == "<" ]] && return 0
            return 1
        fi
    done

    # Versions are equal
    [[ "$operator" == ">=" || "$operator" == "<=" || "$operator" == "==" ]] && return 0
    return 1
}

_octo_host_version_output() (
    # Host metadata probes do not use the credential forwarded for OpenCode.
    unset MISTRAL_API_KEY || return 1
    local total_timeout term_timeout kill_grace
    read -r total_timeout term_timeout kill_grace <<< \
        "$(_octo_bare_probe_budget "${OCTOPUS_VERSION_PROBE_TIMEOUT:-5}")"
    _octo_run_bare_probe_with_timeout \
        "$total_timeout" "$term_timeout" "$kill_grace" "$1" --version </dev/null
)

_octo_cc_bin_stat() {
    local bin_path="$1"
    [[ -n "$bin_path" && -e "$bin_path" ]] || return 1
    stat -Lc '%y:%s:%i' "$bin_path" 2>/dev/null || stat -Lf '%Fm:%z:%i' "$bin_path" 2>/dev/null || stat -Lf '%m:%z:%i' "$bin_path" 2>/dev/null || return 1
}

_octo_claude_worker_models() {
    # A separate worker receives the model, so its version decides which models work.
    # A shim manager links every tool to one file, so the name must match as well.
    local _claude_host_bin _claude_worker_bin
    _claude_host_bin="$(command -v claude 2>/dev/null)" || _claude_host_bin=""
    _claude_worker_bin="$(source "${BASH_SOURCE[0]%/*}/command-argv.sh" &&
        octo_dispatch_command_to_argv "${OCTOPUS_CLAUDE_BIN:-claude}" &&
        command -v "${OCTO_COMMAND_ARGV[0]:-}" 2>/dev/null)" || _claude_worker_bin=""
    if [[ "${OCTOPUS_CLAUDE_BIN:-claude}" != claude && "$_claude_worker_bin" != "$_claude_host_bin" ]] &&
       ! [[ "${_claude_worker_bin##*/}" == claude && "$_claude_worker_bin" -ef "$_claude_host_bin" ]]; then
        local _claude_worker_version _claude_model_floor
        _claude_worker_version="$(unset MISTRAL_API_KEY
            ! _octo_skip_discovery_probes &&
                source "${BASH_SOURCE[0]%/*}/provider-versions.sh" && octo_claude_installed_version)" ||
            _claude_worker_version=unknown
        SUPPORTS_CLAUDE_5_6=false
        if [[ "$_claude_worker_version" =~ ^[0-9] ]]; then
            for _claude_model_floor in OPUS_4_7:2.1.111 OPUS_4_8:2.1.154 SONNET_5:2.1.197 OPUS_5:2.1.219 \
                OPUS_5_5:2.1.280 SONNET_5_5:2.1.284 CLAUDE_5_6:2.1.354; do
                if version_compare "$_claude_worker_version" "${_claude_model_floor#*:}" ">="; then
                    printf -v "SUPPORTS_${_claude_model_floor%%:*}" true
                else
                    printf -v "SUPPORTS_${_claude_model_floor%%:*}" false
                fi
            done
        fi
    fi
    # Seats run in several folders. A relative path or a version manager's shim can start
    # another Claude in each, so one version check cannot turn on the 5.6 defaults.
    local _claude_command
    _claude_command="$(source "${BASH_SOURCE[0]%/*}/command-argv.sh" &&
        octo_dispatch_command_to_argv "${OCTOPUS_CLAUDE_BIN:-claude}" || exit 0
        set -- "${OCTO_COMMAND_ARGV[@]}"
        if [[ "${1##*/}" == env ]]; then
            shift
            while [[ "${1:-}" == *=* ]]; do
                [[ "$1" != PATH=* ]] || _claude_env_path=changed # Not the PATH searched below.
                shift
            done
            [[ "${_claude_env_path:-}" != changed || "${1:-}" == /* ]] || exit 0
        fi
        printf '%s' "${1:-}")"
    _claude_worker_bin="$(command -v -- "$_claude_command" 2>/dev/null)" || _claude_worker_bin=""
    [[ "$_claude_worker_bin" == /* ]] || SUPPORTS_CLAUDE_5_6=false
    local _claude_link="$_claude_worker_bin" _claude_link_target _claude_link_count _claude_volta_bin
    # Volta's home can be anywhere.
    _claude_volta_bin="$(cd -P "${VOLTA_HOME:-$HOME/.volta}/bin" 2>/dev/null && pwd -P)" || _claude_volta_bin=none
    for _claude_link_count in 1 2 3 4 5 6 7 8 last; do
        [[ "$_claude_link_count" != last ]] || SUPPORTS_CLAUDE_5_6=false
        # The folder can be a link to the shims as well.
        case "$_claude_link:$(cd -P "${_claude_link%/*}/" 2>/dev/null && pwd -P)/" in
            */shims/*|*/.volta/bin/*|*/volta-shim:*|*":$_claude_volta_bin/") SUPPORTS_CLAUDE_5_6=false ;;
        esac
        _claude_link_target="$(readlink "$_claude_link" 2>/dev/null)" || break
        [[ "$_claude_link_target" == /* ]] || _claude_link_target="${_claude_link%/*}/$_claude_link_target"
        _claude_link="$_claude_link_target"
    done
    # An earlier relative PATH entry can also hide this Claude in another folder. An unexpanded ~
    # counts as relative: Bash may expand it, but env does not.
    local _claude_path_before=":$PATH:"
    _claude_path_before="${_claude_path_before//\/:/:}"
    _claude_path_before="${_claude_path_before%%":${_claude_worker_bin%/*}:"*}:"
    if [[ "$_claude_path_before" == *:[!/]* && "$_claude_command" != /* ]]; then
        SUPPORTS_CLAUDE_5_6=false
    fi
    # Bedrock keeps the 5.5 defaults because 5.6 is not in every region. Claude Code uses
    # it only when a switch is on, in the environment or in a settings file. AWS variables
    # alone do not turn it on.
    # Claude Code keeps the local settings file at the root of the main checkout. New worktrees
    # start at the repository root, with the settings committed there.
    local _claude_settings_file _claude_main_checkout _claude_project _claude_dir _claude_repo_root
    _claude_project="$(cd "${PROJECT_ROOT:-$PWD}" >/dev/null 2>&1 && pwd)" || _claude_project="$PWD"
    _claude_main_checkout="$(git -C "$_claude_project" worktree list --porcelain 2>/dev/null |
        awk 'NR == 1 && sub(/^worktree /, "")')" || _claude_main_checkout=""
    _claude_repo_root="$(git -C "$_claude_project" rev-parse --show-toplevel 2>/dev/null)" || _claude_repo_root=""
    local -a _claude_settings=("${_claude_main_checkout:-$_claude_project}/.claude/settings.local.json"
        "${_claude_repo_root:-$_claude_project}/.claude/settings.json"
        "${CLAUDE_CONFIG_DIR:-${HOME}/.claude}/settings.json"
        "$_claude_project/.claude/settings.json" "$_claude_project/.claude/settings.local.json"
        "$PWD/.claude/settings.json" "$PWD/.claude/settings.local.json" # Some seats run here.
        /etc/claude-code/managed-settings.json /etc/claude-code/managed-settings.d/*.json
        "/Library/Application Support/ClaudeCode/managed-settings.json"
        "/Library/Application Support/ClaudeCode/managed-settings.d"/*.json)
    # The worker command can carry the switch too: env CLAUDE_CODE_USE_BEDROCK=1 claude, or --settings.
    local _claude_arg _claude_previous_arg="" _claude_switches="${CLAUDE_CODE_USE_BEDROCK:-} ${CLAUDE_CODE_USE_MANTLE:-}"
    while IFS= read -r _claude_arg; do
        case "$_claude_arg" in
            CLAUDE_CODE_USE_BEDROCK=*|CLAUDE_CODE_USE_MANTLE=*) _claude_switches+=" ${_claude_arg#*=}" ;;
            CLAUDE_CONFIG_DIR=*) _claude_settings+=("${_claude_arg#*=}/settings.json") ;;
            HOME=*) _claude_settings+=("${_claude_arg#*=}/.claude/settings.json") ;;
            --settings=*) _claude_settings+=("${_claude_arg#*=}") ;;
            *) [[ "$_claude_previous_arg" != --settings ]] || _claude_settings+=("$_claude_arg") ;;
        esac
        _claude_previous_arg="$_claude_arg"
    done < <(source "${BASH_SOURCE[0]%/*}/command-argv.sh" &&
        octo_dispatch_command_to_argv "${OCTOPUS_CLAUDE_BIN:-claude}" && printf '%s\n' "${OCTO_COMMAND_ARGV[@]}")
    if [[ "$SUPPORTS_CLAUDE_5_6" != true || " $_claude_switches " =~ \ (1|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]|[Oo][Nn])\  ]] ||
       grep -ciE '"CLAUDE_CODE_USE_(BEDROCK|MANTLE)":"?(1|true|yes|on)[",}]' >/dev/null \
           <<< "$(for _claude_dir in "$_claude_project" "$PWD"; do
               cd "$_claude_dir" || continue # Seats resolve relative paths in either folder.
               for _claude_settings_file in "${_claude_settings[@]}"; do
                   if [[ -f "$_claude_settings_file" ]]; then
                       head -c 2097152 "$_claude_settings_file" 2>/dev/null
                   elif [[ "$_claude_settings_file" == *"{"* ]]; then
                       printf '%s\n' "$_claude_settings_file" # --settings also takes JSON.
                   fi
               done
           done | tr -d '[:space:]')"; then
        SUPPORTS_CLAUDE_5_6=false
    fi
}

detect_claude_code_version() {
    _octo_host_version_probe_attempted=false
    SUPPORTS_CLAUDE_5_6=false
    # v9.16.0: Non-Claude hosts skip CC version detection entirely.
    if [[ "$OCTOPUS_HOST" == "codex" ]]; then
        CLAUDE_CODE_VERSION=""
        log "INFO" "${OCTOPUS_HOST} host detected — skipping Claude Code version detection"
        return 0
    fi
    local _host_version_output=""
    CLAUDE_CODE_VERSION=""
    # v8.36.0: Support Factory AI Droid runtime alongside Claude Code
    if [[ "$OCTOPUS_HOST" == "factory" ]]; then
        if command -v droid &>/dev/null; then
            _octo_host_version_probe_attempted=true
            _host_version_output="$(_octo_host_version_output droid 2>/dev/null)" || return $?
            CLAUDE_CODE_VERSION=$(grep -m1 -oE '[0-9]+\.[0-9]+\.[0-9]+' <<< "$_host_version_output") || CLAUDE_CODE_VERSION=""
            log "INFO" "Factory AI Droid detected (v${CLAUDE_CODE_VERSION:-unknown})"
        fi
        # Factory's plugin format is interop with Claude Code — enable all modern features
        # Factory supports the full plugin API (hooks, skills, commands, agents)
        if [[ -z "$CLAUDE_CODE_VERSION" ]]; then
            # Assume latest feature parity if version can't be detected
            CLAUDE_CODE_VERSION="2.1.69"
            log "INFO" "Factory AI host: assuming feature parity with Claude Code v2.1.69"
        fi
    elif ! command -v claude &>/dev/null; then
        # Check common install locations not on PATH in non-interactive shells
        local _claude_path=""
        for _try_path in "$HOME/.local/bin/claude" "/usr/local/bin/claude" "$HOME/.claude/bin/claude"; do
            if [[ -x "$_try_path" ]]; then
                _claude_path="$_try_path"
                break
            fi
        done
        if [[ -n "$_claude_path" ]]; then
            # Add directory to PATH for this session
            export PATH="$(dirname "$_claude_path"):$PATH"
            log "INFO" "Claude Code CLI found at $_claude_path (added to PATH)"
        else
            log "WARN" "Claude Code CLI not found, using fallback mode"
            _octo_claude_worker_models
            return 1
        fi
    fi

    local _cc_cache_enabled=false _cc_cache_file="" _cc_cache_hit=false _cc_cache_dirty=false
    local _cc_bin_path="" _cc_bin_stat="" _cc_now="" _cc_ttl="${OCTOPUS_VERSION_CACHE_TTL:-3600}"
    local _cc_cached_effort_bin="" _cc_cached_effort_stat="" _cc_cached_effort_mode=""
    local _cc_cached_effort_probed="false" _cc_cached_effort_flag="false"
    if [[ "$OCTOPUS_HOST" != "factory" &&
          "${OCTOPUS_DISABLE_VERSION_CACHE:-false}" != "true" &&
          "${OCTOPUS_ARTIFACT_READ_ONLY:-false}" != "true" &&
          "${OCTOPUS_DOCTOR_STATIC:-false}" != "true" &&
          "${OCTOPUS_MODEL_READ_ONLY:-false}" != "true" &&
          -z "${OCTOPUS_TEST_VERSION:-}" ]] &&
       command -v claude &>/dev/null; then
        _cc_bin_path="$(command -v claude 2>/dev/null || true)"
        _cc_bin_stat="$(_octo_cc_bin_stat "$_cc_bin_path" 2>/dev/null || true)"
        if [[ -n "$_cc_bin_path" && -n "$_cc_bin_stat" && "$_cc_bin_path" != *"|"* && "$_cc_bin_stat" != *"|"* ]]; then
            _cc_cache_enabled=true
            _cc_cache_file="${TMPDIR:-/tmp}/octo-cc-ver-${UID:-$(id -u)}.cache"
            _cc_now="$(date +%s)"
            if [[ -f "$_cc_cache_file" && ! -L "$_cc_cache_file" && -O "$_cc_cache_file" ]]; then
                local _c_ts="" _c_path="" _c_stat="" _c_ver="" _c_eb="" _c_es="" _c_em="" _c_ep="" _c_ef=""
                IFS='|' read -r _c_ts _c_path _c_stat _c_ver _c_eb _c_es _c_em _c_ep _c_ef < "$_cc_cache_file" 2>/dev/null || true
                if [[ "$_c_ts" =~ ^[0-9]+$ && "$_cc_ttl" =~ ^[0-9]+$ ]] &&
                   (( _cc_now >= _c_ts && (_cc_now - _c_ts) <= _cc_ttl )) &&
                   [[ "$_c_path" == "$_cc_bin_path" && "$_c_stat" == "$_cc_bin_stat" ]] &&
                   [[ "$_c_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                    CLAUDE_CODE_VERSION="$_c_ver"
                    _octo_host_version_probe_attempted=true
                    _cc_cache_hit=true
                    _cc_cached_effort_bin="$_c_eb"
                    _cc_cached_effort_stat="$_c_es"
                    _cc_cached_effort_mode="$_c_em"
                    _cc_cached_effort_probed="${_c_ep:-false}"
                    _cc_cached_effort_flag="${_c_ef:-false}"
                fi
            fi
        fi
    fi

    if [[ "$_cc_cache_hit" != "true" ]] && command -v claude &>/dev/null; then
        # Get version from Claude CLI
        _octo_host_version_probe_attempted=true
        local _host_probe_status=0
        _host_version_output="$(_octo_host_version_output claude 2>/dev/null)" || _host_probe_status=$?
        if (( _host_probe_status > 0 )); then
            # A separate worker can still work. Do not start it after an interrupt.
            (( _host_probe_status > 128 )) || _octo_claude_worker_models
            return "$_host_probe_status"
        fi
        CLAUDE_CODE_VERSION=$(grep -m1 -oE '[0-9]+\.[0-9]+\.[0-9]+' <<< "$_host_version_output") || CLAUDE_CODE_VERSION=""
        _cc_cache_dirty=true
    fi

    if [[ -z "$CLAUDE_CODE_VERSION" ]]; then
        log "WARN" "Could not detect host platform version, using fallback mode"
        _octo_claude_worker_models
        return 1
    fi

    # Version history proves the interactive /effort command, not necessarily
    # the spawned CLI's --effort argv flag. Probe the configured executable's
    # help once during capability detection so dispatch never guesses.
    SUPPORTS_EFFORT_CLI_FLAG=false
    local -a _claude_capability_cmd=()
    local _claude_capability_help="" _claude_capability_timeout
    local _cc_effort_bin="" _cc_effort_stat="" _cc_effort_args="" _cc_effort_mode="" _cc_effort_probed="false"
    read -r -a _claude_capability_cmd <<< "${OCTOPUS_CLAUDE_BIN:-claude}"
    if [[ "${#_claude_capability_cmd[@]}" -gt 0 ]]; then
        _cc_effort_bin="$(command -v "${_claude_capability_cmd[0]}" 2>/dev/null || true)"
        if [[ -n "$_cc_effort_bin" ]]; then
            _cc_effort_stat="$(_octo_cc_bin_stat "$_cc_effort_bin" 2>/dev/null || true)"
        fi
        if [[ "${#_claude_capability_cmd[@]}" -gt 1 ]]; then
            _cc_effort_args="${_claude_capability_cmd[*]:1}"
        fi
    fi
    local _cc_effort_cacheable="false"
    if [[ -z "${OCTOPUS_CLAUDE_BIN:-}" || "${OCTOPUS_CLAUDE_BIN}" == "claude" ]]; then
        _cc_effort_cacheable="true"
    fi
    _cc_effort_mode="${OCTOPUS_HOST:-claude}:${_cc_effort_args}"
    if ! _octo_skip_discovery_probes &&
       [[ "${#_claude_capability_cmd[@]}" -gt 0 && -n "$_cc_effort_bin" ]]; then
        if [[ "$_cc_effort_cacheable" == "true" &&
              "$_cc_cache_hit" == "true" && "$_cc_cached_effort_probed" == "true" &&
              -n "$_cc_effort_stat" &&
              "$_cc_cached_effort_bin" == "$_cc_effort_bin" &&
              "$_cc_cached_effort_stat" == "$_cc_effort_stat" &&
              "$_cc_cached_effort_mode" == "$_cc_effort_mode" ]]; then
            SUPPORTS_EFFORT_CLI_FLAG="$_cc_cached_effort_flag"
            _cc_effort_probed="true"
        else
            local _claude_help_rc=0
            _claude_capability_timeout="$(_octo_bare_probe_timeout "${OCTOPUS_BARE_PROBE_TIMEOUT:-5}")"
            _claude_capability_help="$(unset MISTRAL_API_KEY || exit 1
                _octo_run_bare_probe_with_timeout \
                "$_claude_capability_timeout" "$_claude_capability_timeout" 0 \
                "${_claude_capability_cmd[@]}" --help 2>/dev/null)" || _claude_help_rc=$?
            if [[ "$_claude_help_rc" -eq 0 ]]; then
                if grep -c -- '--effort' <<< "$_claude_capability_help" >/dev/null 2>&1; then
                    SUPPORTS_EFFORT_CLI_FLAG=true
                fi
                if [[ "$_cc_effort_cacheable" == "true" ]]; then
                    _cc_effort_probed="true"
                    _cc_cache_dirty=true
                fi
            fi
        fi
    fi

    # Persist user-private version/capability cache (0600) on miss or updated probe.
    # Auth-dependent probes (such as --bare) are intentionally excluded from this cache.
    if [[ "$_cc_cache_enabled" == "true" && "$_cc_cache_dirty" == "true" && -n "$_cc_cache_file" &&
          "$_cc_effort_bin" != *"|"* && "$_cc_effort_stat" != *"|"* &&
          "$_cc_effort_mode" != *"|"* && "$_cc_effort_mode" != *$'\n'* ]]; then
        (
            umask 077
            _cc_cache_dir="$(dirname "$_cc_cache_file")"
            _cc_tmp="$(mktemp "${_cc_cache_dir}/.octo-cc-ver.XXXXXX")" || exit 1
            if printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "${_cc_now:-$(date +%s)}" "$_cc_bin_path" "$_cc_bin_stat" \
                "$CLAUDE_CODE_VERSION" "$_cc_effort_bin" "$_cc_effort_stat" \
                "$_cc_effort_mode" "$_cc_effort_probed" "$SUPPORTS_EFFORT_CLI_FLAG" \
                > "$_cc_tmp" && mv -f "$_cc_tmp" "$_cc_cache_file"; then
                exit 0
            else
                rm -f "$_cc_tmp" 2>/dev/null || true
                exit 1
            fi
        ) 2>/dev/null || true
    fi

    # Check for v2.1.12+ features (bash wildcards, basic task management)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.12" ">="; then
        SUPPORTS_TASK_MANAGEMENT=true
        SUPPORTS_BASH_WILDCARDS=true
    fi

    # Check for v2.1.16+ features (fork context, agent field)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.16" ">="; then
        SUPPORTS_FORK_CONTEXT=true
        SUPPORTS_AGENT_FIELD=true
    fi

    # Check for v2.1.30+ features (native token counts in Task tool results)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.30" ">="; then
        SUPPORTS_NATIVE_TASK_METRICS=true
    fi

    # Check for v2.1.32+ features (agent teams, auto memory)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.32" ">="; then
        SUPPORTS_AGENT_TEAMS=true
        SUPPORTS_AUTO_MEMORY=true
    fi

    # Check for v2.1.33+ features (persistent memory, hook events, agent type routing, agent memory, statusline API)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.33" ">="; then
        SUPPORTS_PERSISTENT_MEMORY=true
        SUPPORTS_HOOK_EVENTS=true
        SUPPORTS_AGENT_TYPE_ROUTING=true
        SUPPORTS_AGENT_MEMORY=true
        SUPPORTS_STATUSLINE_API=true
    fi

    # Check for v2.1.34+ features (stable agent teams, sandbox security, agent continuation)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.34" ">="; then
        SUPPORTS_STABLE_AGENT_TEAMS=true
        SUPPORTS_CONTINUATION=true
    fi

    # Check for v2.1.36+ features (fast mode for Opus 4.6)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.36" ">="; then
        SUPPORTS_FAST_OPUS=true
    fi

    # Check for v2.1.38+ features (Agent Teams Bridge - unified task ledger)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.38" ">="; then
        SUPPORTS_AGENT_TEAMS_BRIDGE=true
    fi

    # Check for v2.1.41+ features (auth CLI, anchor mentions, OTel speed)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.41" ">="; then
        SUPPORTS_AUTH_CLI=true
        SUPPORTS_ANCHOR_MENTIONS=true
        SUPPORTS_OTEL_SPEED=true
    fi

    # Check for v2.1.42+ features (prompt cache optimization, fast startup, effort callout)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.42" ">="; then
        SUPPORTS_PROMPT_CACHE_OPT=true
        SUPPORTS_FAST_STARTUP=true
        SUPPORTS_EFFORT_CALLOUT=true
    fi

    # Check for v2.1.43+ features (enterprise backend fixes, structured outputs)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.43" ">="; then
        SUPPORTS_ENTERPRISE_FIX=true
        SUPPORTS_STRUCTURED_OUTPUTS=true
    fi

    # Check for v2.1.44+ features (stable auth refresh)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.44" ">="; then
        SUPPORTS_STABLE_AUTH=true
    fi

    # Check for v2.1.45+ features (Sonnet 4.6, per-project plugins, immediate plugin install)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.45" ">="; then
        SUPPORTS_SONNET_46=true
        SUPPORTS_PER_PROJECT_PLUGINS=true
        SUPPORTS_IMMEDIATE_PLUGIN_INSTALL=true
    fi

    # Check for v2.1.47+ features (stable bg agents, hook last_message, agent model field, deferred hooks, parallel file safety)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.47" ">="; then
        SUPPORTS_STABLE_BG_AGENTS=true
        SUPPORTS_HOOK_LAST_MESSAGE=true
        SUPPORTS_AGENT_MODEL_FIELD=true
        SUPPORTS_DEFERRED_SESSION_HOOKS=true
        SUPPORTS_PARALLEL_FILE_SAFETY=true
    fi

    # Check for v2.1.49+ features (ConfigChange hook, plugin scope fix, SDK model caps)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.49" ">="; then
        SUPPORTS_CONFIG_CHANGE_HOOK=true
        SUPPORTS_PLUGIN_SCOPE_AUTODETECT=true
        SUPPORTS_SDK_MODEL_CAPS=true
    fi

    # Check for v2.1.50+ features (worktree isolation, worktree hooks, agents CLI, fast opus 1M)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.50" ">="; then
        SUPPORTS_WORKTREE_ISOLATION=true
        SUPPORTS_WORKTREE_HOOKS=true
        SUPPORTS_AGENTS_CLI=true
        SUPPORTS_FAST_OPUS_1M=true
    fi

    # v9.50.0: worktree.bgIsolation opt-out — OCTOPUS_WORKTREE_BG_ISOLATION=false
    # disables worktree cloning for background agents (fast direct-edit runs).
    # Mirrors Claude Code's worktree.bgIsolation session flag.
    if [[ "${OCTOPUS_WORKTREE_BG_ISOLATION:-true}" == "false" ]]; then
        SUPPORTS_WORKTREE_ISOLATION=false
    fi

    # Check for v2.1.51+ features (remote control, npm registries, fast bash, disk persist, account env vars, managed settings)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.51" ">="; then
        SUPPORTS_REMOTE_CONTROL=true
        SUPPORTS_NPM_PLUGIN_REGISTRIES=true
        SUPPORTS_FAST_BASH=true
        SUPPORTS_AGGRESSIVE_DISK_PERSIST=true
        SUPPORTS_ACCOUNT_ENV_VARS=true
        SUPPORTS_MANAGED_SETTINGS_PLATFORM=true
    fi

    # Check for v2.1.59+ features (native auto-memory, agent memory GC, smart bash prefixes)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.59" ">="; then
        SUPPORTS_NATIVE_AUTO_MEMORY=true
        SUPPORTS_AGENT_MEMORY_GC=true
        SUPPORTS_SMART_BASH_PREFIXES=true
    fi

    # Check for v2.1.63+ features (HTTP hooks, shared worktree config, memory fixes, batch, MCP opt-out)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.63" ">="; then
        SUPPORTS_HTTP_HOOKS=true
        SUPPORTS_WORKTREE_SHARED_CONFIG=true
        export SUPPORTS_WORKTREE_SHARED_CONFIG  # Exported for worktree-setup.sh hook
        SUPPORTS_MEMORY_LEAK_FIXES=true
        SUPPORTS_BATCH_COMMAND=true
        SUPPORTS_MCP_OPT_OUT=true
        SUPPORTS_SKILL_CACHE_RESET=true
    fi

    # Check for v2.1.66+ features (reduced error logging)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.66" ">="; then
        SUPPORTS_REDUCED_ERROR_LOGGING=true
    fi

    # Check for v2.1.68+ features (Opus medium effort default, ultrathink, Opus 4.0/4.1 removed)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.68" ">="; then
        SUPPORTS_OPUS_MEDIUM_EFFORT=true
        SUPPORTS_ULTRATHINK=true
        SUPPORTS_OPUS_40_REMOVED=true
    fi

    # Check for v2.1.69+ features (CLAUDE_SKILL_DIR, InstructionsLoaded hook, agent fields in hooks, etc.)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.69" ">="; then
        SUPPORTS_SKILL_DIR_VAR=true
        SUPPORTS_INSTRUCTIONS_LOADED_HOOK=true
        SUPPORTS_HOOK_AGENT_FIELDS=true
        SUPPORTS_STATUSLINE_WORKTREE=true
        SUPPORTS_RELOAD_PLUGINS=true
        SUPPORTS_DISABLE_GIT_INSTRUCTIONS=true
        SUPPORTS_GIT_SUBDIR_PLUGINS=true
    fi

    # Check for v2.1.72+ features (Agent model override, effort redesign, cron disable env, parallel tool resilience)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.72" ">="; then
        SUPPORTS_AGENT_MODEL_OVERRIDE=true
        SUPPORTS_EFFORT_REDESIGN=true
        SUPPORTS_DISABLE_CRON_ENV=true
        SUPPORTS_PARALLEL_TOOL_RESILIENCE=true
    fi

    # Check for v2.1.73+ features (modelOverrides, subagent model fix, bg cleanup, skill deadlock fix)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.73" ">="; then
        SUPPORTS_MODEL_OVERRIDES=true
        SUPPORTS_SUBAGENT_MODEL_FIX=true
        SUPPORTS_BG_PROCESS_CLEANUP=true
        SUPPORTS_SKILL_DEADLOCK_FIX=true
    fi

    # Check for v2.1.74+ features (autoMemoryDirectory, full model IDs, /context, plugin-dir override)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.74" ">="; then
        SUPPORTS_AUTO_MEMORY_DIR=true
        SUPPORTS_FULL_MODEL_IDS=true
        SUPPORTS_CONTEXT_SUGGESTIONS=true
        SUPPORTS_PLUGIN_DIR_OVERRIDE=true
    fi

    if version_compare "$CLAUDE_CODE_VERSION" "2.1.76" ">="; then
        SUPPORTS_MCP_ELICITATION=true
        SUPPORTS_WORKTREE_SPARSE_PATHS=true
        SUPPORTS_EFFORT_COMMAND=true
        SUPPORTS_BG_PARTIAL_RESULTS=true
        SUPPORTS_POST_COMPACT_HOOK=true
        SUPPORTS_ELICITATION_HOOKS=true
    fi

    # Check for v2.1.77+ features (allowRead sandbox, /copy N, compound bash fix, resume truncation fix,
    #   PreToolUse deny priority, SendMessage auto-resume, Agent resume param removed, plugin validate,
    #   /fork→/branch rename, bg bash 5GB kill)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.77" ">="; then
        SUPPORTS_ALLOW_READ_SANDBOX=true
        SUPPORTS_COPY_INDEX=true
        SUPPORTS_COMPOUND_BASH_PERMISSION_FIX=true
        SUPPORTS_RESUME_TRUNCATION_FIX=true
        SUPPORTS_PRETOOLUSE_DENY_PRIORITY=true
        SUPPORTS_SENDMESSAGE_AUTO_RESUME=true
        SUPPORTS_AGENT_NO_RESUME_PARAM=true
        SUPPORTS_PLUGIN_VALIDATE_FRONTMATTER=true
        SUPPORTS_BRANCH_COMMAND=true
        SUPPORTS_BG_BASH_5GB_KILL=true
    fi

    # Check for v2.1.78+ features (StopFailure hook, CLAUDE_PLUGIN_DATA, agent effort/maxTurns/disallowedTools)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.78" ">="; then
        SUPPORTS_STOP_FAILURE_HOOK=true
        SUPPORTS_PLUGIN_DATA_DIR=true
        SUPPORTS_AGENT_EFFORT=true
    fi

    # Check for v2.1.80+ features (effort frontmatter, rate_limits statusline field)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.80" ">="; then
        SUPPORTS_SKILL_EFFORT=true
        SUPPORTS_RATE_LIMIT_STATUSLINE=true
    fi

    # Check for v2.1.83+ features (CwdChanged/FileChanged hooks, managed-settings.d/, env scrub, initialPrompt)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.83" ">="; then
        SUPPORTS_CWD_CHANGED_HOOK=true
        SUPPORTS_FILE_CHANGED_HOOK=true
        SUPPORTS_MANAGED_SETTINGS_D=true
        SUPPORTS_ENV_SCRUB=true
        SUPPORTS_AGENT_INITIAL_PROMPT=true
        SUPPORTS_TASKOUTPUT_DEPRECATED=true
    fi

    # Check for v2.1.84+ features (TaskCreated hook, paths: frontmatter, userConfig)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.84" ">="; then
        SUPPORTS_TASK_CREATED_HOOK=true
        SUPPORTS_SKILL_PATHS=true
        SUPPORTS_USER_CONFIG=true
    fi

    # Check for v2.1.85+ features (conditional if on hooks, PreToolUse answering AskUserQuestion)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.85" ">="; then
        SUPPORTS_HOOK_CONDITIONAL_IF=true
        SUPPORTS_HOOK_ASK_ANSWER=true
    fi

    # Check for v2.1.86+ features (skill description 250 char cap)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.86" ">="; then
        SUPPORTS_SKILL_DESC_250=true
    fi

    # Check for v2.1.87+ features (--bare flag, model capability env vars, console auth, worktree HTTP hooks)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.87" ">="; then
        SUPPORTS_BARE_FLAG=true
        SUPPORTS_MODEL_CAP_ENV_VARS=true
        SUPPORTS_CONSOLE_AUTH=true
        SUPPORTS_WORKTREE_HTTP_HOOKS=true
    fi

    # Check for v2.1.88+ features (deep link expansion to 5K chars)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.88" ">="; then
        SUPPORTS_DEEP_LINK_5K=true
    fi

    # Check for v2.1.89+ features (session ID header, PermissionDenied hook, defer permission, NO_FLICKER)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.89" ">="; then
        SUPPORTS_SESSION_ID_HEADER=true
        SUPPORTS_PERMISSION_DENIED_HOOK=true
        SUPPORTS_DEFER_PERMISSION=true
        SUPPORTS_NO_FLICKER=true
    fi

    # Check for v2.1.90+ features (marketplace offline mode)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.90" ">="; then
        SUPPORTS_MARKETPLACE_OFFLINE=true
    fi

    # Check for v2.1.91+ features (plugin executables, MCP result size, disable skill shell, multiline deep links)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.91" ">="; then
        SUPPORTS_PLUGIN_EXECUTABLES=true
        SUPPORTS_MCP_RESULT_SIZE=true
        SUPPORTS_DISABLE_SKILL_SHELL=true
        SUPPORTS_MULTILINE_DEEP_LINKS=true
    fi

    # Check for v2.1.94+ features (keep-coding-instructions, session title hook, skill name invocation, default effort high)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.94" ">="; then
        SUPPORTS_KEEP_CODING_INSTRUCTIONS=true
        SUPPORTS_SESSION_TITLE_HOOK=true
        SUPPORTS_SKILL_NAME_INVOCATION=true
        SUPPORTS_DEFAULT_EFFORT_HIGH=true
    fi

    # Check for v2.1.97+ features (statusline refreshInterval)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.97" ">="; then
        SUPPORTS_STATUSLINE_REFRESH_INTERVAL=true
    fi

    # Check for v2.1.98+ features (exclude dynamic prompt, Perforce mode, Monitor tool, TRACEPARENT)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.98" ">="; then
        SUPPORTS_EXCLUDE_DYNAMIC_PROMPT=true
        SUPPORTS_PERFORCE_MODE=true
        SUPPORTS_MONITOR_TOOL=true
        SUPPORTS_TRACEPARENT=true
    fi

    # Check for v2.1.101+ features (settings resilience, OS CA certs, auto cloud env)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.101" ">="; then
        SUPPORTS_SETTINGS_RESILIENCE=true
        SUPPORTS_OS_CA_CERTS=true
        SUPPORTS_AUTO_CLOUD_ENV=true
    fi

    # v9.23: Claude Code v2.1.105+ (blockable PreCompact, plugin monitors, worktree path reuse, MCP truncate recipes)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.105" ">="; then
        SUPPORTS_PRECOMPACT_BLOCKING=true
        SUPPORTS_PLUGIN_MONITORS=true
        SUPPORTS_ENTER_WORKTREE_PATH=true
        SUPPORTS_MCP_TRUNCATE_RECIPES=true
    fi

    # v9.23: Claude Code v2.1.108+ (1-hour prompt cache, session recap, built-in slash via Skill)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.108" ">="; then
        SUPPORTS_PROMPT_CACHE_1H=true
        SUPPORTS_SESSION_RECAP=true
        SUPPORTS_BUILTIN_SLASH_VIA_SKILL=true
    fi

    # v9.23: Claude Code v2.1.110+ (TaskCreated hook, PermissionRequest re-check, PreToolUse ctx on fail, TUI, OTel raw bodies, PowerShell)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.110" ">="; then
        SUPPORTS_TASKCREATED_HOOK=true
        SUPPORTS_PERMISSIONREQ_RECHECK=true
        SUPPORTS_PRETOOL_CTX_ON_FAIL=true
        SUPPORTS_TUI_FULLSCREEN=true
        SUPPORTS_OTEL_RAW_BODIES=true
        SUPPORTS_POWERSHELL_TOOL=true
    fi

    # v9.23: Claude Code v2.1.111+ (Opus 4.7 + xhigh effort, auto mode GA, /ultrareview)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.111" ">="; then
        SUPPORTS_XHIGH_EFFORT=true
        SUPPORTS_OPUS_4_7=true
        SUPPORTS_AUTO_MODE_GA=true
        SUPPORTS_ULTRAREVIEW=true
    fi

    # v9.36: Claude Code v2.1.126+ (gateway models, project purge, skill activation trigger telemetry)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.126" ">="; then
        SUPPORTS_GATEWAY_MODEL_DISCOVERY=true
        SUPPORTS_PROJECT_PURGE=true
        SUPPORTS_SKILL_ACTIVATED_OTEL_TRIGGER=true
    fi

    # v9.36: Claude Code v2.1.128+ (plugin zip loading, MCP diagnostics, init.plugin_errors)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.128" ">="; then
        SUPPORTS_PLUGIN_ZIP_DIR=true
        SUPPORTS_MCP_TOOL_COUNTS=true
        SUPPORTS_MCP_WORKSPACE_RESERVED=true
        SUPPORTS_LOCAL_SETTINGS_SUGGESTIONS=true
        SUPPORTS_SUBPROCESS_OTEL_SCRUB=true
        SUPPORTS_INIT_PLUGIN_ERRORS=true
        SUPPORTS_PARALLEL_SHELL_READONLY_RESILIENCE=true
        SUPPORTS_PLUGIN_UPDATE_NPM=true
    fi

    # v9.36: Claude Code v2.1.129+ (plugin URL loading, skillOverrides, gateway discovery opt-in)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.129" ">="; then
        SUPPORTS_PLUGIN_URL=true
        SUPPORTS_FORCE_SYNC_OUTPUT=true
        SUPPORTS_PACKAGE_MANAGER_AUTO_UPDATE=true
        SUPPORTS_EXPERIMENTAL_MANIFEST_KEYS=true
        SUPPORTS_GATEWAY_MODEL_DISCOVERY_OPT_IN=true
        SUPPORTS_SKILL_OVERRIDES=true
        SUPPORTS_PR_COUNT_MCP_OTEL=true
    fi

    # v9.37: Claude Code v2.1.132+ (session ID exposed to Bash tool subprocess env)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.132" ">="; then
        SUPPORTS_BASH_SESSION_ID_ENV=true
    fi

    # v9.42: Claude Code v2.1.154+ (Opus 4.8, dynamic workflows, lean prompt default)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.154" ">="; then
        SUPPORTS_OPUS_4_8=true
        SUPPORTS_DYNAMIC_WORKFLOWS=true
        SUPPORTS_LEAN_SYSTEM_PROMPT_DEFAULT=true
    fi

    # v9.42: Claude Code v2.1.157+ (skills autoload, agent settings, worktree switching, richer OTel)
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.157" ">="; then
        SUPPORTS_AGENT_SETTINGS_AGENT_FIELD=true
        SUPPORTS_SKILLS_AUTO_PLUGIN_LOAD=true
        SUPPORTS_ENTER_WORKTREE_SWITCH=true
        SUPPORTS_TOOL_DECISION_PARAMS_OTEL=true
    fi

    # Claude Code v2.1.197+ adds the Sonnet 5 model alias/catalog.
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.197" ">="; then
        SUPPORTS_SONNET_5=true
    fi

    # Claude Code v2.1.219+ adds Opus 5 and makes it the current Opus alias.
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.219" ">="; then
        SUPPORTS_OPUS_5=true
    fi

    if version_compare "$CLAUDE_CODE_VERSION" "2.1.280" ">="; then
        SUPPORTS_OPUS_5_5=true
    fi

    if version_compare "$CLAUDE_CODE_VERSION" "2.1.284" ">="; then
        SUPPORTS_SONNET_5_5=true
    fi

    # Claude Code v2.1.354+ adds Opus 5.6 and Sonnet 5.6.
    if version_compare "$CLAUDE_CODE_VERSION" "2.1.354" ">="; then
        SUPPORTS_CLAUDE_5_6=true
    fi
    _octo_claude_worker_models

    log "INFO" "Claude Code v$CLAUDE_CODE_VERSION detected"
    log "INFO" "Task Management: $SUPPORTS_TASK_MANAGEMENT | Fork Context: $SUPPORTS_FORK_CONTEXT | Agent Teams: $SUPPORTS_AGENT_TEAMS"
    log "INFO" "Persistent Memory: $SUPPORTS_PERSISTENT_MEMORY | Hook Events: $SUPPORTS_HOOK_EVENTS | Agent Type Routing: $SUPPORTS_AGENT_TYPE_ROUTING"
    log "INFO" "Stable Agent Teams: $SUPPORTS_STABLE_AGENT_TEAMS | Agent Memory: $SUPPORTS_AGENT_MEMORY | Fast Opus: $SUPPORTS_FAST_OPUS"
    log "INFO" "Native Task Metrics: $SUPPORTS_NATIVE_TASK_METRICS | Agent Teams Bridge: $SUPPORTS_AGENT_TEAMS_BRIDGE"
    log "INFO" "Auth CLI: $SUPPORTS_AUTH_CLI | Anchor Mentions: $SUPPORTS_ANCHOR_MENTIONS | OTel Speed: $SUPPORTS_OTEL_SPEED"
    log "INFO" "Prompt Cache Opt: $SUPPORTS_PROMPT_CACHE_OPT | Enterprise Fix: $SUPPORTS_ENTERPRISE_FIX | Stable Auth: $SUPPORTS_STABLE_AUTH"
    log "INFO" "Sonnet 4.6: $SUPPORTS_SONNET_46 | Per-Project Plugins: $SUPPORTS_PER_PROJECT_PLUGINS"
    log "INFO" "Stable BG Agents: $SUPPORTS_STABLE_BG_AGENTS | Hook Last Message: $SUPPORTS_HOOK_LAST_MESSAGE | Agent Model Field: $SUPPORTS_AGENT_MODEL_FIELD"
    log "INFO" "ConfigChange Hook: $SUPPORTS_CONFIG_CHANGE_HOOK | Plugin Scope Auto: $SUPPORTS_PLUGIN_SCOPE_AUTODETECT | SDK Model Caps: $SUPPORTS_SDK_MODEL_CAPS"
    log "INFO" "Worktree Isolation: $SUPPORTS_WORKTREE_ISOLATION | Worktree Hooks: $SUPPORTS_WORKTREE_HOOKS | Agents CLI: $SUPPORTS_AGENTS_CLI | Fast Opus 1M: $SUPPORTS_FAST_OPUS_1M"
    log "INFO" "Remote Control: $SUPPORTS_REMOTE_CONTROL | NPM Registries: $SUPPORTS_NPM_PLUGIN_REGISTRIES | Fast Bash: $SUPPORTS_FAST_BASH | Disk Persist: $SUPPORTS_AGGRESSIVE_DISK_PERSIST"
    log "INFO" "Native Auto-Memory: $SUPPORTS_NATIVE_AUTO_MEMORY | Agent Memory GC: $SUPPORTS_AGENT_MEMORY_GC | Smart Bash Prefixes: $SUPPORTS_SMART_BASH_PREFIXES"
    log "INFO" "HTTP Hooks: $SUPPORTS_HTTP_HOOKS | Shared WT Config: $SUPPORTS_WORKTREE_SHARED_CONFIG | Batch: $SUPPORTS_BATCH_COMMAND | MCP Opt-Out: $SUPPORTS_MCP_OPT_OUT"
    log "INFO" "Continuation: $SUPPORTS_CONTINUATION | Skill Cache Reset: $SUPPORTS_SKILL_CACHE_RESET"
    log "INFO" "Opus Medium Effort: $SUPPORTS_OPUS_MEDIUM_EFFORT | Ultrathink: $SUPPORTS_ULTRATHINK | Opus 4.0 Removed: $SUPPORTS_OPUS_40_REMOVED"
    log "INFO" "Skill Dir Var: $SUPPORTS_SKILL_DIR_VAR | Instructions Hook: $SUPPORTS_INSTRUCTIONS_LOADED_HOOK | Hook Agent Fields: $SUPPORTS_HOOK_AGENT_FIELDS"
    log "INFO" "Statusline Worktree: $SUPPORTS_STATUSLINE_WORKTREE | Reload Plugins: $SUPPORTS_RELOAD_PLUGINS | Disable Git Instructions: $SUPPORTS_DISABLE_GIT_INSTRUCTIONS"
    log "INFO" "Agent Model Override: $SUPPORTS_AGENT_MODEL_OVERRIDE | Effort Redesign: $SUPPORTS_EFFORT_REDESIGN | Disable Cron Env: $SUPPORTS_DISABLE_CRON_ENV"
    log "INFO" "Model Overrides: $SUPPORTS_MODEL_OVERRIDES | Subagent Model Fix: $SUPPORTS_SUBAGENT_MODEL_FIX | Parallel Tool Resilience: $SUPPORTS_PARALLEL_TOOL_RESILIENCE"
    log "INFO" "BG Process Cleanup: $SUPPORTS_BG_PROCESS_CLEANUP | Skill Deadlock Fix: $SUPPORTS_SKILL_DEADLOCK_FIX"
    log "INFO" "Auto Memory Dir: $SUPPORTS_AUTO_MEMORY_DIR | Full Model IDs: $SUPPORTS_FULL_MODEL_IDS | Context Suggestions: $SUPPORTS_CONTEXT_SUGGESTIONS"
    log "INFO" "Plugin Dir Override: $SUPPORTS_PLUGIN_DIR_OVERRIDE | MCP Elicitation: $SUPPORTS_MCP_ELICITATION | Worktree Sparse Paths: $SUPPORTS_WORKTREE_SPARSE_PATHS"
    log "INFO" "Effort Command: $SUPPORTS_EFFORT_COMMAND | BG Partial Results: $SUPPORTS_BG_PARTIAL_RESULTS"
    log "INFO" "Allow Read Sandbox: $SUPPORTS_ALLOW_READ_SANDBOX | SendMessage Auto Resume: $SUPPORTS_SENDMESSAGE_AUTO_RESUME | Agent No Resume Param: $SUPPORTS_AGENT_NO_RESUME_PARAM"
    log "INFO" "Plugin Validate Frontmatter: $SUPPORTS_PLUGIN_VALIDATE_FRONTMATTER | Branch Command: $SUPPORTS_BRANCH_COMMAND | BG Bash 5GB Kill: $SUPPORTS_BG_BASH_5GB_KILL"
    log "INFO" "StopFailure Hook: $SUPPORTS_STOP_FAILURE_HOOK | Plugin Data Dir: $SUPPORTS_PLUGIN_DATA_DIR | Agent Effort: $SUPPORTS_AGENT_EFFORT"
    log "INFO" "CwdChanged Hook: $SUPPORTS_CWD_CHANGED_HOOK | FileChanged Hook: $SUPPORTS_FILE_CHANGED_HOOK | Managed Settings.d: $SUPPORTS_MANAGED_SETTINGS_D"
    log "INFO" "Env Scrub: $SUPPORTS_ENV_SCRUB | Agent Initial Prompt: $SUPPORTS_AGENT_INITIAL_PROMPT"
    log "INFO" "PostCompact Hook: $SUPPORTS_POST_COMPACT_HOOK | Elicitation Hooks: $SUPPORTS_ELICITATION_HOOKS"
    log "INFO" "Bare Flag: $SUPPORTS_BARE_FLAG | Model Cap Env Vars: $SUPPORTS_MODEL_CAP_ENV_VARS | Console Auth: $SUPPORTS_CONSOLE_AUTH"
    log "INFO" "Worktree HTTP Hooks: $SUPPORTS_WORKTREE_HTTP_HOOKS | Session ID Header: $SUPPORTS_SESSION_ID_HEADER | Deep Link 5K: $SUPPORTS_DEEP_LINK_5K"
    log "INFO" "Marketplace Offline: $SUPPORTS_MARKETPLACE_OFFLINE | Plugin Executables: $SUPPORTS_PLUGIN_EXECUTABLES | MCP Result Size: $SUPPORTS_MCP_RESULT_SIZE"
    log "INFO" "Disable Skill Shell: $SUPPORTS_DISABLE_SKILL_SHELL | Multiline Deep Links: $SUPPORTS_MULTILINE_DEEP_LINKS"
    log "INFO" "PermissionDenied Hook: $SUPPORTS_PERMISSION_DENIED_HOOK | Defer Permission: $SUPPORTS_DEFER_PERMISSION | NO_FLICKER: $SUPPORTS_NO_FLICKER"
    log "INFO" "Keep Coding Instructions: $SUPPORTS_KEEP_CODING_INSTRUCTIONS | Session Title Hook: $SUPPORTS_SESSION_TITLE_HOOK | Skill Name Invocation: $SUPPORTS_SKILL_NAME_INVOCATION"
    log "INFO" "Default Effort High: $SUPPORTS_DEFAULT_EFFORT_HIGH | Statusline Refresh Interval: $SUPPORTS_STATUSLINE_REFRESH_INTERVAL"
    log "INFO" "Exclude Dynamic Prompt: $SUPPORTS_EXCLUDE_DYNAMIC_PROMPT | Perforce Mode: $SUPPORTS_PERFORCE_MODE | Monitor Tool: $SUPPORTS_MONITOR_TOOL | Traceparent: $SUPPORTS_TRACEPARENT"
    log "INFO" "Settings Resilience: $SUPPORTS_SETTINGS_RESILIENCE | OS CA Certs: $SUPPORTS_OS_CA_CERTS | Auto Cloud Env: $SUPPORTS_AUTO_CLOUD_ENV"
    log "INFO" "Gateway Models: $SUPPORTS_GATEWAY_MODEL_DISCOVERY | Project Purge: $SUPPORTS_PROJECT_PURGE | Skill OTel Trigger: $SUPPORTS_SKILL_ACTIVATED_OTEL_TRIGGER"
    log "INFO" "Plugin Zip Dir: $SUPPORTS_PLUGIN_ZIP_DIR | MCP Tool Counts: $SUPPORTS_MCP_TOOL_COUNTS | MCP Workspace Reserved: $SUPPORTS_MCP_WORKSPACE_RESERVED"
    log "INFO" "Local Settings Suggestions: $SUPPORTS_LOCAL_SETTINGS_SUGGESTIONS | Subprocess OTEL Scrub: $SUPPORTS_SUBPROCESS_OTEL_SCRUB | Init Plugin Errors: $SUPPORTS_INIT_PLUGIN_ERRORS"
    log "INFO" "Plugin URL: $SUPPORTS_PLUGIN_URL | Force Sync Output: $SUPPORTS_FORCE_SYNC_OUTPUT | Package Manager Auto Update: $SUPPORTS_PACKAGE_MANAGER_AUTO_UPDATE"
    log "INFO" "Experimental Manifest Keys: $SUPPORTS_EXPERIMENTAL_MANIFEST_KEYS | Gateway Discovery Opt-in: $SUPPORTS_GATEWAY_MODEL_DISCOVERY_OPT_IN | Skill Overrides: $SUPPORTS_SKILL_OVERRIDES"
    log "INFO" "Bash Session ID Env: $SUPPORTS_BASH_SESSION_ID_ENV"
    log "INFO" "Opus 4.8: $SUPPORTS_OPUS_4_8 | Dynamic Workflows: $SUPPORTS_DYNAMIC_WORKFLOWS | Lean Prompt Default: $SUPPORTS_LEAN_SYSTEM_PROMPT_DEFAULT"
    log "INFO" "Agent Settings Agent Field: $SUPPORTS_AGENT_SETTINGS_AGENT_FIELD | Skills Auto Plugin Load: $SUPPORTS_SKILLS_AUTO_PLUGIN_LOAD | EnterWorktree Switch: $SUPPORTS_ENTER_WORKTREE_SWITCH | Tool Decision Params OTel: $SUPPORTS_TOOL_DECISION_PARAMS_OTEL"
    log "INFO" "Sonnet 5: $SUPPORTS_SONNET_5 | Sonnet 5.5: $SUPPORTS_SONNET_5_5 | Opus 5: $SUPPORTS_OPUS_5 | Opus 5.5: $SUPPORTS_OPUS_5_5 | Claude 5.6: $SUPPORTS_CLAUDE_5_6"

    # v8.29.0: Context window control
    OCTOPUS_CONTEXT_WINDOW="${OCTOPUS_CONTEXT_WINDOW:-auto}"
    if [[ "$OCTOPUS_CONTEXT_WINDOW" == "standard" && "$SUPPORTS_FAST_OPUS_1M" == "true" ]]; then
        export CLAUDE_CODE_DISABLE_1M_CONTEXT=1
        log "INFO" "1M context window disabled by OCTOPUS_CONTEXT_WINDOW=standard"
    elif [[ "$OCTOPUS_CONTEXT_WINDOW" == "auto" ]]; then
        # auto: let Claude Code decide based on model and mode
        unset CLAUDE_CODE_DISABLE_1M_CONTEXT 2>/dev/null || true
    fi

    # v8.34.0: Disable built-in git instructions to save ~2K tokens (v2.1.69+)
    if [[ "$SUPPORTS_DISABLE_GIT_INSTRUCTIONS" == "true" ]]; then
        export CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1
        log "INFO" "Built-in git instructions disabled (SUPPORTS_DISABLE_GIT_INSTRUCTIONS)"
    fi

    # v9.19.0: --bare flag for subprocess synthesis (CC v2.1.87+)
    # Skips hooks/LSP/plugin sync when running claude -p subprocesses, reducing latency.
    # CC v2.1.114 regression (#288): --bare breaks subprocess auth on some installs,
    # causing "Not logged in" exits with exit code 0. Runtime-probe before enabling,
    # and honour OCTOPUS_DISABLE_BARE=1 opt-out. Never cache auth-dependent state.
    _BARE_OPT=""
    if [[ "$SUPPORTS_BARE_FLAG" == "true" && "${OCTOPUS_DISABLE_BARE:-0}" != "1" ]]; then
        # Quick bounded auth probe: a CLI waiting on Keychain, auth, or hooks
        # must not wedge unrelated commands such as `octopus dev` or `status`.
        local _bare_probe="" _bare_probe_rc=0
        _bare_probe=$(_octo_bare_auth_probe 2>/dev/null) || _bare_probe_rc=$?
        _bare_probe="${_bare_probe%%$'\n'*}"
        if [[ "$_bare_probe" == *"Not logged in"* || "$_bare_probe" == *"Please run /login"* ]]; then
            log "WARN" "--bare flag breaks subprocess auth on this install (issue #288) — disabled. Set OCTOPUS_DISABLE_BARE=1 to suppress this probe."
        elif [[ "$_bare_probe_rc" -ne 0 ]]; then
            log "WARN" "--bare authentication probe did not complete (exit ${_bare_probe_rc}) — disabled for this run. Set OCTOPUS_DISABLE_BARE=1 to skip it explicitly."
        else
            _BARE_OPT=" --bare"
            log "INFO" "Subprocess synthesis uses --bare flag for faster claude -p calls"
        fi
    fi
    export _BARE_OPT

    # v9.19.0: Surface 3p provider capabilities via env vars (CC v2.1.87+)
    if [[ "$SUPPORTS_MODEL_CAP_ENV_VARS" == "true" ]]; then
        # Read any ANTHROPIC_DEFAULT_*_MODEL_SUPPORTS env vars for 3p routing
        local _cap_count=0
        for _cap_var in $(env 2>/dev/null | grep '^ANTHROPIC_DEFAULT_.*_MODEL_SUPPORTS=' | cut -d= -f1); do
            ((_cap_count++)) || true
        done
        if [[ $_cap_count -gt 0 ]]; then
            log "INFO" "3P model capabilities: ${_cap_count} ANTHROPIC_DEFAULT_*_MODEL_SUPPORTS env vars detected"
        fi
    fi

    # v8.5: Detect /fast toggle after version detection
    detect_fast_mode
    log "INFO" "User /fast mode: $USER_FAST_MODE"

    return 0
}

# ═══════════════════════════════════════════════════════════════════════════════
# ENTERPRISE BACKEND DETECTION (v8.16 - Claude Code v2.1.42+)
# Detects whether Claude Code is running on an enterprise backend
# (AWS Bedrock, Google Vertex AI, or Anthropic Foundry)
# ═══════════════════════════════════════════════════════════════════════════════

detect_enterprise_backend() {
    # Bedrock: AWS credentials + region
    if [[ -n "${AWS_BEDROCK_REGION:-}" ]] || [[ -n "${AWS_REGION:-}" && -n "${AWS_ACCESS_KEY_ID:-}" ]]; then
        OCTOPUS_BACKEND="bedrock"
        OCTOPUS_AUTH_REFRESH_INTERVAL="${OCTOPUS_AUTH_REFRESH_INTERVAL:-150}"
        log "INFO" "Enterprise backend detected: AWS Bedrock (auth refresh: ${OCTOPUS_AUTH_REFRESH_INTERVAL}s)"
        return 0
    fi

    # Vertex: GCP project
    if [[ -n "${GOOGLE_CLOUD_PROJECT:-}" ]] || [[ -n "${VERTEX_PROJECT:-}" ]]; then
        OCTOPUS_BACKEND="vertex"
        log "INFO" "Enterprise backend detected: Google Vertex AI"
        return 0
    fi

    # Foundry: Anthropic enterprise
    if [[ -n "${ANTHROPIC_FOUNDRY_ORG:-}" ]] || [[ -n "${ANTHROPIC_FOUNDRY_BASE_URL:-}" ]]; then
        OCTOPUS_BACKEND="foundry"
        log "INFO" "Enterprise backend detected: Anthropic Foundry"
        return 0
    fi

    # Auth CLI detection (v2.1.41+): parse `claude auth status` output
    if [[ "$SUPPORTS_AUTH_CLI" == "true" ]]; then
        local auth_output
        auth_output=$(unset MISTRAL_API_KEY AIAPI_NETWORK_API_KEY || exit 1
            claude auth status 2>/dev/null || true)
        if [[ "$auth_output" == *"bedrock"* || "$auth_output" == *"Bedrock"* ]]; then
            OCTOPUS_BACKEND="bedrock"
            OCTOPUS_AUTH_REFRESH_INTERVAL="${OCTOPUS_AUTH_REFRESH_INTERVAL:-150}"
            log "INFO" "Enterprise backend detected via auth CLI: AWS Bedrock"
        elif [[ "$auth_output" == *"vertex"* || "$auth_output" == *"Vertex"* ]]; then
            OCTOPUS_BACKEND="vertex"
            log "INFO" "Enterprise backend detected via auth CLI: Google Vertex AI"
        elif [[ "$auth_output" == *"foundry"* || "$auth_output" == *"Foundry"* ]]; then
            OCTOPUS_BACKEND="foundry"
            log "INFO" "Enterprise backend detected via auth CLI: Anthropic Foundry"
        fi
    fi

    OCTOPUS_BACKEND="${OCTOPUS_BACKEND:-api}"
    log "DEBUG" "Backend: $OCTOPUS_BACKEND"
    return 0
}

# ═══════════════════════════════════════════════════════════════════════════════
# /FAST TOGGLE DETECTION (v8.5 - Claude Code v2.1.36+)
# Detects whether user has enabled /fast mode in their Claude Code session
# ═══════════════════════════════════════════════════════════════════════════════
USER_FAST_MODE="false"

detect_fast_mode() {
    # Check 1: Explicit env var from Claude Code (if exposed)
    if [[ "${CLAUDE_CODE_FAST_MODE:-}" == "true" || "${CLAUDE_CODE_FAST_MODE:-}" == "1" ]]; then
        USER_FAST_MODE="true"
        log "INFO" "/fast mode detected via CLAUDE_CODE_FAST_MODE env var"
        return 0
    fi

    # Check 2: Check Claude Code settings.json for fast mode state
    local settings_file="${HOME}/.claude/settings.json"
    if [[ -f "$settings_file" ]] && command -v jq &>/dev/null; then
        local fast_setting
        fast_setting=$(jq -r '.preferences.fastMode // .fastMode // false' "$settings_file" 2>/dev/null) || fast_setting="false"
        if [[ "$fast_setting" == "true" ]]; then
            USER_FAST_MODE="true"
            log "INFO" "/fast mode detected via settings.json"
            return 0
        fi
    fi

    # Check 3: Check local project settings
    local local_settings="${HOME}/.claude/projects/$(pwd | tr '/' '-')/settings.json"
    if [[ -f "$local_settings" ]] && command -v jq &>/dev/null; then
        local fast_local
        fast_local=$(jq -r '.preferences.fastMode // .fastMode // false' "$local_settings" 2>/dev/null) || fast_local="false"
        if [[ "$fast_local" == "true" ]]; then
            USER_FAST_MODE="true"
            log "INFO" "/fast mode detected via project settings"
            return 0
        fi
    fi

    USER_FAST_MODE="false"
    return 0
}

# Check if a provider is healthy (CLI available + credentials present)
# Returns 0 if healthy, 1 if unhealthy. Prints diagnostic to stderr.
_commandcode_auth_mode() {
    local cc_bin="${OCTOPUS_COMMANDCODE_BIN:-}"
    if [[ -z "$cc_bin" ]]; then
        if command -v command-code >/dev/null 2>&1; then
            cc_bin="command-code"
        elif command -v cmd >/dev/null 2>&1; then
            cc_bin="cmd"
        else
            printf '%s\n' "missing"
            return 1
        fi
    fi
    if [[ -n "${COMMAND_CODE_API_KEY:-}" ]]; then
        printf '%s\n' "api-key"
        return 0
    fi
    # Health probes run before dispatch filtering. Keep other seats' keys in the parent.
    if (unset MISTRAL_API_KEY AIAPI_NETWORK_API_KEY && "$cc_bin" status --json) >/dev/null 2>&1; then
        printf '%s\n' "cli"
        return 0
    fi
    printf '%s\n' "none"
    return 1
}

check_provider_health() {
    local provider="$1"
    local resolved_model="${2:-}"
    local errors=0

    if declare -f octo_provider_allowed >/dev/null 2>&1 && ! octo_provider_allowed "$provider"; then
        echo "$provider: disabled by provider allowlist" >&2
        return 1
    fi

    case "$provider" in
        codex)
            if ! command -v codex &>/dev/null; then
                echo "codex CLI not found in PATH" >&2
                return 1
            fi
            # Check for either OAuth or API key
            if [[ -z "${OPENAI_API_KEY:-}" ]]; then
                # Try resolving from profile/.env before failing
                resolve_provider_env "OPENAI_API_KEY" 2>/dev/null
            fi
            if [[ -z "${OPENAI_API_KEY:-}" ]]; then
                # Check if OAuth is configured via auth.json (codex auth status was removed in v0.114)
                if [[ ! -f "${HOME}/.codex/auth.json" ]]; then
                    echo "codex: no OPENAI_API_KEY and no ~/.codex/auth.json (run: codex auth)" >&2
                    return 1
                fi
            fi
            ;;
        commandcode)
            local cc_bin="${OCTOPUS_COMMANDCODE_BIN:-}"
            if [[ -z "$cc_bin" ]]; then
                if command -v command-code >/dev/null 2>&1; then
                    cc_bin="command-code"
                elif command -v cmd >/dev/null 2>&1; then
                    cc_bin="cmd"
                fi
            fi
            if [[ -z "$cc_bin" ]] || ! { [[ -x "$cc_bin" ]] || command -v "$cc_bin" >/dev/null 2>&1; }; then
                echo "commandcode CLI is not executable or not found" >&2
                return 1
            fi
            if [[ -z "${COMMAND_CODE_API_KEY:-}" ]]; then
                resolve_provider_env "COMMAND_CODE_API_KEY" 2>/dev/null || true
            fi
            _commandcode_auth_mode >/dev/null || {
                echo "commandcode: no API key or authenticated CLI session" >&2
                return 1
            }
            ;;
        agy|antigravity)
            if ! command -v agy &>/dev/null; then
                echo "agy CLI not found in PATH" >&2
                return 1
            fi
            ;;
        claude)
            if ! command -v claude &>/dev/null; then
                echo "claude CLI not found in PATH" >&2
                return 1
            fi
            ;;
        perplexity)
            if [[ -z "${PERPLEXITY_API_KEY:-}" ]]; then
                echo "perplexity: PERPLEXITY_API_KEY not set" >&2
                return 1
            fi
            ;;
        openrouter)
            if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
                echo "openrouter: OPENROUTER_API_KEY not set" >&2
                return 1
            fi
            ;;
        orcarouter)
            if [[ -z "${ORCAROUTER_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
                resolve_provider_env "ORCAROUTER_API_KEY" 2>/dev/null || true
            fi
            if [[ -z "${ORCAROUTER_API_KEY:-}" ]]; then
                echo "orcarouter: ORCAROUTER_API_KEY not set" >&2
                return 1
            fi
            ;;
        atlascloud)
            if [[ -z "${ATLASCLOUD_API_KEY:-}" ]]; then
                resolve_provider_env "ATLASCLOUD_API_KEY" 2>/dev/null
            fi
            if [[ ! "${ATLASCLOUD_API_KEY:-}" =~ [^[:space:]] ]]; then
                echo "atlascloud: ATLASCLOUD_API_KEY not set" >&2
                return 1
            fi
            local atlas_health_model="$resolved_model"
            [[ -n "$atlas_health_model" ]] || atlas_health_model="$(octo_atlascloud_model 2>/dev/null || true)"
            if ! octo_atlascloud_model "$atlas_health_model" >/dev/null; then
                echo "atlascloud: set ATLASCLOUD_MODEL or OCTOPUS_ATLASCLOUD_MODEL before dispatch" >&2
                return 1
            fi
            ;;
        cheaperinference)
            if [[ -z "${CHEAPER_INFERENCE_API_KEY:-}" ]]; then
                resolve_provider_env "CHEAPER_INFERENCE_API_KEY" 2>/dev/null
            fi
            if [[ ! "${CHEAPER_INFERENCE_API_KEY:-}" =~ [^[:space:]] ]]; then
                echo "cheaperinference: CHEAPER_INFERENCE_API_KEY not set" >&2
                return 1
            fi
            local ci_health_model="$resolved_model"
            [[ -n "$ci_health_model" ]] || ci_health_model="$(octo_cheaperinference_model 2>/dev/null || true)"
            if ! octo_cheaperinference_model "$ci_health_model" >/dev/null; then
                echo "cheaperinference: set a valid CHEAPER_INFERENCE_MODEL, OCTOPUS_CHEAPERINFERENCE_MODEL, or providers.json cheaperinference.default before dispatch" >&2
                return 1
            fi
            ;;
        uberllm)
            if [[ -z "${UBERLLM_API_KEY:-}" ]]; then
                resolve_provider_env "UBERLLM_API_KEY" 2>/dev/null
            fi
            if [[ ! "${UBERLLM_API_KEY:-}" =~ [^[:space:]] ]]; then
                echo "uberllm: UBERLLM_API_KEY not set" >&2
                return 1
            fi
            local ull_health_model="$resolved_model"
            if [[ -n "$resolved_model" ]]; then
                ull_health_model="$(octo_uberllm_effective_model "$resolved_model" 2>/dev/null || true)"
                [[ "$ull_health_model" == "$resolved_model" ]] || ull_health_model=""
            else
                ull_health_model="$(octo_uberllm_effective_model 2>/dev/null || true)"
            fi
            if [[ -z "$ull_health_model" ]]; then
                echo "uberllm: set a valid UBERLLM_MODEL, OCTOPUS_UBERLLM_MODEL, or providers.json uberllm.default before dispatch" >&2
                return 1
            fi
            ;;
        aiapi-network)
            declare -f _utils_log >/dev/null 2>&1 || source "${_providers_lib_dir}/utils.sh" || return 1
            if ! command -v python3 >/dev/null 2>&1; then
                _utils_log ERROR "aiapi-network: Python 3 is required"
                return 1
            fi
            if [[ -z "${AIAPI_NETWORK_API_KEY:-}" ]]; then
                resolve_provider_env "AIAPI_NETWORK_API_KEY" 2>/dev/null
            fi
            if [[ ! "${AIAPI_NETWORK_API_KEY:-}" =~ [^[:space:]] ]]; then
                _utils_log ERROR "aiapi-network: AIAPI_NETWORK_API_KEY not set"
                return 1
            fi
            local aan_health_model="$resolved_model"
            if [[ -n "$resolved_model" ]]; then
                aan_health_model="$(octo_aiapi_network_effective_model "$resolved_model" 2>/dev/null || true)"
                [[ "$aan_health_model" == "$resolved_model" ]] || aan_health_model=""
            else
                aan_health_model="$(octo_aiapi_network_effective_model 2>/dev/null || true)"
            fi
            if [[ -z "$aan_health_model" ]]; then
                _utils_log ERROR "aiapi-network: set a valid AIAPI_NETWORK_MODEL, OCTOPUS_AIAPI_NETWORK_MODEL, or providers.json aiapi-network.default before dispatch"
                return 1
            fi
            ;;
        api-route)
            if [[ -z "${API_ROUTE_API_KEY:-}" ]]; then
                resolve_provider_env "API_ROUTE_API_KEY" 2>/dev/null
            fi
            if [[ ! "${API_ROUTE_API_KEY:-}" =~ [^[:space:]] ]]; then
                echo "api-route: API_ROUTE_API_KEY not set" >&2
                return 1
            fi
            local ci_health_model="$resolved_model"
            [[ -n "$ci_health_model" ]] || ci_health_model="$(octo_api_route_model 2>/dev/null || true)"
            if ! octo_api_route_effective_model "$ci_health_model" >/dev/null; then
                echo "api-route: set a valid API_ROUTE_MODEL, OCTOPUS_API_ROUTE_MODEL, or providers.json api-route.default before dispatch" >&2
                return 1
            fi
            ;;
        litellm)
            if [[ -z "${LITELLM_API_KEY:-}" ]]; then
                resolve_provider_env "LITELLM_API_KEY" 2>/dev/null
            fi
            if [[ ! "${LITELLM_API_KEY:-}" =~ [^[:space:]] ]]; then
                echo "litellm: LITELLM_API_KEY not set" >&2
                return 1
            fi
            if ! octo_litellm_base_url >/dev/null; then
                log ERROR "litellm: LITELLM_BASE_URL requires HTTPS, or HTTP on localhost or 127.0.0.1, without credentials"
                return 1
            fi
            local ci_health_model="$resolved_model"
            [[ -n "$ci_health_model" ]] || ci_health_model="$(octo_litellm_model 2>/dev/null || true)"
            if ! octo_litellm_effective_model "$ci_health_model" >/dev/null; then
                echo "litellm: set a valid LITELLM_MODEL, OCTOPUS_LITELLM_MODEL, or providers.json litellm.default before dispatch" >&2
                return 1
            fi
            ;;
        ollama)
            if ! command -v ollama &>/dev/null; then
                echo "ollama CLI not found in PATH" >&2
                return 1
            fi
            # Check server is running
            if ! curl -sf http://localhost:11434/api/tags &>/dev/null; then
                echo "ollama: server not running (run: ollama serve)" >&2
                return 1
            fi
            ;;
        copilot)
            if ! command -v copilot &>/dev/null; then
                echo "copilot CLI not found in PATH" >&2
                return 1
            fi
            if ! declare -f copilot_has_required_capabilities >/dev/null 2>&1 || \
               ! copilot_has_required_capabilities; then
                echo "copilot: installed CLI lacks required non-interactive flags; update Copilot CLI" >&2
                return 1
            fi
            if ! copilot_is_available; then
                echo "copilot: not authenticated (run: copilot login)" >&2
                return 1
            fi
            ;;
        qwen)
            if ! command -v qwen &>/dev/null; then
                echo "qwen CLI not found in PATH" >&2
                return 1
            fi
            # Check auth — must be a VALID source, not just a present file.
            # oco-dar: an expired oauth_creds.json (free OAuth tier EOL 2026-04-15,
            # refresh broken) must fail here, otherwise dispatch hangs on the
            # interactive browser device-auth flow.
            if declare -f qwen_auth_method >/dev/null 2>&1; then
                case "$(qwen_auth_method)" in
                    env:QWEN_API_KEY|env:OPENAI_COMPAT|oauth|config) : ;;  # usable
                    oauth-expired)
                        echo "qwen: OAuth token expired and not refreshable (free tier discontinued 2026-04-15). Set QWEN_API_KEY or configure Coding-Plan (OPENAI_API_KEY + OPENAI_BASE_URL)." >&2
                        return 1
                        ;;
                    *)
                        echo "qwen: not authenticated. Set QWEN_API_KEY or configure Coding-Plan (OPENAI_API_KEY + OPENAI_BASE_URL)." >&2
                        return 1
                        ;;
                esac
            elif [[ -n "${QWEN_API_KEY:-}" ]] || \
                 [[ -n "${OPENAI_API_KEY:-}" && -n "${OPENAI_BASE_URL:-}" ]] || \
                 [[ -f "${HOME}/.qwen/config.json" ]]; then
                :
            else
                echo "qwen: not authenticated (set QWEN_API_KEY or configure Coding-Plan)" >&2
                return 1
            fi
            ;;
        anthropic-api)
            if ! command -v python3 >/dev/null 2>&1 || ! _octo_value_has_nonwhitespace "${ANTHROPIC_API_KEY:-}"; then
                echo "anthropic-api: Python 3 and an explicit ANTHROPIC_API_KEY are required" >&2
                return 1
            fi
            ;;
        claude-sdk)
            # v9.50.0: Agent SDK seat — key is the only hard requirement; the
            # shim falls back from claude-agent to headless claude at exec time.
            if [[ -z "${CLAUDE_SDK_API_KEY:-}" ]]; then
                echo "claude-sdk: CLAUDE_SDK_API_KEY not set" >&2
                return 1
            fi
            if ! command -v claude-agent &>/dev/null && ! command -v claude &>/dev/null; then
                echo "claude-sdk: neither claude-agent (Agent SDK) nor claude CLI found in PATH" >&2
                return 1
            fi
            ;;
        grok)
            if ! command -v grok &>/dev/null; then
                echo "grok: CLI not found in PATH" >&2
                return 1
            fi
            # Auth: env XAI_API_KEY or ~/.grok/auth.json (grok login session)
            if [[ -z "${XAI_API_KEY:-}" && ! -f "${HOME}/.grok/auth.json" ]]; then
                echo "grok: not authenticated (run: grok login or set XAI_API_KEY)" >&2
                return 1
            fi
            ;;
        kimi)
            local OCTOPUS_KIMI_MODEL="${resolved_model:-${OCTOPUS_KIMI_MODEL:-default}}"
            export OCTOPUS_KIMI_MODEL
            if ! command -v kimi &>/dev/null; then
                echo "kimi: CLI not found in PATH" >&2
                return 1
            fi
            if ! declare -f kimi_configured_credential_method >/dev/null 2>&1 || \
               ! kimi_configured_credential_method >/dev/null 2>&1; then
                case "$(kimi_credential_issue 2>/dev/null || true)" in
                    model-missing)
                        echo "kimi: no model configured (run kimi and enter /login, or configure default_model and its model/provider mapping in $(kimi_config_file); OCTOPUS_KIMI_MODEL cannot create a missing Kimi model alias)" >&2
                        ;;
                    keyring-migration-required)
                        echo "kimi: legacy keyring session is unsupported (run kimi with the same KIMI_CODE_HOME and enter /login again)" >&2
                        ;;
                    vertex-adc-unsupported)
                        echo "kimi: Vertex ADC is unsupported through this integration (configure VERTEXAI_API_KEY or GOOGLE_API_KEY in the selected provider's env table in $(kimi_config_file))" >&2
                        ;;
                    config-invalid)
                        echo "kimi: invalid config (repair $(kimi_config_file); a complete default model and selected provider mapping are required)" >&2
                        ;;
                    validator-unavailable)
                        echo "kimi: config validator unavailable (reinstall or update Kimi Code so its built-in config validator is available)" >&2
                        ;;
                    oauth-invalid)
                        echo "kimi: OAuth session is missing or malformed (run kimi and enter /login again)" >&2
                        ;;
                    *)
                        echo "kimi: selected provider has no usable configured credentials (run kimi and enter /login, or update $(kimi_config_file); shell-only API keys are not read automatically)" >&2
                        ;;
                esac
                return 1
            fi
            ;;
        cursor-agent)
            if ! command -v agent &>/dev/null; then
                echo "cursor-agent: CLI not found in PATH" >&2
                return 1
            fi
            # Verify binary identity — `agent` is a generic name
            if ! declare -f _is_cursor_agent_binary >/dev/null 2>&1 || ! _is_cursor_agent_binary; then
                echo "cursor-agent: 'agent' binary is not Cursor Agent CLI" >&2
                return 1
            fi
            # Check auth: env var or Cursor session (lib/cursor-agent.sh owns the probe)
            if ! cursor_agent_is_authenticated; then
                echo "cursor-agent: not authenticated (run: agent login or set CURSOR_API_KEY)" >&2
                return 1
            fi
            ;;
        opencode)
            local opencode_health_rc=0
            command -v opencode >/dev/null 2>&1 || opencode_health_rc=1
            if [[ "$opencode_health_rc" -eq 0 ]]; then
                _octo_opencode_has_saved_login || opencode_health_rc=$?
            fi
            [[ "$opencode_health_rc" -ne 125 ]] || return 125
            if [[ "$opencode_health_rc" -ne 0 ]]; then
                declare -f _utils_log >/dev/null 2>&1 || source "${_providers_lib_dir}/utils.sh" || return 1
                _utils_log ERROR "opencode: no confirmed login (run: opencode auth login)"
                return 1
            fi
            ;;
        vibe)
            if ! command -v vibe &>/dev/null; then
                echo "vibe CLI not found in PATH" >&2
                return 1
            fi
            # Try resolving env var from profile/.env for non-interactive shells
            # (mirrors codex/gemini — keeps shell-profile-only keys from being misreported)
            if [[ -z "${MISTRAL_API_KEY:-}" ]]; then
                resolve_provider_env "MISTRAL_API_KEY" 2>/dev/null
            fi
            # Check auth: env-file with MISTRAL_API_KEY, env var, or config.toml api_key
            if ! _octo_value_has_nonwhitespace "${MISTRAL_API_KEY:-}" && \
               ! _octo_assignment_has_nonempty_value "${HOME}/.vibe/.env" "MISTRAL_API_KEY" && \
               ! _octo_assignment_has_nonempty_value "${HOME}/.vibe/config.toml" "api_key" && \
               ! _octo_vibe_keyring_has_key "${_octo_vibe_check_context:-selected}"; then
                if [[ "${_octo_vibe_check_context:-selected}" != selected ]]; then
                    echo "vibe: run /octo:setup and select Vibe to inspect its OS keyring, or set MISTRAL_API_KEY" >&2
                else
                    echo "vibe: not authenticated (run: vibe --setup or set MISTRAL_API_KEY)" >&2
                fi
                return 1
            fi
            ;;
    esac
    return 0
}

# Run health checks for all configured providers, return summary
# Usage: check_all_providers
check_all_providers() {
    local _octo_vibe_check_context=automatic
    local healthy=0 unhealthy=0
    local -a results=()

    for provider in $(octo_provider_ids health); do
        local diag
        if diag=$(check_provider_health "$provider" 2>&1); then
            results+=("  ✓ $provider")
            ((healthy++))
        else
            results+=("  ✗ $provider: $diag")
            ((unhealthy++))
        fi
    done

    echo "Provider Health Check:"
    printf '%s\n' "${results[@]}"
    echo "  ($healthy healthy, $unhealthy unavailable)"
}

# ── Extracted from orchestrate.sh (optimization sweep) ──

# ═══════════════════════════════════════════════════════════════════════════════
# OPENROUTER INTEGRATION (v4.8)
# Universal fallback using OpenRouter API (400+ models)
# ═══════════════════════════════════════════════════════════════════════════════

# Select OpenRouter model based on task type
get_openrouter_model() {
    local task_type="$1"
    local complexity="${2:-2}"

    # Apply routing preference suffix
    local routing_suffix=""
    if [[ -n "$OPENROUTER_ROUTING_OVERRIDE" ]]; then
        routing_suffix="$OPENROUTER_ROUTING_OVERRIDE"
    elif [[ "$PROVIDER_OPENROUTER_ROUTING_PREF" != "default" ]]; then
        routing_suffix=":${PROVIDER_OPENROUTER_ROUTING_PREF}"
    fi

    case "$task_type" in
        coding|review)
            case "$complexity" in
                3) echo "anthropic/claude-opus-4-6${routing_suffix}" ;;   # v8.0: Opus for premium
                1) echo "anthropic/claude-haiku${routing_suffix}" ;;
                *) echo "anthropic/claude-sonnet-4.6${routing_suffix}" ;;
            esac
            ;;
        image)
            echo "google/gemini-2.0-flash${routing_suffix}"
            ;;
        research|design)
            echo "anthropic/claude-sonnet-4.6${routing_suffix}"
            ;;
        *)
            echo "anthropic/claude-sonnet-4.6${routing_suffix}"
            ;;
    esac
}

# Execute prompt via OpenRouter API
execute_openrouter() {
    local prompt="$1"
    local task_type="${2:-general}"
    local complexity="${3:-2}"

    if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
        log ERROR "OPENROUTER_API_KEY not set"
        return 1
    fi
    if [[ "$OPENROUTER_API_KEY" == *$'\n'* || "$OPENROUTER_API_KEY" == *$'\r'* ]]; then
        log ERROR "OPENROUTER_API_KEY contains invalid CR/LF characters"
        return 1
    fi

    local model
    model=$(get_openrouter_model "$task_type" "$complexity")

    [[ "$VERBOSE" == "true" ]] && log DEBUG "OpenRouter request: model=$model" || true

    # Build JSON payload (properly escape all special characters)
    local escaped_prompt
    escaped_prompt=$(json_escape "$prompt")

    local payload
    payload=$(cat << EOF
{
  "model": "$model",
  "messages": [
    {"role": "user", "content": "$escaped_prompt"}
  ]
}
EOF
)

    # SEC-5: Pass bearer credential via stdin curl config instead of process argv.
    local _openrouter_auth_escaped
    _openrouter_auth_escaped="${OPENROUTER_API_KEY//\\/\\\\}"
    _openrouter_auth_escaped="${_openrouter_auth_escaped//\"/\\\"}"

    local response
    response=$(printf 'header = "Authorization: Bearer %s"\n' "$_openrouter_auth_escaped" | \
        curl -s -X POST "https://openrouter.ai/api/v1/chat/completions" \
        --config - \
        -H "Content-Type: application/json" \
        -H "Connection: keep-alive" \
        -H "HTTP-Referer: https://github.com/nyldn/claude-octopus" \
        -H "X-Title: Claude Octopus" \
        -d "$payload")

    # Extract content from response (fast regex extraction)
    local content=""
    if json_extract "$response" "content"; then
        content="$REPLY"
    fi

    if [[ -z "$content" ]]; then
        # Check for error
        if [[ "$response" =~ \"error\":\{([^\}]*)\} ]]; then
            log ERROR "OpenRouter error: ${BASH_REMATCH[1]}"
            return 1
        fi
        log WARN "Empty response from OpenRouter"
        echo "$response"  # Return raw response for debugging
    else
        # Unescape the content
        echo "$content" | sed 's/\\n/\n/g; s/\\t/\t/g; s/\\"/"/g'
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# ORCAROUTER INTEGRATION
# Universal fallback via the OrcaRouter gateway (https://www.orcarouter.ai),
# which serves OpenAI-compatible /v1/chat/completions and accepts namespaced
# model IDs (anthropic/*, deepseek/*, ...).
# ═══════════════════════════════════════════════════════════════════════════════

# Select OrcaRouter model based on task type
get_orcarouter_model() {
    local task_type="$1"
    local complexity="${2:-2}"

    case "$task_type" in
        coding|review)
            case "$complexity" in
                1) echo "anthropic/claude-haiku-4.5" ;;
                *) echo "anthropic/claude-sonnet-4.6" ;;
            esac
            ;;
        image)
            echo "anthropic/claude-sonnet-4.6"
            ;;
        research|design)
            echo "anthropic/claude-sonnet-4.6"
            ;;
        *)
            echo "anthropic/claude-sonnet-4.6"
            ;;
    esac
}

# ── agy_current_model: resolve the model the Antigravity CLI will actually use ──
# agy-exec.sh runs `agy --print` with `--model default` (no --model flag) unless
# OCTOPUS_AGY_MODEL is set, so agy uses whatever is selected in its own /model UI —
# persisted to ~/.gemini/antigravity-cli/settings.json. Resolve that here so the
# council roster artifact and the activation banner record the REAL model
# (e.g. "Gemini 3.1 Pro (Low)") instead of the opaque "default", which is what makes
# a Codex+agy panel's cross-lab-vs-same-lineage status verifiable from the artifact.
# Fail-safe: purely diagnostic, never gate logic — echo "default (unresolved)" if the
# selection can't be read, and never abort a run.
agy_current_model() {
    local override="${OCTOPUS_AGY_MODEL:-}"
    if [[ -n "$override" && "$override" != "default" ]]; then
        printf '%s\n' "$override"
        return 0
    fi
    local settings="${HOME}/.gemini/antigravity-cli/settings.json"
    if [[ -f "$settings" ]] && command -v jq >/dev/null 2>&1; then
        local m
        m="$(jq -r '.model // empty' "$settings" 2>/dev/null)"
        if [[ -n "$m" ]]; then
            printf '%s\n' "$m"
            return 0
        fi
    fi
    printf '%s\n' "default (unresolved)"
}

# ── detect_providers: multi-CLI + auth detection (moved from orchestrate.sh v9.22.1) ──
detect_providers() {
    local result=""

    # Detect Codex CLI
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed codex; } && command -v codex &>/dev/null; then
        local codex_auth="none"
        if [[ -f "$HOME/.codex/auth.json" ]]; then
            codex_auth="oauth"
        elif [[ -n "${OPENAI_API_KEY:-}" ]]; then
            codex_auth="api-key"
        fi
        result="${result}codex:${codex_auth} "
    fi

    # Detect Command Code CLI
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed commandcode; } && command -v command-code >/dev/null 2>&1; then
        local commandcode_auth
        commandcode_auth="$(_commandcode_auth_mode 2>/dev/null || true)"
        [[ "$commandcode_auth" == "api-key" || "$commandcode_auth" == "cli" ]] && result="${result}commandcode:${commandcode_auth} "
    fi

    # Detect Antigravity CLI (agy)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed agy; } && command -v agy &>/dev/null; then
        result="${result}agy:cli "
    fi

    # Detect Claude CLI (always available in Claude Code context)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed claude; } && command -v claude &>/dev/null; then
        local claude_auth="oauth"
        # v8.8: Use claude auth status for reliable auth verification
        if [[ "$SUPPORTS_AUTH_CLI" == "true" ]]; then
            if (unset MISTRAL_API_KEY AIAPI_NETWORK_API_KEY && claude auth status) &>/dev/null; then
                claude_auth="verified"
            else
                claude_auth="oauth"  # Fallback: assume oauth in Claude Code context
                log "DEBUG" "claude auth status returned non-zero, assuming oauth context"
            fi
        fi
        result="${result}claude:${claude_auth} "
    fi

    # Detect OpenRouter (API key only)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed openrouter; } && [[ -n "${OPENROUTER_API_KEY:-}" ]]; then
        result="${result}openrouter:api-key "
    fi

    # Detect OrcaRouter (API key only, including ~/.env/profile resolution)
    if [[ -z "${ORCAROUTER_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
        resolve_provider_env "ORCAROUTER_API_KEY" 2>/dev/null || true
    fi
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed orcarouter; } && [[ -n "${ORCAROUTER_API_KEY:-}" ]]; then
        result="${result}orcarouter:api-key "
    fi

    # Detect generic OpenAI-compatible tool-loop provider (API key only)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed openai-compatible; } && declare -f openai_compatible_is_available >/dev/null 2>&1 && openai_compatible_is_available; then
        result="${result}openai-compatible:api-key "
    fi

    # Detect Atlas Cloud (OpenAI-compatible API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed atlascloud; }; then
        if [[ -z "${ATLASCLOUD_API_KEY:-}" ]]; then
            resolve_provider_env "ATLASCLOUD_API_KEY" 2>/dev/null
        fi
        if [[ "${ATLASCLOUD_API_KEY:-}" =~ [^[:space:]] ]] && octo_atlascloud_model >/dev/null; then
            result="${result}atlascloud:api-key "
        fi
    fi

    # Detect Cheaper Inference (OpenAI-compatible API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed cheaperinference; }; then
        if [[ -z "${CHEAPER_INFERENCE_API_KEY:-}" ]]; then
            resolve_provider_env "CHEAPER_INFERENCE_API_KEY" 2>/dev/null
        fi
        if [[ "${CHEAPER_INFERENCE_API_KEY:-}" =~ [^[:space:]] ]] && octo_cheaperinference_model >/dev/null; then
            result="${result}cheaperinference:api-key "
        fi
    fi

    # Detect UberLLM (OpenAI-compatible API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed uberllm; }; then
        if [[ -z "${UBERLLM_API_KEY:-}" ]]; then
            resolve_provider_env "UBERLLM_API_KEY" 2>/dev/null
        fi
        if [[ "${UBERLLM_API_KEY:-}" =~ [^[:space:]] ]] && octo_uberllm_effective_model >/dev/null; then
            result="${result}uberllm:api-key "
        fi
    fi

    # Detect AI API (OpenAI-compatible API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed aiapi-network; }; then
        if [[ -z "${AIAPI_NETWORK_API_KEY:-}" ]]; then
            resolve_provider_env "AIAPI_NETWORK_API_KEY" 2>/dev/null
        fi
        if command -v python3 >/dev/null 2>&1 &&
           [[ "${AIAPI_NETWORK_API_KEY:-}" =~ [^[:space:]] ]] && octo_aiapi_network_effective_model >/dev/null; then
            result="${result}aiapi-network:api-key "
        fi
    fi

    # Detect API Route (OpenAI-compatible API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed api-route; }; then
        if [[ -z "${API_ROUTE_API_KEY:-}" ]]; then
            resolve_provider_env "API_ROUTE_API_KEY" 2>/dev/null
        fi
        if [[ "${API_ROUTE_API_KEY:-}" =~ [^[:space:]] ]] && octo_api_route_effective_model >/dev/null; then
            result="${result}api-route:api-key "
        fi
    fi
    # Detect LiteLLM (self-hosted proxy URL + API key + explicit model)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed litellm; }; then
        if [[ -z "${LITELLM_API_KEY:-}" ]]; then
            resolve_provider_env "LITELLM_API_KEY" 2>/dev/null
        fi
        if [[ "${LITELLM_API_KEY:-}" =~ [^[:space:]] ]] && octo_litellm_base_url >/dev/null && octo_litellm_effective_model >/dev/null; then
            result="${result}litellm:api-key "
        fi
    fi

    # Detect Perplexity (API key only)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed perplexity; } && [[ -n "${PERPLEXITY_API_KEY:-}" ]]; then
        result="${result}perplexity:api-key "
    fi

    # Detect Ollama (CLI + server)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed ollama; } && command -v ollama &>/dev/null; then
        if curl -sf http://localhost:11434/api/tags &>/dev/null; then
            result="${result}ollama:running "
        else
            result="${result}ollama:installed "
        fi
    fi

    # Detect Copilot CLI (v9.9.0)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed copilot; } && command -v copilot &>/dev/null; then
        local copilot_auth="none"
        if [[ -n "${COPILOT_GITHUB_TOKEN:-}" ]]; then
            copilot_auth="pat"
        elif [[ -n "${GH_TOKEN:-}" ]] || [[ -n "${GITHUB_TOKEN:-}" ]]; then
            copilot_auth="env-token"
        elif [[ -f "${HOME}/.copilot/config.json" ]]; then
            copilot_auth="keychain"
        elif command -v gh &>/dev/null && (unset MISTRAL_API_KEY AIAPI_NETWORK_API_KEY && gh auth status) &>/dev/null 2>&1; then
            copilot_auth="gh-cli"
        fi
        result="${result}copilot:${copilot_auth} "
    fi

    # Detect Qwen CLI (v9.10.0). oco-dar: report expiry-aware auth state so an
    # expired OAuth token surfaces as "oauth-expired" rather than a usable "oauth".
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed qwen; } && command -v qwen &>/dev/null; then
        local qwen_auth="none"
        if declare -f qwen_auth_method >/dev/null 2>&1; then
            case "$(qwen_auth_method)" in
                env:QWEN_API_KEY) qwen_auth="api-key" ;;
                env:OPENAI_COMPAT) qwen_auth="openai-compatible" ;;
                oauth)            qwen_auth="oauth" ;;
                oauth-unvalidated) qwen_auth="oauth-unvalidated" ;;
                oauth-expired)    qwen_auth="oauth-expired" ;;
                config)           qwen_auth="config" ;;
                *)                qwen_auth="none" ;;
            esac
        elif [[ -f "${HOME}/.qwen/oauth_creds.json" ]]; then
            qwen_auth="oauth-unvalidated"
        elif [[ -f "${HOME}/.qwen/config.json" ]]; then
            qwen_auth="config"
        elif [[ -n "${QWEN_API_KEY:-}" ]]; then
            qwen_auth="api-key"
        elif [[ -n "${OPENAI_API_KEY:-}" && -n "${OPENAI_BASE_URL:-}" ]]; then
            qwen_auth="openai-compatible"
        fi
        result="${result}qwen:${qwen_auth} "
    fi

    # Detect Cursor CLI (`agent`; Cursor subscription models)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed cursor-agent; } && declare -f _is_cursor_agent_binary >/dev/null 2>&1 && _is_cursor_agent_binary; then
        local cursor_auth="none"
        if declare -f cursor_agent_auth_method >/dev/null 2>&1; then
            cursor_auth="$(cursor_agent_auth_method)"
        fi
        result="${result}cursor-agent:${cursor_auth} "
    fi

    # Detect xAI Grok CLI (standalone grok provider)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed grok; } && declare -f grok_is_available >/dev/null 2>&1 && grok_is_available; then
        result="${result}grok:$(grok_auth_method) "
    fi

    # Detect Moonshot Kimi Code CLI
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed kimi; } && command -v kimi &>/dev/null; then
        result="${result}kimi:$(kimi_auth_method) "
    fi

    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed anthropic-api; } &&
       command -v python3 >/dev/null 2>&1 && _octo_value_has_nonwhitespace "${ANTHROPIC_API_KEY:-}"; then
        result="${result}anthropic-api:api-key "
    fi

    # Detect Claude Agent SDK seat (CLAUDE_SDK_API_KEY unlocks Opus 5 + 1M context)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed claude-sdk; } && \
       _octo_value_has_nonwhitespace "${CLAUDE_SDK_API_KEY:-}"; then
        if command -v claude-agent &>/dev/null; then
            result="${result}claude-sdk:agent-sdk "
        elif command -v claude &>/dev/null; then
            result="${result}claude-sdk:headless-fallback "
        fi
    fi

    # Detect Vibe CLI (Mistral Vibe interactive CLI)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed vibe; } && command -v vibe &>/dev/null; then
        local vibe_auth="none"
        if _octo_assignment_has_nonempty_value "${HOME}/.vibe/.env" "MISTRAL_API_KEY"; then
            vibe_auth="env-file"
        elif _octo_value_has_nonwhitespace "${MISTRAL_API_KEY:-}"; then
            vibe_auth="api-key"
        elif _octo_assignment_has_nonempty_value "${HOME}/.vibe/config.toml" "api_key"; then
            vibe_auth="config"
        fi
        result="${result}vibe:${vibe_auth} "
    fi

    # Detect OpenCode CLI (v9.11.0 — multi-provider router)
    if { ! declare -f octo_provider_allowed >/dev/null 2>&1 || octo_provider_allowed opencode; } && command -v opencode &>/dev/null; then
        local opencode_auth="none"
        if _octo_opencode_auth_store_present ||
           _octo_opencode_environment_auth_present; then
            # Discovery is local-only. A live readiness check confirms whether
            # either CLI generation actually has a usable configured login.
            opencode_auth="configured"
        fi
        result="${result}opencode:${opencode_auth} "
    fi

    # Fail gracefully with helpful message if no providers found
    if [[ -z "$result" ]]; then
        log WARN "No AI providers detected. Install at least one:"
        log WARN "  - Codex: npm i -g @openai/codex"
        log WARN "  - Antigravity (Google seat): install agy, then launch plain agy and complete browser sign-in"
        log WARN "  - Claude: Available in Claude Code context"
        log WARN "  - OpenRouter: Set OPENROUTER_API_KEY environment variable"
        log WARN "  - OrcaRouter: Set ORCAROUTER_API_KEY environment variable"
        log WARN "  - Atlas Cloud: Set ATLASCLOUD_API_KEY and ATLASCLOUD_MODEL"
        log WARN "  - Cheaper Inference: Set CHEAPER_INFERENCE_API_KEY and CHEAPER_INFERENCE_MODEL"
        log WARN "  - UberLLM: Set UBERLLM_API_KEY and UBERLLM_MODEL"
        log WARN "  - AI API (aiapi.network): Set AIAPI_NETWORK_API_KEY and AIAPI_NETWORK_MODEL"
        log WARN "  - API Route: Set API_ROUTE_API_KEY and API_ROUTE_MODEL"
        log WARN "  - LiteLLM: Set LITELLM_API_KEY, LITELLM_MODEL, and LITELLM_BASE_URL (self-hosted proxy)"
        log WARN "  - Copilot: brew install copilot-cli (zero additional cost)"
        log WARN "  - Ollama: brew install ollama (free local LLM)"
        log WARN "  - Qwen: npm i -g @qwen-code/qwen-code; set QWEN_API_KEY or configure Coding-Plan"
        log WARN "  - OpenCode: npm i -g opencode (multi-provider router)"
        echo "none:unavailable"
        return 1
    fi

    echo "$result" | xargs  # Trim whitespace
}
