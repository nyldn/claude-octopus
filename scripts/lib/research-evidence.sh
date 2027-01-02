#!/usr/bin/env bash
# Durable research evidence state for probe/research/embrace.
# Source-safe and Bash 3.2 compatible; no Python runtime is required.

OCTOPUS_RESEARCH_INTENSITY="${OCTOPUS_RESEARCH_INTENSITY:-standard}"
OCTOPUS_RESEARCH_EVIDENCE="${OCTOPUS_RESEARCH_EVIDENCE:-true}"
OCTOPUS_RESEARCH_RUN_ID="${OCTOPUS_RESEARCH_RUN_ID:-}"
OCTOPUS_RESEARCH_RESUME="${OCTOPUS_RESEARCH_RESUME:-false}"

research_set_intensity() {
    case "$1" in
        light) OCTOPUS_RESEARCH_INTENSITY=quick ;;
        exhaustive) OCTOPUS_RESEARCH_INTENSITY=deep ;;
        quick|standard|deep) OCTOPUS_RESEARCH_INTENSITY="$1" ;;
        *) return 2 ;;
    esac
}

research_parse_global_option() {
    local option="${1:-}" value="${2:-}"
    RESEARCH_OPTION_SHIFT=1
    case "$option" in
        --intensity=*) research_set_intensity "${option#*=}" || return 2 ;;
        --breadth=*) research_set_intensity "${option#*=}" || return 2 ;;
        --research-run=*) OCTOPUS_RESEARCH_RUN_ID="${option#*=}" ;;
        --resume-research=*)
            OCTOPUS_RESEARCH_RUN_ID="${option#*=}"
            OCTOPUS_RESEARCH_RESUME=true
            ;;
        --intensity|--breadth|--research-run|--resume-research)
            [[ -n "$value" ]] || return 2
            RESEARCH_OPTION_SHIFT=2
            case "$option" in
                --intensity|--breadth) research_set_intensity "$value" || return 2 ;;
                --research-run) OCTOPUS_RESEARCH_RUN_ID="$value" ;;
                --resume-research)
                    OCTOPUS_RESEARCH_RUN_ID="$value"
                    OCTOPUS_RESEARCH_RESUME=true
                    ;;
            esac
            ;;
        *) return 1 ;;
    esac
}

research_dispatch_command() {
    local command="$1"
    shift
    case "$command" in
        research-resume)
            [[ $# -eq 1 ]] || {
                printf 'Usage: %s research-resume <run-id>\n' "$(basename "$0")" >&2
                return 2
            }
            research_dispatch_publication research_resume_run "$1"
            ;;
        research-verify)
            [[ $# -eq 2 ]] || {
                printf 'Usage: %s research-verify <run-id> <synthesis-file>\n' "$(basename "$0")" >&2
                return 2
            }
            research_dispatch_publication research_verify_run "$1" "$2"
            ;;
        *) return 2 ;;
    esac
}

research_dispatch_publication() {
    if [[ -z "${OCTOPUS_ACTIVE_PROBE_TASK_GROUP:-}" && -z "${OCTOPUS_ORCHESTRATOR_PID:-}" ]]; then
        _research_dispatch_publication "$@"
        return $?
    fi

    # Let the caller interrupt wait. The publisher and its descendants
    # retain the run lock until publication or rollback finishes.
    local active_research_publication_pid="" publication_launching=false
    local previous_background_pid
    # Bash 3.2 raises a nounset error on ${!:-} before the first background job.
    previous_background_pid=$(set +u; printf '%s' "$!")
    publication_launching=true
    _research_dispatch_publication "$@" <&0 &
    active_research_publication_pid=$!
    publication_launching=false
    wait "$active_research_publication_pid"
}

research_cancel_active_publication() {
    local pid="${active_research_publication_pid:-}"
    # A trap can run between the background launch and the PID assignment.
    if [[ -z "$pid" && "${publication_launching:-false}" == true ]]; then
        local latest_background_pid
        latest_background_pid=$(set +u; printf '%s' "$!")
        if [[ "$latest_background_pid" != "${previous_background_pid:-}" ]]; then
            pid="$latest_background_pid"
        fi
    fi
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
        if octo_terminate_process_tree "$pid" 1; then
            wait "$pid" 2>/dev/null || true
        else
            log ERROR "Could not terminate research publication; the run lock remains held while publishing processes are active"
        fi
    fi
}

_research_dispatch_publication() (
    local handler="$1" run_id="$2"
    shift 2
    local run_dir
    run_dir=$(research_run_dir "$run_id") || return $?
    if [[ ! -r "$run_dir/manifest.json" ]]; then
        printf 'Research run not found: %s\n' "$run_id" >&2
        return 1
    fi
    # The run directory is stable across publication attempts. The lock
    # belongs to this open descriptor and remains held by publishing children
    # even if this shell exits before them.
    if ! { exec 9< "$run_dir"; } 2>/dev/null || ! research_hold_publication_lock; then
        printf 'Could not lock research run %s; publication already in progress or lock unavailable.\n' "$run_id" >&2
        return 1
    fi
    "$handler" "$run_id" "$@"
)

research_hold_publication_lock() {
    if command -v flock >/dev/null 2>&1; then
        flock -n 9
    elif command -v perl >/dev/null 2>&1; then
        # macOS provides Perl's flock but does not ship the flock utility.
        perl -MFcntl=:flock -e 'open(my $lock, "<&=9") or exit 1; flock($lock, LOCK_EX | LOCK_NB) or exit 1'
    else
        printf 'Research publication requires flock or Perl.\n' >&2
        return 1
    fi
}

research_sha256() {
    local file="$1" digest
    if command -v shasum >/dev/null 2>&1; then
        digest=$(shasum -a 256 < "$file") || return 1
    elif command -v sha256sum >/dev/null 2>&1; then
        digest=$(sha256sum < "$file") || return 1
    elif command -v openssl >/dev/null 2>&1; then
        digest=$(openssl dgst -sha256 -r < "$file") || return 1
    else
        return 1
    fi
    printf '%s\n' "${digest%% *}"
}

research_json_string() {
    if declare -F _octo_json_string >/dev/null 2>&1; then
        _octo_json_string "$1"
        return
    fi
    local value="$1"
    case "$value" in
        *[[:cntrl:]]*) : ;;
        *)
            local fast="${value//\\/\\\\}"
            printf '"%s"\n' "${fast//\"/\\\"}"
            return 0
            ;;
    esac

    local out="" ch ord escaped i
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    for ((i = 0; i < ${#value}; i++)); do
        ch="${value:i:1}"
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
    printf '"%s"\n' "$out"
}

research_safe_id() {
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]
}

research_manifest_value() {
    local manifest="$1" key="$2"
    [[ -r "$manifest" ]] || return 1
    sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -1
}

research_default_project_root() {
    (cd "${PROJECT_ROOT:-$PWD}" 2>/dev/null && pwd -P) || true
}

research_run_dir() {
    local run_id="$1"
    research_safe_id "$run_id" || return 2
    local root="${OCTOPUS_RESEARCH_ROOT:-${WORKSPACE_DIR:-${RESULTS_DIR:?}}/research-runs}"
    printf '%s/%s\n' "$root" "$run_id"
}

research_lock_acquire() {
    local lock="$1" tries=0
    local token="$$.$RANDOM.$RANDOM"
    # Some mkdir implementations report success after losing a concurrent
    # creation race. Claim the owner exclusively as well: no contender may
    # replace an existing owner's token and enter its critical section (#1166).
    while ! { mkdir "$lock" 2>/dev/null \
        && (set -C; printf '%s\n' "$token" > "$lock/owner") 2>/dev/null; }; do
        tries=$((tries + 1))
        # A killed process can leave a mkdir lock behind. Reclaim only locks
        # that have been idle for five minutes. Rename the stale inode first:
        # deleting the live path after a check would race with a new owner.
        if [[ -d "$lock" ]] \
           && [[ -n "$(find "$lock" -prune -mmin +5 -print 2>/dev/null)" ]]; then
            local stale_lock="${lock}.stale.${token}.${tries}"
            if mv "$lock" "$stale_lock" 2>/dev/null; then
                rm -f "$stale_lock/owner" "$stale_lock/pid" 2>/dev/null || true
                rmdir "$stale_lock" 2>/dev/null || true
                continue
            fi
        fi
        [[ "$tries" -ge 100 ]] && return 1
        sleep 0.02
    done
    printf '%s\n' "$token"
}

research_lock_release() {
    local lock="$1" token="$2" owner=""
    [[ -r "$lock/owner" ]] && IFS= read -r owner < "$lock/owner"
    [[ -n "$token" && "$owner" == "$token" ]] || return 0
    rm -f "$lock/owner" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
}

research_run_event() {
    local run_dir="$1" event="$2" detail="${3:-}"
    local events="$run_dir/events.jsonl" lock="$run_dir/.events.lock"
    mkdir -p "$run_dir" 2>/dev/null || return 1
    local lock_token
    lock_token=$(research_lock_acquire "$lock") || return 1
    local sequence timestamp record
    if [[ -f "$events" ]]; then
        sequence=$(( $(wc -l < "$events" 2>/dev/null || echo 0) + 1 ))
    else
        sequence=1
    fi
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date +%s)
    printf -v record '{"sequence":%s,"timestamp":%s,"event":%s,"detail":%s}\n' \
        "$sequence" "$(research_json_string "$timestamp")" \
        "$(research_json_string "$event")" "$(research_json_string "$detail")"
    printf '%s' "$record" >> "$events"
    research_lock_release "$lock" "$lock_token"
}

research_manifest_write() {
    local run_dir="$1" run_id="$2" task_group="$3" prompt="$4"
    local intensity="$5" stage="$6" status="$7"
    local synthesis_name="${8:-}" synthesis_sha256="${9:-}" synthesis_path_hex="${10:-}"
    local manifest="$run_dir/manifest.json" tmp="$run_dir/.manifest.$$" lock="$run_dir/.manifest.lock"
    local created_at updated_at fetch_max provider_results_dir
    provider_results_dir="${RESEARCH_PROVIDER_RESULTS_DIR:-${RESULTS_DIR:-}}"
    created_at=$(research_manifest_value "$manifest" created_at 2>/dev/null || true)
    [[ -n "$created_at" ]] || created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    updated_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    case "$intensity" in
        quick) fetch_max=0 ;;
        deep) fetch_max=20 ;;
        *) fetch_max=8 ;;
    esac
    fetch_max="${OCTOPUS_RESEARCH_FETCH_MAX:-$fetch_max}"
    [[ "$fetch_max" =~ ^[0-9]+$ ]] || fetch_max=0
    local lock_token
    lock_token=$(research_lock_acquire "$lock") || return 1
    if [[ -z "$synthesis_name" ]]; then
        # A failed attempt must not erase the last verified publication.
        synthesis_name=$(research_manifest_value "$manifest" synthesis_name 2>/dev/null || true)
        synthesis_sha256=$(research_manifest_value "$manifest" synthesis_sha256 2>/dev/null || true)
        synthesis_path_hex=$(research_manifest_value "$manifest" synthesis_path_hex 2>/dev/null || true)
    fi
    if ! (
        umask 077
        {
            printf '{\n'
            printf '  "schema_version": 1,\n'
            printf '  "run_id": %s,\n' "$(research_json_string "$run_id")"
            printf '  "task_group": %s,\n' "$(research_json_string "$task_group")"
            printf '  "prompt": %s,\n' "$(research_json_string "$prompt")"
            printf '  "intensity": %s,\n' "$(research_json_string "$intensity")"
            printf '  "stage": %s,\n' "$(research_json_string "$stage")"
            printf '  "status": %s,\n' "$(research_json_string "$status")"
            if [[ -n "$synthesis_name" ]]; then
                printf '  "synthesis_name": %s,\n' "$(research_json_string "$synthesis_name")"
                printf '  "synthesis_sha256": %s,\n' "$(research_json_string "$synthesis_sha256")"
                if [[ -n "$synthesis_path_hex" ]]; then
                    printf '  "synthesis_path_hex": "%s",\n' "$synthesis_path_hex"
                fi
            fi
            printf '  "created_at": %s,\n' "$(research_json_string "$created_at")"
            printf '  "updated_at": %s,\n' "$(research_json_string "$updated_at")"
            printf '  "provider_results_dir": %s,\n' "$(research_json_string "$provider_results_dir")"
            printf '  "project_root": %s,\n' "$(research_json_string "${RESEARCH_PROJECT_ROOT:-}")"
            printf '  "limits": {"external_fetches": %s, "response_bytes": %s},\n' \
                "$fetch_max" "${OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES:-2097152}"
            printf '  "artifacts": {\n'
            printf '    "prompt": "prompt.txt",\n'
            printf '    "events": "events.jsonl",\n'
            printf '    "sources": "sources.jsonl",\n'
            printf '    "claims": "claims.jsonl",\n'
            printf '    "verification": "verification.json",\n'
            printf '    "source_catalog": "source-catalog.md"\n'
            printf '  }\n'
            printf '}\n'
        } > "$tmp"
    ); then
        rm -f "$tmp"
        research_lock_release "$lock" "$lock_token"
        return 1
    fi
    mv -f "$tmp" "$manifest" || {
        rm -f "$tmp"
        research_lock_release "$lock" "$lock_token"
        return 1
    }
    research_lock_release "$lock" "$lock_token"
}

