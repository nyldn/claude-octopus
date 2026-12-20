#!/usr/bin/env bash
# Claude Octopus — Cloud Environment Setup Script
# Ready-to-run / ready-to-paste setup for Claude Code cloud environments
# (claude.ai/code) to enable multi-LLM workflows using canonical providers
# (Codex + Antigravity/agy + optional RTK via brew).
#
# Bash 3.2 compatible; no jq required.

set -euo pipefail

MODE="setup"
WITH_RTK=false
JSON_OUTPUT=false
CODEX_NPM_SPEC="${OCTOPUS_CODEX_NPM_SPEC:-@openai/codex@0}"

SCRIPT_NAME="${0##*/}"

usage() {
    printf '%s\n' \
        "Usage: ${SCRIPT_NAME} [OPTIONS]" \
        "" \
        "Prepare a Claude Code cloud environment (claude.ai/code) for multi-LLM" \
        "Claude Octopus workflows by installing pinned Codex CLI and verifying" \
        "canonical provider CLI availability (codex, agy) and API key presence." \
        "" \
        "Options:" \
        "  -h, --help      Show this help message and exit" \
        "  --check         Read-only inspection of CLIs and environment variables" \
        "  --dry-run       Read-only inspection plus planned install actions (no changes)" \
        "  --with-rtk      Opt-in installation of the RTK token optimizer via Homebrew (brew)" \
        "  --json          Emit machine-readable JSON status output (no jq required)" \
        "" \
        "Environment variables (configure in claude.ai/code -> environment settings):" \
        "  OPENAI_API_KEY          Required for Codex CLI (@openai/codex)" \
        "  PERPLEXITY_API_KEY      Optional: live web and CVE research (research-only)" \
        "  OPENROUTER_API_KEY      Optional: multi-model gateway fallback" \
        "  OCTOPUS_CODEX_NPM_SPEC  Optional: override pinned Codex npm spec (default: @openai/codex@0)" \
        "" \
        "Canonical Gemini provider:" \
        "  Gemini runs through the canonical \"agy\" CLI using cli-session authentication," \
        "  not the retired @google/gemini-cli npm package or raw GEMINI_API_KEY." \
        "" \
        "Network access:" \
        "  Set cloud environment network access to \"Full internet\" so npm package" \
        "  installs and external provider API calls can succeed." \
        "" \
        "Safety:" \
        "  - Read-only modes (--check, --dry-run) make zero modifications." \
        "  - Environment variable values are NEVER printed (only \"set\" or \"unset\")." \
        "  - Installer subprocesses (npm, brew) run with a strict minimal env -i" \
        "    allowlist so provider, cloud, and auth credentials cannot reach installers;" \
        "    npm runs with --ignore-scripts." \
        "  - Optional RTK installation is off by default, uses Homebrew (brew install rtk)" \
        "    only, and never pipes remote install scripts to a shell."
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --check)
            MODE="check"
            ;;
        --dry-run)
            MODE="dry-run"
            ;;
        --with-rtk)
            WITH_RTK=true
            ;;
        --json)
            JSON_OUTPUT=true
            ;;
        *)
            printf 'Error: unknown option: %s\n' "$1" >&2
            printf 'Run "%s --help" for usage.\n' "$SCRIPT_NAME" >&2
            exit 2
            ;;
    esac
    shift
done

has_control_chars() {
    local s="$1"
    local i=0 len=${#s} ch="" ord=0
    case "$s" in
        *[[:cntrl:]]*) return 0 ;;
    esac
    for ((i = 0; i < len; i++)); do
        ch="${s:i:1}"
        LC_ALL=C printf -v ord '%d' "'$ch"
        if (( ord < 32 || ord == 127 )); then
            return 0
        fi
    done
    return 1
}

case "$CODEX_NPM_SPEC" in
    -*)
        printf 'Error: invalid OCTOPUS_CODEX_NPM_SPEC (must not start with "-")\n' >&2
        exit 2
        ;;
esac

if has_control_chars "$CODEX_NPM_SPEC"; then
    printf 'Error: invalid OCTOPUS_CODEX_NPM_SPEC (must not contain control characters)\n' >&2
    exit 2
fi

has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

cli_status() {
    if has_cmd "$1"; then
        printf 'present'
    else
        printf 'missing'
    fi
}

