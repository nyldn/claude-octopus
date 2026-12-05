#!/usr/bin/env bash
# State management utilities for Claude Octopus
# Provides persistent state tracking across sessions

# v9.7.8: Use -eo (not -euo) to match orchestrate.sh's strictness level.
# When sourced, -u (nounset) would escalate globally and crash on any unguarded
# ${VAR} in the 14K+ line caller and its libraries (#108, #189).
set -eo pipefail

# Configuration. Both standalone and orchestrated calls default to the
# host/plugin-data workspace, namespaced by project, so merely inspecting or
# starting a workflow never dirties the user's repository (#841). Set
# OCTOPUS_WORKFLOW_STATE_DIR to opt into a different location.
configure_state_paths() {
    STATE_DIR="${1:-.claude-octopus}"
    STATE_FILE="$STATE_DIR/state.json"
    BACKUP_FILE="$STATE_DIR/state.json.backup"
    _octopus_workflow_project_id="${2:-}"
}

# Resolve the persistent host workspace identically for standalone commands and
# the orchestrator. CLAUDE_PLUGIN_DATA is host-owned; the user override remains
# second in precedence. A missing HOME falls back to the physical caller path.
resolve_octopus_workspace() {
    local workspace home_base
    home_base="${HOME:-$PWD}"
    workspace="${CLAUDE_PLUGIN_DATA:-${CLAUDE_OCTOPUS_WORKSPACE:-${home_base}/.claude-octopus}}"
    if [[ "$workspace" == \~* ]]; then
        workspace="${home_base}${workspace#\~}"
    fi
    printf '%s\n' "$workspace"
}

state_project_id() {
    local project_root="${1:-$PWD}"
    local identity digest byte_count remote resolved_root
    local -a hash_command
    remote="$(git -C "$project_root" config --get remote.origin.url 2>/dev/null || true)"
    resolved_root="$(cd "$project_root" 2>/dev/null && pwd -P || printf '%s' "$project_root")"
    identity="${remote}|${resolved_root}"

    if command -v sha256sum >/dev/null 2>&1; then
        hash_command=(sha256sum)
    elif command -v shasum >/dev/null 2>&1; then
        hash_command=(shasum -a 256)
    elif command -v md5sum >/dev/null 2>&1; then
        hash_command=(md5sum)
    elif command -v md5 >/dev/null 2>&1; then
        hash_command=(md5 -q)
    else
        hash_command=(cksum)
    fi

    # Capture the hash command's status before parsing its output.
    digest="$(printf '%s' "$identity" | "${hash_command[@]}")" || return 1
    [[ "$digest" != *$'\n'* ]] || return 1
    IFS=$' \t' read -r digest byte_count _ <<< "$digest"
    case "${hash_command[0]}" in
        sha256sum|shasum)
            [[ "$digest" =~ ^[[:xdigit:]]{64}$ ]] || return 1
            ;;
        md5sum|md5)
            [[ "$digest" =~ ^[[:xdigit:]]{32}$ ]] || return 1
            ;;
        cksum)
            [[ "$digest" =~ ^[0-9]+$ && "$byte_count" =~ ^[0-9]+$ ]] || return 1
            digest="$digest-$byte_count"
            ;;
    esac
    printf '%s\n' "$digest"
}

# Only select the default namespace once its project hash is available.
configure_project_state_paths() {
    local workspace="$1" project_root="$2" project_id
    if ! project_id="$(state_project_id "$project_root")"; then
        unset STATE_DIR STATE_FILE BACKUP_FILE _octopus_workflow_project_id
        printf 'ERROR: Cannot identify the project for workflow state.\n' >&2
        return 1
    fi
    configure_state_paths "$workspace/projects/$project_id" "$project_id"
}

if [[ "${BASH_SOURCE[0]}" != "$0" && "${_octo_defer_workflow_state_paths:-false}" == true ]]; then
    # The orchestrator selects the project after parsing its arguments.
    unset STATE_DIR STATE_FILE BACKUP_FILE _octopus_workflow_project_id
elif [[ -n "${OCTOPUS_WORKFLOW_STATE_DIR:-}" ]]; then
    configure_state_paths "$OCTOPUS_WORKFLOW_STATE_DIR"