research_run_begin() {
    local task_group="$1" prompt="$2" intensity="${3:-standard}"
    local requested_id="${OCTOPUS_RESEARCH_RUN_ID:-}"
    case "$intensity" in quick|standard|deep) ;; *) intensity=standard ;; esac
    [[ -n "$requested_id" ]] || requested_id="$task_group"
    research_safe_id "$requested_id" || {
        printf 'Invalid research run id: %s\n' "$requested_id" >&2
        return 2
    }
    local run_dir
    run_dir=$(research_run_dir "$requested_id") || return $?
    mkdir -p "$run_dir/snapshots" || return 1
    if [[ "${OCTOPUS_RESEARCH_RESUME:-false}" == "true" ]]; then
        [[ -r "$run_dir/manifest.json" ]] || {
            printf 'Research run not found: %s\n' "$requested_id" >&2
            return 1
        }
        RESEARCH_TASK_GROUP=$(research_manifest_value "$run_dir/manifest.json" task_group)
        if [[ -r "$run_dir/prompt.txt" ]]; then
            RESEARCH_PROMPT=$(<"$run_dir/prompt.txt")
        else
            RESEARCH_PROMPT=$(research_manifest_value "$run_dir/manifest.json" prompt)
        fi
        RESEARCH_INTENSITY=$(research_manifest_value "$run_dir/manifest.json" intensity)
        RESEARCH_PROVIDER_RESULTS_DIR=$(research_manifest_value "$run_dir/manifest.json" provider_results_dir)
        [[ -n "$RESEARCH_PROVIDER_RESULTS_DIR" ]] || RESEARCH_PROVIDER_RESULTS_DIR="${RESULTS_DIR:-}"
        RESEARCH_PROJECT_ROOT=$(research_manifest_value "$run_dir/manifest.json" project_root)
        [[ -n "$RESEARCH_PROJECT_ROOT" ]] || RESEARCH_PROJECT_ROOT=$(research_default_project_root)
        [[ -n "$RESEARCH_TASK_GROUP" && -n "$RESEARCH_PROMPT" ]] || return 1
        export RESEARCH_PROVIDER_RESULTS_DIR RESEARCH_PROJECT_ROOT
        research_run_event "$run_dir" "run.resumed" "stage=$(research_manifest_value "$run_dir/manifest.json" stage)" || true
    else
        local create_lock="$run_dir/.run-create.lock"
        local create_lock_token
        create_lock_token=$(research_lock_acquire "$create_lock") || return 1
        if [[ -e "$run_dir/manifest.json" ]]; then
            research_lock_release "$create_lock" "$create_lock_token"
            printf 'Research run already exists: %s (use --resume-research to continue it)\n' "$requested_id" >&2
            return 3
        fi
        RESEARCH_TASK_GROUP="$task_group"
        RESEARCH_PROMPT="$prompt"
        RESEARCH_INTENSITY="$intensity"
        RESEARCH_PROVIDER_RESULTS_DIR="${RESULTS_DIR:-}"
        RESEARCH_PROJECT_ROOT=$(research_default_project_root)
        export RESEARCH_PROVIDER_RESULTS_DIR RESEARCH_PROJECT_ROOT
        if ! printf '%s' "$prompt" > "$run_dir/.prompt.$$" \
           || ! mv -f "$run_dir/.prompt.$$" "$run_dir/prompt.txt" \
           || ! research_manifest_write "$run_dir" "$requested_id" "$task_group" "$prompt" "$intensity" "initialized" "running"; then
            rm -f "$run_dir/.prompt.$$"
            research_lock_release "$create_lock" "$create_lock_token"
            return 1
        fi
        research_lock_release "$create_lock" "$create_lock_token"
        research_run_event "$run_dir" "run.started" "intensity=$intensity" || true
    fi
    RESEARCH_RUN_ID="$requested_id"
    RESEARCH_RUN_DIR="$run_dir"
    export RESEARCH_RUN_ID RESEARCH_RUN_DIR RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
}

research_run_update() {
    local stage="$1" status="${2:-running}" detail="${3:-}"
    [[ -n "${RESEARCH_RUN_DIR:-}" ]] || return 0
    research_manifest_write "$RESEARCH_RUN_DIR" "$RESEARCH_RUN_ID" \
        "$RESEARCH_TASK_GROUP" "$RESEARCH_PROMPT" "$RESEARCH_INTENSITY" \
        "$stage" "$status" "${4:-}" "${5:-}" "${6:-}" || return 1
    research_run_event "$RESEARCH_RUN_DIR" "run.$stage" "$detail" || true
}

# Restore the marker binding and use its saved prompt when the caller omitted one.
research_read_synthesis_marker() {
    local marker_file="$1" marker_task_group marker_run_id
    local task_group="" prompt=""
    marker_task_group=$(sed -n 's/^task_group=//p' "$marker_file")
    marker_run_id=$(sed -n 's/^durable_research_run_id=//p' "$marker_file")
    if ! research_safe_id "$marker_task_group" ||
        [[ -n "$synth_task_group" && "$synth_task_group" != "$marker_task_group" ]] ||
        { [[ -n "$marker_run_id" ]] && ! research_safe_id "$marker_run_id"; }; then
        log ERROR "Probe synthesis marker does not match the requested task group"
        return 1
    fi
    if [[ -z "$synth_prompt" ]]; then
        # Older markers encode the saved prompt with Bash printf %q.
        # shellcheck disable=SC1090
        source "$marker_file" || return 1
        synth_prompt="${prompt:-}"
    fi
    synth_task_group="$marker_task_group"
    durable_research_run_id="$marker_run_id"
}

research_synthesis_prepare() {
    local task_group="$1" original_prompt="$2"
    [[ -z "${RESEARCH_RUN_DIR:-}" ]] || return 0

    local named_run="${3:-${OCTOPUS_RESEARCH_RUN_ID:-}}"
    local run_id="${named_run:-$task_group}" existing_research_dir
    existing_research_dir=$(research_run_dir "$run_id") || return 1
    if [[ -r "$existing_research_dir/manifest.json" ]]; then
        if [[ "$(research_manifest_value "$existing_research_dir/manifest.json" run_id)" != "$run_id" ||
            "$(research_manifest_value "$existing_research_dir/manifest.json" task_group)" != "$task_group" ]]; then
            printf 'Research run %s does not belong to task group %s.\n' "$run_id" "$task_group" >&2
            return 1
        fi
        OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=true \
            research_run_begin "$task_group" "$original_prompt" \
                "${OCTOPUS_RESEARCH_INTENSITY:-standard}" || return 1
        return 0
    fi
    if [[ -n "$named_run" ]]; then
        printf 'Research run not found: %s\n' "$run_id" >&2
        return 1
    fi

    # Standalone recovery also calls the synthesis function for legacy probe
    # artifacts. Do not turn that best-effort path into a new fail-closed run.
    # Live durable workflows begin their run before synthesis, and interrupted
    # durable workflows resume through the existing manifest above.
    return 0
}

research_synthesis_already_complete() {
    local task_group="$1" keep_previous="${2:-false}" result_var="${3:-}"
    local manifest="$RESEARCH_RUN_DIR/manifest.json" status name expected_sha completed_file actual_sha path_hex
    status=$(research_manifest_value "$manifest" status) || return 1
    if [[ "$status" != completed && "$keep_previous" != true ]]; then
        # Resume retries interrupted drafts, but a known rejected replacement
        # can still serve its previous verified publication.
        [[ "$keep_previous" == rejected-draft && "$status" == blocked ]] || return 1
        [[ "$(research_manifest_value "$manifest" stage)" == verification_failed ]] || return 1
    fi
    name=$(research_manifest_value "$manifest" synthesis_name) || return 1
    expected_sha=$(research_manifest_value "$manifest" synthesis_sha256) || return 1
    if [[ -z "$name" && -z "$expected_sha" && "$status" == completed ]]; then
        # The earlier writer recorded the path in the completion event. Match
        # the last event and the saved draft before trusting a legacy result.
        local last_completion expected_event
        last_completion=$(grep -F '"event":"run.complete","detail":' "$RESEARCH_RUN_DIR/events.jsonl" | tail -n 1) || return 1
        for completed_file in "$RESULTS_DIR/probe-synthesis-$task_group.md" \
            "$RESULTS_DIR/probe-synthesis-$RESEARCH_RUN_ID.md"; do
            expected_event='"event":"run.complete","detail":'$(research_json_string "synthesis=$completed_file")'}'
            [[ "$last_completion" == *"$expected_event" ]] && break
        done
        [[ "$last_completion" == *"$expected_event" && -f "$completed_file" &&
            -s "$completed_file" && ! -L "$completed_file" &&
            -f "$RESEARCH_RUN_DIR/synthesis-draft.md" ]] || return 1
        cmp -s "$completed_file" "$RESEARCH_RUN_DIR/synthesis-draft.md" || return 1
    else
        [[ "$name" != */* && "$expected_sha" =~ ^[0-9a-f]{64}$ ]] || return 1
        [[ "$name" == "probe-synthesis-$RESEARCH_RUN_ID.md" || "$name" == "probe-synthesis-$task_group.md" ]] || return 1
        path_hex=$(research_manifest_value "$manifest" synthesis_path_hex) || return 1
        if [[ -n "$path_hex" ]]; then
            [[ "$path_hex" =~ ^([0-9a-f]{2})+$ && ! "$path_hex" =~ ^([0-9a-f]{2})*00 ]] || return 1
            printf -v completed_file '%b' "$(sed 's/../\\x&/g' <<< "$path_hex")"
            [[ "$completed_file" == /* && "${completed_file##*/}" == "$name" ]] || return 1
        else
            # Older manifests record the basename and digest only.
            completed_file="$RESULTS_DIR/$name"
        fi
        [[ -f "$completed_file" && -s "$completed_file" && ! -L "$completed_file" ]] || return 1
        actual_sha=$(research_sha256 "$completed_file") || return 1
        [[ "$actual_sha" == "$expected_sha" ]] || return 1
    fi
    if [[ -n "$result_var" ]]; then
        printf -v "$result_var" '%s' "$completed_file" || return 1
    fi
    if [[ "$status" == blocked ]]; then
        log WARN "Using the previous verified research synthesis after a blocked attempt: $completed_file" || true
    else
        log INFO "✓ Research run already complete: $completed_file" || true
    fi
}

# Return the recorded result for durable runs and the task-group path for
# synthesis that ran with durable evidence disabled.
research_synthesis_result() {
    local group="$1" output_var="$2" keep_previous="${3:-false}"
    if [[ -n "${RESEARCH_RUN_DIR:-}" ]]; then
        research_synthesis_already_complete "$group" "$keep_previous" "$output_var"
    else
        printf -v "$output_var" '%s' "$RESULTS_DIR/probe-synthesis-$group.md"
    fi
}

# The caller holds the run's publication lock across collection, drafting,
# verification and the optional repair, which reads the verification report.
research_synthesize_probe() {
    local task_group="$2" prompt="$3" usable="${4:-0}"
    local mode="${5:-recover}" failed_providers="${6:-}" collect_sources=false stage
    case "$mode" in
        resume)
            # A direct verification could have completed between the workflow's
            # initial check and lock acquisition.
            if research_synthesis_already_complete "$task_group" rejected-draft; then return 0; fi
            collect_sources=true
            ;;
        collect) collect_sources=true ;;
        recover)
            if research_synthesis_already_complete "$task_group" true; then return 0; fi
            stage=$(research_manifest_value "$RESEARCH_RUN_DIR/manifest.json" stage) || return 1
            case "$stage" in
                initialized|providers_complete)
                    # Collection publishes the ledger before advancing the manifest.
                    # Preserve any fetched evidence even if catalog publication stopped.
                    if [[ -f "$RESEARCH_RUN_DIR/sources.jsonl" ]]; then
                        research_publish_source_catalog "$RESEARCH_RUN_DIR" || return 1
                    else
                        # Standalone recovery does not fetch new evidence.
                        OCTOPUS_RESEARCH_FETCH=false research_collect_sources "$task_group" || return 1
                    fi
                    ;;
                *)
                    # A subsequent interrupted collection can leave newer snapshots
                    # behind even when a previous catalog was already published.
                    if [[ -e "$RESEARCH_RUN_DIR/sources.jsonl" || -L "$RESEARCH_RUN_DIR/sources.jsonl" ]]; then
                        research_publish_source_catalog "$RESEARCH_RUN_DIR" check || return 1
                    fi
                    ;;
            esac
            ;;
    esac
    if [[ -n "$failed_providers" ]]; then
        research_run_update "providers_complete" "running" "usable=$usable failed=$failed_providers" || return 1
    fi
    if [[ "$collect_sources" == true ]]; then
        research_collect_sources "$task_group" || return 1
    fi
    _synthesize_probe_results "$task_group" "$prompt" "$usable"
}

research_synthesis_select_draft() {
    local synthesis_file="$1" task_group="$2"
    RESEARCH_SYNTHESIS_DRAFT_FILE="$synthesis_file"
    if [[ -n "${RESEARCH_RUN_DIR:-}" ]]; then
        RESEARCH_SYNTHESIS_DRAFT_FILE="$RESEARCH_RUN_DIR/synthesis-draft.md"
        research_run_update "drafting" "running" "task_group=$task_group" || return 1
    fi
}

