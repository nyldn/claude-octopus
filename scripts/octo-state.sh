#!/usr/bin/env bash
# Project-level state management for Claude Octopus
# Manages .octo/ directory with STATE.md, PROJECT.md, ROADMAP.md, etc.

set -eo pipefail

# Configuration
OCTO_DIR=".octo"
STATE_FILE="$OCTO_DIR/STATE.md"
PROJECT_FILE="$OCTO_DIR/PROJECT.md"
ROADMAP_FILE="$OCTO_DIR/ROADMAP.md"
CONFIG_FILE="$OCTO_DIR/config.json"
ISSUES_FILE="$OCTO_DIR/ISSUES.md"
LESSONS_FILE="$OCTO_DIR/LESSONS.md"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Valid status values
VALID_STATUSES="ready planned planning building in_progress complete complete_with_gaps shipped blocked paused"

# Valid context tiers
VALID_TIERS="minimal planning execution brownfield full auto"

# Keep project-section updates well below platform command and memory limits.
MAX_PROJECT_SECTION_BYTES=1048576

# ═══════════════════════════════════════════════════════════════════════════════
# UTILITY FUNCTIONS
# ═══════════════════════════════════════════════════════════════════════════════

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

info() {
    echo -e "${BLUE}INFO:${NC} $1"
}

# Validate phase is an integer >= 1
validate_phase() {
    local phase="$1"
    if ! [[ "$phase" =~ ^[0-9]+$ ]] || [[ "$phase" -lt 1 ]]; then
        error "Phase must be a positive integer (got: '$phase')"
    fi
}

# Validate status is in enum
validate_status() {
    local status="$1"
    local found=false
    for valid in $VALID_STATUSES; do
        if [[ "$status" == "$valid" ]]; then
            found=true
            break
        fi
    done
    if [[ "$found" != "true" ]]; then
        error "Invalid status '$status'. Valid values: $VALID_STATUSES"
    fi
}

# Validate tier is in enum
validate_tier() {
    local tier="$1"
    local found=false
    for valid in $VALID_TIERS; do
        if [[ "$tier" == "$valid" ]]; then
            found=true
            break
        fi
    done
    if [[ "$found" != "true" ]]; then
        error "Invalid tier '$tier'. Valid values: $VALID_TIERS"
    fi
}

# Get current timestamp in ISO 8601 format
get_timestamp() {
    date -u +"%Y-%m-%dT%H:%M:%SZ"
}