else
    configure_project_state_paths "$(resolve_octopus_workspace)" "${OCTOPUS_STATE_PROJECT_ROOT:-$PWD}" ||
        { return 1 2>/dev/null || exit 1; }
fi

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Error handling
error() {
    echo -e "${RED}ERROR:${NC} $1" >&2
    exit 1
}

warning() {
    echo -e "${YELLOW}WARNING:${NC} $1" >&2
}

success() {
    echo -e "${GREEN}SUCCESS:${NC} $1"
}

# All JSON mutations hold the same directory lock through publication. The
# writer's subshell owns descriptor 9, so every exit releases the lock.
state_writer_lock() {
    exec 9< "$STATE_DIR" || return 1
    python3 -I - <<'LOCK'
import fcntl
import sys
import time

deadline = time.monotonic() + 10
while True:
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        if time.monotonic() >= deadline:
            sys.exit("ERROR: Timed out waiting for the workflow state writer")
        time.sleep(0.05)
LOCK
}

# Status 1 means corrupt data. Other failures leave the saved file in place.
# Validate and optionally emit the same bytes, even if a writer replaces the path.
validate_state_json() {
    local validator_status=0
    python3 -I - "$1" "${2:-}" <<'PY' || validator_status=$?
import json
import os
import subprocess
import sys


def reject_non_json_number(value):
    raise ValueError(value)


try:
    with open(sys.argv[1], "rb") as state:
        data = state.read()
    # jq replaces malformed UTF-8 and accepts some non-JSON number literals.
    # Validate the document syntax before checking the shape with jq.
    json.loads(
        data.decode("utf-8-sig"),
        parse_constant=reject_non_json_number,
        parse_int=str,
        parse_float=str,
    )
    result = subprocess.run(
        ["jq", "-eRs", '(try fromjson catch null) | type == "object"'],
        input=data,
        stdout=subprocess.PIPE,
    )
    if result.returncode == 1 and result.stdout == b"false\n":
        sys.exit(os.EX_DATAERR)
    if result.returncode != 0 or result.stdout != b"true\n":
        sys.exit(2)
    if sys.argv[2] == "print":
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
except ValueError:
    sys.exit(os.EX_DATAERR)
except (OSError, RecursionError, MemoryError):
    sys.exit(2)
PY
    # Only EX_DATAERR is an explicit corruption verdict. A crashed interpreter
    # can also exit 1, so propagate it as a validator failure instead.
    case "$validator_status" in
        0) return 0 ;;
        65) return 1 ;;
        *) return 2 ;;
    esac
}

# The caller holds the state-directory lock through archive and state publication.
archive_corrupt_state() (
    local backup_timestamp recovery_file new_archive archive_temp="" archive_number=0
    backup_timestamp="$(date +%s)" || return 1
    recovery_file="${STATE_FILE}.corrupt.${backup_timestamp}"
    while [[ -e "$recovery_file" || -L "$recovery_file" ]]; do
        archive_number=$((archive_number + 1))
        recovery_file="${STATE_FILE}.corrupt.${backup_timestamp}.${archive_number}"
    done
    # Retain the original inode until publication, without copying its bytes.
    # An interrupted publication may already have linked the same inode.
    if new_archive="$(python3 -I - "$STATE_FILE" "$recovery_file" 2>/dev/null <<'PYARCHIVE'
import os
from pathlib import Path
import sys

state, archive = map(Path, sys.argv[1:])
active = state.lstat()
if active.st_nlink > 1:
    # Compare directory entries so two symlinks to one target stay distinct.
    for previous in state.parent.glob(state.name + ".corrupt.*"):
        try:
            if os.path.samestat(active, previous.lstat()):
                # Only a newly created archive is eligible for failure cleanup.
                sys.exit(0)
        except FileNotFoundError:
            continue
os.link(state, archive, follow_symlinks=False)
print(archive)
PYARCHIVE
)"; then
        printf '%s\n' "$new_archive"
        return 0
    fi

    # Some state directories are on filesystems without hard-link support.
    trap '[[ -z "$archive_temp" ]] || rm -f "$archive_temp"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    archive_temp="$(mktemp "${STATE_FILE}.archive.tmp.XXXXXX")" || return 1
    cp -pP "$STATE_FILE" "$archive_temp" && mv "$archive_temp" "$recovery_file" || return 1
    printf '%s\n' "$recovery_file"
)