json_escape() {
    local s="$1"
    local out="" ch="" escaped=""
    local i=0 len=0 ord=0

    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"

    case "$s" in
        *[[:cntrl:]]*) ;;
        *)
            printf '%s' "$s"
            return 0
            ;;
    esac

    len=${#s}
    for ((i = 0; i < len; i++)); do
        ch="${s:i:1}"
        case "$ch" in
            $'\b') out="${out}\\b" ;;
            $'\f') out="${out}\\f" ;;
            $'\n') out="${out}\\n" ;;
            $'\r') out="${out}\\r" ;;
            $'\t') out="${out}\\t" ;;
            *)
                LC_ALL=C printf -v ord '%d' "'$ch"
                if (( ord < 32 )); then
                    printf -v escaped '\\u%04x' "$ord"
                    out="${out}${escaped}"
                else
                    out="${out}${ch}"
                fi
                ;;
        esac
    done
    printf '%s' "$out"
}

# Report strictly "set" or "unset" — never read/echo the secret value to output.
env_status() {
    local var_name="$1"
    local val=""
    case "$var_name" in
        OPENAI_API_KEY)     val="${OPENAI_API_KEY:-}" ;;
        PERPLEXITY_API_KEY) val="${PERPLEXITY_API_KEY:-}" ;;
        OPENROUTER_API_KEY) val="${OPENROUTER_API_KEY:-}" ;;
        *)                  val="" ;;
    esac
    if [[ -n "$val" ]]; then
        printf 'set'
    else
        printf 'unset'
    fi
}

log_info() {
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        printf '%s\n' "$1" >&2
    else
        printf '%s\n' "$1"
    fi
}

# Invoke package installers inside a strict minimal env -i allowlist so
# provider, cloud, and auth credentials can never reach npm or brew.
run_installer_sanitized() {
    local env_bin=""
    local -a env_args=()

    if has_cmd env; then
        env_bin="$(command -v env)"
    elif [[ -x /usr/bin/env ]]; then
        env_bin="/usr/bin/env"
    elif [[ -x /bin/env ]]; then
        env_bin="/bin/env"
    else
        log_info "  [warn] env command not found; refusing to run installer without env -i isolation"
        return 1
    fi

    env_args+=("PATH=${PATH:-/usr/local/bin:/usr/bin:/bin}")
    if [[ -n "${HOME:-}" ]]; then env_args+=("HOME=${HOME}"); fi
    if [[ -n "${TMPDIR:-}" ]]; then env_args+=("TMPDIR=${TMPDIR}"); fi
    if [[ -n "${LANG:-}" ]]; then env_args+=("LANG=${LANG}"); fi
    if [[ -n "${LC_ALL:-}" ]]; then env_args+=("LC_ALL=${LC_ALL}"); fi
    if [[ -n "${LC_CTYPE:-}" ]]; then env_args+=("LC_CTYPE=${LC_CTYPE}"); fi
    if [[ -n "${TERM:-}" ]]; then env_args+=("TERM=${TERM}"); fi
    if [[ -n "${USER:-}" ]]; then env_args+=("USER=${USER}"); fi
    if [[ -n "${LOGNAME:-}" ]]; then env_args+=("LOGNAME=${LOGNAME}"); fi
    if [[ -n "${HTTP_PROXY:-}" ]]; then env_args+=("HTTP_PROXY=${HTTP_PROXY}"); fi
    if [[ -n "${HTTPS_PROXY:-}" ]]; then env_args+=("HTTPS_PROXY=${HTTPS_PROXY}"); fi
    if [[ -n "${NO_PROXY:-}" ]]; then env_args+=("NO_PROXY=${NO_PROXY}"); fi
    if [[ -n "${http_proxy:-}" ]]; then env_args+=("http_proxy=${http_proxy}"); fi
    if [[ -n "${https_proxy:-}" ]]; then env_args+=("https_proxy=${https_proxy}"); fi
    if [[ -n "${no_proxy:-}" ]]; then env_args+=("no_proxy=${no_proxy}"); fi
    if [[ -n "${SSL_CERT_FILE:-}" ]]; then env_args+=("SSL_CERT_FILE=${SSL_CERT_FILE}"); fi
    if [[ -n "${SSL_CERT_DIR:-}" ]]; then env_args+=("SSL_CERT_DIR=${SSL_CERT_DIR}"); fi
    if [[ -n "${NODE_EXTRA_CA_CERTS:-}" ]]; then env_args+=("NODE_EXTRA_CA_CERTS=${NODE_EXTRA_CA_CERTS}"); fi
    if [[ -n "${npm_config_prefix:-}" ]]; then env_args+=("npm_config_prefix=${npm_config_prefix}"); fi
    if [[ -n "${npm_config_cache:-}" ]]; then env_args+=("npm_config_cache=${npm_config_cache}"); fi
    if [[ -n "${HOMEBREW_PREFIX:-}" ]]; then env_args+=("HOMEBREW_PREFIX=${HOMEBREW_PREFIX}"); fi
    if [[ -n "${HOMEBREW_CELLAR:-}" ]]; then env_args+=("HOMEBREW_CELLAR=${HOMEBREW_CELLAR}"); fi
    if [[ -n "${HOMEBREW_REPOSITORY:-}" ]]; then env_args+=("HOMEBREW_REPOSITORY=${HOMEBREW_REPOSITORY}"); fi

    "$env_bin" -i "${env_args[@]}" "$@"
}