research_cleanup_synthesis_publication() {
    local staged="$1" previous="$2" synthesis_file="$3" digest="$4" manifest="$5" destination_dir="$6" path_hex="$7"
    # Complete any rollback even if the caller signals again during cleanup.
    trap '' INT TERM
    # The staged entry disappears at rename. The manifest can commit before
    # research_run_update returns, so consult it before rolling anything back.
    if [[ ! -e "$staged" ]] &&
       ! { [[ "$(research_manifest_value "$manifest" status)" == completed ]] &&
           [[ "$(research_manifest_value "$manifest" synthesis_name)" == "${synthesis_file##*/}" ]] &&
           [[ "$(research_manifest_value "$manifest" synthesis_sha256)" == "$digest" ]] &&
           [[ "$(research_manifest_value "$manifest" synthesis_path_hex)" == "$path_hex" ]]; }; then
        if [[ -L "$synthesis_file" || ! -f "$synthesis_file" ||
              "$(research_sha256 "$synthesis_file")" != "$digest" ]]; then
            printf 'Research synthesis changed during publication: %s\n' "$synthesis_file" >&2
        elif [[ -e "$previous" || -L "$previous" ]]; then
            mv -f -- "$previous" "$destination_dir/" || true
        else
            rm -f -- "$synthesis_file" || true
        fi
        if [[ -e "$previous" || -L "$previous" ]]; then
            printf 'Could not restore the previous research synthesis. Its backup is at: %s\n' "$previous" >&2
            return
        fi
    fi
    rm -f -- "$staged" "$previous"
    rmdir -- "${previous%/*}" "${staged%/*}"
}

research_synthesis_publish() (
    local draft_file="$1" synthesis_file="$2"
    [[ -n "${RESEARCH_RUN_DIR:-}" ]] || return 0
    # RESULTS_DIR belongs to the current session, so bind the commit to the
    # actual publication path even when a later session uses another directory.
    [[ "$synthesis_file" == /* ]] || synthesis_file="$PWD/$synthesis_file"
    local destination_dir staging_dir staged synthesis_sha256 previous_dir previous path_hex
    destination_dir="${synthesis_file%/*}"
    destination_dir="${destination_dir:-/}"
    # Encode path bytes for the shell-only manifest reader, including JSON escapes.
    path_hex=$(printf '%s' "$synthesis_file" | od -An -v -tx1 | tr -d '[:space:]') || return 2
    [[ -n "$path_hex" ]] || return 2
    if ! staging_dir=$(mktemp -d "$destination_dir/.synthesis.XXXXXX"); then
        printf 'Could not stage research synthesis: %s\n' "$synthesis_file" >&2
        return 2
    fi
    staged="$staging_dir/${synthesis_file##*/}"
    # Bash 3.2 can drop function locals before the subshell's EXIT trap.
    # shellcheck disable=SC2064
    trap "rm -f -- $(printf '%q' "$staged"); rmdir -- $(printf '%q' "$staging_dir")" EXIT
    # Enter EXIT cleanup even when cancellation arrives during verification.
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if ! (umask 077; cat < "$draft_file" > "$staged"); then
        printf 'Could not stage research synthesis: %s\n' "$synthesis_file" >&2
        return 2
    fi
    # Verify the private copy that will be published. The draft may be replaced
    # while verification is running or as a later attempt rewrites the draft.
    if [[ ! -s "$staged" ]]; then
        printf 'Cannot publish an empty research synthesis: %s\n' "$synthesis_file" >&2
        return 2
    fi
    # Only 1 authorizes a repair using findings written by this verification.
    local verification_status=0
    research_verify_synthesis "$staged" || verification_status=$?
    if [[ "$verification_status" == 1 ]]; then
        research_run_update "verification_failed" "blocked" \
            "report=$RESEARCH_RUN_DIR/verification.json" || true
        log ERROR "Research synthesis failed mechanical evidence verification: $RESEARCH_RUN_DIR/verification.json"
        return 1
    fi
    if [[ "$verification_status" != 0 ]]; then
        research_run_update "verification_unavailable" "blocked" || true
        log ERROR "Could not write research verification evidence: $RESEARCH_RUN_DIR"
        return 2
    fi
    # Passing the parent to mv makes it rename the staged basename directly.
    # A directory at the final path causes the rename to fail on GNU and BSD mv.
    if ! synthesis_sha256=$(research_sha256 "$staged") ||
        [[ ! "$synthesis_sha256" =~ ^[0-9a-f]{64}$ ]]; then
        printf 'Could not hash verified research synthesis: %s\n' "$synthesis_file" >&2
        return 2
    fi
    previous_dir="$staging_dir/previous"
    previous="$previous_dir/${synthesis_file##*/}"
    mkdir -- "$previous_dir" || return 2
    # Retain the old directory entry until the manifest commits the replacement.
    # Preserve symlinks as entries without reading their targets.
    # shellcheck disable=SC2064
    trap "research_cleanup_synthesis_publication $(printf '%q ' "$staged" "$previous" "$synthesis_file" "$synthesis_sha256" "$RESEARCH_RUN_DIR/manifest.json" "$destination_dir" "$path_hex")" EXIT
    if [[ -L "$synthesis_file" || -e "$synthesis_file" ]]; then
        if [[ ! -L "$synthesis_file" && ! -f "$synthesis_file" ]] ||
           ! cp -pP -- "$synthesis_file" "$previous"; then
            printf 'Could not preserve the previous research synthesis: %s\n' "$synthesis_file" >&2
            return 2
        fi
    fi
    if ! mv -f -- "$staged" "$destination_dir/"; then
        printf 'Could not publish research synthesis: %s\n' "$synthesis_file" >&2
        return 2
    fi
    if ! research_run_update "complete" "completed" "synthesis=$synthesis_file" \
        "${synthesis_file##*/}" "$synthesis_sha256" "$path_hex"; then
        printf 'Could not record research completion for: %s\n' "$synthesis_file" >&2
        return 2
    fi
)

research_synthesis_repairable_findings() {
    local report="$1"
    [[ -r "$report" ]] && command -v jq >/dev/null 2>&1 || return 0
    jq -r '.checks[]
        | select(.kind | IN("missing_citation", "unresolved_local_citation", "unknown_source", "false_consensus", "number_mismatch", "quote_mismatch"))
        | "- line \(.line) [\(.kind)]: \(.detail)"' "$report" 2>/dev/null || true
}

research_url_parts() {
    local url="$1"
    local re='^https://([^/?#]+)(/[^?#]*)?(\?[^#]*)?([#].*)?$'
    [[ "$url" =~ $re ]] || return 1
    local authority="${BASH_REMATCH[1]}"
    local raw_path="${BASH_REMATCH[2]:-/}${BASH_REMATCH[3]}"
    [[ "$authority" != *"@"* && "$authority" != *"["* && "$authority" != *"]"* ]] || return 1
    case "$authority" in
        *:*) [[ "$authority" == *:443 ]] || return 1; authority="${authority%:443}" ;;
    esac
    authority=$(printf '%s' "$authority" | tr '[:upper:]' '[:lower:]')
    [[ "$authority" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || return 1
    [[ "$authority" != *..* && "$authority" != .* && "$authority" != *. ]] || return 1
    case "$authority" in
        localhost|localhost.*|*.localhost|*.local|*.internal|*.home|*.lan) return 1 ;;
    esac
    RESEARCH_URL_HOST="$authority"
    RESEARCH_URL_PATH="$raw_path"
    export RESEARCH_URL_HOST RESEARCH_URL_PATH
}

research_ipv4_is_public() {
    local ip="$1"
    awk -F. '
        NF != 4 { exit 1 }
        { for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) exit 1 }
        $1 == 0 || $1 == 10 || $1 == 127 { exit 1 }
        $1 == 100 && $2 >= 64 && $2 <= 127 { exit 1 }
        $1 == 169 && $2 == 254 { exit 1 }
        $1 == 172 && $2 >= 16 && $2 <= 31 { exit 1 }
        $1 == 192 && ($2 == 0 || $2 == 168) { exit 1 }
        $1 == 192 && $2 == 0 && $3 == 2 { exit 1 }
        $1 == 198 && ($2 == 18 || $2 == 19 || ($2 == 51 && $3 == 100)) { exit 1 }
        $1 == 203 && $2 == 0 && $3 == 113 { exit 1 }
        $1 >= 224 { exit 1 }
        { exit 0 }
    ' <<< "$ip"
}

research_resolve_ipv4() {
    local host="$1"
    if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        local first second third fourth octet
        IFS=. read -r first second third fourth <<< "$host"
        for octet in "$first" "$second" "$third" "$fourth"; do
            case "$octet" in
                0|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;;
                *) return 1 ;;
            esac
            [[ "$octet" -le 255 ]] || return 1
        done
        printf '%s.%s.%s.%s\n' "$first" "$second" "$third" "$fourth"
    elif command -v getent >/dev/null 2>&1; then
        getent ahostsv4 "$host" 2>/dev/null | awk '{print $1}' | sort -u
    elif command -v dig >/dev/null 2>&1; then
        dig +short A "$host" 2>/dev/null | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/'
    elif command -v dscacheutil >/dev/null 2>&1; then
        dscacheutil -q host -a name "$host" 2>/dev/null | sed -n 's/^ip_address: //p' | awk '/^[0-9]+\./'
    else
        return 1
    fi
}

research_validate_fetch_target() {
    local url="$1"
    research_url_parts "$url" || return 1
    local addresses ip found=false
    addresses=$(research_resolve_ipv4 "$RESEARCH_URL_HOST") || return 1
    while IFS= read -r ip; do
        [[ -n "$ip" ]] || continue
        found=true
        research_ipv4_is_public "$ip" || return 1
    done <<< "$addresses"
    [[ "$found" == "true" ]] || return 1
    RESEARCH_URL_IP=$(printf '%s\n' "$addresses" | head -1)
    export RESEARCH_URL_IP
}

research_resolve_redirect() {
    local base="$1" location="$2"
    location=${location//$'\r'/}
    case "$location" in
        https://*) printf '%s\n' "${location%%#*}" ;;
        //*) printf 'https:%s\n' "${location%%#*}" ;;
        /*)
            research_url_parts "$base" || return 1
            printf 'https://%s%s\n' "$RESEARCH_URL_HOST" "${location%%#*}"
            ;;
        *)
            research_url_parts "$base" || return 1
            local base_path="${RESEARCH_URL_PATH%%\?*}"
            local directory="${base_path%/*}"
            printf 'https://%s%s/%s\n' "$RESEARCH_URL_HOST" "$directory" "${location%%#*}"
            ;;
    esac
}

research_fetch_url() {
    local url="$1" output="$2"
    local max_bytes="${3:-${OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES:-2097152}}"
    local max_redirects="${OCTOPUS_RESEARCH_MAX_REDIRECTS:-5}"
    [[ "$max_bytes" =~ ^[1-9][0-9]*$ && "$max_redirects" =~ ^[0-9]+$ ]] || return 2
    command -v curl >/dev/null 2>&1 || return 127
    local current="$url" hop=0 tmp_body="${output}.tmp.$$" tmp_headers="${output}.headers.$$"
    rm -f "$tmp_body" "$tmp_headers"
    while :; do
        research_validate_fetch_target "$current" || { rm -f "$tmp_body" "$tmp_headers"; return 3; }
        local code curl_status=0
        local prior_errexit=false
        case "$-" in *e*) prior_errexit=true; set +e ;; esac
        # -q prevents a user's curlrc from injecting headers, proxies, or
        # other request behavior into this bounded evidence fetch.
        curl -q --silent --show-error --request GET \
            --output - --dump-header "$tmp_headers" \
            --proto '=https' --proto-redir '=https' \
            --max-redirs 0 --connect-timeout 10 --max-time 30 \
            --max-filesize "$max_bytes" --noproxy '*' \
            --resolve "${RESEARCH_URL_HOST}:443:${RESEARCH_URL_IP}" \
            "$current" | head -c "$((max_bytes + 1))" > "$tmp_body"
        local pipeline_curl_status="${PIPESTATUS[0]}" pipeline_head_status="${PIPESTATUS[1]}"
        curl_status="$pipeline_curl_status"
        local head_status="$pipeline_head_status"
        [[ "$prior_errexit" == "true" ]] && set -e
        [[ "$head_status" -eq 0 ]] || { rm -f "$tmp_body" "$tmp_headers"; return 1; }
        code=$(awk '/^HTTP\/[0-9.]+[[:space:]]+[0-9]+/ { value=$2 } END { print value }' "$tmp_headers" 2>/dev/null)
        [[ "$code" =~ ^[0-9]{3}$ ]] || { rm -f "$tmp_body" "$tmp_headers"; return 22; }
        case "$code" in
            2??)
                local size
                size=$(wc -c < "$tmp_body" 2>/dev/null | tr -d '[:space:]')
                [[ "$size" =~ ^[0-9]+$ && "$size" -le "$max_bytes" ]] \
                    || { rm -f "$tmp_body" "$tmp_headers"; return 63; }
                [[ "$curl_status" -eq 0 ]] || { rm -f "$tmp_body" "$tmp_headers"; return "$curl_status"; }
                mv -f "$tmp_body" "$output"
                rm -f "$tmp_headers"
                RESEARCH_FETCH_FINAL_URL="$current"
                export RESEARCH_FETCH_FINAL_URL
                return 0
                ;;
            301|302|303|307|308)
                [[ "$hop" -lt "$max_redirects" ]] || { rm -f "$tmp_body" "$tmp_headers"; return 47; }
                local location
                location=$(sed -n 's/^[Ll]ocation:[[:space:]]*//p' "$tmp_headers" | tail -1 | tr -d '\r')
                [[ -n "$location" ]] || { rm -f "$tmp_body" "$tmp_headers"; return 47; }
                current=$(research_resolve_redirect "$current" "$location") || { rm -f "$tmp_body" "$tmp_headers"; return 3; }
                hop=$((hop + 1))
                rm -f "$tmp_body" "$tmp_headers"
                ;;
            *) rm -f "$tmp_body" "$tmp_headers"; return 22 ;;
        esac
    done
}