# Initialize state file with default structure
init_state() (
    mkdir -p "$STATE_DIR" || return 1
    state_writer_lock || return 1
    if [[ ( -e "$STATE_FILE" || -L "$STATE_FILE" ) && ! -f "$STATE_FILE" ]]; then
        printf 'ERROR: State destination is not a regular file: %s\n' "$STATE_FILE" >&2
        return 1
    fi
    mkdir -p "$STATE_DIR/context" "$STATE_DIR/summaries" "$STATE_DIR/quick" || return 1

    local corrupt_state=false
    if [ -f "$STATE_FILE" ]; then
        if validate_state_json "$STATE_FILE"; then
            success "State file already exists and is valid"
            return 0
        elif [[ "$?" -ne 1 ]]; then
            error "Could not validate workflow state: $STATE_FILE"
        fi
        corrupt_state=true
    fi

    # Generate a stable project ID without assuming GNU md5sum is installed.
    local project_id session_start
    project_id="${_octopus_workflow_project_id:-}"
    if [[ -z "$project_id" ]] && ! project_id="$(state_project_id "${OCTOPUS_STATE_PROJECT_ROOT:-$PWD}")"; then
        printf 'ERROR: Cannot identify the project for workflow state.\n' >&2
        return 1
    fi
    session_start="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || return 1

    # Build the replacement before archiving any corrupt state.
    local initial_state
    initial_state="$(cat <<EOF
{
  "version": "1.0.0",
  "project_id": "$project_id",
  "current_workflow": null,
  "current_phase": null,
  "session_start": "$session_start",
  "decisions": [],
  "blockers": [],
  "context": {
    "discover": null,
    "define": null,
    "develop": null,
    "deliver": null
  },
  "metrics": {
    "phases_completed": 0,
    "total_execution_time_minutes": 0,
    "provider_usage": {
      "codex": 0,
      "agy": 0,
      "perplexity": 0,
      "claude": 0
    }
  }
}
EOF
)" || return 1
    atomic_write "$initial_state" "$corrupt_state" || return 1
    success "Initialized state file at $STATE_FILE"
)

# Only an absent path qualifies for the missing-state defaults.
state_file_missing() {
    [[ ! -e "$STATE_FILE" && ! -L "$STATE_FILE" ]]
}

# Emit the validated bytes. Writers consume these bytes under the directory
# lock so jq cannot silently normalize invalid input during an update.
read_state() {
    if state_file_missing; then
        error "State file not found. Run 'init_state' first."
    fi
    [[ -f "$STATE_FILE" ]] || error "State destination is not a regular file: $STATE_FILE"

    if validate_state_json "$STATE_FILE" print; then
        return 0
    elif [[ "$?" -eq 1 ]]; then
        error "State file is corrupted"
    else
        error "Could not validate workflow state: $STATE_FILE"
    fi
}

# Use the same position rules in queries and reports. Null or absent fields
# remain valid for workflows that have not started.
_workflow_position_jq='
    def workflow_name:
        .current_workflow
        | if . == null or type == "string" then .
          else error("Expected saved workflow name to be text")
          end;
    def workflow_phase:
        .current_phase
        | if . == null or type == "string" or type == "number" then .
          else error("Expected saved workflow phase to be text or a number")
          end;
'

# Get current phase
get_current_phase() {
    if state_file_missing; then
        echo "null"
        return
    fi

    read_state | jq -r "$_workflow_position_jq workflow_phase"
}

# Get current workflow
get_current_workflow() {
    if state_file_missing; then
        echo "null"
        return
    fi

    read_state | jq -r "$_workflow_position_jq workflow_name"
}

