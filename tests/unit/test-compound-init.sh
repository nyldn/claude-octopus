#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "compound init model resolution"

export PLUGIN_DIR="$PROJECT_ROOT"
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
export OCTOPUS_STATE_DIR="$TEST_TMP_DIR/state"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export OCTOPUS_REVIEWER_FLIP=codex OCTOPUS_ROUTING_POLICY=off
mkdir -p "$WORKSPACE_DIR"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/agent-utils.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
# Disable only persistent caching; exercise the real provider and model resolvers.
octo_model_cache_file() { return 1; }
SUPPORTS_SONNET_5=true
SUPPORTS_OPUS_5=true
unset OCTOPUS_CODEX_MODEL OCTOPUS_CLAUDE_MODEL OCTOPUS_OPUS_MODEL CLAUDE_MODEL
printf '%s\n' '{"routing":{"roles":{},"phases":{}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
INIT_BLOCK="$(awk '/^    init-workflow\)/ {active=1; next} active && /^[[:space:]]*;;$/ {exit} active {print}' "$PROJECT_ROOT/scripts/orchestrate.sh")"
bundle() { ( eval "$INIT_BLOCK" ); }

assert_models() {
    local description="$1" expression="$2" data="$3"
    test_case "$description"
    if jq -e "$expression" <<< "$data" >/dev/null; then test_pass; else test_fail "incorrect summary: $data"; fi
}
assert_models "default summary distinguishes research, implementation and synthesis" \
    '.models.researcher == "default" and .models.implementer == "gpt-5.6-sol" and .models.reviewer == "gpt-5.6-sol" and .models.synthesizer == "claude-sonnet-5"' "$(bundle tangle)"

printf '%s\n' '{"routing":{"roles":{"implementer":{"provider":"claude","model":"claude-opus-5"}}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
assert_models "configured role provider and model reach the summary" \
    '.models.implementer == "claude-opus-5"' "$(bundle tangle)"

printf '%s\n' '{"routing":{"phases":{"tangle":{"provider":"codex","model":"gpt-5.6-terra"}}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
assert_models "phase routing uses the requested workflow" \
    '.models.implementer == "gpt-5.6-terra" and .models.synthesizer == "gpt-5.6-terra"' "$(bundle tangle)"
assert_models "environment model pin wins over configuration" \
    '.models.implementer == "gpt-5.6-luna"' "$(OCTOPUS_CODEX_MODEL=gpt-5.6-luna bundle tangle)"
assert_models "unresolvable provider is reported as unknown" \
    '.models.implementer == "unknown"' "$(OCTOPUS_TANGLE_CODING_AGENT=unregistered-provider bundle tangle)"
assert_models "develop alias honors Tangle coding and reasoning overrides" \
    '.models.implementer == "claude-opus-5" and .models.researcher == "claude-sonnet-5"' \
    "$(OCTOPUS_TANGLE_CODING_AGENT=claude-opus OCTOPUS_TANGLE_REASONING_AGENT=claude-sonnet bundle develop)"

test_case "the init-workflow command refuses to return a bundle when state initialization fails"
if (
    export HOME="$TEST_TMP_DIR/blocked-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    mkdir -p "$saved" || exit 1
    printf '%s\n' 'keep this file' > "$saved/sentinel" || exit 1
    if "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" init-workflow tangle \
        > "$HOME/bundle.json" 2> "$HOME/bundle.err"; then
        exit 1
    fi
    [[ ! -s "$HOME/bundle.json" ]] &&
        grep -Fq 'State destination is not a regular file:' "$HOME/bundle.err" &&
        grep -Fxq 'keep this file' "$saved/sentinel"
); then test_pass; else test_fail "the command hid a state initialization failure or returned a bundle"; fi

test_case "the init-workflow command emits one JSON bundle for new and existing state"
if (
    export HOME="$TEST_TMP_DIR/working-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    mkdir -p "$HOME" || exit 1
    for state in new existing; do
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" init-workflow tangle \
            > "$HOME/$state.json" 2> "$HOME/$state.err" &&
            jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/$state.json" >/dev/null &&
            jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null || exit 1
    done
); then test_pass; else test_fail "workflow initialization did not leave valid state and clean JSON output"; fi

test_case "init-workflow returns its bundle with read-only stderr or a broken diagnostics pipe"
if (
    export HOME="$TEST_TMP_DIR/read-only-stderr-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    unset CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
    mkdir -p "$HOME" || exit 1
    cd "$HOME" || exit 1
    command() {
        if [[ "$#" == 2 && "$1" == -v ]]; then
            case "$2" in
                codex|agy|claude) return 1 ;;
            esac
        fi
        builtin command "$@"
    }
    export -f command
    "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" init-workflow tangle \
        > "$HOME/bundle.json" 2< /dev/null &&
        jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/bundle.json" >/dev/null &&
        jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null || exit 1

    printf '%s\n' 'corrupt state' > "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" || exit 1
    python3 -I - "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" init-workflow tangle \
        > "$HOME/recovery.json" <<'PY' || exit 1
import os
import subprocess
import sys

reader, writer = os.pipe()
os.close(reader)
with os.fdopen(writer, "wb") as stderr:
    subprocess.run(sys.argv[1:], stderr=stderr, check=True, timeout=15)
PY
    jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/recovery.json" >/dev/null &&
        jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null &&
        grep -Fxq 'corrupt state' "$OCTOPUS_WORKFLOW_STATE_DIR"/state.json.corrupt.*
); then test_pass; else test_fail "unwritable diagnostics turned a valid initialization into failure"; fi

test_summary