research_canonical_url() {
    local url="$1"
    url="${url%%#*}"
    while :; do
        case "$url" in
            *\)|*\"|*\.|*\,|*\;|*:) url="${url%?}" ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$url"
}

research_extract_urls() {
    grep -Eo "https://[^][()<>{}\"'[:space:]]+" "$1" 2>/dev/null \
        | sed -E 's/\\[nrt].*$//; s/\\+$//; /^https:\/\/$/d' || true
}

research_physical_path() {
    local path="$1" dir target hops=0
    while :; do
        dir=$(cd "$(dirname "$path")" 2>/dev/null && pwd -P) || return 1
        path="$dir/$(basename "$path")"
        [[ -L "$path" ]] || break
        hops=$((hops + 1))
        [[ "$hops" -le 8 ]] || return 1
        target=$(readlink "$path") || return 1
        case "$target" in
            /*) path="$target" ;;
            *) path="$dir/$target" ;;
        esac
    done
    printf '%s\n' "$path"
}

research_local_citation_tokens() {
    printf '%s\n' "$1" \
        | sed -E 's#[A-Za-z][A-Za-z0-9+.-]*://[^[:space:]]*##g' \
        | grep -Eo '[A-Za-z0-9_.@+~/-]*[./][A-Za-z0-9_.@+~/-]*:[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*' \
        | awk '!seen[$0]++ { print length($0) "\t" $0 }' | sort -rn | cut -f2- || true
}

research_resolve_local_citation() {
    local root="$1" token="$2"
    local path="${token%:*}" spec="${token##*:}"
    [[ -n "$root" && "$root" != "/" && -n "$path" ]] || return 1
    [[ "$spec" =~ ^[0-9]{1,9}(-[0-9]{1,9})?(,[0-9]{1,9}(-[0-9]{1,9})?)*$ ]] || return 1
    case "$path" in
        /*) ;;
        *) path="$root/${path#./}" ;;
    esac
    local physical line_count range start end
    physical=$(research_physical_path "$path") || return 1
    case "$physical" in
        "$root"/*) ;;
        *) return 1 ;;
    esac
    [[ -f "$physical" && -r "$physical" ]] || return 1
    # Cap cited files like fetched snapshots before counting lines or normalizing
    # their contents. BSD wc pads its count, so strip whitespace.
    local size max_bytes="${OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES:-2097152}"
    [[ "$max_bytes" =~ ^[0-9]{1,15}$ ]] || max_bytes=2097152
    max_bytes=$((10#$max_bytes))
    size=$(wc -c < "$physical" 2>/dev/null | tr -d '[:space:]') || return 1
    [[ "$size" =~ ^[0-9]+$ ]] && (( 10#$size <= 10#$max_bytes )) || return 1
    line_count=$(awk 'END { print NR }' "$physical" 2>/dev/null) || return 1
    for range in ${spec//,/ }; do
        start=$((10#${range%-*}))
        end=$((10#${range#*-}))
        [[ "$start" -ge 1 && "$start" -le "$end" && "$end" -le "$line_count" ]] || return 1
    done
    printf '%s|%s\n' "${physical#"$root"/}" "$physical"
}

research_normalize_local_file() {
    [[ -r "$1" ]] || return 1
    LC_ALL=C awk '{ gsub(/[\r\t\f\v ]+/, " "); print }' < "$1" 2>/dev/null
}

research_canonical_line_spec() {
    local spec="$1" range start end out=""
    for range in ${spec//,/ }; do
        start=$((10#${range%-*}))
        end=$((10#${range#*-}))
        if [[ "$start" -eq "$end" ]]; then
            out="${out:+${out},}${start}"
        else
            out="${out:+${out},}${start}-${end}"
        fi
    done
    printf '%s\n' "$out"
}

research_extract_local_lines() {
    local file="$1" spec="$2" join_mode="${3:-lines}"
    [[ -r "$file" ]] || return 1
    LC_ALL=C awk -v spec="$spec" -v join_mode="$join_mode" '
        BEGIN {
            n = split(spec, parts, ",")
            for (i = 1; i <= n; i++) {
                if (parts[i] == "") continue
                dash = index(parts[i], "-")
                if (dash > 0) {
                    s = substr(parts[i], 1, dash - 1) + 0
                    e = substr(parts[i], dash + 1) + 0
                } else {
                    s = parts[i] + 0
                    e = s
                }
                if (s >= 1 && s <= e) {
                    rc++
                    rstart[rc] = s
                    rend[rc] = e
                }
            }
            prev_nr = 0
            buf = ""
        }
        {
            in_range = 0
            for (i = 1; i <= rc; i++) {
                if (NR >= rstart[i] && NR <= rend[i]) {
                    in_range = 1
                    break
                }
            }
            if (!in_range) next
            if (join_mode == "contiguous") {
                if (prev_nr == 0) {
                    buf = $0
                } else if (NR == prev_nr + 1) {
                    buf = buf " " $0
                } else {
                    gsub(/  +/, " ", buf)
                    print buf
                    buf = $0
                }
                prev_nr = NR
            } else {
                print $0
            }
        }
        END {
            if (join_mode == "contiguous" && prev_nr > 0) {
                gsub(/  +/, " ", buf)
                print buf
            }
        }
    ' < "$file"
}

research_source_field() {
    local sources="$1" source_id="$2" field="$3"
    if command -v jq >/dev/null 2>&1; then
        jq -r --arg id "$source_id" --arg field "$field" \
            'select(.source_id == $id) | .[$field] // ""' "$sources" 2>/dev/null | head -1
    else
        sed -n '/"source_id":"'"$source_id"'"/s/.*"'"$field"'":"\([^"]*\)".*/\1/p' "$sources" | head -1
    fi
}

research_extract_numbers() {
    local line="$1"
    # Do not mistake ordered-list markers ("1." / "2)" / "**3.**") for
    # factual values.
    line=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]*([-*+][[:space:]]*)?(\*\*|__|\*|_)?[0-9]+[.)](\*\*|__|\*|_)?[[:space:]]+//')
    printf '%s\n' "$line" | research_numeric_claims | sort -u || true
}