# A failed copy must leave the previous recovery file intact.
save_state_backup() {
    local backup_temp
    backup_temp="$(mktemp "${BACKUP_FILE}.tmp.XXXXXX")" || return 1
    if ! cp "$STATE_FILE" "$backup_temp" ||
       ! python3 -I - "$backup_temp" "$BACKUP_FILE" <<'PY'
import os
import stat
import sys

candidate, backup = sys.argv[1:]
try:
    try:
        mode = os.lstat(backup).st_mode
    except FileNotFoundError:
        pass
    else:
        if not stat.S_ISREG(mode):
            sys.exit(f"ERROR: State backup destination is not a regular file: {backup}")
        # Root can bypass mode checks, so require explicit permission from the owner.
        # Non-root users can still write through group or other permissions.
        write_bits = stat.S_IWUSR
        if os.geteuid() != 0:
            write_bits |= stat.S_IWGRP | stat.S_IWOTH
        if not mode & write_bits or not os.access(backup, os.W_OK):
            sys.exit(f"ERROR: State backup destination is not writable: {backup}")
    os.replace(candidate, backup)
except OSError as exc:
    sys.exit(f"ERROR: Could not publish workflow state backup: {exc}")
PY
    then
        rm -f "$backup_temp"
        return 1
    fi
}

publish_state_file() {
    python3 -I - "$1" "$2" <<'PYPUBLISH'
import os
import sys

try:
    os.replace(*sys.argv[1:])
except OSError as exc:
    sys.exit(f"ERROR: Could not publish workflow state: {exc}")
PYPUBLISH
}

