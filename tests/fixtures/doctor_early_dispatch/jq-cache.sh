# Loaded only at startup of a fixture's Doctor CLI.
# shellcheck shell=bash
unset BASH_ENV

# Read the immutable manifest lists once. Doctor still validates every returned
# path. Other files, filters, and jq options go to the same real jq as usual.
fixture_manifest="$PLUGIN_DIR/scripts/../.claude-plugin/plugin.json"
if command -v jq >/dev/null 2>&1; then
    if fixture_lists="$(command jq -er '
        select([.skills, .commands] | all(type == "array" and all(.[]; type == "string")))
        | @sh "fixture_skills=(\(.skills))\nfixture_commands=(\(.commands))"
    ' "$fixture_manifest" 2>/dev/null)"; then
        fixture_skills=()
        fixture_commands=()
        eval "$fixture_lists"
    else
        unset fixture_manifest
    fi

    jq() {
        local index
        local manifest_index='^\.(skills|commands)\[(0|[1-9][0-9]{0,4})\]$'
        # jq's tojson leaves printable ASCII unchanged except quotes and backslashes.
        # shellcheck disable=SC2016 # Match the literal jq program.
        if [[ $# == 5 && $1 == -Rrn && $2 == --arg && $3 == value &&
              $5 == '$value | tojson | .[1:-1]' ]]; then
            local LC_ALL=C
            case "$4" in
                *[![:print:]]*|*\"*|*\\*) ;;
                *) printf '%s\n' "$4"; return ;;
            esac
        fi
        if [[ -n "${fixture_manifest:-}" && $# == 2 && $2 == "$fixture_manifest" ]]; then
            case "$1" in
                '.skills | length') printf '%s\n' "${#fixture_skills[@]}"; return ;;
                '.commands | length') printf '%s\n' "${#fixture_commands[@]}"; return ;;
            esac
        fi
        if [[ -n "${fixture_manifest:-}" && $# == 3 && $1 == -r && $3 == "$fixture_manifest" &&
              $2 =~ $manifest_index ]]; then
            index="${BASH_REMATCH[2]}"
            case "${BASH_REMATCH[1]}" in
                skills) printf '%s\n' "${fixture_skills[index]-null}" ;;
                commands) printf '%s\n' "${fixture_commands[index]-null}" ;;
            esac
            return
        fi
        command jq "$@"
    }
fi