# A synthesis that numbers its findings refers back to them: "See point 2.",
# "points 2 and 3", "item 4:". A whole number after point(s) or item(s), or
# continuing such a list with a comma, "and", "or" or "&", is not a numeric claim
# when no other word follows it. "2 retries", "point 40 requests" and
# "section 2" are still checked.
research_numeric_claims() {
    LC_ALL=C awk '
    function unformat(text,    at, marker, width, previous, following, depth, result, piece, scan, paren_depth, marks, starts, drops, ticks, next_tick, parens, close_paren, destination_depth) {
        # Pair equal-length backtick runs once. Literal code and destinations
        # must not open or close emphasis in the surrounding prose.
        scan = 1
        while (match(substr(text, scan), /`+/)) {
            at = scan + RSTART - 1; width = RLENGTH
            if (width in ticks) next_tick[ticks[width]] = at
            ticks[width] = at; scan = at + width
        }
        # Index balanced destinations once, including nested parentheses.
        # Re-scanning an unterminated destination at every ]( is quadratic.
        scan = 1; paren_depth = 0; destination_depth = 0
        while (scan <= length(text)) {
            marker = substr(text, scan, 1)
            if (marker == "\\") { scan += 2; continue }
            if (scan in next_tick && destination_depth == 0) {
                match(substr(text, scan), /^`+/)
                scan = next_tick[scan] + RLENGTH; continue
            }
            if (marker == "(") {
                parens[++paren_depth] = scan
                # Backticks inside a destination are literal, even if a
                # matching run follows the link in ordinary prose.
                if (destination_depth == 0 && substr(text, scan - 1, 1) == "]") destination_depth = paren_depth
            }
            if (marker == ")" && paren_depth > 0) {
                if (paren_depth == destination_depth) destination_depth = 0
                close_paren[parens[paren_depth--]] = scan
            }
            scan++
        }
        at = 1; depth = 0
        while (at <= length(text)) {
            marker = substr(text, at, 1)
            if (marker == "\\") { at += 2; continue }
            if (at in next_tick) {
                match(substr(text, at), /^`+/)
                at = next_tick[at] + RLENGTH; continue
            }
            if (substr(text, at, 2) == "](" && (at + 1) in close_paren) {
                at = close_paren[at + 1] + 1; continue
            }
            if (substr(text, at, 2) == "][" && match(substr(text, at + 2), /^[^]]*\]/)) {
                at += 2 + RLENGTH; continue
            }
            if (marker != "*" && marker != "_") { at++; continue }
            while (substr(text, at + length(marker), 1) == substr(marker, 1, 1)) marker = marker substr(marker, 1, 1)
            width = length(marker)
            previous = substr(text, at - 1, 1)
            following = substr(text, at + width, 1)
            if (depth > 0 && marks[depth] == marker && previous !~ /[ \t]/ &&
                (substr(marker, 1, 1) == "*" || following !~ /[0-9A-Za-z]/)) {
                drops[starts[depth]] = width; drops[at] = width; depth--
            } else if (following != "" && following !~ /[ \t]/ &&
                       (at == 1 || previous !~ /[0-9A-Za-z_]/ || (depth > 0 && previous == "_"))) {
                depth++; marks[depth] = marker; starts[depth] = at
            }
            at += width
        }
        result = ""; piece = 1
        for (at = 1; at <= length(text); at++) {
            if (at in drops) {
                result = result substr(text, piece, at - piece)
                at += drops[at] - 1; piece = at + 1
            }
        }
        return result substr(text, piece)
    }
    function ordinal_reference(before, after, start, number,    gap, label, label_prefix, list_join, list_number, list_reference, section_reference) {
        label_prefix = "[*_]*(points?|items?|findings?|risks?|probes?|conflicts?|decisions?|gaps?)[*_]*([ \\t]+|[ \\t]*:[*_]*[ \\t]*)"
        label = label_prefix "$"
        list_join = "([ \\t]*,[ \\t]*|[ \\t]*,?[ \\t]*((and|or)[ \\t]+|&[ \\t]*))"
        list_number = "(" label_prefix ")?[*_]*[0-9]+([.,][0-9]+)*[*_]*"
        section_reference = (tolower(before) ~ /(^|[(;.!?|]|(^|[^0-9a-z_])see[ \t])[ \t]*([-*+][ \t]+)?[*_]*(findings?|risks?|probes?|conflicts?|decisions?|gaps?)[*_]*([ \t]+|[ \t]*:[*_]*[ \t]*)$/)
        # Commas without spaces can join references, but keep thousands groups
        # and decimal values as claims even beside point/item labels.
        if (number !~ /^[0-9]+$/) {
            if (number !~ /^[0-9]+(,[0-9]+)+$/ || number ~ /^[0-9][0-9]?[0-9]?(,[0-9][0-9][0-9])+$/) return 0
            if (tolower(before) !~ ("(^|[^0-9a-z_])" label) && !section_reference && ord_end == 0) return 0
        }
        # Quantities, including range endpoints and fraction numerators,
        # remain substantive before any label/list exemptions.
        # A trailing total describes quantities throughout the list.
        if (tolower(after) ~ ("^(" list_join list_number ")*[ \\t]*,?[ \\t]+in[ \\t]+total([^0-9a-z_]|$)")) return 0
        if (after ~ /^[ \t]*(-|\342\200\223|\342\200\224|\342\210\222|\/)[ \t]*[*_]*[0-9]/) return 0
        if (after ~ /^[ \t]*%/) return 0
        if (after ~ /^[ \t]*\+/) return 0
        if (after ~ /^[ \t]*&/ && tolower(after) !~ ("^[ \\t]*&[ \\t]*" list_number)) return 0
        # Link labels, including relative, fragment and reference links, can
        # name units. Keep the quantity even for a shortcut reference label.
        if (after ~ /^[ \t]*\[[^]]+\]/) return 0
        if (after ~ /^[ \t]*[*_`(]*([0-9A-Za-z]|\302\260|\302\265|\316\274)/ && tolower(after) !~ /^[ \t]+(and|or)[ \t]/) return 0
        # Check every list member before exemptions, including its final number.
        # Conjunctions continue references only before a number or numbered label.
        if (tolower(after) ~ /^[ \t]+(and|or)[ \t]/ &&
            tolower(after) !~ /^[ \t]+(and|or)[ \t]+([*_]*(points?|items?|findings?|risks?|probes?|conflicts?|decisions?|gaps?)[*_]*([ \t]+|[ \t]*:[*_]*[ \t]*))?[*_]*[0-9]/) return 0
        gap = tolower(substr(line, ord_end, start - ord_end))
        list_reference = (ord_end > 0 && gap ~ ("^" list_join label))
        # A label may describe a score or count. Only standalone labels,
        # including Markdown list items, and explicit references are exempt.
        # "and"/"or" continues a reference list only after a skipped reference
        # or a section number, so "points: 50 and items: 10" stays a claim.
        if (section_reference) return 1
        if (tolower(before) ~ ("(^|[^0-9a-z_])" label) &&
            tolower(before) !~ ("(^|[;.!?|])[ \\t]*([-*+][ \\t]+)?" label) &&
            !list_reference &&
            tolower(before) !~ ("(^|[^0-9a-z_])(see|sections?[ \\t]+[0-9]+[ \\t]*,?[ \\t]*(and|or)|refer[ \\t]+to|(corrected|covered|described|discussed|explained|listed|shown|noted|mentioned|addressed|detailed)[ \\t]+in)[ \\t]+" label)) return 0
        if (tolower(before) ~ ("(^|[^0-9a-z_])" label)) return 1
        return (ord_end > 0 && gap ~ ("^" list_join "$"))
    }
    {
        line = $0
        # Treat common nonbreaking unit/list spaces like ASCII spaces under C locale.
        gsub(/\302\240|\342\200\257/, " ", line)
        line = unformat(line)
        # Nested emphasis can expose a list marker missed by the first pass.
        sub(/^[ \t]*([-*+][ \t]*)?[0-9]+[.)][ \t]+/, "", line)
        pos = 1; id_end = -1; ord_end = 0
        while (match(substr(line, pos), /[0-9]+([.,][0-9]+)*%?/)) {
            start = pos + RSTART - 1; len = RLENGTH; pos = start + len
            before = substr(line, 1, start - 1); after = substr(line, pos)
            # Strip paired emphasis around this number before checking either
            # reference context or identifier boundaries. Units still follow
            # the closing marker and must remain substantive quantities.
            # Underscores within an identifier are not emphasis delimiters.
            emphasis_width = 0
            if (match(before, /(\*\*|__|\*|_)$/)) {
                emphasis = substr(before, RSTART)
                emphasis_prefix = substr(before, 1, RSTART - 1)
                if (emphasis_prefix !~ /[0-9A-Za-z]$/ && substr(after, 1, length(emphasis)) == emphasis) {
                    emphasis_width = length(emphasis)
                    before = substr(before, 1, length(before) - emphasis_width)
                    after = substr(after, emphasis_width + 1)
                }
            }
            match(before, /[0-9A-Za-z]*$/); word = substr(before, RSTART)
            match(after, /^[0-9A-Za-z]*/); word = word substr(line, start, len) substr(after, 1, RLENGTH)
            hyphen_word = ""
            if (match(before, /[0-9A-Za-z]+-$/)) hyphen_word = substr(before, RSTART, RLENGTH - 1)
            if (before ~ /([A-Za-z_#]|\302\247)$/ || hyphen_word ~ /^[A-Za-z]/ \
                || (start == id_end + 1 && before ~ /-$/) \
                || (length(word) >= 7 && length(word) <= 40 && word ~ /^[0-9a-f]*[a-f][0-9a-f]*$/)) {
                id_end = pos
                continue
            }
            if (ordinal_reference(before, after, start - emphasis_width, substr(line, start, len))) {
                ord_end = pos + emphasis_width
                continue
            }
            print substr(line, start, len)
        }
    }'
}

research_number_in_snapshot() {
    local number="$1" snapshot="$2" escaped
    escaped=$(printf '%s' "$number" | sed 's/[.[\*^$\\]/\\&/g')
    if [[ "$number" == *% ]]; then
        grep -Ei -c "(^|[^0-9])${escaped}([^0-9]|$)" "$snapshot" >/dev/null
    else
        grep -Ei -c "(^|[^0-9])${escaped}([^0-9%]|$)" "$snapshot" >/dev/null
    fi
}

research_collect_sources() {
    local task_group="$1" run_dir="${RESEARCH_RUN_DIR:?}"
    local sources="$run_dir/sources.jsonl" tmp="$run_dir/.sources.$$"
    local seen="$run_dir/.source-urls.$$"
    : > "$tmp"; : > "$seen"
    local fetch_max
    case "${RESEARCH_INTENSITY:-standard}" in quick) fetch_max=0 ;; deep) fetch_max=20 ;; *) fetch_max=8 ;; esac
    fetch_max="${OCTOPUS_RESEARCH_FETCH_MAX:-$fetch_max}"
    [[ "$fetch_max" =~ ^[0-9]+$ ]] || fetch_max=0
    [[ "${OCTOPUS_RESEARCH_FETCH:-true}" == "true" ]] || fetch_max=0
    local index=0 fetched=0 result url canonical host source_id status reason snapshot sha independence
    local provider_results_dir="${RESEARCH_PROVIDER_RESULTS_DIR:-$RESULTS_DIR}"
    for result in "$provider_results_dir"/*-probe-${task_group}-*.md; do
        [[ -f "$result" ]] || continue
        probe_result_file_is_usable "$result" || continue
        while IFS= read -r url; do
            canonical=$(research_canonical_url "$url")
            [[ -n "$canonical" ]] || continue
            grep -Fxc -- "$canonical" "$seen" >/dev/null 2>&1 && continue
            printf '%s\n' "$canonical" >> "$seen"
            index=$((index + 1)); printf -v source_id 'S%03d' "$index"
            status="not_fetched"; reason="budget"; sha=""; independence=""
            if research_url_parts "$canonical"; then
                host="$RESEARCH_URL_HOST"
                independence="host:$host"
                snapshot="$run_dir/snapshots/${source_id}.body"
                if [[ "$fetched" -lt "$fetch_max" ]]; then
                    if research_fetch_url "$canonical" "$snapshot"; then
                        fetched=$((fetched + 1)); status="fetched"; reason=""
                        sha=$(research_sha256 "$snapshot" 2>/dev/null || true)
                        [[ -n "$sha" ]] && independence="content:$sha"
                        canonical="${RESEARCH_FETCH_FINAL_URL:-$canonical}"
                    else
                        status="fetch_failed"; reason="blocked_or_unavailable"
                    fi
                fi
            else
                host=""; status="rejected"; reason="unsafe_url"; independence="rejected:$source_id"
            fi
            printf '{"source_id":%s,"url":%s,"canonical_url":%s,"publisher":%s,"provider_artifact":%s,"retrieved_at":%s,"fetch_status":%s,"reason":%s,"content_sha256":%s,"independence_key":%s}\n' \
                "$(research_json_string "$source_id")" "$(research_json_string "$url")" \
                "$(research_json_string "$canonical")" "$(research_json_string "$host")" \
                "$(research_json_string "$(basename "$result")")" \
                "$(research_json_string "$(date -u +"%Y-%m-%dT%H:%M:%SZ")")" \
                "$(research_json_string "$status")" "$(research_json_string "$reason")" \
                "$(research_json_string "$sha")" "$(research_json_string "$independence")" >> "$tmp"
        done < <(research_extract_urls "$result")
    done
    rm -f "$seen"
    if [[ -d "$sources" ]] || ! mv -f "$tmp" "$sources"; then
        rm -f "$tmp"
        return 1
    fi
    research_publish_source_catalog "$run_dir"
}

research_publish_source_catalog() (
    local run_dir="$1" sources="$1/sources.jsonl" catalog="$1/source-catalog.md" mode="${2:-publish}"
    local staged source_ids sid surl spub sind sstatus snapshot expected_sha actual_sha index=0 fetched=0
    [[ -f "$sources" && -r "$sources" ]] || return 1
    source_ids=$(sed -n 's/.*"source_id":"\([^"]*\)".*/\1/p' "$sources") || return 1
    if [[ "$mode" == check ]]; then
        staged=/dev/null
    else
        [[ ! -d "$catalog" ]] || return 1
        staged=$(mktemp "$run_dir/.source-catalog.XXXXXXXX") || return 1
        # Bash 3.2 can drop function locals before running the EXIT trap.
        # shellcheck disable=SC2064
        trap "rm -f -- $(printf '%q' "$staged")" EXIT
    fi
    {
        printf '%s\n\n' '# Research Source Catalog' || return 1
        if [[ -z "$source_ids" ]]; then
            echo "No external source URLs were found. Treat provider conclusions as analysis, not independent evidence."
        else
            while IFS= read -r sid; do
                surl=$(research_source_field "$sources" "$sid" canonical_url) || return 1
                spub=$(research_source_field "$sources" "$sid" publisher) || return 1
                sind=$(research_source_field "$sources" "$sid" independence_key) || return 1
                sstatus=$(research_source_field "$sources" "$sid" fetch_status) || return 1
                if [[ "$sstatus" == fetched ]]; then
                    # An interrupted collection may have replaced a body before committing its ledger.
                    snapshot="$run_dir/snapshots/${sid}.body"
                    expected_sha=$(research_source_field "$sources" "$sid" content_sha256) || return 1
                    if [[ ! "$sid" =~ ^S[0-9]{3,}$ || ! "$expected_sha" =~ ^[0-9a-f]{64}$ ||
                          ! -f "$snapshot" || -L "$snapshot" ]] ||
                       ! actual_sha=$(research_sha256 "$snapshot") || [[ "$actual_sha" != "$expected_sha" ]]; then
                        printf 'Fetched research snapshot does not match the source ledger: %s\n' "$sid" >&2
                        return 1
                    fi
                    fetched=$((fetched + 1))
                fi
                printf -- '- [source:%s] %s (publisher: %s; independence: %s; snapshot: %s)\n' \
                    "$sid" "$surl" "${spub:-unknown}" "$sind" "$sstatus" || return 1
                index=$((index + 1))
            done <<< "$source_ids"
        fi
    } > "$staged" || return 1
    [[ "$mode" != check ]] || return 0
    mv -f "$staged" "$catalog" || return 1
    research_run_update "evidence_ready" "running" "sources=$index fetched=$fetched"
)

research_source_catalog() {
    [[ -r "${RESEARCH_RUN_DIR:-}/source-catalog.md" ]] && cat "$RESEARCH_RUN_DIR/source-catalog.md"
}

research_normalize_snapshot() {
    sed 's/<[^>]*>/ /g; s/&quot;/"/g; s/&#39;/'"'"'/g; s/&nbsp;/ /g; s/&amp;/\&/g' "$1" 2>/dev/null \
        | tr '\n\r\t' '   ' | sed 's/[[:space:]][[:space:]]*/ /g'
}

research_is_sources_heading() {
    local line="${1%$'\r'}"
    local pattern='^##[[:space:]]+[Ss]ources([[:space:]]*(&|and)[[:space:]]+[Aa]ttribution)?[[:space:]]*:?[[:space:]]*$'
    [[ "$line" =~ $pattern ]]
}

research_is_top_level_heading() {
    local line="${1%$'\r'}"
    local pattern='^##?[[:space:]]+'
    [[ "$line" =~ $pattern ]]
}

research_resolve_ledger_id() {
    local exact="$1" num="$2" sources="$3"
    local trimmed padded
    trimmed="${num#"${num%%[!0]*}"}"
    trimmed="${trimmed:-0}"
    printf -v padded 'S%03d' "$trimmed"
    if [[ -n "$exact" ]]; then
        if [[ -r "$sources" ]] && grep -Fc "\"source_id\":\"${exact}\"" "$sources" >/dev/null 2>&1; then
            printf '%s\n' "$exact"
        elif [[ -r "$sources" ]] && grep -Fc "\"source_id\":\"${padded}\"" "$sources" >/dev/null 2>&1; then
            printf '%s\n' "$padded"
        elif [[ -r "$sources" ]] && grep -Fc "\"source_id\":\"S${trimmed}\"" "$sources" >/dev/null 2>&1; then
            printf '%s\n' "S${trimmed}"
        else
            printf '%s\n' "$exact"
        fi
    else
        if [[ -r "$sources" ]] && grep -Fc "\"source_id\":\"${padded}\"" "$sources" >/dev/null 2>&1; then
            printf '%s\n' "$padded"
        elif [[ -r "$sources" ]] && grep -Fc "\"source_id\":\"S${trimmed}\"" "$sources" >/dev/null 2>&1; then
            printf '%s\n' "S${trimmed}"
        else
            printf '%s\n' "$padded"
        fi
    fi
}