# A custom publisher receives the staged file and destination after validation
# and backup, while the caller still holds the host state writer lock.
atomic_write() {
    local content="$1" corrupt_state="${2:-false}" temp_file archived_state="" publication_status
    local -a publisher=(publish_state_file)
    if [[ $# -gt 2 ]]; then
        publisher=("${@:3}")
    fi
    if [[ "$corrupt_state" != true && -f "$STATE_FILE" && ( -e "$BACKUP_FILE" || -L "$BACKUP_FILE" ) ]]; then
        if [[ -L "$BACKUP_FILE" || ! -f "$BACKUP_FILE" ]]; then
            printf 'ERROR: State backup destination is not a regular file: %s\n' "$BACKUP_FILE" >&2
            return 1
        fi
        if [[ ! -w "$BACKUP_FILE" ]]; then
            printf 'ERROR: State backup destination is not writable: %s\n' "$BACKUP_FILE" >&2
            return 1
        fi
    fi

    temp_file="$(mktemp "${STATE_FILE}.tmp.XXXXXX")" || return 1
    if ! printf '%s\n' "$content" > "$temp_file" ||
       ! validate_state_json "$temp_file"; then
        rm -f "$temp_file"
        printf '%s\n' 'ERROR: Could not prepare valid workflow state JSON' >&2
        return 1
    fi
    if [[ "$corrupt_state" == true ]]; then
        warning "State file is corrupted, backing up and recreating"
        if ! archived_state="$(archive_corrupt_state)"; then
            rm -f "$temp_file"
            return 1
        fi
    elif [[ -f "$STATE_FILE" ]] && ! save_state_backup; then
        rm -f "$temp_file"
        return 1
    fi
    "${publisher[@]}" "$temp_file" "$STATE_FILE" || {
        publication_status=$?
        rm -f "$temp_file"
        # A retry needs only the original if publication left it in place.
        if [[ -n "$archived_state" ]] && cmp -s "$STATE_FILE" "$archived_state"; then
            rm -f "$archived_state"
        fi
        return "$publication_status"
    }
}

publish_state_with_project_phase() (
    local state_tool="$1" phase="$2" position="$3" staged="$4" destination="$5" project_dir
    project_dir=$("$state_tool" project_root) || return 1
    [[ "$staged" == /* ]] || staged="$PWD/$staged"
    [[ "$destination" == /* ]] || destination="$PWD/$destination"
    cd -- "$project_dir" || return 1
    # Load the project writer in this subshell. Its child receives only the
    # host publication function and the already staged JSON paths.
    export -f publish_state_file
    # shellcheck source=scripts/octo-state.sh
    source "$state_tool"
    [[ ! -L "$OCTO_DIR" ]] || error "Project state directory must not be a symlink"
    with_project_state_lock write_state_with_workflow_locked "$phase" "$position" "$staged" "$destination"
)

handoff_path() {
    if [[ -n "${OCTOPUS_WORKFLOW_STATE_DIR:-}" ]]; then
        # An explicit directory is already stable and remains authoritative.
        printf '%s\n' "$STATE_DIR/discovery-handoff.json"
    else
        python3 "$(dirname "${BASH_SOURCE[0]}")/helpers/discovery-handoff.py" "${1:-locate}" "$(resolve_octopus_workspace)" "$STATE_FILE"
    fi
}

# Set current workflow and phase
set_current_workflow() (
    local workflow="$1"
    local phase="${2:-null}"
    local project_phase position script_dir discovery_record
    local -a publisher=(publish_state_file)

    if [[ $# -gt 2 ]]; then
        script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 1
        if [[ $# -eq 3 && "$3" == "--start-project-phase" ]]; then
            case "$workflow:$phase" in
                flow-define:define) project_phase=2; position="Definition" ;;
                flow-develop:develop) project_phase=3; position="Development" ;;
                flow-deliver:deliver) project_phase=4; position="Delivery" ;;
                *) error "No project phase start for workflow '$workflow', phase '$phase'" ;;
            esac
            publisher=(publish_state_with_project_phase "$script_dir/octo-state.sh" "$project_phase" "$position")
        elif [[ $# -eq 4 && "$3" == "--start-discovery" && "$workflow:$phase" == "flow-discover:discover" ]]; then
            discovery_record=$(handoff_path locate-nowait) || return $?
            publisher=(python3 -I "$script_dir/helpers/discovery-handoff.py" start "$discovery_record" "$4")
        else
            error "Usage: set_current_workflow <workflow> [phase] [--start-project-phase | --start-discovery RUN]"
        fi
    fi

    state_writer_lock || return 1

    local updated
    updated=$(read_state | jq --arg workflow "$workflow" --arg phase "$phase" \
        '.current_workflow = $workflow | .current_phase = $phase') || return 1

    atomic_write "$updated" false "${publisher[@]}" || return $?
    success "Set current workflow to '$workflow', phase to '$phase'"
)

# Write a decision
write_decision() (
    local phase="$1"
    local decision="$2"
    local rationale="$3"
    local commit="${4:-$(git rev-parse HEAD 2>/dev/null || echo 'none')}"

    state_writer_lock || return 1

    local decision_obj day
    day="$(date -u +%Y-%m-%d)" || return 1
    decision_obj=$(jq -n \
        --arg phase "$phase" \
        --arg decision "$decision" \
        --arg rationale "$rationale" \
        --arg date "$day" \
        --arg commit "$commit" \
        '{phase: $phase, decision: $decision, rationale: $rationale, date: $date, commit: $commit}') || return 1

    local updated
    updated=$(read_state | jq --argjson decision "$decision_obj" \
        '.decisions += [$decision]') || return 1

    atomic_write "$updated" || return 1
    success "Recorded decision for phase '$phase'"
)

# Write a blocker
write_blocker() (
    local description="$1"
    local phase="$2"
    local status="${3:-active}"

    state_writer_lock || return 1

    local blocker_obj day
    day="$(date -u +%Y-%m-%d)" || return 1
    blocker_obj=$(jq -n \
        --arg description "$description" \
        --arg phase "$phase" \
        --arg status "$status" \
        --arg created "$day" \
        '{description: $description, phase: $phase, status: $status, created: $created}') || return 1

    local updated
    updated=$(read_state | jq --argjson blocker "$blocker_obj" \
        '.blockers += [$blocker]') || return 1

    atomic_write "$updated" || return 1
    success "Recorded blocker for phase '$phase'"
)

# Update blocker status
update_blocker_status() (
    local description="$1"
    local new_status="$2"

    state_writer_lock || return 1

    local updated
    updated=$(read_state | jq --arg desc "$description" --arg status "$new_status" \
        'if any(.blockers[]; .description == $desc) then
             (.blockers[] | select(.description == $desc) | .status) = $status
         else
             error("No workflow blocker matches that description")
         end') || return 1

    atomic_write "$updated" || return 1
    success "Updated blocker status to '$new_status'"
)

# Update phase context
update_context() (
    local phase="$1"
    local -a context_arg=(--arg context "$2")
    if [[ "${3:-}" == stdin ]]; then
        # jq reads validated JSON on stdin and context on the original input.
        context_arg=(--rawfile context /dev/fd/3)
    fi

    state_writer_lock || return 1

    local updated
    updated=$(read_state | jq --arg phase "$phase" "${context_arg[@]}" \
        '.context[$phase] = $context') || return 1

    atomic_write "$updated" || return 1
    success "Updated context for phase '$phase'"
) 3<&0

# Get phase context
get_context() {
    local phase="$1"

    if state_file_missing; then
        echo "null"
        return
    fi

    read_state | jq -r --arg phase "$phase" '
        .context
        | if . == null then null
          elif type == "object" then .[$phase]
          else error("Expected saved workflow context to be an object")
          end
        | if . == null or type == "string" then .
          else error("Expected saved workflow context for the requested phase to be text")
          end
    '
}

# Update metrics
update_metrics() (
    local metric_type="$1"
    local value="$2"

    state_writer_lock || return 1

    local updated
    case "$metric_type" in
        "phases_completed"|"provider")
            updated=$(read_state | jq --arg metric "$metric_type" --arg provider "$value" '
                def increment:
                    if . == null then 1
                    # Count increments must remain exact on jq versions using doubles.
                    elif type == "number" and . >= 0 and . < 9007199254740991 and floor == . then . + 1
                    else error("Expected an incrementable non-negative integer workflow metric")
                    end;
                if $metric == "provider" then .metrics.provider_usage[$provider] |= increment
                else .metrics.phases_completed |= increment end
            ') || return 1
            ;;
        "execution_time")
            updated=$(read_state | jq --arg time "$value" '
                def finite_number: type == "number" and isfinite and (isnan | not);
                # fromjson accepts forms such as +1 and .5 outside the JSON grammar.
                def json_number: test("\\A[ \t\r\n]*-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?[ \t\r\n]*\\z");
                ($time | if json_number then fromjson else null end) as $minutes
                | if ($minutes | finite_number | not) then
                    error("Expected finite minutes for execution time")
                  else
                    .metrics.total_execution_time_minutes += $minutes
                    | if (.metrics.total_execution_time_minutes | finite_number) then .
                      else error("Execution time total is out of range") end
                  end
            ') || return 1
            ;;
        *)
            error "Unknown metric type: $metric_type"
            ;;
    esac

    atomic_write "$updated" || return 1
    success "Updated metric '$metric_type'"
)

# Get all decisions for a phase
get_decisions() {
    local phase="${1:-all}"

    if state_file_missing; then
        echo "[]"
        return
    fi

    read_state | jq -r --arg phase "$phase" '
        .decisions
        | if . == null then []
          elif type != "array" then error("Expected a workflow decision array")
          elif any(.[]; type != "object" or (.decision | type) != "string") then
              error("Expected workflow decision objects with string decision text")
          elif any(.[]; .phase != null and (.phase | type) != "string") then
              error("Expected saved workflow decision phases to be text")
          else . end
        | if $phase == "all" then . else .[] | select(.phase == $phase) end
    '
}

# Get active blockers
get_active_blockers() {
    if state_file_missing; then
        echo "[]"
        return
    fi

    read_state | jq -r '
        .blockers
        | if . == null then []
          elif type != "array" then error("Expected a workflow blocker array")
          elif any(.[]; type != "object") then error("Expected a workflow blocker object")
          else . end
        | .[] | select(.status == "active")
    '
}

# Display state summary
show_summary() {
    local summary
    summary=$(read_state | jq -er "$_workflow_position_jq"'
        def records($name):
            if type != "array" then error("Expected workflow \($name) array")
            elif any(.[]; type != "object") then error("Expected workflow \($name) objects")
            else . end;
        (.decisions | if . == null then [] else records("decision") end) as $decisions |
        (.blockers | records("blocker")) as $blockers |
        [
        "=== Claude Octopus State Summary ===", "",
        "Project ID: \(.project_id)",
        "Session Start: \(.session_start)",
        "Current Workflow: \(workflow_name // "none")",
        "Current Phase: \(workflow_phase // "none")", "",
        "Metrics:",
        "  Phases Completed: \(.metrics.phases_completed)",
        "  Execution Time: \(.metrics.total_execution_time_minutes) minutes",
        "  Provider Usage:",
        "    - Codex: \(.metrics.provider_usage.codex)",
        "    - Antigravity: \(.metrics.provider_usage.agy // 0)",
        "    - Perplexity: \(.metrics.provider_usage.perplexity // 0)",
        "    - Claude: \(.metrics.provider_usage.claude)", "",
        "Decisions: \($decisions | length)",
        "Active Blockers: \([$blockers[] | select(.status == "active")] | length)"
    ] | .[]') || return 1
    printf '%s\n' "$summary"
}

publish_state_md() {
    python3 -I - "$1" 3<&0 <<'PY'
import os
from pathlib import Path
import stat
import sys
from tempfile import TemporaryDirectory

report = Path(sys.argv[1])
try:
    with os.fdopen(3, "rb") as rendered:
        content = rendered.read()
    try:
        previous = report.lstat()
    except FileNotFoundError:
        # Stage under the state directory so its default ACL reaches the new report.
        with TemporaryDirectory(prefix=f"{report.name}.tmp.", dir=report.parent) as staging:
            candidate = Path(staging) / "report"
            candidate.write_bytes(content)
            os.link(candidate, report)
    else:
        if not stat.S_ISREG(previous.st_mode):
            sys.exit(f"ERROR: State report destination is not a writable regular file: {report}")
        # Refresh the existing inode so permission changes stay with the report.
        fd = os.open(report, os.O_WRONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "wb") as current:
            opened = os.fstat(fd)
            if not os.path.samestat(opened, previous):
                sys.exit(f"ERROR: State report changed during publication: {report}")
            if opened.st_nlink != 1:
                sys.exit(f"ERROR: State report must have exactly one hard link: {report}")
            current.write(content)
            current.truncate()
except OSError as exc:
    sys.exit(f"ERROR: Could not publish workflow state report: {exc}")
PY
}

read_structured_decisions() {
    python3 -I - "$1" <<'PY_DECISIONS'
import os
from pathlib import Path
import stat
import subprocess
import sys

path = Path(sys.argv[1])
try:
    try:
        # A FIFO must not block before the type of the open file can be checked.
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except FileNotFoundError:
        try:
            path.lstat()
        except FileNotFoundError:
            # A missing entry is normal. A broken link is a read failure.
            if path.parent.is_symlink():
                path.parent.stat()
            print("No structured decisions recorded.")
            sys.exit(0)
        raise

    with os.fdopen(fd, "rb") as decisions:
        if not stat.S_ISREG(os.fstat(decisions.fileno()).st_mode):
            raise OSError("path is not a regular file")
        subprocess.run(["tail", "-n", "60"], stdin=decisions, check=True)
except (OSError, subprocess.CalledProcessError) as error:
    sys.exit(f"ERROR: Could not read structured decisions at {path}: {error}")
PY_DECISIONS
}

# v8.14.0: Generate human-readable STATE.md from state.json
write_state_md() (
    if state_file_missing; then
        return 0
    fi

    state_writer_lock || return 1

    local state_json state_md="$STATE_DIR/STATE.md"
    state_json=$(read_state) || return 1
    local wf ph start pc et

    wf=$(jq -r "$_workflow_position_jq workflow_name // \"none\"" <<< "$state_json") || return 1
    ph=$(jq -r "$_workflow_position_jq workflow_phase // \"none\"" <<< "$state_json") || return 1
    start=$(jq -r '.session_start // "unknown"' <<< "$state_json") || return 1
    pc=$(jq -r '.metrics.phases_completed // 0' <<< "$state_json") || return 1
    et=$(jq -r '.metrics.total_execution_time_minutes // 0' <<< "$state_json") || return 1

    local provider_usage decisions active_blockers phase_context

    # Missing legacy sections have defaults. A render error must stop publication.
    provider_usage=$(jq -r '.metrics.provider_usage |
        if . == null then "None tracked."
        elif type != "object" then error("Expected a provider usage object")
        elif any(.[]; (type == "number" and isfinite and . >= 0 and floor == .) | not) then
            error("Expected a non-negative integer provider call count")
        else to_entries[] | "- **\(.key):** \(.value) calls" end' <<< "$state_json") || return 1
    decisions=$(jq -r '.decisions |
        if . == null then "None yet."
        elif type != "array" then error("Expected a workflow decision array")
        else .[] |
            if type != "object" then error("Expected a workflow decision object")
            else "- [\(.phase)] \(.decision) — \(.rationale) (\(.date))" end
        end' <<< "$state_json") || return 1
    active_blockers=$(jq -r '.blockers |
        if . == null then "None."
        elif type != "array" then error("Expected a workflow blocker array")
        else .[] |
            if type != "object" then error("Expected a workflow blocker object")
            else select(.status == "active") | "- [\(.phase)] \(.description) (since \(.created))" end
        end' <<< "$state_json") || return 1
    phase_context=$(jq -r '.context |
        if . == null then "No context captured yet."
        elif type != "object" then error("Expected a workflow phase context object")
        elif any(.[]; . != null and type != "string") then
            error("Expected saved workflow phase context values to be text or null")
        else to_entries[] | select(.value != null) | "### \(.key | ascii_upcase)\n\(.value)\n" end' <<< "$state_json") || return 1

    local rendered_report updated_at structured_decisions
    structured_decisions=$(read_structured_decisions "$STATE_DIR/../.octo/decisions.md") || return 1
    updated_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) || return 1
    if ! rendered_report=$(cat << STATEMD
# Project State

**Last updated:** $updated_at

## Current Position

- **Workflow:** $wf
- **Phase:** $ph
- **Session start:** $start
- **Phases completed:** $pc
- **Execution time:** ${et} minutes

## Provider Usage

$provider_usage

## Decisions

$decisions

## Active Blockers

$active_blockers

## Phase Context

$phase_context

## Recent Structured Decisions
$structured_decisions
STATEMD
    ); then
        return 1
    fi

    publish_state_md "$state_md" <<< "$rendered_report"
)

# Main command dispatcher
main() {
    local command="${1:-help}"
    shift || true

    case "$command" in
        init_state)
            init_state
            ;;
        read_state)
            read_state
            ;;
        state_path)
            printf '%s\n' "$STATE_FILE"
            ;;
        handoff_path)
            handoff_path
            ;;
        get_current_phase)
            get_current_phase
            ;;
        get_current_workflow)
            get_current_workflow
            ;;
        set_current_workflow)
            set_current_workflow "$@"
            ;;
        write_decision)
            write_decision "$@"
            ;;
        write_blocker)
            write_blocker "$@"
            ;;
        update_blocker_status)
            update_blocker_status "$@"
            ;;
        update_context)
            update_context "$1" "$2"
            ;;
        update_context_stdin)
            update_context "$1" "" stdin
            ;;
        get_context)
            get_context "$@"
            ;;
        update_metrics)
            update_metrics "$@"
            ;;
        get_decisions)
            get_decisions "$@"
            ;;
        get_active_blockers)
            get_active_blockers
            ;;
        show_summary)
            show_summary
            ;;
        write_state_md)
            write_state_md
            ;;
        help)
            cat <<EOF
Claude Octopus State Manager

Usage: state-manager.sh <command> [args]

Commands:
  init_state                                  Initialize state file
  read_state                                  Display current state (JSON)
  state_path                                  Display the resolved state file path
  get_current_phase                           Get current phase
  handoff_path                                Resolve stable discovery state, adopting legacy records
  get_current_workflow                        Get current workflow
  set_current_workflow <workflow> [phase]     Set current workflow and phase
      [--start-project-phase]                Also start required Define, Develop or Deliver Markdown
      [--start-discovery RUN]                 Prepare opted-in Discovery under its handoff lock
                                             Exit 75 if the handoff is busy. Retry the same run.
  write_decision <phase> <decision> <rationale> [commit]
                                              Record a decision
  write_blocker <description> <phase> [status]
                                              Record a blocker
  update_blocker_status <description> <status>
                                              Update blocker status
  update_context <phase> <context>            Update phase context
  update_context_stdin <phase>                Update phase context from standard input
  get_context <phase>                         Get phase context
  update_metrics <type> <value>               Update metrics
                                              Types: phases_completed, execution_time, provider
                                              execution_time takes finite JSON minutes
  get_decisions [phase]                       Get decisions (all or by phase)
  get_active_blockers                         Get active blockers
  show_summary                                Display state summary
  write_state_md                              Generate human-readable STATE.md
  help                                        Show this help

Examples:
  state-manager.sh init_state
  state-manager.sh write_decision "define" "React 19" "Modern DX"
  state-manager.sh update_context "discover" "researched auth patterns"
  state-manager.sh update_metrics "provider" "agy"
  state-manager.sh show_summary
EOF
            ;;
        *)
            error "Unknown command: $command. Run 'state-manager.sh help' for usage."
            ;;
    esac
}

# Run if executed directly
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