project_root() (
    local diagnostics here directory root=""
    here=$(pwd -P) || return 1
    diagnostics=$(mktemp "${TMPDIR:-/tmp}/octo-project-root.XXXXXX") || return 1
    trap 'rm -f -- "$diagnostics"' EXIT
    if root=$(LC_ALL=C git rev-parse --show-toplevel 2>"$diagnostics"); then
        if [[ "$root" != /* || ( "$here" != "$root" && "$here" != "${root%/}/"* ) ]]; then
            error "Cannot resolve the project root from the current directory: $root"
        fi
    else
        case "$(sed -n 's/^fatal: //p' "$diagnostics")" in
            'not a git repository (or any of the parent directories): .git'|\
            'not a git repository (or any parent up to mount point '*) ;;
            *) error "Cannot resolve the project root: $(cat "$diagnostics")" ;;
        esac
    fi

    # Git may skip incomplete metadata and select an enclosing checkout.
    directory="$here"
    while [[ "$directory" != "$root" ]]; do
        if [[ ! -x "$directory" || -f "$directory/.git" || -L "$directory/.git" ||
              -e "$directory/.git/HEAD" || -e "$directory/.git/config" ||
              -d "$directory/.git/objects" ]]; then
            error "Cannot resolve the project root: Git did not select the checkout at $directory"
        fi
        [[ "$directory" != / ]] || break
        directory=${directory%/*}
        directory=${directory:-/}
    done
    printf '%s\n' "${root:-$here}"
)

# ═══════════════════════════════════════════════════════════════════════════════
# ATOMIC WRITE
# ═══════════════════════════════════════════════════════════════════════════════

atomic_write() {
    local target_file="$1"
    local content="$2"
    local temp_file="${target_file}.tmp.$$"
    
    # Ensure directory exists
    mkdir -p "$(dirname "$target_file")" || return 1
    
    # Callers may handle publication failure explicitly under the writer lock.
    printf '%s\n' "$content" > "$temp_file" || return 1
    
    # Verify temp file was written
    if [[ ! -f "$temp_file" ]]; then
        error "Failed to write temporary file"
    fi
    
    # Atomic move
    mv "$temp_file" "$target_file"
}

# ═══════════════════════════════════════════════════════════════════════════════
# TEMPLATE FILES
# ═══════════════════════════════════════════════════════════════════════════════

generate_state_template() {
    local timestamp
    timestamp=$(get_timestamp)
    cat <<EOF
# Octo State

**Schema:** 2.0
**History Format:** status-first-v1
**Last Updated:** $timestamp
**Current Phase:** 1
**Current Position:** Project initialized
**Status:** ready

## Blockers

(none)

## History

- [$timestamp] Phase 1: [ready] Project initialized
EOF
}

generate_project_template() {
    cat <<EOF
# Project

## Vision

(Describe the project's purpose and goals)

## Requirements

### Functional Requirements

- [ ] Requirement 1
- [ ] Requirement 2

### Non-Functional Requirements

- [ ] Performance targets
- [ ] Security requirements

## Constraints

- Timeline: (specify)
- Resources: (specify)
- Technical: (specify)

## Decisions

| Date | Decision | Rationale | Impact |
|------|----------|-----------|--------|
| | | | |
EOF
}

generate_roadmap_template() {
    cat <<EOF
# Roadmap

## Overview

Total Phases: 1
Current Phase: 1

## Phase 1: Initial Setup

**Status:** ready
**Success Criteria:**
- [ ] Criterion 1
- [ ] Criterion 2

**Dependencies:** None

**Plans:**
(To be defined)

## Milestone Deliverables

- [ ] Deliverable 1
- [ ] Deliverable 2
EOF
}

generate_config_template() {
    local timestamp
    timestamp=$(get_timestamp)
    cat <<EOF
{
  "interaction_mode": "interactive",
  "git_strategy": "per_task",
  "review_depth": "detailed",
  "security_audit": true,
  "simplification_review": true,
  "iac_validation": "auto",
  "documentation_generation": true,
  "codebase_docs_path": ".octo/codebase",
  "model_routing": {
    "validation": "haiku",
    "building": "sonnet",
    "planning": "sonnet",
    "architecture": "opus",
    "debugging": "opus",
    "review": "sonnet",
    "security_audit": "sonnet"
  },
  "context_tier": "auto",
  "created_at": "$timestamp",
  "version": "1.0"
}
EOF
}

generate_issues_template() {
    cat <<EOF
# Issues

## Active

(none)

## Resolved

(none)
EOF
}

generate_lessons_template() {
    cat <<EOF
# Lessons Learned

## Technical

(none yet)

## Process

(none yet)

## Architecture

(none yet)
EOF
}

# ═══════════════════════════════════════════════════════════════════════════════
# INIT_PROJECT
# ═══════════════════════════════════════════════════════════════════════════════

init_project() {
    local dry_run=false
    
    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)
                dry_run=true
                shift
                ;;
            *)
                error "Unknown argument: $1"
                ;;
        esac
    done
    
    # Check before directory/readiness tests, which follow symbolic links.
    # Return to sourced callers as well as the standalone command.
    if [[ -L "$OCTO_DIR" ]]; then
        printf 'ERROR: Refusing to initialize %s: symbolic link\n' "$OCTO_DIR" >&2
        return 1
    fi

    if [[ "$dry_run" == "true" ]]; then
        echo "DRY RUN: Would create the following structure:"
        echo ""
        echo "$OCTO_DIR/"
        echo "├── STATE.md        # Current session position, status, history"
        echo "├── PROJECT.md      # Project vision, requirements, constraints"
        echo "├── ROADMAP.md      # Phase structure, success criteria, dependencies"
        echo "├── config.json     # Configuration (interaction mode, git strategy, etc.)"
        echo "├── ISSUES.md       # Active and resolved issues"
        echo "├── LESSONS.md      # Lessons learned"
        echo "├── phases/         # Phase-specific plans and summaries"
        echo "└── codebase/       # Codebase analysis (brownfield projects)"
        echo ""
        echo "To create: ./octo-state.sh init_project"
        return 0
    fi
    
    # Check if already initialized
    if [[ -d "$OCTO_DIR" ]]; then
        if [[ -f "$STATE_FILE" ]]; then
            warning ".octo/ directory already exists. Use 'read_state' to view current state."
            return 0
        fi
    fi
    
    # Create directory structure
    mkdir -p "$OCTO_DIR"
    mkdir -p "$OCTO_DIR/phases"
    mkdir -p "$OCTO_DIR/codebase"
    
    # Generate template files
    [[ -e "$STATE_FILE" || -L "$STATE_FILE" ]] || atomic_write "$STATE_FILE" "$(generate_state_template)"
    [[ -e "$PROJECT_FILE" || -L "$PROJECT_FILE" ]] || atomic_write "$PROJECT_FILE" "$(generate_project_template)"
    [[ -e "$ROADMAP_FILE" || -L "$ROADMAP_FILE" ]] || atomic_write "$ROADMAP_FILE" "$(generate_roadmap_template)"
    [[ -e "$CONFIG_FILE" || -L "$CONFIG_FILE" ]] || atomic_write "$CONFIG_FILE" "$(generate_config_template)"
    [[ -e "$ISSUES_FILE" || -L "$ISSUES_FILE" ]] || atomic_write "$ISSUES_FILE" "$(generate_issues_template)"
    [[ -e "$LESSONS_FILE" || -L "$LESSONS_FILE" ]] || atomic_write "$LESSONS_FILE" "$(generate_lessons_template)"
    
    success "Initialized .octo/ directory with template files"
    echo ""
    echo "Next steps:"
    echo "  1. Edit $PROJECT_FILE with your project vision and requirements"
    echo "  2. Edit $ROADMAP_FILE with your phase breakdown"
    echo "  3. Run 'octo-state.sh read_state' to view current state"
}

# Replace one top-level PROJECT.md section from a bounded file input.
# File input avoids ARG_MAX failures and preserves multiline synthesis content.
update_project() {
    local section=""
    local content_file=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --section)
                [[ $# -ge 2 ]] || error "--section requires a value"
                section="$2"
                shift 2
                ;;
            --content-file)
                [[ $# -ge 2 ]] || error "--content-file requires a path"
                content_file="$2"
                shift 2
                ;;
            *)
                error "Unknown update_project option: $1"
                ;;
        esac
    done

    local heading
    case "$section" in
        vision)       heading="## Vision" ;;
        requirements) heading="## Requirements" ;;
        constraints)  heading="## Constraints" ;;
        decisions)    heading="## Decisions" ;;
        *) error "Unsupported project section '$section'. Valid sections: vision requirements constraints decisions" ;;
    esac

    [[ -f "$PROJECT_FILE" ]] || error "Project file not found. Run 'init_project' first."
    [[ -f "$content_file" && -r "$content_file" ]] || error "Content file is missing or unreadable: $content_file"
    [[ -s "$content_file" ]] || error "Content file is empty: $content_file"

    local content_bytes
    content_bytes=$(LC_ALL=C wc -c < "$content_file")
    content_bytes=${content_bytes//[[:space:]]/}
    if [[ "$content_bytes" -gt "$MAX_PROJECT_SECTION_BYTES" ]]; then
        error "Content file exceeds ${MAX_PROJECT_SECTION_BYTES} bytes: $content_file"
    fi

    local temp_file
    if ! temp_file=$(mktemp "${PROJECT_FILE}.tmp.XXXXXX"); then
        error "Failed to allocate temporary project file"
    fi
    if ! awk -v heading="$heading" -v content_file="$content_file" '
        BEGIN {
            while ((getline content_line < content_file) > 0) {
                content = content content_line "\n"
            }
            close(content_file)
        }
        $0 == heading {
            print
            printf "%s\n", content
            replacing = 1
            found = 1
            next
        }
        replacing && /^## / { replacing = 0 }
        !replacing { print }
        END { if (!found) exit 42 }
    ' "$PROJECT_FILE" > "$temp_file"; then
        rm -f "$temp_file"
        error "Project section not found: $heading"
    fi

    if [[ ! -s "$temp_file" ]]; then
        rm -f "$temp_file"
        error "Failed to write updated project file"
    fi
    if ! mv "$temp_file" "$PROJECT_FILE"; then
        rm -f "$temp_file"
        error "Failed to publish updated project file"
    fi
    success "Updated PROJECT.md section: $section"
}

# ═══════════════════════════════════════════════════════════════════════════════
# READ_STATE
# ═══════════════════════════════════════════════════════════════════════════════

# Read the header status only. Canonical status takes precedence over legacy
# status regardless of ordering; historical fields never supply current state.
read_current_status() {
    awk '
        /^## History/ { exit }
        /^\*\*Status:\*\*/ {
            sub(/^\*\*Status:\*\*[[:space:]]*/, "")
            print
            canonical=1
            exit
        }
        /^status:/ && !legacy_found {
            legacy=$0
            sub(/^status:[[:space:]]*/, "", legacy)
            legacy_found=1
        }
        END { if (!canonical && legacy_found) print legacy }
    ' "$STATE_FILE"
}

read_state() {
    if [[ ! -f "$STATE_FILE" ]]; then
        error "State file not found. Run 'init_project' first."
    fi
    
    # Parse STATE.md fields
    local schema last_updated current_phase current_position status
    
    schema=$(grep -E "^\*\*Schema:\*\*" "$STATE_FILE" | sed 's/\*\*Schema:\*\* //' || echo "unknown")
    last_updated=$(grep -E "^\*\*Last Updated:\*\*" "$STATE_FILE" | sed 's/\*\*Last Updated:\*\* //' || echo "unknown")
    current_phase=$(grep -E "^\*\*Current Phase:\*\*" "$STATE_FILE" | sed 's/\*\*Current Phase:\*\* //' || echo "0")
    current_position=$(grep -E "^\*\*Current Position:\*\*" "$STATE_FILE" | sed 's/\*\*Current Position:\*\* //' || echo "unknown")
    status=$(read_current_status || echo "unknown")
    status="${status:-unknown}"
    
    # Output as simple key=value pairs for easy parsing
    echo "schema=$schema"
    echo "last_updated=$last_updated"
    echo "current_phase=$current_phase"
    echo "current_position=$current_position"
    echo "status=$status"
}

# ═══════════════════════════════════════════════════════════════════════════════
# WRITE_STATE
# ═══════════════════════════════════════════════════════════════════════════════

require_phase_at_most() {
    local raw_phase="$1" raw_limit="$2" phase limit LC_ALL=C
    [[ "$raw_phase" =~ ^0*([1-9][0-9]*)$ ]] || error "Cannot verify the current project phase"
    phase="${BASH_REMATCH[1]}"
    [[ "$raw_limit" =~ ^0*([1-9][0-9]*)$ ]] || error "Expected a positive maximum project phase"
    limit="${BASH_REMATCH[1]}"
    if (( ${#phase} > ${#limit} )) ||
       { (( ${#phase} == ${#limit} )) && [[ "$phase" > "$limit" ]]; }; then
        error "Project state already records phase $phase, later than phase $limit"
    fi
}

read_current_phase() {
    [[ -f "$STATE_FILE" ]] || error "State file not found. Run 'init_project' first."
    local header
    header=$(sed -n '/^## History/q; /^\*\*Current Phase:\*\*/p' "$STATE_FILE") || return 1
    [[ "$header" == '**Current Phase:** '* ]] || error "Cannot verify the current project phase"
    printf '%s\n' "${header#'**Current Phase:** '}"
}

read_current_phase_at_most() {
    [[ $# -eq 1 ]] || error "Usage: check_current_phase <maximum phase>"
    local phase
    phase=$(read_current_phase) || return 1
    require_phase_at_most "$phase" "$1"
    printf '%s\n' "$phase"
}

with_project_state_lock() {
    local script_dir
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 1
    local -a writer=(python3 -I "$script_dir/helpers/project-state-lock.py" "$OCTO_DIR/.state-writer.lock"
        "$BASH" -c 'source "$1"; shift; "$@"' _ "$script_dir/octo-state.sh" "$@")
    if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
        # Deliver signals to the locked writer at the original CLI PID.
        exec "${writer[@]}"
    fi
    "${writer[@]}"
}

write_state() {
    [[ -f "$STATE_FILE" ]] || error "State file not found. Run 'init_project' first."
    with_project_state_lock write_state_locked "$@"
}

write_state_locked() {
    local phase=""
    local max_current_phase=""
    local required_current_phase=""
    local position=""
    local status=""
    local blocker=""
    local history_note=""
    
    # Parse arguments
    while [[ $# -gt 0 ]]; do
        [[ $# -ge 2 ]] || error "Missing value for $1"
        case "$1" in
            --phase)
                validate_phase "$2"
                phase="$2"
                shift 2
                ;;
            --max-current-phase)
                [[ -n "$2" ]] || error "Expected a positive maximum project phase"
                max_current_phase="$2"
                shift 2
                ;;
            --require-current-phase)
                [[ "$2" =~ ^0*([1-9][0-9]*)$ ]] || error "Expected a positive required project phase"
                required_current_phase="${BASH_REMATCH[1]}"
                shift 2
                ;;
            --position)
                position="$2"
                shift 2
                ;;
            --status)
                validate_status "$2"
                status="$2"
                shift 2
                ;;
            --blocker)
                blocker="$2"
                shift 2
                ;;
            --history)
                history_note="$2"
                shift 2
                ;;
            *)
                error "Unknown argument: $1"
                ;;
        esac
    done
    
    if [[ ! -f "$STATE_FILE" ]]; then
        error "State file not found. Run 'init_project' first."
    fi
    
    # Read current state
    local current_schema current_phase_val current_position_val current_status current_history_format
    current_schema=$(grep -E "^\*\*Schema:\*\*" "$STATE_FILE" | sed 's/\*\*Schema:\*\* //' || echo "2.0")
    if [[ -n "$max_current_phase" || -n "$required_current_phase" ]]; then
        current_phase_val=$(read_current_phase) || return 1
        if [[ -n "$max_current_phase" ]]; then
            require_phase_at_most "$current_phase_val" "$max_current_phase"
        fi
        if [[ -n "$required_current_phase" && ! "$current_phase_val" =~ ^0*${required_current_phase}$ ]]; then
            error "Project state must record phase $required_current_phase before this update"
        fi
    else
        current_phase_val=$(grep -E "^\*\*Current Phase:\*\*" "$STATE_FILE" | sed 's/\*\*Current Phase:\*\* //' || echo "1")
    fi
    current_position_val=$(grep -E "^\*\*Current Position:\*\*" "$STATE_FILE" | sed 's/\*\*Current Position:\*\* //' || echo "unknown")
    current_status=$(read_current_status || echo "ready")
    current_status="${current_status:-ready}"
    current_history_format=$(sed -n 's/^\*\*History Format:\*\* //p' "$STATE_FILE")
    case "$current_history_format" in
        ''|status-first-v1) ;;
        *) error "Unsupported history format: $current_history_format" ;;
    esac
    
    # Extract existing history (everything after "## History")
    local history
    history=$(sed -n '/^## History/,$ p' "$STATE_FILE" | tail -n +2 || echo "")
    
    # Use provided values or keep current
    local new_phase="${phase:-$current_phase_val}"
    local new_position="${position:-$current_position_val}"
    local new_status="${status:-$current_status}"
    
    # Validate inputs
    validate_phase "$new_phase"
    validate_status "$new_status"
    case "$new_position$blocker" in
        *$'\n'*|*$'\r'*) error "Position and blocker must be single-line values; use --history for notes" ;;
    esac

    if [[ -z "$current_history_format" ]]; then
        history=$(printf '%s\n' "$history" | awk -v statuses="$VALID_STATUSES" '
            BEGIN {
                count=split(statuses, values, " ")
                for (i=1; i<=count; i++) valid[values[i]]=1
            }
            /^## / { outside=1 }
            !outside && /^- \[[^]]+\] Phase [0-9]+: / {
                if ($0 ~ / \([a-z_]+\)$/) {
                    status=$0; sub(/^.* \(/, "", status); sub(/\)$/, "", status)
                    if (status in valid) {
                        prefix=$0; sub(/: .*/, ": ", prefix)
                        position=$0; sub(/^- \[[^]]+\] Phase [0-9]+: /, "", position)
                        sub(/ \([a-z_]+\)$/, "", position)
                        print prefix "[" status "] " position
                        next
                    }
                }
                # Preserve unrecognized legacy records as notes, never statuses.
                print "  " $0
                next
            }
            { print }
        ')
    fi
    
    local timestamp
    timestamp=$(get_timestamp)
    
    # Build blocker section
    local blocker_section="(none)"
    if [[ -n "$blocker" ]]; then
        blocker_section="- $blocker"
    fi
    
    # Build new history entry
    local new_history_entry="- [$timestamp] Phase $new_phase: [$new_status] $new_position"
    if [[ -n "$history_note" ]]; then
        new_history_entry+=$'\n'"$(printf '%s\n' "$history_note" | sed 's/^/  /')"
    fi
    
    # Generate new STATE.md content
    local new_content
    new_content=$(cat <<EOF
# Octo State

**Schema:** $current_schema
**History Format:** status-first-v1
**Last Updated:** $timestamp
**Current Phase:** $new_phase
**Current Position:** $new_position
**Status:** $new_status

## Blockers

$blocker_section

## History

$new_history_entry
$history
EOF
)
    
    atomic_write "$STATE_FILE" "$new_content" || return 1
    success "Updated STATE.md (phase=$new_phase, status=$new_status)"
}

# Internal phase entry used by state-manager.sh, with both writer locks held.
write_state_with_workflow_locked() (
    local phase="$1" position="$2" staged="$3" destination="$4" previous output status
    local keep_previous=false
    [[ ! -L "$OCTO_DIR" && -f "$STATE_FILE" && ! -L "$STATE_FILE" ]] ||
        error "Project phase entry requires a regular STATE.md"
    previous=$(mktemp "${STATE_FILE}.tmp.rollback.XXXXXX") || return 1
    trap '[[ "$keep_previous" == true ]] || rm -f -- "$previous"' EXIT
    cp -p -- "$STATE_FILE" "$previous" || return 1
    # Keep the staged inode open so a failed publisher cannot hide an already
    # committed rename. Both writer locks remain held during this check.
    exec 8< "$staged" || return 1

    # Keep the recovery copy if the writer is interrupted during publication.
    keep_previous=true
    if output=$(write_state_locked --phase "$phase" --max-current-phase "$phase" \
        --position "$position" --status in_progress) && {
        publish_state_file "$staged" "$destination" 8<&- || {
            # Compare the open descriptor directly. /dev/fd entries do not
            # reliably identify the underlying inode on macOS.
            [[ ! -e "$staged" ]] && python3 -I -c '
import os
import sys

try:
    published = os.lstat(sys.argv[1])
    staged = os.fstat(sys.stdin.fileno())
except OSError:
    sys.exit(1)
sys.exit(0 if os.path.samestat(published, staged) else 1)
' "$destination" <&8
        }
    }; then
        keep_previous=false
        printf '%s\n' "$output"
    else
        status=$?
        if ! cmp -s "$previous" "$STATE_FILE" && ! publish_state_file "$previous" "$STATE_FILE"; then
            error "Project state rollback failed. The previous state is saved at $PWD/$previous"
        fi
        keep_previous=false
        return "$status"
    fi
)

# ═══════════════════════════════════════════════════════════════════════════════
# UPDATE_PHASE
# ═══════════════════════════════════════════════════════════════════════════════

update_phase() {
    local phase="$1"
    local position="${2:-Phase $phase started}"
    local status="${3:-in_progress}"
    
    if [[ -z "$phase" ]]; then
        error "Phase number required. Usage: update_phase <phase> [position] [status]"
    fi
    
    validate_phase "$phase"
    validate_status "$status"
    
    write_state --phase "$phase" --position "$position" --status "$status"
}

get_phase_status() {
    [[ $# -eq 1 ]] || error "Usage: get_phase_status <phase>"
    local phase="$1" current_phase current_status history_format found=""
    validate_phase "$phase"
    [[ -f "$STATE_FILE" ]] || error "State file not found. Run 'init_project' first."
    current_phase=$(sed -n 's/^\*\*Current Phase:\*\* //p' "$STATE_FILE")
    if [[ "$current_phase" == "$phase" ]]; then
        current_status=$(read_current_status)
        if [[ -z "$current_status" ]]; then
            printf 'unknown\n'
            return
        fi
        validate_status "$current_status"
        printf '%s\n' "$current_status"
        return
    fi
    history_format=$(sed -n 's/^\*\*History Format:\*\* //p' "$STATE_FILE")
    case "$history_format" in
        ''|status-first-v1) ;;
        *) error "Unsupported history format: $history_format" ;;
    esac
    # The marker selects one format for the whole history. Never interpret a
    # new position suffix as legacy status; writes migrate old records first.
    found=$(awk -v phase="$phase" -v format="$history_format" '
        /^## History$/ { history=1; next }
        history && /^## / { exit }
        history && format == "status-first-v1" && $0 ~ "^- \\[[^]]+\\] Phase " phase ": \\[[a-z_]+\\] " {
            sub("^- \\[[^]]+\\] Phase " phase ": \\[", "")
            sub(/\].*$/, "")
            print
            exit
        }
        history && format == "" && $0 ~ "^- \\[[^]]+\\] Phase " phase ": .* \\([a-z_]+\\)$" {
            sub(/^.* \(/, "")
            sub(/\)$/, "")
            print
            exit
        }
    ' "$STATE_FILE")
    if [[ -n "$found" ]]; then
        validate_status "$found"
        printf '%s\n' "$found"
    else
        printf 'unknown\n'
    fi
}

update_roadmap() {
    if [[ $# -eq 4 && "$1" == "--from-synthesis" && "$3" == "--max-current-phase" ]]; then
        [[ -f "$STATE_FILE" ]] || error "State file not found. Run 'init_project' first."
        with_project_state_lock update_roadmap_locked "$2" "$4"
    elif [[ $# -eq 2 && "$1" == "--from-synthesis" ]]; then
        import_roadmap "$2"
    else
        error "Usage: update_roadmap --from-synthesis <file> [--max-current-phase <N>]"
    fi
}

update_roadmap_locked() {
    read_current_phase_at_most "$2" >/dev/null || return 1
    import_roadmap "$1"
}

import_roadmap() {
    local source_file="$1" content_bytes temp_file roadmap_mode cleanup
    [[ ! -L "$ROADMAP_FILE" ]] || error "Roadmap file must not be a symlink"
    [[ -f "$ROADMAP_FILE" ]] || error "Roadmap file not found. Run 'init_project' first."
    roadmap_mode=$(stat -c '%a' "$ROADMAP_FILE" 2>/dev/null || stat -f '%Lp' "$ROADMAP_FILE" 2>/dev/null) || error "Failed to read roadmap permissions"
    [[ "$roadmap_mode" =~ ^[0-7]{1,4}$ ]] || error "Invalid roadmap permissions"
    [[ -f "$source_file" && -r "$source_file" && -s "$source_file" ]] || error "Synthesis file is missing, unreadable, or empty: $source_file"
    content_bytes=$(LC_ALL=C wc -c < "$source_file")
    content_bytes=${content_bytes//[[:space:]]/}
    [[ "$content_bytes" -le "$MAX_PROJECT_SECTION_BYTES" ]] || error "Synthesis exceeds ${MAX_PROJECT_SECTION_BYTES} bytes"
    if grep -cE -- '^<!-- octopus:definition-synthesis:(start|end) -->$' "$source_file" >/dev/null; then
        error "Synthesis contains reserved roadmap markers"
    fi
    temp_file=$(mktemp "${ROADMAP_FILE}.tmp.XXXXXX") || error "Failed to allocate temporary roadmap"
    # EXIT can run after Bash has unwound this function's local variables.
    printf -v cleanup 'rm -f -- %q' "$temp_file"
    trap "$cleanup" EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if ! OCTO_ROADMAP_SYNTHESIS_FILE="$source_file" awk '
        function emit( line) {
            print "<!-- octopus:definition-synthesis:start -->"
            print "## Definition synthesis\n"
            while ((read_status = getline line < ENVIRON["OCTO_ROADMAP_SYNTHESIS_FILE"]) > 0) print line
            close(ENVIRON["OCTO_ROADMAP_SYNTHESIS_FILE"])
            if (read_status < 0) { invalid=1; exit 42 }
            print "<!-- octopus:definition-synthesis:end -->"
        }
        $0 == "<!-- octopus:definition-synthesis:start -->" {
            if (skipping || count) { invalid=1; exit 42 }
            count++; skipping=1; emit(); next
        }
        $0 == "<!-- octopus:definition-synthesis:end -->" {
            if (!skipping) { invalid=1; exit 42 }
            skipping=0; next
        }
        !skipping { print }
        END {
            if (invalid || skipping || count > 1) exit 42
            if (!count) { print ""; emit() }
        }
    ' "$ROADMAP_FILE" > "$temp_file"; then
        rm -f "$temp_file"
        error "Roadmap has malformed synthesis markers"
    fi
    # Keep partial output private, then restore the roadmap mode before publication.
    chmod "$roadmap_mode" "$temp_file" || error "Failed to preserve roadmap permissions"
    [[ ! -L "$ROADMAP_FILE" ]] || error "Roadmap became a symlink during import"
    mv "$temp_file" "$ROADMAP_FILE" || { rm -f "$temp_file"; error "Failed to update roadmap"; }
    trap - EXIT INT TERM HUP
    success "Updated roadmap definition synthesis; existing phase plans preserved"
}

# ═══════════════════════════════════════════════════════════════════════════════
# GET_CONTEXT_TIER
# ═══════════════════════════════════════════════════════════════════════════════

get_context_tier() {
    local tier="${1:-auto}"
    
    validate_tier "$tier"
    
    # If auto, determine tier from status
    if [[ "$tier" == "auto" ]]; then
        if [[ ! -f "$STATE_FILE" ]]; then
            tier="minimal"
        else
            local status
            status=$(read_current_status || echo "ready")
            status="${status:-ready}"
            
            case "$status" in
                ready|planned|planning|complete|shipped)
                    tier="planning"
                    ;;
                building|in_progress)
                    tier="execution"
                    ;;
                blocked|paused)
                    tier="execution"
                    ;;
                *)
                    tier="planning"
                    ;;
            esac
        fi
    fi
    
    echo "=== Context Tier: $tier ==="
    echo ""
    
    case "$tier" in
        minimal)
            # ~300 tokens: STATE.md only
            if [[ -f "$STATE_FILE" ]]; then
                echo "### STATE.md"
                cat "$STATE_FILE"
            else
                echo "(STATE.md not found)"
            fi
            ;;
        planning)
            # ~1200 tokens: STATE.md + PROJECT.md + ROADMAP.md (first 80 lines)
            if [[ -f "$STATE_FILE" ]]; then
                echo "### STATE.md"
                cat "$STATE_FILE"
                echo ""
            fi
            if [[ -f "$PROJECT_FILE" ]]; then
                echo "### PROJECT.md"
                cat "$PROJECT_FILE"
                echo ""
            fi
            if [[ -f "$ROADMAP_FILE" ]]; then
                echo "### ROADMAP.md (first 80 lines)"
                head -n 80 "$ROADMAP_FILE"
                echo ""
            fi
            ;;
        execution)
            # ~2000 tokens: planning + phase plans + recent summaries
            if [[ -f "$STATE_FILE" ]]; then
                echo "### STATE.md"
                cat "$STATE_FILE"
                echo ""
            fi
            if [[ -f "$PROJECT_FILE" ]]; then
                echo "### PROJECT.md"
                cat "$PROJECT_FILE"
                echo ""
            fi
            if [[ -f "$ROADMAP_FILE" ]]; then
                echo "### ROADMAP.md (first 80 lines)"
                head -n 80 "$ROADMAP_FILE"
                echo ""
            fi
            # Phase plans (first 50 lines each, max 3)
            local plan_count=0
            for plan in "$OCTO_DIR"/phases/phase-*-plan.md; do
                if [[ -f "$plan" ]] && [[ $plan_count -lt 3 ]]; then
                    echo "### $(basename "$plan") (first 50 lines)"
                    head -n 50 "$plan"
                    echo ""
                    ((plan_count++)) || true
                fi
            done
            # Recent summaries (first 30 lines each, max 3)
            local summary_count=0
            for summary in "$OCTO_DIR"/phases/phase-*-summary.md; do
                if [[ -f "$summary" ]] && [[ $summary_count -lt 3 ]]; then
                    echo "### $(basename "$summary") (first 30 lines)"
                    head -n 30 "$summary"
                    echo ""
                    ((summary_count++)) || true
                fi
            done
            ;;
        brownfield)
            # ~3500 tokens: execution + codebase analysis
            # First output execution tier
            get_context_tier "execution" 2>/dev/null | tail -n +3  # Skip header
            
            # Add codebase analysis
            for doc in STACK.md ARCHITECTURE.md CONVENTIONS.md CONCERNS.md; do
                if [[ -f "$OCTO_DIR/codebase/$doc" ]]; then
                    echo "### codebase/$doc (first 40 lines)"
                    head -n 40 "$OCTO_DIR/codebase/$doc"
                    echo ""
                fi
            done
            ;;
        full)
            # ~6000+ tokens: everything in .octo/
            echo "### Full Context (all .octo/ files)"
            echo ""
            for file in "$OCTO_DIR"/*.md "$OCTO_DIR"/*.json; do
                if [[ -f "$file" ]]; then
                    echo "#### $(basename "$file")"
                    cat "$file"
                    echo ""
                fi
            done
            # All phase plans and summaries
            for file in "$OCTO_DIR"/phases/*.md; do
                if [[ -f "$file" ]]; then
                    echo "#### phases/$(basename "$file")"
                    cat "$file"
                    echo ""
                fi
            done
            # All codebase docs
            for file in "$OCTO_DIR"/codebase/*.md; do
                if [[ -f "$file" ]]; then
                    echo "#### codebase/$(basename "$file")"
                    cat "$file"
                    echo ""
                fi
            done
            ;;
    esac
}

# ═══════════════════════════════════════════════════════════════════════════════
# HELP
# ═══════════════════════════════════════════════════════════════════════════════

show_help() {
    cat <<EOF
Octo State Manager - Project-level state management for Claude Octopus

Usage: octo-state.sh <command> [options]

Commands:
  project_root                       Find the Git worktree or a non-Git project directory
  check_current_phase <maximum>      Verify the saved project phase without writing
  init_project [--dry-run]           Initialize .octo/ directory with template files
                                     --dry-run: Show what would be created without making changes

  read_state                         Read and parse .octo/STATE.md
                                     Returns key=value pairs for easy scripting

  write_state [options]              Update .octo/STATE.md with atomic write
                                     --max-current-phase <N>  Reject a later saved phase
                                     --require-current-phase <N>  Require the matching saved phase
                                     --phase <N>        Set current phase (positive integer)
                                     --position <text>  Set current position description
                                     --status <status>  Set status (see valid values below)
                                     --blocker <text>   Set blocker description
                                     --history <text>   Append an indented history note

  update_state [options]             Alias for write_state used by workflow skills
  get_phase_status <phase>           Read current or recorded phase status, or unknown
  update_roadmap --from-synthesis <file>
                                     Import at most 1 MiB without replacing phase plans
                                     --max-current-phase <N>  Reject a later phase under the writer lock

  update_project [options]           Replace one PROJECT.md section atomically
                                     --section <name>   vision, requirements, constraints, decisions
                                     --content-file <path>
                                                        Read at most 1 MiB from a file

  update_phase <phase> [position] [status]
                                     Shorthand for updating phase with position and status
                                     Defaults: position="Phase N started", status="in_progress"

  get_context_tier [tier]            Return context based on tier
                                     Tiers: minimal, planning, execution, brownfield, full, auto
                                     Default: auto (detects from status)

  help                               Show this help message

Valid Status Values:
  ready              - Phase initialized, ready to plan
  planned            - Phase decomposed into plans
  planning           - Planning in progress
  building           - Build in progress
  in_progress        - Execution in progress
  complete           - Phase complete, all gates passed
  complete_with_gaps - Phase complete but with known gaps
  shipped            - Milestone delivered
  blocked            - Workflow blocked by external issue
  paused             - Workflow paused by user

Context Tiers:
  minimal   (~300 tokens)   - STATE.md only
  planning  (~1200 tokens)  - + PROJECT.md + ROADMAP.md (first 80 lines)
  execution (~2000 tokens)  - + phase plans + recent summaries
  brownfield (~3500 tokens) - + codebase analysis
  full      (~6000+ tokens) - everything in .octo/
  auto      (default)       - detect from status field

Examples:
  octo-state.sh init_project --dry-run
  octo-state.sh init_project
  octo-state.sh read_state
  octo-state.sh write_state --phase 2 --status planning --position "Planning phase 2"
  octo-state.sh update_project --section vision --content-file /path/to/synthesis.md
  octo-state.sh update_phase 3 "Building authentication module" building
  octo-state.sh get_context_tier planning
  octo-state.sh get_context_tier auto
EOF
}

# ═══════════════════════════════════════════════════════════════════════════════
# MAIN
# ═══════════════════════════════════════════════════════════════════════════════

main() {
    local command="${1:-help}"
    shift || true
    
    case "$command" in
        project_root)
            project_root
            ;;
        check_current_phase)
            read_current_phase_at_most "$@" >/dev/null
            ;;
        init_project)
            init_project "$@"
            ;;
        read_state)
            read_state
            ;;
        write_state|update_state)
            write_state "$@"
            ;;
        update_project)
            update_project "$@"
            ;;
        update_phase)
            update_phase "$@"
            ;;
        get_phase_status)
            get_phase_status "$@"
            ;;
        update_roadmap)
            update_roadmap "$@"
            ;;
        get_context_tier)
            get_context_tier "$@"
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            error "Unknown command: $command. Run 'octo-state.sh help' for usage."
            ;;
    esac
}

# Run if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
