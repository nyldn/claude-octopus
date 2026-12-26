#!/usr/bin/env bash
# Internal host adapter. Existing commands own activation and user decisions.
set -euo pipefail
helper_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$helper_dir/../lib/feature-workflow.sh"
PROJECT_ROOT="${OCTOPUS_PROJECT_DIR:-$PWD}"
operation="${1:-}"
shift || true

require_feature_mutation_context() {
    if [[ "${FEATURE_ACTIVE:-false}" == true && -n "${FEATURE_RUNTIME_DIR:-}" && -n "${FEATURE_SOURCE_ROOT:-}" &&
          -f "${FEATURE_SELECTION:-}" ]]; then
        return 0
    fi
    feature_workflow_warning 'feature context unavailable; cannot update feature state'
    return 1
}

case "$operation" in
    prepare)
        phase="${1:-spec}"
        name="${2:-feature}"
        OCTOPUS_FEATURE="${3:-${OCTOPUS_FEATURE:-}}"
        create=false
        [[ "$phase" != spec ]] || create=true
        if ! feature_workflow_begin "$phase" "$name" "$create" false ||
            [[ -z "${FEATURE_SELECTION:-}" || ! -f "$FEATURE_SELECTION" || -z "${FEATURE_RUNTIME_DIR:-}" ]]; then
            feature_workflow_warning 'feature context unavailable; continuing legacy workflow'
            printf '{"schema_version":1,"feature":null,"feature_context":false}\n'
            exit 0
        fi
        jq -c --arg runtime_dir "$FEATURE_RUNTIME_DIR" --arg policy_snapshot "${FEATURE_POLICY_SNAPSHOT:-}" \
            '. + {runtime_dir:$runtime_dir,policy_snapshot:$policy_snapshot}' "$FEATURE_SELECTION"
        ;;
    boundary)
        phase="${1:-develop}"
        OCTOPUS_FEATURE="${2:-${OCTOPUS_FEATURE:-}}"
        feature_workflow_begin "$phase" feature false false
        [[ "${FEATURE_AMBIGUOUS:-false}" != true ]] || exit 1
        clarification_context=''
        if [[ "${FEATURE_ACTIVE:-false}" == true ]]; then
            if ! clarification_context="$(feature_workflow_with_spec_lock feature_workflow_publish_clarifications boundary '' '')"; then
                feature_workflow_warning 'could not refresh clarification decisions; deferring the workflow'
                exit 1
            fi
        fi
        rc=0
        # Use the same point-in-time decisions for the gate and the host response.
        if [[ "$phase" == develop ]]; then
            feature_workflow_preimplement "$clarification_context" || rc=$?
        else
            feature_workflow_gate --clarification-snapshot "$clarification_context" "$phase" || rc=$?
        fi
        if [[ -n "$clarification_context" ]]; then
            printf '%s\n' "$clarification_context"
        else
            printf '%s\n' '{"feature_context":false,"batch":[]}'
        fi
        exit "$rc"
        ;;
    save)
        [[ $# -ge 6 ]] || exit 64
        kind="$1" draft="$2" provider="$3" model="$4" run_id="$5"
        OCTOPUS_FEATURE="$6"
        feature_workflow_begin "$kind" feature false false
        require_feature_mutation_context
        if [[ "$kind" == spec ]]; then
            feature_workflow_with_spec_lock feature_workflow_save_spec_locked "$draft" "$provider" "$model" "$run_id" "${7:-}"
        else
            feature_contract publish --root "$FEATURE_SOURCE_ROOT" --feature "$FEATURE_SELECTED" --kind "$kind" \
                --input "$draft" --provider "$provider" --model "$model" --run-id "$run_id"
            if [[ "$kind" == plan ]]; then
                feature_workflow_plan_completed "$draft" "$provider" "$run_id" "$model" || true
            fi
        fi
        ;;
    answer)
        [[ $# -ge 2 && -n "$1" ]] || exit 64
        answers="$1"
        OCTOPUS_FEATURE="$2"
        feature_workflow_begin plan feature false false
        require_feature_mutation_context
        feature_workflow_with_spec_lock feature_workflow_publish_clarifications answer '' "$answers"
        ;;
    *)
        printf 'Internal feature adapter: prepare, boundary, save or answer\n' >&2
        exit 64
        ;;
esac
