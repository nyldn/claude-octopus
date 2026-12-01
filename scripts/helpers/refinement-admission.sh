#!/usr/bin/env bash
# Check, without calling any model, whether a frozen refinement judge request
# fits the context budget that judge dispatch will apply to one seat.
#
# Usage: refinement-admission.sh PROVIDER_SPEC PROMPT_FILE
# Prints one JSON object: {"admitted": bool, "estimated_tokens": N, "budget": N}
# Exit status: 0 admitted, 3 refused, 2 invalid input or configuration.
set -uo pipefail

if [[ $# -ne 2 || -z "$1" || ! -f "$2" || ! -r "$2" ]]; then
    printf '%s\n' 'Usage: refinement-admission.sh PROVIDER_SPEC PROMPT_FILE' >&2
    exit 2
fi
provider="$1"
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)"

log() {
    [[ "${1:-}" == ERROR ]] && printf 'ERROR: %s\n' "${*:2}" >&2
    return 0
}
source "$LIB_DIR/json-contract.sh" || exit 2
source "$LIB_DIR/dispatch.sh" || exit 2

# Judge dispatch sets this flag in refinement-judge.sh; set it here so the
# check applies the same budget, role share and refusal strategy.
export OCTOPUS_REFINEMENT_JUDGE=true

# Read the file exactly as probe-single reads --perspective-file.
prompt="$(cat -- "$2")" || exit 2
budget="$(get_provider_context_limit "$provider" probe researcher)" || exit 2
estimated="$(octo_estimate_prompt_tokens "$prompt")" || exit 2
admitted=false
if fitted="$(enforce_context_budget "$prompt" researcher "$provider" probe "admission" 2>/dev/null)" &&
   [[ "$fitted" == "$prompt" ]]; then
    admitted=true
fi
printf '{"admitted": %s, "estimated_tokens": %s, "budget": %s}\n' "$admitted" "$estimated" "$budget"
[[ "$admitted" == true ]] || exit 3