research_source_id_for_url() {
    local sources="$1" raw_url="$2"
    [[ -r "$sources" && -s "$sources" ]] || return 1
    local target target_noslash
    target=$(research_canonical_url "$raw_url")
    [[ -n "$target" ]] || return 1
    target_noslash="${target%/}"
    local sid canon url canon_norm url_norm fallback_sid=""
    if command -v jq >/dev/null 2>&1; then
        while IFS=$'\037' read -r sid canon url; do
            [[ -n "$sid" ]] || continue
            if [[ "$canon" == "$target" || "$url" == "$target" ]]; then
                printf '%s\n' "$sid"
                return 0
            fi
            canon_norm=""
            url_norm=""
            [[ -n "$canon" ]] && canon_norm=$(research_canonical_url "$canon")
            [[ -n "$url" ]] && url_norm=$(research_canonical_url "$url")
            if [[ "$canon_norm" == "$target" || "$url_norm" == "$target" ]]; then
                printf '%s\n' "$sid"
                return 0
            fi
            if [[ -z "$fallback_sid" ]]; then
                if [[ -n "$canon_norm" && "${canon_norm%/}" == "$target_noslash" ]] \
                   || [[ -n "$url_norm" && "${url_norm%/}" == "$target_noslash" ]]; then
                    fallback_sid="$sid"
                fi
            fi
        done < <(jq -r '[.source_id // "", .canonical_url // "", .url // ""] | join("\u001f")' "$sources" 2>/dev/null || true)
    else
        local sline
        while IFS= read -r sline || [[ -n "$sline" ]]; do
            [[ -n "$sline" ]] || continue
            sid=$(printf '%s\n' "$sline" | sed -n 's/.*"source_id":"\([^"]*\)".*/\1/p')
            [[ -n "$sid" ]] || continue
            canon=$(printf '%s\n' "$sline" | sed -n 's/.*"canonical_url":"\([^"]*\)".*/\1/p')
            url=$(printf '%s\n' "$sline" | sed -n 's/.*"url":"\([^"]*\)".*/\1/p')
            if [[ "$canon" == "$target" || "$url" == "$target" ]]; then
                printf '%s\n' "$sid"
                return 0
            fi
            canon_norm=""
            url_norm=""
            [[ -n "$canon" ]] && canon_norm=$(research_canonical_url "$canon")
            [[ -n "$url" ]] && url_norm=$(research_canonical_url "$url")
            if [[ "$canon_norm" == "$target" || "$url_norm" == "$target" ]]; then
                printf '%s\n' "$sid"
                return 0
            fi
            if [[ -z "$fallback_sid" ]]; then
                if [[ -n "$canon_norm" && "${canon_norm%/}" == "$target_noslash" ]] \
                   || [[ -n "$url_norm" && "${url_norm%/}" == "$target_noslash" ]]; then
                    fallback_sid="$sid"
                fi
            fi
        done < "$sources"
    fi
    if [[ -n "$fallback_sid" ]]; then
        printf '%s\n' "$fallback_sid"
        return 0
    fi
    return 1
}

research_sources_map_has_num() {
    local map_file="$1" target_num="$2" mnum _
    [[ -r "$map_file" ]] || return 1
    while IFS='|' read -r mnum _; do
        [[ "$mnum" == "$target_num" ]] && return 0
    done < "$map_file"
    return 1
}

research_resolve_sources_entry() {
    local entry_line="$1" sources="$2"
    local bracket_tokens token exact num resolved_id found_ledger=false
    bracket_tokens=$(printf '%s\n' "$entry_line" | grep -Eo '\[source:S[0-9]{1,6}\]|\[S[0-9]{1,6}\]' || true)
    if [[ -n "$bracket_tokens" ]]; then
        while IFS= read -r token; do
            [[ -n "$token" ]] || continue
            case "$token" in
                \[source:S[0-9]*\])
                    exact="${token#\[source:}"
                    exact="${exact%\]}"
                    ;;
                \[S[0-9]*\])
                    exact="${token#\[}"
                    exact="${exact%\]}"
                    ;;
                *) continue ;;
            esac
            num="${exact#S}"
            resolved_id=$(research_resolve_ledger_id "$exact" "$num" "$sources")
            printf 'ledger|%s\n' "$resolved_id"
            found_ledger=true
        done <<< "$bracket_tokens"
        [[ "$found_ledger" == "true" ]] && return 0
    fi

    local url_regex='https?://[^][()<>{}"'\''`[:space:]]+'
    local urls url matched_id="" has_url=false
    urls=$(printf '%s\n' "$entry_line" | grep -Eo "$url_regex" | sed -E 's/\\[nrt].*$//; s/\\+$//' || true)
    if [[ -n "$urls" ]]; then
        has_url=true
        while IFS= read -r url; do
            [[ -n "$url" ]] || continue
            if matched_id=$(research_source_id_for_url "$sources" "$url"); then
                printf 'ledger|%s\n' "$matched_id"
                return 0
            fi
        done <<< "$urls"
    fi

    local line_no_urls bare_tokens bare padded_pat='^S[0-9]{3,6}$'
    line_no_urls=$(printf '%s\n' "$entry_line" | sed -E 's#https?://[^[:space:]]*##g')
    bare_tokens=$(printf '%s\n' "$line_no_urls" | awk '{
        s = $0
        while (match(s, /(^|[^A-Za-z0-9_])S[0-9]+([^A-Za-z0-9_]|$)/)) {
            mstart = RSTART
            chunk = substr(s, mstart, RLENGTH)
            lead = match(chunk, /S[0-9]+/)
            tok = substr(chunk, lead, RLENGTH)
            if (length(tok) <= 7) print tok
            s = substr(s, mstart + lead + length(tok) - 1)
        }
    }' || true)
    if [[ -n "$bare_tokens" && -r "$sources" ]]; then
        while IFS= read -r bare; do
            [[ -n "$bare" ]] || continue
            if [[ "$has_url" == "true" && ! "$bare" =~ $padded_pat ]]; then
                continue
            fi
            if grep -Fc "\"source_id\":\"${bare}\"" "$sources" >/dev/null 2>&1; then
                printf 'ledger|%s\n' "$bare"
                return 0
            fi
        done <<< "$bare_tokens"
    fi

    if [[ "$has_url" == "false" ]]; then
        local local_tokens ltok found_local=false
        local_tokens=$(research_local_citation_tokens "$entry_line")
        if [[ -n "$local_tokens" ]]; then
            while IFS= read -r ltok; do
                [[ -n "$ltok" ]] || continue
                [[ "$ltok" != //* && "${ltok%:*}" == *[A-Za-z]* ]] || continue
                printf 'local|%s\n' "$ltok"
                found_local=true
            done <<< "$local_tokens"
            [[ "$found_local" == "true" ]] && return 0
        fi
    fi

    return 1
}

research_parse_sources_section() {
    local draft="$1" sources="$2" map_file="$3"
    : > "$map_file" || return 2
    local line trimmed_line in_fence=false in_sources=false has_sources_section=false
    local current_num="" current_resolved=false entry_num resolved_lines rline
    local pat_src_prefix='^[[:space:]]*([-*+][[:space:]]+)?(\*\*|__|\*|_)?\[[Ss]ource[[:space:]]+([0-9]{1,6})\](.*)$'
    local pat_ord_prefix='^[[:space:]]*(\*\*|__|\*|_)?([0-9]{1,6})[.)](\*\*|__|\*|_)?[[:space:]]+(.*)$'
    local pat_src_word_prefix='^[[:space:]]*([-*+][[:space:]]+)?(\*\*|__|\*|_)?[Ss]ource[[:space:]]+([0-9]{1,6})(\*\*|__|\*|_)?[[:space:]]*(:|-|—|–)(.*)$'
    local pat_src_anywhere='\[[Ss]ource[[:space:]]+([0-9]{1,6})\]'
    local pat_table_num='^[[:space:]]*\|[[:space:]]*(\*\*|__)?([0-9]{1,6})(\*\*|__)?[[:space:]]*\|(.*)$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        trimmed_line="${line%$'\r'}"
        if [[ "$trimmed_line" == '```'* ]]; then
            if [[ "$in_fence" == "true" ]]; then
                in_fence=false
            else
                in_fence=true
            fi
            continue
        fi
        [[ "$in_fence" == "true" ]] && continue
        if research_is_sources_heading "$trimmed_line"; then
            if [[ "$has_sources_section" == "false" ]]; then
                has_sources_section=true
                printf '__META__|has_sources_section|true\n' >> "$map_file" || return 2
            fi
            if [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
                printf '%s|unmapped|Source %s\n' "$current_num" "$current_num" >> "$map_file" || return 2
            fi
            current_num=""
            current_resolved=false
            in_sources=true
            continue
        elif [[ "$in_sources" == "true" ]] && research_is_top_level_heading "$trimmed_line"; then
            if [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
                printf '%s|unmapped|Source %s\n' "$current_num" "$current_num" >> "$map_file" || return 2
            fi
            current_num=""
            current_resolved=false
            in_sources=false
            continue
        fi
        [[ "$in_sources" == "true" ]] || continue
        [[ -n "${trimmed_line//[[:space:]]/}" ]] || continue
        if [[ "$trimmed_line" == \#* || "$trimmed_line" == '---'* ]]; then
            if [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
                printf '%s|unmapped|Source %s\n' "$current_num" "$current_num" >> "$map_file" || return 2
            fi
            current_num=""
            current_resolved=false
            continue
        fi
        entry_num=""
        if [[ "$trimmed_line" =~ $pat_src_prefix ]]; then
            entry_num="${BASH_REMATCH[3]}"
        elif [[ "$trimmed_line" =~ $pat_ord_prefix ]]; then
            entry_num="${BASH_REMATCH[2]}"
        elif [[ "$trimmed_line" =~ $pat_src_word_prefix ]]; then
            entry_num="${BASH_REMATCH[3]}"
        elif [[ "$trimmed_line" =~ $pat_src_anywhere ]]; then
            entry_num="${BASH_REMATCH[1]}"
        elif [[ "$trimmed_line" =~ $pat_table_num ]]; then
            entry_num="${BASH_REMATCH[2]}"
        fi
        if [[ -n "$entry_num" ]]; then
            entry_num="${entry_num#"${entry_num%%[!0]*}"}"
            entry_num="${entry_num:-0}"
            if [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
                printf '%s|unmapped|Source %s\n' "$current_num" "$current_num" >> "$map_file" || return 2
            fi
            if research_sources_map_has_num "$map_file" "$entry_num"; then
                current_num=""
                current_resolved=true
                continue
            fi
            current_num="$entry_num"
            current_resolved=false
            resolved_lines=$(research_resolve_sources_entry "$trimmed_line" "$sources" || true)
            if [[ -n "$resolved_lines" ]]; then
                while IFS= read -r rline; do
                    [[ -n "$rline" ]] || continue
                    printf '%s|%s\n' "$current_num" "$rline" >> "$map_file" || return 2
                done <<< "$resolved_lines"
                current_resolved=true
            fi
        elif [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
            resolved_lines=$(research_resolve_sources_entry "$trimmed_line" "$sources" || true)
            if [[ -n "$resolved_lines" ]]; then
                while IFS= read -r rline; do
                    [[ -n "$rline" ]] || continue
                    printf '%s|%s\n' "$current_num" "$rline" >> "$map_file" || return 2
                done <<< "$resolved_lines"
                current_resolved=true
            fi
        fi
    done < "$draft" || return 2
    if [[ -n "$current_num" && "$current_resolved" == "false" ]]; then
        printf '%s|unmapped|Source %s\n' "$current_num" "$current_num" >> "$map_file" || return 2
    fi
}

research_extract_mapped_local_citations() {
    local line="$1" sources_map="${2:-}"
    [[ -n "$sources_map" && -r "$sources_map" && -s "$sources_map" ]] || return 0
    local token num trimmed map_num map_kind map_val
    while IFS= read -r token; do
        [[ -n "$token" ]] || continue
        num="${token#\[[Ss]ource}"
        num="${num%\]}"
        num="${num//[[:space:]]/}"
        trimmed="${num#"${num%%[!0]*}"}"
        trimmed="${trimmed:-0}"
        while IFS='|' read -r map_num map_kind map_val; do
            if [[ "$map_num" == "$trimmed" && "$map_kind" == "local" && -n "$map_val" ]]; then
                printf '%s\n' "$map_val"
            fi
        done < "$sources_map"
    done < <(printf '%s\n' "$line" | grep -Eo '\[[Ss]ource[[:space:]]+[0-9]{1,6}\]' || true)
}

research_extract_source_ids() {
    local line="$1" sources="$2" sources_map="${3:-}"
    local token num trimmed exact resolved="" resolved_id
    local found_in_map has_sources_section map_num map_kind map_val
    while IFS= read -r token; do
        [[ -n "$token" ]] || continue
        case "$token" in
            \[source:S[0-9]*\])
                exact="${token#\[source:}"
                exact="${exact%\]}"
                num="${exact#S}"
                ;;
            \[[Ss]ource[[:space:]]*\])
                num="${token#\[[Ss]ource}"
                num="${num%\]}"
                num="${num//[[:space:]]/}"
                exact=""
                ;;
            \[S[0-9]*\])
                exact="${token#\[}"
                exact="${exact%\]}"
                num="${exact#S}"
                ;;
            *)
                continue
                ;;
        esac
        trimmed="${num#"${num%%[!0]*}"}"
        trimmed="${trimmed:-0}"
        if [[ -n "$exact" ]]; then
            resolved_id=$(research_resolve_ledger_id "$exact" "$trimmed" "$sources")
            resolved="${resolved}${resolved_id}"$'\n'
        else
            found_in_map=false
            has_sources_section=false
            if [[ -n "$sources_map" && -r "$sources_map" && -s "$sources_map" ]]; then
                while IFS='|' read -r map_num map_kind map_val; do
                    if [[ "$map_num" == "__META__" && "$map_kind" == "has_sources_section" && "$map_val" == "true" ]]; then
                        has_sources_section=true
                        continue
                    fi
                    [[ "$map_num" == "$trimmed" ]] || continue
                    found_in_map=true
                    case "$map_kind" in
                        ledger|unmapped)
                            resolved="${resolved}${map_val}"$'\n'
                            ;;
                        local)
                            ;;
                    esac
                done < "$sources_map"
            fi
            if [[ "$found_in_map" == "false" ]]; then
                if [[ "$has_sources_section" == "true" ]]; then
                    resolved="${resolved}Source ${trimmed}"$'\n'
                else
                    resolved_id=$(research_resolve_ledger_id "" "$trimmed" "$sources")
                    resolved="${resolved}${resolved_id}"$'\n'
                fi
            fi
        fi
    done < <(printf '%s\n' "$line" | grep -Eo '\[source:S[0-9]{1,6}\]|\[S[0-9]{1,6}\]|\[[Ss]ource[[:space:]]+[0-9]{1,6}\]' || true)
    printf '%s' "$resolved" | sed '/^$/d' | sort -u
}