install_npm_cli() {
    local bin_name="$1"
    local pkg_name="$2"

    if has_cmd "$bin_name"; then
        log_info "  [ok] ${bin_name} already installed"
        return 0
    fi

    if ! has_cmd npm; then
        log_info "  [warn] npm not found; skipping ${pkg_name} install (continuing)"
        return 0
    fi

    log_info "  [install] npm install -g --ignore-scripts ${pkg_name} (sanitized env -i) ..."
    if run_installer_sanitized npm install -g --ignore-scripts "$pkg_name" >/dev/null 2>&1; then
        log_info "  [ok] installed ${pkg_name}"
    else
        log_info "  [warn] failed to install ${pkg_name} (offline or permission issue; continuing)"
    fi
    return 0
}

install_rtk_opt_in() {
    if has_cmd rtk; then
        log_info "  [ok] rtk already installed"
        return 0
    fi

    if has_cmd brew; then
        log_info "  [install] brew install rtk (sanitized env -i) ..."
        if run_installer_sanitized brew install rtk >/dev/null 2>&1; then
            log_info "  [ok] installed rtk via Homebrew"
            return 0
        fi
        log_info "  [warn] brew install rtk failed; install manually with:"
        log_info "         brew install rtk"
        return 0
    fi

    log_info "  [warn] Homebrew (brew) not found; install rtk manually with:"
    log_info "         brew install rtk"
    return 0
}

run_setup() {
    log_info "Claude Octopus Cloud Setup"
    log_info "=========================="
    install_npm_cli "codex" "$CODEX_NPM_SPEC" || true

    if has_cmd agy; then
        log_info "  [ok] agy CLI present (canonical Gemini provider; cli-session auth)"
    else
        log_info "  [info] agy CLI missing (Gemini uses canonical agy cli-session auth, not retired @google/gemini-cli)"
    fi

    if [[ "$WITH_RTK" == "true" ]]; then
        install_rtk_opt_in || true
    fi
    log_info ""
}

