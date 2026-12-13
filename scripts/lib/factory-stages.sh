#!/usr/bin/env bash
# Composable Factory stages. The caller implements and validates between them.
# Keep the working directory, prompt variables and permissions local to this call.

factory_stage() (
    local stage="$1" out="" spec="" prepared="" digest="" base="" head="" ci=false
    local ratio="${OCTOPUS_FACTORY_HOLDOUT_RATIO:-0.20}" helper
    helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/factory-stage.py" || return 1
    shift
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                echo 'factory-prepare --ci --spec FILE --out NEW_DIR [--holdout-ratio RATIO]'
                echo 'factory-evaluate --ci --prepared DIR --digest SHA256 --base COMMIT --head COMMIT --out NEW_DIR'
                echo 'Supply an exclusive output directory outside the checkout. See docs/factory-stages.md.'
                return 0 ;;
            --ci) ci=true; shift; continue ;;
            --spec|--out|--prepared|--digest|--base|--head|--holdout-ratio)
                if [[ -z "${2:-}" || "$2" == --* ]]; then
                    log ERROR "Missing value for $1"
                    return 2
                fi ;;
            *) log ERROR "Unexpected Factory stage argument: $1"; return 2 ;;
        esac
        case "$stage/$1" in
            */--out) out="$2" ;;
            factory-prepare/--spec) spec="$2" ;;
            factory-prepare/--holdout-ratio) ratio="$2" ;;
            factory-evaluate/--prepared) prepared="$2" ;;
            factory-evaluate/--digest) digest="$2" ;;
            factory-evaluate/--base) base="$2" ;;
            factory-evaluate/--head) head="$2" ;;
            *) log ERROR "Invalid argument $1 for $stage"; return 2 ;;
        esac
        shift 2
    done
    if [[ "$ci" != true || -z "$out" ]]; then
        log ERROR "Supervised Factory stages require explicit --ci approval and --out"
        return 2
    fi
    if [[ "$stage" == factory-prepare ]]; then
        [[ -n "$spec" ]] || { log ERROR "Missing --spec"; return 2; }
    elif [[ -z "$prepared" || -z "$digest" || -z "$base" || -z "$head" ]]; then
        log ERROR "Evaluation requires --prepared, --digest, --base and --head"
        return 2
    fi
    if [[ "${DRY_RUN:-false}" == true ]]; then
        echo "Dry run: $stage"
        return 0
    fi
    umask 077
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    cd -- "${PROJECT_ROOT:-$PWD}" || return 1
    export OCTOPUS_PROJECT_DIR="$PWD"
    out=$(python3 -I "$helper" new "$out") || return 1

    # Neither preparation nor evaluation owns implementation.
    export OCTOPUS_CODEX_SANDBOX=read-only OCTOPUS_AGY_RESEARCH_ONLY=1
    local claude_bin="${OCTOPUS_CLAUDE_BIN:-claude}" claude_help
    claude_help=$("${claude_bin%% *}" --help 2>/dev/null) || claude_help=""
    export OCTOPUS_CLAUDE_BIN="$claude_bin --tools Read,Glob,Grep --strict-mcp-config"
    if [[ "$claude_help" == *--restricted* && "$claude_help" == *--safe-mode* ]]; then
        OCTOPUS_CLAUDE_BIN+=" --restricted --safe-mode"
    fi

    local snapshot target maturity quality scenarios visible holdout
    if [[ "$stage" == factory-prepare ]]; then
        _factory_archive_spec "$spec" "$out/spec.md" || return 1
        snapshot=$(cat -- "$out/spec.md" && printf .) || return 1
        snapshot=${snapshot%.}
        maturity=$(assess_spec_maturity "$out/spec.md") || return 1
        if [[ "$maturity" == Skeleton\|* ]]; then
            log ERROR "Factory requires at least a Draft specification"
            return 65
        fi
        target=$(parse_factory_spec "$spec" "$out" "${maturity#*|*|}" "$ratio" 0 --use-saved-spec) || return 1
        _factory_saved_spec_matches "$out/spec.md" "$snapshot" || return 1
        quality=$(score_nlspec_quality "$out/spec.md" "$out" --supervised) || return 1
        _factory_saved_spec_matches "$out/spec.md" "$snapshot" || return 1
        [[ -s "$out/nqs-scores.json" ]] || return 1
        if [[ "$quality" == *\|FAIL ]]; then
            log ERROR "Factory specification quality is below the admission threshold"
            return 65
        fi
        scenarios=$(generate_factory_scenarios "$out/spec.md" "$out") || return 1
        split_holdout_scenarios "$out/scenarios-all.md" "$out" "$ratio" "$scenarios" visible holdout || return 1
        _factory_saved_spec_matches "$out/spec.md" "$snapshot" || return 1
        python3 -I "$helper" seal "$out" "$target" "$quality" || return 1
    else
        local context score result
        context=$(python3 -I "$helper" open "$out" "$prepared" "$digest" "$base" "$head") || return 1
        target=$(jq -er '.satisfaction_target' "$out/session.json") || return 1
        snapshot=$(cat -- "$out/spec.md" && printf .) || return 1
        snapshot=${snapshot%.}
        holdout=$(cat -- "$out/scenarios-holdout.md" && printf .) || return 1
        holdout=${holdout%.}
        score=$(run_holdout_tests "$out" "$holdout" "$snapshot" "$context") || return 1
        python3 -I "$helper" check "$out" "$digest" "$context" || return 1
        result=$(score_satisfaction "$out" "$target" "$score" "$snapshot" "$context") || return 1
        generate_factory_report "$out" "$target" "${result%%|*}" "${result#*|}" "$score" "$snapshot" --supervised || return 1
        python3 -I "$helper" finish "$out" "$digest" "$context" || return 1
    fi
    printf 'FACTORY_RUN_DIR=%s\n' "$out"
)