research_strip_source_citations() {
    printf '%s\n' "$1" | sed -E \
        's/\[source:S[0-9]{1,6}\]//g; s/\[S[0-9]{1,6}\]//g; s/\[[Ss]ource[[:space:]]+[0-9]{1,6}\]//g'
}

research_has_annotated_inference_marker() {
    # Case-insensitive [inference...] / [Inference] markers must close outside
    # literal source text and cannot borrow a nested label's closing bracket.
    # Bare lowercase [inference] retains its legacy inline check in the caller.
    local marker marker_pattern='^\[[Ii][Nn][Ff][Ee][Rr][Ee][Nn][Cc][Ee]([^[:alpha:]]|$)'
    local lexical_line="$1" word_apostrophe_pattern="^(.*[[:alnum:]])'([[:alnum:]].*)$"
    # Classify in-word apostrophes in the shell's text locale before
    # byte scanning. Possessives remain text even inside a quoted literal.
    while [[ "$lexical_line" =~ $word_apostrophe_pattern ]]; do
        lexical_line="${BASH_REMATCH[1]}\\'${BASH_REMATCH[2]}"
    done
    # Flag ordinary following tokens in the text locale. The byte scanner
    # cannot classify a UTF-8 first byte as alnum; punctuation gets no flag.
    lexical_line=$(printf '%s\n' "$lexical_line" | sed -E "s/([sS])'([[:space:]]+)([[:alnum:]])/\\1'\\2A\\3/g")
    while IFS= read -r marker; do
        [[ "$marker" =~ $marker_pattern ]] && return 0
    done < <(printf '%s\n' "$lexical_line" | LC_ALL=C awk '
        {
            depth=0; candidate=0; quote=""; ticks=0; possessive=0; found=0
            size=split($0, chars, "")
            for (i=1; i<=size; i++) {
                c=chars[i]
                if (c == "\\") { i++; continue }
                if (ticks == 0 && quote != "" && c == quote) { quote=""; continue }
                if (ticks == 0 && quote == "" && (c == "\"" || c == "\047")) {
                    # A terminal s possessive introduces an ordinary word or
                    # number, not a label or punctuation after whitespace.
                    # Closed pairs around labels take priority over ambiguous
                    # possessive readings, including a later s apostrophe.
                    if (c == "\047" && depth == 0 && chars[i-1] ~ /[sS]/ &&
                        chars[i+1] ~ /[[:space:]]/) {
                        next_word=i+1
                        while (chars[next_word] ~ /[[:space:]]/) next_word++
                        if (chars[next_word] ~ /[[:alnum:]]/) {
                            if (possessive && found && starts[found] > possessive) {
                                while (found && starts[found] > possessive) found--
                                possessive=0
                            } else if (!possessive) possessive=i
                            continue
                        }
                    }
                    # Any unescaped apostrophe outside a label or ordinary
                    # quote closes a provisional span. Defer emitting labels
                    # so that closing it revokes all enclosed exemptions.
                    if (c == "\047" && possessive && depth == 0) {
                        while (found && starts[found] > possessive) found--
                        possessive=0
                        continue
                    }
                    quote=c; continue
                }
                if (quote == "" && c == "`") {
                    run=1
                    while (chars[i+run] == "`") run++
                    if (ticks == 0) ticks=run
                    else if (ticks == run) ticks=0
                    i+=run-1; continue
                }
                if (quote != "" || ticks != 0) continue
                if (c == "[") {
                    if (depth == 0) {
                        delimiter=chars[i+10]
                        candidate=(tolower(substr($0,i,10)) == "[inference" && delimiter != "")
                        start=i
                    } else candidate=0
                    depth++
                } else if (c == "]" && depth > 0) {
                    if (depth == 1 && candidate) {
                        starts[++found]=start
                        markers[found]=substr($0,start,i-start+1)
                    }
                    depth--
                }
            }
            for (j=1; j<=found; j++) print markers[j]
        }
    ')
    return 1
}

research_verify_synthesis() {
    local draft="$1" run_dir="${RESEARCH_RUN_DIR:?}"
    local sources="$run_dir/sources.jsonl" claims="$run_dir/claims.jsonl"
    local report="$run_dir/verification.json" findings="$run_dir/.verification-findings.$$"
    local sources_map="$run_dir/.sources-map.$$"
    : > "$claims" || return 2
    : > "$findings" || return 2
    if ! research_parse_sources_section "$draft" "$sources" "$sources_map"; then
        rm -f "$findings" "$sources_map"
        return 2
    fi
    local claim_count=0 failures=0 warnings=0 line_no=0 line plain_line ids id invalid groups group unique_groups
    local in_fence=false in_sources=false
    local probe_header=false invocation_header_pattern='^<!-- octopus-workflow-invocation: [A-Za-z0-9._-]* -->$'
    local snapshot normalized number quote numbers quotes score source_json groups_json write_failed=false
    local project_root token resolved local_refs local_entries local_entry local_ref local_json evidence_file evidence_spec canonical_spec unresolved_refs
    local local_index cached_index excerpt_index excerpt_key excerpt cache_bytes excerpt_bytes cached_bytes=0 cached_excerpt_bytes=0 cache_error=false
    local max_cache_bytes="${OCTOPUS_RESEARCH_MAX_LOCAL_CACHE_BYTES:-16777216}"
    [[ "$max_cache_bytes" =~ ^[0-9]{1,15}$ ]] || max_cache_bytes=16777216
    max_cache_bytes=$((10#$max_cache_bytes))
    local -a normalized_local_paths=() normalized_local_files=()
    local -a local_excerpt_keys=() local_excerpt_files=()
    local RESEARCH_LOCAL_EXCERPT_FILE=""

    _research_get_local_excerpt() {
        local target_file="$1" target_spec="$2"
        excerpt_key="${target_file}|${target_spec}"
        excerpt_index=-1
        for ((local_index=0; local_index<${#local_excerpt_keys[@]}; local_index++)); do
            if [[ "${local_excerpt_keys[$local_index]}" == "$excerpt_key" ]]; then
                excerpt_index=$local_index
                break
            fi
        done
        if [[ "$excerpt_index" -ge 0 ]]; then
            RESEARCH_LOCAL_EXCERPT_FILE="${local_excerpt_files[$excerpt_index]}"
            return 0
        fi
        cached_index=-1
        for ((local_index=0; local_index<${#normalized_local_paths[@]}; local_index++)); do
            if [[ "${normalized_local_paths[$local_index]}" == "$target_file" ]]; then
                cached_index=$local_index
                break
            fi
        done
        if [[ "$cached_index" -lt 0 ]]; then
            if ! normalized=$(mktemp "$run_dir/.normalized-local.XXXXXXXX"); then
                failures=$((failures + 1))
                printf 'local_cache_error|%s|mktemp\n' "$line_no" >> "$findings"
                return 1
            fi
            if ! research_normalize_local_file "$target_file" > "$normalized"; then
                rm -f -- "$normalized"
                failures=$((failures + 1))
                printf 'local_cache_error|%s|normalization\n' "$line_no" >> "$findings"
                return 1
            fi
            cache_bytes=$(wc -c < "$normalized" 2>/dev/null | tr -d '[:space:]') || cache_bytes=""
            if [[ ! "$cache_bytes" =~ ^[0-9]+$ ]] || (( cache_bytes > max_cache_bytes - cached_bytes )); then
                rm -f -- "$normalized"
                failures=$((failures + 1))
                printf 'local_cache_limit|%s|limit=%s\n' "$line_no" "$max_cache_bytes" >> "$findings"
                return 1
            fi
            cached_bytes=$((cached_bytes + cache_bytes))
            normalized_local_paths+=("$target_file")
            normalized_local_files+=("$normalized")
        else
            normalized="${normalized_local_files[$cached_index]}"
        fi
        if ! excerpt=$(mktemp "$run_dir/.normalized-local-excerpt.XXXXXXXX"); then
            failures=$((failures + 1))
            printf 'local_cache_error|%s|mktemp\n' "$line_no" >> "$findings"
            return 1
        fi
        if ! research_extract_local_lines "$normalized" "$target_spec" contiguous > "$excerpt"; then
            rm -f -- "$excerpt"
            failures=$((failures + 1))
            printf 'local_cache_error|%s|excerpt\n' "$line_no" >> "$findings"
            return 1
        fi
        excerpt_bytes=$(wc -c < "$excerpt" 2>/dev/null | tr -d '[:space:]') || excerpt_bytes=""
        if [[ ! "$excerpt_bytes" =~ ^[0-9]+$ ]] || (( excerpt_bytes > max_cache_bytes - cached_excerpt_bytes )); then
            rm -f -- "$excerpt"
            failures=$((failures + 1))
            printf 'local_cache_limit|%s|limit=%s\n' "$line_no" "$max_cache_bytes" >> "$findings"
            return 1
        fi
        cached_excerpt_bytes=$((cached_excerpt_bytes + excerpt_bytes))
        local_excerpt_keys+=("$excerpt_key")
        local_excerpt_files+=("$excerpt")
        RESEARCH_LOCAL_EXCERPT_FILE="$excerpt"
        return 0
    }
    project_root="${RESEARCH_PROJECT_ROOT:-}"
    [[ -n "$project_root" ]] || project_root=$(research_default_project_root)
    if [[ -n "$project_root" ]]; then
        project_root=$(cd "$project_root" 2>/dev/null && pwd -P) || project_root=""
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line_no=$((line_no + 1))
        [[ "$line_no" != 1 || "$line" != '# PROBE Phase Synthesis' ]] || probe_header=true
        # Only the launcher's second-line identity is metadata. Provider comments
        # elsewhere still receive the normal citation and numeric-claim checks.
        if [[ "$line_no" == 2 && "$probe_header" == true && "$line" =~ $invocation_header_pattern ]]; then
            continue
        fi
        if [[ "$line" == '```'* ]]; then
            if [[ "$in_fence" == "true" ]]; then
                in_fence=false
            else
                in_fence=true
            fi
            continue
        fi
        [[ "$in_fence" == "true" ]] && continue
        if research_is_sources_heading "$line"; then
            in_sources=true
            continue
        elif [[ "$in_sources" == "true" ]] && research_is_top_level_heading "$line"; then
            in_sources=false
        fi
        [[ "$in_sources" == "true" ]] && continue
        [[ -n "${line//[[:space:]]/}" ]] || continue
        [[ "$line" == \#* || "$line" == '---'* ]] && continue
        ids=$(research_extract_source_ids "$line" "$sources" "$sources_map")
        plain_line=$(research_strip_source_citations "$line")
        local_refs=""; local_entries=""; unresolved_refs=false
        while IFS= read -r token; do
            [[ -n "$token" ]] || continue
            if ! resolved=$(research_resolve_local_citation "$project_root" "$token"); then
                [[ "$token" != //* && "${token%:*}" == *[A-Za-z]* ]] || continue
                plain_line=${plain_line//$token/}
                unresolved_refs=true
                failures=$((failures + 1))
                printf 'unresolved_local_citation|%s|%s\n' "$line_no" "$token" >> "$findings"
                continue
            fi
            plain_line=${plain_line//$token/}
            canonical_spec=$(research_canonical_line_spec "${token##*:}")
            local_refs="${local_refs}${resolved%%|*}:${token##*:}"$'\n'
            local_entries="${local_entries}${resolved#*|}|${canonical_spec}"$'\n'
        done < <({
            research_local_citation_tokens "$line"
            research_extract_mapped_local_citations "$line" "$sources_map"
        } | awk '!seen[$0]++')
        local_refs=$(printf '%s' "$local_refs" | awk '!seen[$0]++')
        local_entries=$(printf '%s' "$local_entries" | awk '!seen[$0]++')
        numbers=$(research_extract_numbers "$plain_line")
        quotes=$(printf '%s\n' "$plain_line" | awk '{ s=$0; while (match(s, /"[^"][^"][^"][^"]+"/)) { print substr(s,RSTART+1,RLENGTH-2); s=substr(s,RSTART+RLENGTH) } }')
        if [[ -z "$ids" && -z "$local_refs" && "$unresolved_refs" == "false" && ( -n "$numbers" || -n "$quotes" ) \
              && "$line" != *"[inference]"* && "$line" != *"[opinion"* ]] \
           && ! research_has_annotated_inference_marker "$line"; then
            failures=$((failures + 1))
            printf 'missing_citation|%s|%s\n' "$line_no" "$line" >> "$findings"
            continue
        fi
        [[ -n "$ids" || -n "$local_refs" ]] || continue
        claim_count=$((claim_count + 1)); invalid=false; groups=""; source_json=""; groups_json=""; local_json=""
        while IFS= read -r id; do
            [[ -n "$id" ]] || continue
            if ! grep -Fc '"source_id":"'"$id"'"' "$sources" >/dev/null 2>&1; then
                invalid=true
                failures=$((failures + 1))
                printf 'unknown_source|%s|%s\n' "$line_no" "$id" >> "$findings"
                continue
            fi
            group=$(research_source_field "$sources" "$id" independence_key)
            groups="${groups}${group}"$'\n'
            source_json="${source_json}${source_json:+,}\"${id}\""
        done <<< "$ids"
        while IFS= read -r local_ref; do
            [[ -n "$local_ref" ]] || continue
            groups="${groups}local:${local_ref%:*}"$'\n'
            local_json="${local_json}${local_json:+,}$(research_json_string "$local_ref")"
        done <<< "$local_refs"
        unique_groups=$(printf '%s' "$groups" | sed '/^$/d' | sort -u | wc -l | tr -d ' ')
        groups_json=$(printf '%s' "$groups" | sed '/^$/d' | sort -u | awk 'BEGIN{s=""} {gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); s=s (s?",":"") "\"" $0 "\""} END{print s}')
        local cited_count
        cited_count=$(printf '%s\n%s\n' "$ids" "$local_refs" | sed '/^$/d' | wc -l | tr -d ' ')
        score=$(awk -v u="${unique_groups:-0}" -v c="${cited_count:-1}" 'BEGIN { if (c < 1) c=1; printf "%.3f", u/c }')
        if [[ "$line" =~ [Cc]onsensus|[Ss]ources[[:space:]]+agree|[Mm]ultiple[[:space:]]+(independent[[:space:]]+)?sources|[Cc]orroborat ]] \
           && [[ "${unique_groups:-0}" -lt 2 ]]; then
            failures=$((failures + 1))
            printf 'false_consensus|%s|independent_groups=%s\n' "$line_no" "${unique_groups:-0}" >> "$findings"
        fi
        if [[ "$invalid" == "false" && ( -n "$numbers" || -n "$quotes" ) ]]; then
            # Recollection can reuse a source ID while leaving its former body on disk.
            # Only the current ledger can admit a snapshot for claim checks.
            local fetched_ids=""
            while IFS= read -r id; do
                [[ -n "$id" && -r "$run_dir/snapshots/${id}.body" ]] || continue
                if [[ $(research_source_field "$sources" "$id" fetch_status) == fetched ]]; then
                    fetched_ids+="${id}"$'\n'
                fi
            done <<< "$ids"
            while IFS= read -r number; do
                [[ -n "$number" ]] || continue
                local checked=false matched=false
                while IFS= read -r id; do
                    [[ -n "$id" ]] || continue
                    snapshot="$run_dir/snapshots/${id}.body"; [[ -r "$snapshot" ]] || continue
                    checked=true; research_number_in_snapshot "$number" "$snapshot" 2>/dev/null && matched=true
                done <<< "$fetched_ids"
                while IFS= read -r local_entry; do
                    [[ -n "$local_entry" ]] || continue
                    evidence_file="${local_entry%|*}"
                    evidence_spec="${local_entry##*|}"
                    checked=true
                    if ! _research_get_local_excerpt "$evidence_file" "$evidence_spec"; then
                        cache_error=true
                        break 2
                    fi
                    research_number_in_snapshot "$number" "$RESEARCH_LOCAL_EXCERPT_FILE" 2>/dev/null && matched=true
                done <<< "$local_entries"
                if [[ "$checked" == "true" && "$matched" != "true" ]]; then
                    failures=$((failures + 1)); printf 'number_mismatch|%s|%s\n' "$line_no" "$number" >> "$findings"
                elif [[ "$checked" != "true" ]]; then
                    warnings=$((warnings + 1)); printf 'number_unverified|%s|%s\n' "$line_no" "$number" >> "$findings"
                fi
            done <<< "$numbers"
            if [[ "$cache_error" != "true" ]]; then
                while IFS= read -r quote; do
                    [[ -n "$quote" ]] || continue
                    local checked=false matched=false
                    while IFS= read -r id; do
                        [[ -n "$id" ]] || continue
                        snapshot="$run_dir/snapshots/${id}.body"; [[ -r "$snapshot" ]] || continue
                        checked=true
                        normalized="$run_dir/.normalized-${id}.$$"
                        research_normalize_snapshot "$snapshot" > "$normalized"
                        grep -Fic -- "$quote" "$normalized" >/dev/null 2>&1 && matched=true
                        rm -f "$normalized"
                    done <<< "$fetched_ids"
                    while IFS= read -r local_entry; do
                        [[ -n "$local_entry" ]] || continue
                        evidence_file="${local_entry%|*}"
                        evidence_spec="${local_entry##*|}"
                        checked=true
                        if ! _research_get_local_excerpt "$evidence_file" "$evidence_spec"; then
                            cache_error=true
                            break 2
                        fi
                        grep -Fic -- "$quote" "$RESEARCH_LOCAL_EXCERPT_FILE" >/dev/null 2>&1 && matched=true
                    done <<< "$local_entries"
                    if [[ "$checked" == "true" && "$matched" != "true" ]]; then
                        failures=$((failures + 1)); printf 'quote_mismatch|%s|%s\n' "$line_no" "$quote" >> "$findings"
                    elif [[ "$checked" != "true" ]]; then
                        warnings=$((warnings + 1)); printf 'quote_unverified|%s|%s\n' "$line_no" "$quote" >> "$findings"
                    fi
                done <<< "$quotes"
            fi
        fi
        printf '{"claim_id":"C%03d","line":%s,"text":%s,"source_ids":[%s],"local_citations":[%s],"independence_groups":[%s],"independence_score":%s}\n' \
            "$claim_count" "$line_no" "$(research_json_string "$line")" \
            "$source_json" "$local_json" "$groups_json" "$score" >> "$claims" || {
                write_failed=true
                break
            }
        if [[ "$cache_error" == "true" ]]; then
            break
        fi
    done < "$draft" || write_failed=true
    local verification_status="passed"
    [[ "$failures" -gt 0 || "$write_failed" == true ]] && verification_status="failed"
    (
        printf '{\n  "status": %s,\n  "claims_checked": %s,\n  "failures": %s,\n  "warnings": %s,\n  "checks": [\n' \
            "$(research_json_string "$verification_status")" "$claim_count" "$failures" "$warnings" || exit 1
        sep=""
        while IFS='|' read -r kind fline detail; do
            [[ -n "$kind" ]] || continue
            printf '%s    {"kind":%s,"line":%s,"detail":%s}' "$sep" \
                "$(research_json_string "$kind")" "${fline:-0}" "$(research_json_string "$detail")" || exit 1
            sep=$',\n'
        done < "$findings" || exit 1
        printf '%s  ]\n}\n' "${sep:+$'\n'}"
    ) > "$report" || write_failed=true
    rm -f "$findings" "$sources_map"
    if [[ ${#normalized_local_files[@]} -gt 0 ]]; then
        rm -f -- "${normalized_local_files[@]}"
    fi
    if [[ ${#local_excerpt_files[@]} -gt 0 ]]; then
        rm -f -- "${local_excerpt_files[@]}"
    fi
    unset -f _research_get_local_excerpt 2>/dev/null || true
    [[ "$write_failed" == false ]] || return 2
    research_run_event "$run_dir" "verification.completed" "status=$verification_status failures=$failures warnings=$warnings" || true
    [[ "$failures" -eq 0 ]]
}

research_resume_run() {
    local run_id="$1"
    OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=true \
        research_run_begin "$run_id" "" "standard" || return $?
    local final
    # A rejected replacement is available for correction, while the previous
    # verified publication still satisfies an explicit resume.
    if research_synthesis_already_complete "$RESEARCH_TASK_GROUP" rejected-draft final; then
        printf '%s\n' "$final"
        return
    fi
    final="$RESULTS_DIR/probe-synthesis-${RESEARCH_RUN_ID}.md"
    local draft="$RESEARCH_RUN_DIR/synthesis-draft.md"
    if [[ -r "$draft" ]]; then
        # A saved draft can outlive an interrupted collection that changed its snapshots.
        if [[ -e "$RESEARCH_RUN_DIR/sources.jsonl" || -L "$RESEARCH_RUN_DIR/sources.jsonl" ]]; then
            research_publish_source_catalog "$RESEARCH_RUN_DIR" check || return 1
        fi
        research_synthesis_publish "$draft" "$final" || return 1
        printf '%s\n' "$final"
        return 0
    fi
    research_synthesize_probe "$run_id" "$RESEARCH_TASK_GROUP" "$RESEARCH_PROMPT" "0" collect
}

research_probe_single_begin() {
    local task_id="$1" prompt="$2"
    local evidence="${OCTOPUS_RESEARCH_EVIDENCE-true}"
    local intensity="${OCTOPUS_RESEARCH_INTENSITY-standard}"
    local configured_run_id="${OCTOPUS_RESEARCH_RUN_ID-}"
    [[ "$evidence" == "true" ]] || return 0
    [[ "$task_id" =~ ^probe-[0-9]+(-[0-9a-f]+)?-[0-9]+$ ]] || return 0
    local task_group
    task_group="${task_id#probe-}"
    task_group="${task_group%-*}"
    local run_id="$configured_run_id"
    [[ -n "$run_id" ]] || run_id="flow-$task_group"
    local run_dir
    run_dir=$(research_run_dir "$run_id") || return 1
    local begin_rc=0
    if [[ -r "$run_dir/manifest.json" ]]; then
        OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=true \
            research_run_begin "$task_group" "$prompt" "$intensity" || return $?
    else
        # Several probe children can reach this point together. The first
        # child owns run creation; later children must resume the run it just
        # created rather than treating the expected race as a hard failure.
        OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=false \
            research_run_begin "$task_group" "$prompt" "$intensity" || begin_rc=$?
        if [[ "$begin_rc" -eq 3 && -r "$run_dir/manifest.json" ]]; then
            OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=true \
                research_run_begin "$task_group" "$prompt" "$intensity" || return $?
        elif [[ "$begin_rc" -ne 0 ]]; then
            return "$begin_rc"
        fi
    fi
    research_run_event "$RESEARCH_RUN_DIR" "provider.started" "task_id=$task_id" || true
}

research_probe_single_record() {
    local task_id="$1" agent_type="$2" status="$3"
    [[ -n "$status" ]] || status="completed"
    [[ -n "${RESEARCH_RUN_DIR:-}" ]] || return 0
    research_run_event "$RESEARCH_RUN_DIR" "provider.completed" \
        "task_id=$task_id provider=$agent_type status=$status" || true
}

research_save_verification_draft() (
    local draft="$1" run_dir="$2" staging_dir staged
    staging_dir=$(mktemp -d "$run_dir/.synthesis.XXXXXX") || return 1
    staged="$staging_dir/synthesis-draft.md"
    # Bash 3.2 can drop function locals before running the EXIT trap.
    # shellcheck disable=SC2064
    trap "rm -f -- $(printf '%q' "$staged"); rmdir -- $(printf '%q' "$staging_dir")" EXIT
    (umask 077; cat < "$draft" > "$staged") || return 1
    # Rename onto the saved basename, even when the input was the saved draft.
    mv -f -- "$staged" "$run_dir/"
)

research_verify_run() (
    local run_id="$1" draft="$2"
    [[ -r "$draft" ]] || { printf 'Synthesis draft is not readable: %s\n' "$draft" >&2; return 2; }
    OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=true \
        research_run_begin "$run_id" "" "standard" || return $?
    local staging_dir snapshot final
    staging_dir=$(mktemp -d "$RESEARCH_RUN_DIR/.synthesis.XXXXXX") || return 1
    snapshot="$staging_dir/input.md"
    # shellcheck disable=SC2064
    trap "rm -f -- $(printf '%q' "$snapshot"); rmdir -- $(printf '%q' "$staging_dir")" EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if ! (umask 077; cat < "$draft" > "$snapshot"); then
        printf 'Could not read research synthesis draft: %s\n' "$draft" >&2
        return 1
    fi
    if [[ ! -s "$snapshot" ]]; then
        printf 'Cannot verify an empty research synthesis draft: %s\n' "$draft" >&2
        return 1
    fi
    research_collect_sources "$RESEARCH_TASK_GROUP" || return 1
    if ! research_save_verification_draft "$snapshot" "$RESEARCH_RUN_DIR"; then
        printf 'Could not save research synthesis draft in: %s\n' "$RESEARCH_RUN_DIR" >&2
        return 1
    fi
    final="$RESULTS_DIR/probe-synthesis-$RESEARCH_RUN_ID.md"
    research_synthesis_publish "$snapshot" "$final" || return 1
    printf '%s\n' "$final"
)