render_report() {
    local codex_st agy_st rtk_st node_st npm_st
    local openai_env perplexity_env openrouter_env
    local codex_ready="false" agy_ready="false" perplexity_ready="false" openrouter_ready="false"
    local multi_llm_ready="false"
    local escaped_spec=""

    codex_st="$(cli_status codex)"
    agy_st="$(cli_status agy)"
    rtk_st="$(cli_status rtk)"
    node_st="$(cli_status node)"
    npm_st="$(cli_status npm)"

    openai_env="$(env_status OPENAI_API_KEY)"
    perplexity_env="$(env_status PERPLEXITY_API_KEY)"
    openrouter_env="$(env_status OPENROUTER_API_KEY)"

    if [[ "$codex_st" == "present" && "$openai_env" == "set" ]]; then
        codex_ready="true"
    fi
    if [[ "$agy_st" == "present" ]]; then
        agy_ready="true"
    fi
    if [[ "$perplexity_env" == "set" ]]; then
        perplexity_ready="true"
    fi
    if [[ "$openrouter_env" == "set" ]]; then
        openrouter_ready="true"
    fi
    # Multi-LLM execution requires at least one canonical non-Claude execution
    # provider: (codex CLI + OPENAI_API_KEY) OR (canonical agy CLI).
    # Bare legacy gemini binaries, PERPLEXITY_API_KEY alone, or
    # OPENROUTER_API_KEY alone never satisfy multi_llm_ready.
    if [[ "$codex_ready" == "true" || "$agy_ready" == "true" ]]; then
        multi_llm_ready="true"
    fi

    if [[ "$JSON_OUTPUT" == "true" ]]; then
        escaped_spec="$(json_escape "$CODEX_NPM_SPEC")"
        printf '{\n'
        printf '  "schema": "octopus/cloud-setup-v1",\n'
        printf '  "mode": "%s",\n' "$MODE"
        printf '  "with_rtk": %s,\n' "$WITH_RTK"
        printf '  "codex_npm_spec": "%s",\n' "$escaped_spec"
        printf '  "clis": {\n'
        printf '    "codex": "%s",\n' "$codex_st"
        printf '    "agy": "%s",\n' "$agy_st"
        printf '    "rtk": "%s",\n' "$rtk_st"
        printf '    "node": "%s",\n' "$node_st"
        printf '    "npm": "%s"\n' "$npm_st"
        printf '  },\n'
        printf '  "env": {\n'
        printf '    "OPENAI_API_KEY": "%s",\n' "$openai_env"
        printf '    "PERPLEXITY_API_KEY": "%s",\n' "$perplexity_env"
        printf '    "OPENROUTER_API_KEY": "%s"\n' "$openrouter_env"
        printf '  },\n'
        printf '  "ready_providers": {\n'
        printf '    "codex": %s,\n' "$codex_ready"
        printf '    "agy": %s,\n' "$agy_ready"
        printf '    "perplexity": %s,\n' "$perplexity_ready"
        printf '    "openrouter": %s\n' "$openrouter_ready"
        printf '  },\n'
        printf '  "multi_llm_ready": %s\n' "$multi_llm_ready"
        printf '}\n'
        return 0
    fi

    case "$MODE" in
        check)   printf 'Claude Octopus Cloud Environment Check (read-only)\n' ;;
        dry-run) printf 'Claude Octopus Cloud Environment Dry-Run (read-only)\n' ;;
        *)       printf 'Claude Octopus Cloud Setup Verification\n' ;;
    esac
    printf '%s\n' '----------------------------------------'
    printf 'CLIs:\n'
    printf '  %-10s %s\n' "codex:" "$codex_st"
    printf '  %-10s %s\n' "agy:" "${agy_st} (canonical Gemini CLI; cli-session auth)"
    printf '  %-10s %s\n' "rtk:" "${rtk_st} (optional)"
    printf '  %-10s %s\n' "node:" "$node_st"
    printf '  %-10s %s\n' "npm:" "$npm_st"
    printf '\n'
    printf 'Environment variables (values redacted):\n'
    printf '  %-20s %s\n' "OPENAI_API_KEY:" "$openai_env"
    printf '  %-20s %s\n' "PERPLEXITY_API_KEY:" "${perplexity_env} (optional; research-only)"
    printf '  %-20s %s\n' "OPENROUTER_API_KEY:" "${openrouter_env} (optional; gateway fallback)"
    printf '\n'
    printf 'Note: Gemini runs through canonical agy CLI session auth, not retired @google/gemini-cli or raw GEMINI_API_KEY.\n'

    if [[ "$MODE" == "dry-run" ]]; then
        printf '\n'
        printf 'Planned actions (dry-run — no changes made):\n'
        if [[ "$codex_st" == "missing" ]]; then
            printf '  - Install Codex CLI: npm install -g --ignore-scripts %s (sanitized via env -i allowlist)\n' "$CODEX_NPM_SPEC"
        else
            printf '  - Skip Codex CLI (already present)\n'
        fi
        if [[ "$agy_st" == "present" ]]; then
            printf '  - Canonical Gemini CLI (agy): already present (cli-session auth)\n'
        else
            printf '  - Canonical Gemini CLI (agy): not installed via npm (requires agy cli-session auth)\n'
        fi
        if [[ "$WITH_RTK" == "true" ]]; then
            if [[ "$rtk_st" == "missing" ]]; then
                printf '  - Install RTK (opt-in --with-rtk enabled; brew install rtk only, sanitized via env -i allowlist)\n'
            else
                printf '  - Skip RTK (already present)\n'
            fi
        else
            printf '  - Skip RTK (opt-in only; pass --with-rtk to install via brew)\n'
        fi
    fi

    printf '\n'
    if [[ "$multi_llm_ready" == "true" ]]; then
        printf 'Status: multi-LLM cloud environment ready.\n'
    else
        printf 'Status: Claude-only mode (install Codex CLI + set OPENAI_API_KEY, or provision canonical agy CLI, for multi-LLM execution).\n'
    fi
}

if [[ "$MODE" == "setup" ]]; then
    run_setup
fi

render_report
