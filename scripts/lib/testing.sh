#!/usr/bin/env bash
# Resolve helpers at load time for Bash 3.2 command substitutions.
_octopus_testing_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_octopus_testing_lib_dir/result-file.sh"
source "$_octopus_testing_lib_dir/secure.sh"

# testing.sh — Extracted from orchestrate.sh
# Contains: validate_tangle_results, squeeze_test

# Validate tangle results with quality gate
# v3.0: Supports configurable threshold and loop-until-approved retry logic

extract_explicit_file_refs() {
    local text="$1"

    printf '%s\n' "$text" \
        | grep -oE '(src|lib|app|test|tests|docs|pkg|cmd|internal|scripts|config|public|assets|components|pages|utils|hooks|services|models|controllers|routes|middleware|api)/[a-zA-Z0-9_./-]+\.[a-zA-Z]{1,5}|\./[a-zA-Z0-9_./-]+\.[a-zA-Z]{1,5}' 2>/dev/null \
        | sed 's#^\./##' \
        | head -100 \
        | sort -u || true
}

extract_tangle_result_output() {
    local result_file="$1"
    local framed_rc=0
    octo_result_framed_sections "$result_file" output && return 0 || framed_rc=$?
    [[ "$framed_rc" -eq 2 ]] || return 1

    awk '
        /^## Output[[:space:]]*$/ { capture = 1; next }
        /^## Status:/ { capture = 0 }
        capture { print }
    ' "$result_file" 2>/dev/null || true
}

# Keep the byte bound before shell capture, which would silently drop NULs.
# Attributes may force binary files through Git's text-diff path.
tangle_challenge_text_excerpt() {
    python3 -I -c 'import codecs, sys
data = sys.stdin.buffer.read(4096)
try:
    text = codecs.getincrementaldecoder("utf-8")().decode(data, final=len(data) < 4096)
except UnicodeDecodeError:
    sys.exit(0)
data = text.encode("utf-8")
if not any(c < 32 and c not in (9, 10, 13) for c in data) and b"\nBinary files " not in data:
    sys.stdout.buffer.write(data)
'
}

# Match head -c for malformed bytes, trimming only a valid UTF-8 character
# that crosses the cap. Three lookahead bytes cover the longest UTF-8 suffix.
tangle_challenge_cap_bytes() {
    python3 -I -c 'import sys
limit = int(sys.argv[1])
data = sys.stdin.buffer.read(limit + 3)
prefix = data[:limit]
for start in range(max(0, limit - 3), min(limit, len(data))):
    lead = data[start]
    width = 2 if 0xC2 <= lead <= 0xDF else 3 if 0xE0 <= lead <= 0xEF else 4 if 0xF0 <= lead <= 0xF4 else 0
    if not width or start + width <= limit:
        continue
    try:
        data[start:start + width].decode("utf-8")
    except UnicodeDecodeError:
        continue
    prefix = data[:start]
    break
sys.stdout.buffer.write(prefix)
' "$1"
}

# Give the challenger bounded, policy-filtered changes from the run's start.
# Missing helpers or an unverifiable baseline omit the diff, never widen reads.
tangle_challenge_change_evidence() (
    local baseline="${1:-}" paths="${2:-}" repo_root path excerpt count=0 examined=0 key driver filter_keys
    [[ "$baseline" =~ ^[0-9a-fA-F]{40}$ ]] || return 0
    declare -F tangle_read_scope_is_allowed >/dev/null || return 0
    # Resolve and read this repository without caller-supplied Git routing.
    for key in ${!GIT_@}; do unset "$key"; done
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
    repo_root=$(tangle_resolve_repo_root 2>/dev/null) || return 0
    local -a git_command=(git -C "$repo_root" -c core.fsmonitor=false)
    "${git_command[@]}" cat-file -e "${baseline}^{commit}" 2>/dev/null || return 0
    # --no-textconv does not disable attribute-selected clean/process filters.
    # Read only configuration names and override every driver before any diff.
    filter_keys=$(mktemp "${TMPDIR:-/tmp}/octo-challenge-config.XXXXXX") || return 0
    trap 'rm -f "$filter_keys"' EXIT
    "${git_command[@]}" config --null --name-only --list > "$filter_keys" 2>/dev/null || return 0
    [[ $(wc -c < "$filter_keys") -le 65536 ]] || return 0
    while IFS= read -r -d '' key; do
        case "$key" in
            filter.*.clean|filter.*.process|filter.*.required)
                driver=${key%.*}
                [[ "$driver" != *=* ]] || return 0
                git_command+=(-c "$driver.clean=" -c "$driver.process=" -c "$driver.required=false")
                ;;
        esac
    done < "$filter_keys"
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        [[ "$count" -lt 20 && "$examined" -lt 200 ]] || break
        examined=$((examined + 1))
        OCTOPUS_TANGLE_READ_SCOPE_MODE=strict tangle_read_scope_is_allowed "$path" || continue
        # A directory or gitlink could recursively include forbidden children.
        [[ ! -d "$repo_root/$path" && ! -L "$repo_root/$path" ]] || continue
        [[ ! -e "$repo_root/$path" || -f "$repo_root/$path" ]] || continue
        case "$("${git_command[@]}" cat-file -t "${baseline}:$path" 2>/dev/null)" in
            tree|commit) continue ;;
        esac
        if "${git_command[@]}" cat-file -e "${baseline}:$path" 2>/dev/null ||
           "${git_command[@]}" ls-files --error-unmatch -- ":(literal)$path" >/dev/null 2>&1; then
            excerpt=$("${git_command[@]}" diff --no-ext-diff --no-textconv --no-renames \
                --submodule=short "$baseline" -- ":(literal)$path" 2>/dev/null | tangle_challenge_text_excerpt) || true
        elif [[ -f "$repo_root/$path" ]]; then
            excerpt=$("${git_command[@]}" diff --no-index --no-ext-diff --no-textconv \
                -- /dev/null "$repo_root/$path" 2>/dev/null | tangle_challenge_text_excerpt) || true
        else
            continue
        fi
        [[ -n "$excerpt" ]] || continue
        count=$((count + 1))
        printf '\n### %s\n%s\n' "$path" "$excerpt"
    done <<< "$paths"
)

extract_tangle_result_body() {
    local result_file="$1"
    local framed_rc=0
    [[ -f "$result_file" ]] || return 0
    octo_result_framed_sections "$result_file" output && return 0 || framed_rc=$?
    # A known but incomplete/malformed frame cannot supply provider output.
    [[ "$framed_rc" -eq 2 ]] || return 0
    if grep -q '^## Output[[:space:]]*$' "$result_file" 2>/dev/null; then
        extract_tangle_result_output "$result_file"
    else
        cat "$result_file" 2>/dev/null || true
    fi
}

tangle_result_has_blocker_output() {
    local result_file="$1"
    local output status_lines
    local blocker_pattern='(blocker report|cannot complete|unable to complete|sandbox (is )?blocking|blocked by (the )?sandbox|landlock|no write tools available|all shell commands (are )?blocked|filesystem access is blocked|cannot create or modify files|apply_patch.*not available)'
    local self_reported_statement_pattern='(^|[.!?:;][*_]*[[:space:]]+)[[:space:]>#*_-]*((the|this|that|my|our) )?(implementation|subtask|task|work|verification) (is|remains) (therefore |still )?[*_]*(incomplete|blocked)'
    local self_reported_status_pattern='^[[:space:]>#*_-]*(incomplete|blocked)[*_]*[[:space:]]*(:|$|(due to|by|pending|because)[[:space:]])'
    local cleared_status_pattern='^[[:space:]>#*_-]*(incomplete|blocked)[*_]*[[:space:]]*:[*_]*[[:space:]]*[*_]*(none|no|n/a|nothing|false)[*_.]*[[:space:]]*$'
    output=$(extract_tangle_result_body "$result_file")

    grep -Eiq "$blocker_pattern" <<< "$output" && return 0
    grep -Eiq "$self_reported_statement_pattern" <<< "$output" && return 0
    status_lines=$(grep -Ei "$self_reported_status_pattern" <<< "$output") || return 1
    grep -Eivq "$cleared_status_pattern" <<< "$status_lines"
}

check_explicit_file_coverage() {
    # Managed workflows supply parent-owned Files:/Creates: paths. They are
    # checked on disk, not inferred from quoted read context or model wording.
    if [[ "${TANGLE_REQUIRED_OUTPUT_SCOPES+x}" == x ]]; then
        printf '%s\n' "$TANGLE_REQUIRED_OUTPUT_SCOPES" | python3 -I "$_octopus_testing_lib_dir/../helpers/required-output-coverage.py" "${PROJECT_ROOT:-$PWD}" "${TANGLE_REQUIRED_OUTPUT_BASELINE:-}"
        return $?
    fi
    local original_prompt="$1"
    local output_corpus="$2"
    local missing=""
    local output_refs=""
    local write_instructions=""
    local ref

    write_instructions=$(printf '%s\n' "$original_prompt" | python3 -I -c '
import re,sys
text=sys.stdin.read()
# Keep every reference unless a recognizable read-only clause excludes it.
# Read words inside write instructions must not open a read-only clause.
starts=re.compile(r"(?:^|[.!?]\s+|;\s*|,\s*then\s+|\band\s+then\s+)[ \t]*(?:[-*]\s+|\d+[.)]\s+)?(?:(?:first|next|then|finally)\s+)?(?:please\s+)?(?:after\s+reading|read|review|inspect|consult|context|inputs?|references?)\b(?=[:\s]|$)[:\s]*",re.I|re.M)
writes=r"(?:add|update|create|edit|modify|delete|remove|refactor|fix|write|implement|rename|move)"
ends=re.compile(r"[.!?]\s+|;|\n|,(?=\s*"+writes+r"\b)|\b(?:and\s+)?then\b|\b(?:and|to)\s+"+writes+r"\b",re.I)
for event in reversed(list(starts.finditer(text))):
    boundary=ends.search(text,event.end())
    end=boundary.start() if boundary else len(text)
    text=text[:event.end()]+" "+text[end:]
print(text)
') || return 1

    output_refs="$(extract_explicit_file_refs "$output_corpus")"
    while IFS= read -r ref; do
        [[ -z "$ref" ]] && continue
        case $'\n'"$output_refs"$'\n' in
            *$'\n'"$ref"$'\n'*) ;;
            *) missing+="${ref}"$'\n' ;;
        esac
    done <<< "$(extract_explicit_file_refs "$write_instructions")"

    printf '%s' "$missing"
}

snapshot_tangle_worktree_state() {
    local repo_root=""
    local path=""

    if [[ -n "${PROJECT_ROOT:-}" ]]; then
        if [[ -d "$PROJECT_ROOT" ]]; then
            repo_root=$(git -C "$PROJECT_ROOT" rev-parse --show-toplevel 2>/dev/null || true)
            [[ -n "$repo_root" ]] || return 0
        else
            repo_root=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || true)
        fi
    else
        repo_root=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || true)
    fi
    [[ -n "$repo_root" ]] || return 0

    printf '%s\n' '## unstaged'
    git -C "$repo_root" diff --binary --no-ext-diff 2>/dev/null || true
    printf '%s\n' '## staged'
    git -C "$repo_root" diff --cached --binary --no-ext-diff 2>/dev/null || true
    printf '%s\n' '## untracked'
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue
        case "$path" in
            .claude-octopus|.claude-octopus/*|.octo|.octo/*) continue ;;
        esac
        printf '%s\t' "$path"
        git -C "$repo_root" hash-object --no-filters -- "$path" 2>/dev/null || printf '%s\n' missing
    done < <(git -C "$repo_root" ls-files --others --exclude-standard 2>/dev/null || true)

    # Keep a path-level, mode-aware manifest in addition to the human-readable
    # diffs above. A path can already appear in the pre-run snapshot (for
    # example as a staged symlink), so comparing names alone would let a worker
    # replace/delete that entry and have the final scan mistake it for baseline
    # state. The manifest is deliberately derived from Git's index and the
    # worktree rather than from a worker-controlled report file.
    printf '%s\n' '## manifest'
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        case "$path" in
            .claude-octopus|.claude-octopus/*|.octo|.octo/*) continue ;;
        esac
        local index_entry working_entry
        index_entry=$(git -C "$repo_root" ls-files --stage -- "$path" 2>/dev/null | head -n 1 || true)
        if [[ -L "$repo_root/$path" ]]; then
            working_entry="symlink:$(readlink "$repo_root/$path" 2>/dev/null || printf '%s' '<unreadable>')"
        elif [[ -e "$repo_root/$path" ]]; then
            working_entry="file:$(git -C "$repo_root" hash-object --no-filters -- "$path" 2>/dev/null || printf '%s' '<unreadable>')"
        else
            working_entry="missing"
        fi
        printf 'ENTRY\t%s\t%s\t%s\n' "$path" "$index_entry" "$working_entry"
    done < <(snapshot_tangle_worktree_paths)
}

tangle_state_manifest_entries() {
    local state_file="$1"
    [[ -f "$state_file" ]] || return 0
    awk -F '\t' '$1 == "ENTRY" { print $0 }' "$state_file" 2>/dev/null || true
}

tangle_state_manifest_paths_changed() {
    local before_state="$1" current_state="$2"
    local before_entries current_entries changed_entries changed_paths rc=0
    before_entries=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-state-before.XXXXXX") || return 1
    current_entries=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-state-current.XXXXXX") || {
        rm -f "$before_entries"
        return 1
    }
    changed_entries=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-state-changed.XXXXXX") || {
        rm -f "$before_entries" "$current_entries"
        return 1
    }
    # Byte order, because sort and comm can disagree about order in other locales.
    tangle_state_manifest_entries "$before_state" | LC_ALL=C sort > "$before_entries"
    tangle_state_manifest_entries "$current_state" | LC_ALL=C sort > "$current_entries"
    LC_ALL=C comm -23 "$before_entries" "$current_entries" > "$changed_entries" || {
        rm -f "$before_entries" "$current_entries" "$changed_entries"
        return 1
    }
    LC_ALL=C comm -13 "$before_entries" "$current_entries" >> "$changed_entries" || {
        rm -f "$before_entries" "$current_entries" "$changed_entries"
        return 1
    }
    changed_paths=$(awk -F '\t' '$1 == "ENTRY" && NF >= 2 { print $2 }' "$changed_entries" | sed '/^$/d' | sort -u) || rc=$?
    rm -f "$before_entries" "$current_entries" "$changed_entries"
    [[ "$rc" -eq 0 ]] || return "$rc"
    printf '%s\n' "$changed_paths" | sed '/^$/d'
}

tangle_file_digest() {
    local file="$1"
    [[ -f "$file" ]] || return 1
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$file" | awk '{print $1}'
    else
        return 1
    fi
}

snapshot_tangle_worktree_paths() {
    local repo_root=""

    if [[ -n "${PROJECT_ROOT:-}" ]]; then
        if [[ -d "$PROJECT_ROOT" ]]; then
            repo_root=$(git -C "$PROJECT_ROOT" rev-parse --show-toplevel 2>/dev/null || true)
            [[ -n "$repo_root" ]] || return 0
        else
            repo_root=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || true)
        fi
    else
        repo_root=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || true)
    fi
    [[ -n "$repo_root" ]] || return 0

    {
        git -C "$repo_root" diff --name-only 2>/dev/null || true
        git -C "$repo_root" diff --cached --name-only 2>/dev/null || true
        git -C "$repo_root" ls-files --others --exclude-standard 2>/dev/null || true
    } | sed /^$/d | grep -Ev '^\.claude-octopus(/|$)|^\.octo(/|$)' | sort -u
}

tangle_prompt_requires_worktree_changes() {
    local original_prompt="$1"
    local mode="${OCTOPUS_TANGLE_REQUIRE_WORKTREE_CHANGES:-auto}"

    case "$mode" in
        false|off|0|no)
            return 1
            ;;
        true|on|1|yes)
            return 0
            ;;
    esac

    if [[ -n "$(extract_explicit_file_refs "$original_prompt")" ]]; then
        return 0
    fi

    local impl_hits
    impl_hits=$(printf '%s\n' "$original_prompt" \
        | grep -Eic '\b(implement|build|create|add|update|modify|edit|fix|refactor|wire|integrate|feature|component|command|route|hook|template|test|tests|typescript|javascript|code|app|ui)\b' 2>/dev/null || true)
    impl_hits=${impl_hits%%$'\n'*}
    [[ ${impl_hits:-0} -gt 0 ]]
}

check_tangle_worktree_changes() {
    local before_file="$1"
    local baseline_head="${2:-}"
    local before_state_file="${3:-}"
    local current_file
    current_file=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-worktree-after.XXXXXX") || return 1

    # The snapshot is parent-owned evidence. If a provider can rewrite it,
    # subtracting the rewritten names would turn an out-of-scope change into
    # apparent baseline state. The digest lives in the parent shell and is not
    # available to the provider subprocess.
    if [[ -n "${TANGLE_WORKTREE_BEFORE_PATHS_DIGEST:-}" && -f "$before_file" ]]; then
        local before_digest
        if command -v sha256sum >/dev/null 2>&1; then
            before_digest=$(sha256sum "$before_file" | awk '{print $1}')
        elif command -v shasum >/dev/null 2>&1; then
            before_digest=$(shasum -a 256 "$before_file" | awk '{print $1}')
        else
            rm -f "$current_file"
            return 1
        fi
        if [[ "$before_digest" != "$TANGLE_WORKTREE_BEFORE_PATHS_DIGEST" ]]; then
            rm -f "$current_file"
            return 1
        fi
    fi

    if [[ -n "$baseline_head" ]]; then
        local repo_root baseline_paths committed_paths working_paths baseline_new_paths new_paths
        repo_root=$(git -C "${PROJECT_ROOT:-$PWD}" rev-parse --show-toplevel 2>/dev/null) || {
            rm -f "$current_file"
            return 1
        }
        git -C "$repo_root" cat-file -e "${baseline_head}^{commit}" 2>/dev/null || {
            rm -f "$current_file"
            return 1
        }
        local current_head
        current_head=$(git -C "$repo_root" rev-parse --verify "HEAD^{commit}" 2>/dev/null) || {
            rm -f "$current_file"
            return 1
        }
        # Compare the immutable start commit with the final HEAD explicitly.
        # `git diff <start>` alone is easy to misread and has regressed in the
        # past when a worker committed and left a clean worktree.
        committed_paths=$(git -C "$repo_root" diff --name-only "$baseline_head" "$current_head" -- 2>/dev/null) || {
            rm -f "$current_file"
            return 1
        }
        working_paths=$(git -C "$repo_root" diff --name-only "$current_head" -- 2>/dev/null) || {
            rm -f "$current_file"
            return 1
        }
        baseline_paths=$(printf '%s\n%s\n' "$committed_paths" "$working_paths" | sed '/^$/d' | sort -u)
        baseline_new_paths="$baseline_paths"
        if [[ -f "$before_file" ]]; then
            baseline_new_paths=$(LC_ALL=C comm -23 <(printf '%s\n' "$baseline_paths" | LC_ALL=C sort -u) <(LC_ALL=C sort -u "$before_file"))
        fi
        # An empty clean snapshot can return grep's no-match status under
        # pipefail; the Git repository and immutable baseline were already
        # verified above, so normalize that status to an empty path set.
        snapshot_tangle_worktree_paths > "$current_file" 2>/dev/null || true
        new_paths=""
        if [[ -f "$before_file" ]]; then
            new_paths=$(LC_ALL=C comm -13 <(LC_ALL=C sort -u "$before_file") <(LC_ALL=C sort -u "$current_file"))
        else
            new_paths=$(<"$current_file")
        fi
        local state_delta=""
        if [[ -n "$before_state_file" && -f "$before_state_file" ]]; then
            local current_state
            current_state=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-state-final.XXXXXX") || {
                rm -f "$current_file"
                return 1
            }
            snapshot_tangle_worktree_state > "$current_state" 2>/dev/null || true
            state_delta=$(tangle_state_manifest_paths_changed "$before_state_file" "$current_state") || {
                rm -f "$current_file" "$current_state"
                return 1
            }
            rm -f "$current_state"
        fi
        {
            printf '%s\n' "$baseline_new_paths"
            printf '%s\n' "$new_paths"
            printf '%s\n' "$state_delta"
        } | sed '/^$/d' | awk '!/^\.claude-octopus(\/|$)/ && !/^\.octo(\/|$)/' | sort -u
        rm -f "$current_file"
        return 0
    fi

    snapshot_tangle_worktree_paths > "$current_file" 2>/dev/null || true
    if [[ -f "$before_file" ]]; then
        LC_ALL=C comm -13 <(LC_ALL=C sort -u "$before_file") <(LC_ALL=C sort -u "$current_file")
    fi
    if [[ -n "$before_state_file" && -f "$before_state_file" ]]; then
        local current_state state_delta
        current_state=$(mktemp "${TMPDIR:-/tmp}/octo-tangle-state-final.XXXXXX") || {
            rm -f "$current_file"
            return 1
        }
        snapshot_tangle_worktree_state > "$current_state" 2>/dev/null || true
        state_delta=$(tangle_state_manifest_paths_changed "$before_state_file" "$current_state") || {
            rm -f "$current_file" "$current_state"
            return 1
        }
        printf '%s\n' "$state_delta"
        rm -f "$current_state"
    fi
    rm -f "$current_file"
}

tangle_check_supabase_migration_history() {
    local changed_paths="$1"
    local repo_root cli output migration_rows mismatches

    if ! grep -qE '^supabase/migrations/[^/]+\.sql$' <<< "$changed_paths"; then
        printf '%s\n' "No changed Supabase migrations."
        return 0
    fi

    repo_root=$(git -C "${PROJECT_ROOT:-$PWD}" rev-parse --show-toplevel 2>/dev/null \
        || git -C "$PWD" rev-parse --show-toplevel 2>/dev/null) || {
        printf '%s\n' "Unable to resolve the repository for Supabase migration validation."
        return 3
    }
    if command -v supabase >/dev/null 2>&1; then
        cli=$(command -v supabase)
    elif [[ -x "$repo_root/node_modules/.bin/supabase" ]]; then
        cli="$repo_root/node_modules/.bin/supabase"
    else
        printf '%s\n' "Supabase CLI is unavailable; local migration history was not verified."
        return 2
    fi

    if declare -F run_with_timeout >/dev/null 2>&1; then
        output=$(cd "$repo_root" && run_with_timeout 20 "$cli" migration list --local </dev/null 2>&1) || {
            printf '%s\n' "Supabase local migration history query failed or timed out."
            return 3
        }
    else
        output=$(cd "$repo_root" && "$cli" migration list --local </dev/null 2>&1) || {
            printf '%s\n' "Supabase local migration history query failed."
            return 3
        }
    fi

    migration_rows=$(printf '%s\n' "$output" | sed 's/│/|/g' | awk -F '|' '
        NF >= 2 {
            disk = $1
            database = $2
            gsub(/[[:space:]]/, "", disk)
            gsub(/[[:space:]]/, "", database)
            if (disk ~ /^[0-9]+$/ || database ~ /^[0-9]+$/) {
                if (disk == "") disk = "missing"
                if (database == "") database = "missing"
                print disk "|" database
            }
        }
    ')
    if [[ -z "$migration_rows" ]]; then
        printf '%s\n' "Supabase local migration history returned no comparable versions."
        return 3
    fi
    mismatches=$(printf '%s\n' "$migration_rows" | awk -F '|' \
        '$1 != $2 { print "disk=" $1 ", database=" $2 }')
    if [[ -n "$mismatches" ]]; then
        printf '%s\n' "Supabase local migration history does not match files on disk:" "$mismatches"
        return 1
    fi

    printf '%s\n' "Supabase local migration history matches files on disk."
    return 0
}

tangle_result_latest_status() {
    local result="$1"
    local status_line=""
    status_line=$(octo_result_launcher_status "$result" 2>/dev/null || true)
    case "$status_line" in
        "## Status: SUCCESS"*) echo "success" ;;
        "## Status: FAILED"*|"## Status: TIMEOUT"*|"## Status: STALLED"*|"## Status: ERROR"*) echo "failed" ;;
        *) echo "unknown" ;;
    esac
}

tangle_result_terminal_outcome() {
    local result="$1"
    local status_line=""
    status_line=$(octo_result_launcher_status "$result" 2>/dev/null || true)
    case "$status_line" in
        "## Status: SUCCESS"*)
            if tangle_result_has_blocker_output "$result"; then
                echo "blocked"
            else
                echo "success"
            fi
            ;;
        *"Execution contract persistence failed"*) echo "persistence_failed" ;;
        *STALLED*) echo "stalled" ;;
        *TIMEOUT*) echo "timeout" ;;
        *FAILED*) echo "failed" ;;
        *ERROR*) echo "error" ;;
        *) echo "unknown" ;;
    esac
}

tangle_result_paths_outcome_summary() {
    local result_lines="${1:-}"
    local expected_task_ids="${2:-}"
    local success=0 stalled=0 timeout=0 persistence_failed=0 blocked=0 failed=0 error=0 unknown=0
    local entry result outcome task_id observed_task_ids=""
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        result="${entry#result:}"
        if [[ ! -f "$result" ]]; then
            [[ -n "$expected_task_ids" ]] || ((unknown++)) || true
            continue
        fi
        task_id=$(tangle_result_logical_task_id "$result")
        [[ -z "$task_id" ]] || observed_task_ids+="$task_id"$'\n'
        outcome=$(tangle_result_terminal_outcome "$result")
        case "$outcome" in
            success) ((success++)) || true ;;
            stalled) ((stalled++)) || true ;;
            timeout) ((timeout++)) || true ;;
            persistence_failed) ((persistence_failed++)) || true ;;
            blocked) ((blocked++)) || true ;;
            failed) ((failed++)) || true ;;
            error) ((error++)) || true ;;
            *) ((unknown++)) || true ;;
        esac
    done <<< "$result_lines"

    # The effective result set contains only artifacts that were written. Keep
    # the dispatched task identities as the accounting baseline so a missing
    # artifact remains visible in the terminal summary as an unknown outcome.
    while IFS= read -r task_id; do
        [[ -n "$task_id" ]] || continue
        if ! grep -Fqx "$task_id" <<< "$observed_task_ids"; then
            ((unknown++)) || true
        fi
    done <<< "$expected_task_ids"

    local parts=()
    [[ "$success" -gt 0 ]] && parts+=("$success succeeded")
    [[ "$stalled" -gt 0 ]] && parts+=("$stalled stalled")
    [[ "$timeout" -gt 0 ]] && parts+=("$timeout timed out")
    [[ "$persistence_failed" -gt 0 ]] && parts+=("$persistence_failed persistence failed")
    [[ "$blocked" -gt 0 ]] && parts+=("$blocked blocked")
    [[ "$failed" -gt 0 ]] && parts+=("$failed failed")
    [[ "$error" -gt 0 ]] && parts+=("$error errored")
    [[ "$unknown" -gt 0 ]] && parts+=("$unknown unknown")

    if [[ "${#parts[@]}" -eq 0 ]]; then
        printf '%s\n' "none"
        return 0
    fi
    local summary="${parts[0]}"
    local part
    for part in "${parts[@]:1}"; do
        summary+=", $part"
    done
    printf '%s\n' "$summary"
}

tangle_quality_retry_limit_value() {
    if declare -f quality_retry_limit >/dev/null 2>&1; then
        quality_retry_limit
        return $?
    fi
    local retry_limit="${MAX_QUALITY_RETRIES:-${CLAUDE_OCTOPUS_MAX_RETRIES:-3}}"
    [[ "$retry_limit" =~ ^[0-9]+$ ]] || retry_limit=3
    printf '%s\n' "$retry_limit"
}

tangle_quality_retry_limit_reached() {
    local retry_count="${1:-0}"
    if declare -f quality_retry_limit_reached >/dev/null 2>&1; then
        quality_retry_limit_reached "$retry_count"
        return $?
    fi
    local retry_limit
    retry_limit=$(tangle_quality_retry_limit_value)
    [[ "$retry_count" -ge "$retry_limit" ]]
}

tangle_result_logical_task_id() {
    local result_file="$1"
    local task_id base suffix
    task_id=$(awk '/^# Task ID: / { sub(/^# Task ID: /, ""); print; exit }' "$result_file" 2>/dev/null || true)
    if [[ -z "$task_id" ]]; then
        base=$(basename "$result_file" .md)
        if [[ "$base" == *-tangle-* ]]; then
            suffix="${base#*-tangle-}"
            task_id="tangle-${suffix}"
        fi
    fi
    printf '%s\n' "$task_id" | sed -E 's/-retry[0-9]+-([0-9]+)$/-\1/'
}

tangle_result_retry_rank() {
    local result_file="$1"
    local task_id rank
    task_id=$(awk '/^# Task ID: / { sub(/^# Task ID: /, ""); print; exit }' "$result_file" 2>/dev/null || true)
    if [[ -z "$task_id" ]]; then
        task_id=$(basename "$result_file" .md)
    fi
    rank=$(printf '%s\n' "$task_id" | sed -nE 's/.*-retry([0-9]+)-[0-9]+$/\1/p')
    printf '%s\n' "${rank:-0}"
}

tangle_effective_result_files() {
    local task_group="$1"
    local result task_id retry_rank records=""

    for result in "$RESULTS_DIR"/*-tangle-${task_group}*.md; do
        [[ -f "$result" ]] || continue
        [[ "$(basename "$result")" == *validation* ]] && continue
        task_id=$(tangle_result_logical_task_id "$result")
        retry_rank=$(tangle_result_retry_rank "$result")
        records+="${task_id}"$'\t'"${retry_rank}"$'\t'"${result}"$'\n'
    done

    [[ -n "$records" ]] || return 0
    printf '%s' "$records" | awk -F '\t' '
        {
            key[NR]=$1
            rank[NR]=$2 + 0
            path[NR]=$3
            if (!($1 in max_rank) || ($2 + 0) > max_rank[$1]) max_rank[$1]=$2 + 0
        }
        END {
            for (i=1; i<=NR; i++) {
                if (rank[i] == max_rank[key[i]]) print path[i]
            }
        }
    '
}

validate_tangle_results() {
    local task_group="$1"
    local original_prompt="$2"
    local worktree_before_file="${3:-}"
    local baseline_head="${4:-}"
    local worktree_before_state_file="${5:-}"
    local expected_task_ids="${6:-}"
    local validation_file="${RESULTS_DIR}/tangle-validation-${task_group}.md"
    local quality_retry_count=0
    local correction_file="${OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE:-}"
    local correction_round="${OCTOPUS_TANGLE_VALIDATION_CORRECTION_ROUND:-}"
    local correction_status="${OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS:-}"
    local correction_changed="${OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED:-}"
    local correction_overlay_applied=false
    local tangle_threshold
    tangle_threshold=$(get_gate_threshold "tangle")

    while true; do
        # Collect all results
        local results=""
        local result_outputs=""
        local challenge_outputs=""
        local success_result_files=""
        local retry_candidate_result_files=""
        local success_count=0
        local fail_count=0
        local hard_gate_retry_feedback=""
        FAILED_SUBTASKS=""  # Reset for this validation pass (string-based)
        TANGLE_HARD_GATE_RETRY_FEEDBACK=""

        local effective_result_files
        effective_result_files=$(tangle_effective_result_files "$task_group")

        local result
        while IFS= read -r result; do
            [[ -n "$result" && -f "$result" ]] || continue

            # v8.20.0: Run file path validation (non-blocking warnings)
            if [[ "${OCTOPUS_FILE_VALIDATION:-true}" == "true" ]] && type run_file_validation &>/dev/null 2>&1; then
                local agent_from_file
                agent_from_file=$(basename "$result" .md | sed 's/tangle-[0-9]*-//')
                run_file_validation "$agent_from_file" "$(cat "$result" 2>/dev/null)" 2>/dev/null || true
            fi

            # #560 + main reconciliation: use the LATEST ## Status: line (so a
            # task that completes late and appends a newer status is judged on its
            # final state, not any earlier SUCCESS), AND keep main's blocker-output
            # guard (a result that emitted a blocker is not a real success).
            local result_status
            result_status=$(tangle_result_latest_status "$result")
            if [[ "$result_status" == "success" ]] && ! tangle_result_has_blocker_output "$result"; then
                ((success_count++)) || true
                success_result_files="${success_result_files}result:${result}"$'\n'
                local result_role
                result_role=$(awk '/^# Role: / { sub(/^# Role: /, ""); print; exit }' "$result" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
                case "$result_role" in
                    researcher|research|analyst|reviewer|code-reviewer|security-auditor|qa-reviewer|qa-engineer|synthesizer) ;;
                    *) retry_candidate_result_files="${retry_candidate_result_files}result:${result}"$'\n' ;;
                esac
            else
                ((fail_count++)) || true
                # Store the failed result file for retry (if loop-until-approved enabled).
                # The retry path reconstructs the original prompt plus failure feedback from
                # the result artifact. This preserves multiline task context and avoids
                # treating output-quality failures as provider-unavailability failures.
                if [[ "$LOOP_UNTIL_APPROVED" == "true" ]]; then
                    FAILED_SUBTASKS="${FAILED_SUBTASKS}result:${result}"$'\n'
                fi
            fi
            results+="$(<"$result")\n\n---\n\n"
            local result_body
            result_body=$(extract_tangle_result_body "$result")
            result_outputs+="$result_body"$'\n'
            challenge_outputs+="$result_body"$'\n'
        done <<< "$effective_result_files"

        local terminal_outcome_summary
        terminal_outcome_summary=$(tangle_result_paths_outcome_summary "$effective_result_files" "$expected_task_ids")

        local worktree_changes=""
        local requires_worktree_changes=false
        local migration_history_status="NOT REQUIRED"
        local migration_history_details="No changed Supabase migrations."
        local migration_history_failed=false
        if [[ -n "$worktree_before_file" && -f "$worktree_before_file" ]]; then
            if ! worktree_changes=$(check_tangle_worktree_changes "$worktree_before_file" "$baseline_head" "$worktree_before_state_file"); then
                worktree_changes=""
                hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'Hard gate failure: immutable Tangle start HEAD could not be verified against the final worktree.\n\n'
                log ERROR "Unable to verify Tangle worktree changes against immutable start HEAD"
            fi
            if tangle_prompt_requires_worktree_changes "$original_prompt"; then
                requires_worktree_changes=true
            fi
        fi

        if grep -qE '^supabase/migrations/[^/]+\.sql$' <<< "$worktree_changes"; then
            local migration_history_rc=0
            migration_history_details=$(tangle_check_supabase_migration_history "$worktree_changes") || migration_history_rc=$?
            case "$migration_history_rc" in
                0)
                    migration_history_status="PASSED"
                    ;;
                1)
                    migration_history_status="FAILED"
                    migration_history_failed=true
                    hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'Hard gate failure: Supabase migration history differs from the files on disk. Reset disposable local state from the current tree before verification; do not repair history to hide a renamed migration.\n'
                    hard_gate_retry_feedback="${hard_gate_retry_feedback}${migration_history_details}"$'\n\n'
                    ;;
                2|3)
                    if [[ "${OCTOPUS_TANGLE_ALLOW_UNVERIFIED_MIGRATIONS:-false}" == "true" ]]; then
                        migration_history_status="SKIPPED BY EXPLICIT OVERRIDE"
                    else
                        migration_history_status="FAILED"
                        migration_history_failed=true
                        hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'Hard gate failure: changed Supabase migrations could not be checked against local applied history. Start the disposable local stack and make the CLI available, or explicitly set OCTOPUS_TANGLE_ALLOW_UNVERIFIED_MIGRATIONS=true to accept this risk.\n'
                        hard_gate_retry_feedback="${hard_gate_retry_feedback}${migration_history_details}"$'\n\n'
                    fi
                    ;;
            esac
        fi

        local correction_result_body=""
        if [[ -n "$correction_file" && -f "$correction_file" ]]; then
            correction_result_body=$(extract_tangle_result_body "$correction_file")
            results+="
---

## Correction Overlay${correction_round:+ Round $correction_round}
$(<"$correction_file")
"
            result_outputs+="$correction_result_body"$'
'
            challenge_outputs="$correction_result_body"$'\n'"$challenge_outputs"
            result_outputs+="$worktree_changes"$'
'
        fi

        local missing_explicit_files
        if ! missing_explicit_files=$(check_explicit_file_coverage "$original_prompt" "$result_outputs"); then
            log ERROR "Unable to verify declared output coverage; refusing the quality gate"
            cat > "$validation_file" << EOF
# TANGLE Phase Validation Report
<!-- octopus-workflow-invocation: ${OCTOPUS_WORKFLOW_INVOCATION_ID:-} -->
## Task: $original_prompt
### Quality Gate: FAILED
### Explicit File Coverage
Unable to verify declared output coverage; refusing the quality gate.
EOF
            return 1
        fi

        # Quality gate check (using configurable per-phase threshold - v8.19.0)
        local total=$((success_count + fail_count))
        local success_rate=0
        [[ $total -gt 0 ]] && success_rate=$((success_count * 100 / total))
        local static_success_count="$success_count"
        local static_fail_count="$fail_count"
        local static_total="$total"
        local static_success_rate="$success_rate"

        local effective_success_count="$success_count"
        local effective_fail_count="$fail_count"
        local effective_total="$total"
        local effective_success_rate="$success_rate"
        if [[ -n "$correction_file" && -f "$correction_file" ]] \
            && [[ "$(tangle_result_latest_status "$correction_file")" == "success" ]] \
            && ! tangle_result_has_blocker_output "$correction_file" \
            && [[ "${correction_changed:-0}" == "1" || -n "$worktree_changes" ]]; then
            correction_overlay_applied=true
            # A successful correction overlay proves the validated worktree was
            # repaired. Preserve the original subtask rate for diagnostics, but
            # use the effective post-correction rate for the quality decision.
            effective_fail_count=0
            effective_success_count=$(( static_total > 0 ? static_total : 1 ))
            effective_total=$((effective_success_count + effective_fail_count))
            effective_success_rate=100
            log INFO "Post-correction validation overlay applied${correction_round:+ for round ${correction_round}}: static tangle result rate ${static_success_rate}% -> effective ${effective_success_rate}%"
        fi

        local quality_success_rate="$effective_success_rate"

        local gate_status="PASSED"
        local gate_color="${GREEN}"
        if [[ $quality_success_rate -lt $tangle_threshold ]]; then
            gate_status="FAILED"
            gate_color="${RED}"
        elif [[ $quality_success_rate -lt 90 ]]; then
            gate_status="WARNING"
            gate_color="${YELLOW}"
        fi

        if [[ "$migration_history_failed" == "true" ]]; then
            gate_status="FAILED"
            gate_color="${RED}"
        fi

        if [[ -n "$missing_explicit_files" ]]; then
            gate_status="FAILED"
            gate_color="${RED}"
            hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'Hard gate failure: missing explicit file coverage.\nMissing explicit files from the approved task/plan:\n'
            hard_gate_retry_feedback="${hard_gate_retry_feedback}$(printf '%s\n' "$missing_explicit_files" | sed '/^$/d; s/^/- /')"
            hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'\n\n'
            log WARN "Tangle missing explicit file coverage: $(echo "$missing_explicit_files" | tr '\n' ' ')" 2>/dev/null || true
        fi

        if [[ "$requires_worktree_changes" == "true" && -z "$worktree_changes" ]]; then
            gate_status="FAILED"
            gate_color="${RED}"
            hard_gate_retry_feedback="${hard_gate_retry_feedback}"$'Hard gate failure: missing worktree changes.\nThis prompt was classified as implementation work, but no new modified, staged, or untracked paths were produced.\n\n'
            log WARN "Tangle produced no new worktree changes for an implementation task" 2>/dev/null || true
        fi

        # v8.20.1: Record quality gate metric
        record_task_metric "quality_gate" "$quality_success_rate" 2>/dev/null || true

        # v8.19.0: Log threshold applied
        write_structured_decision \
            "quality-gate" \
            "validate_tangle_results" \
            "Quality gate ${gate_status}: ${quality_success_rate}% success rate (threshold: ${tangle_threshold}%)" \
            "tangle-${task_group}" \
            "$(if [[ $quality_success_rate -ge 90 ]]; then echo "high"; elif [[ $quality_success_rate -ge $tangle_threshold ]]; then echo "medium"; else echo "low"; fi)" \
            "Success: ${effective_success_count}/${effective_total}, failures: ${effective_fail_count}, threshold: ${tangle_threshold}%" \
            "" 2>/dev/null || true

        # ═══════════════════════════════════════════════════════════════════════
        # v8.31.0: Anti-sycophancy challenge — devil's advocate on high-pass results
        # Runs silently when results pass too easily (90%+), forcing a critical look
        # ═══════════════════════════════════════════════════════════════════════
        if [[ "$gate_status" == "PASSED" && $quality_success_rate -ge 90 && "${OCTOPUS_ANTISYCOPHANCY:-true}" != "false" ]]; then
            echo -e "  ${DIM}Running anti-sycophancy check...${NC}"
            # Randomized bypass token prevents prompt injection from LLM-generated results
            local clean_token="GENUINELY_CLEAN_${RANDOM}${RANDOM}"
            local challenge_result=""
            local challenge_evidence challenge_changes
            challenge_changes=$(tangle_challenge_change_evidence "$baseline_head" "$worktree_changes" | tangle_challenge_cap_bytes 12000) || true
            challenge_evidence=$(sanitize_external_content "Provider output excerpts, capped at 6000 bytes:
$(tangle_challenge_cap_bytes 6000 <<< "$challenge_outputs")

Change excerpts from the run's starting commit, examining at most 200 candidate
paths and emitting at most 20 paths,
4096 bytes per path and 12000 bytes total. Untracked regular files are shown
as additions. Binary contents,
directories, symlinks and credential paths are omitted. Missing excerpts are
not evidence that no changes occurred.
${challenge_changes:-No eligible change excerpt is available.}" "tangle-challenge")
            challenge_result=$(run_agent_sync "claude-sonnet" "
IMPORTANT: Do NOT read, explore, or modify any files. Do NOT run any shell commands. Output TEXT only.

You are a DEVIL'S ADVOCATE reviewer. This implementation passed quality gates with ${quality_success_rate}% success.

YOUR JOB: Find problems the initial review MISSED. Assume the reviewers were too lenient.
Identify at least 2 concrete issues or risks.

If you genuinely cannot find real issues, respond with exactly: ${clean_token}
and explain why each concern is actually handled correctly.

Do NOT say 'looks good' without specific evidence.
Do NOT invent problems that don't exist — but be genuinely critical.

Original task: ${original_prompt}

Results to challenge:
${challenge_evidence}
" 60 "code-reviewer" "quality-gate") || true

            if [[ -n "$challenge_result" ]] && ! echo "$challenge_result" | grep -Fc "$clean_token" >/dev/null 2>&1; then
                gate_status="CHALLENGED"
                gate_color="${YELLOW}"
                echo -e "  ${YELLOW}⚠ Anti-sycophancy challenge raised concerns — review recommended${NC}"
                log WARN "Anti-sycophancy challenge raised concerns on ${quality_success_rate}% pass rate"
                results+="
---
## Anti-Sycophancy Challenge (v8.31.0)
$challenge_result
"
            else
                echo -e "  ${GREEN}✓ Anti-sycophancy check passed — results confirmed${NC}"
            fi
        fi

        # ═══════════════════════════════════════════════════════════════════════
        # CONDITIONAL BRANCHING - Quality gate decision tree
        # ═══════════════════════════════════════════════════════════════════════
        local quality_branch
        quality_branch=$(evaluate_quality_branch "$quality_success_rate" "$quality_retry_count")

        if [[ -n "$hard_gate_retry_feedback" ]]; then
            TANGLE_HARD_GATE_RETRY_FEEDBACK="${hard_gate_retry_feedback}"$'Apply a delta-only correction. Preserve correct existing work, do not restart the whole plan, and explicitly cover the missing hard-gate requirements in the final output.\n'
            if [[ -z "$FAILED_SUBTASKS" ]]; then
                FAILED_SUBTASKS="${retry_candidate_result_files:-$success_result_files}"
            fi
            if ! tangle_quality_retry_limit_reached "$quality_retry_count"; then
                quality_branch="retry"
            elif [[ "${AUTONOMY_MODE:-semi-autonomous}" == "supervised" ]]; then
                quality_branch="escalate"
            else
                quality_branch="abort"
            fi
        fi

        # Write validation report before branching so abort/escalate/retry paths
        # still leave an actionable artifact for embrace and post-run diagnosis.
        local task_prompt_bytes
        task_prompt_bytes=$(LC_ALL=C printf '%s' "$original_prompt" | wc -c | tr -d '[:space:]')
        cat > "$validation_file" << EOF
# TANGLE Phase Validation Report
<!-- octopus-workflow-invocation: ${OCTOPUS_WORKFLOW_INVOCATION_ID:-} -->
<!-- octopus-task-bytes: ${task_prompt_bytes} -->
## Task: $original_prompt
## Generated: $(date)

### Quality Gate: ${gate_status}
- Success Rate: ${quality_success_rate}% (threshold: ${tangle_threshold}%)
- Successful: ${success_count}/${total} result files
- Failed: ${fail_count}/${total} result files
- Terminal Outcomes: ${terminal_outcome_summary}
- Decision Branch: ${quality_branch}
- Retry Attempts: ${quality_retry_count}/$(tangle_quality_retry_limit_value)
$(if [[ "$correction_overlay_applied" == "true" ]]; then
    echo "- Static Subtask Rate Before Correction Overlay: ${static_success_rate}% (${static_success_count}/${static_total} successful, ${static_fail_count}/${static_total} failed)"
    echo "- Effective Rate After Correction Overlay: ${effective_success_rate}% (${effective_success_count}/${effective_total} successful, ${effective_fail_count}/${effective_total} failed)"
    echo "- Correction Overlay: ${correction_file}"
    echo "- Correction Status: ${correction_status:-unknown}; changed=${correction_changed:-unknown}"
fi)

### Explicit File Coverage
$(if [[ -n "$missing_explicit_files" ]]; then
    echo "#### Missing Explicit File Coverage"
    echo "$missing_explicit_files" | sed '/^$/d; s/^/- /'
else
    echo "All explicit file references from the task were covered by tangle outputs."
fi)

### Worktree Change Evidence
$(if [[ "$requires_worktree_changes" == "true" ]]; then
    if [[ -n "$worktree_changes" ]]; then
        echo "Tangle produced worktree changes:"
        echo "$worktree_changes" | sed '/^$/d; s/^/- /'
    else
        echo "#### Missing Worktree Changes"
        echo "This prompt was classified as implementation work, but tangle produced no new modified, staged, or untracked paths. Agents likely returned analysis/plans instead of applying edits."
    fi
else
    echo "Not required for this prompt."
fi)

### Migration History: ${migration_history_status}
${migration_history_details}

### Subtask Results
$results
EOF

        case "$quality_branch" in
            proceed|proceed_warn)
                # Quality gate passed - continue to delivery
                ;;
            retry)
                # Retry failed tasks
                if ! tangle_quality_retry_limit_reached "$quality_retry_count"; then
                    ((quality_retry_count++)) || true
                    local retry_limit_display
                    retry_limit_display=$(tangle_quality_retry_limit_value)
                    echo ""
                    echo -e "${YELLOW}${_BOX_TOP}${NC}"
                    echo -e "${YELLOW}║  🐙 Branching: Retry Path (attempt $quality_retry_count/$retry_limit_display)                    ║${NC}"
                    echo -e "${YELLOW}${_BOX_BOT}${NC}"
                    local retry_outcome_summary
                    retry_outcome_summary=$(tangle_result_paths_outcome_summary "$FAILED_SUBTASKS")
                    if [[ -n "$hard_gate_retry_feedback" ]]; then
                        log INFO "Retry reason: hard-gate correction; candidate terminal outcomes: ${retry_outcome_summary}"
                        log WARN "Hard-gate correction required: $(printf '%s' "$hard_gate_retry_feedback" | tr '\n' ' ') Retrying..."
                    else
                        log INFO "Retrying failed subtasks: ${retry_outcome_summary}"
                        log WARN "Quality gate at ${quality_success_rate}%, below ${tangle_threshold}%. Terminal outcomes: ${terminal_outcome_summary}. Retrying..."
                    fi
                    # v8.18.0: Lock providers that failed quality gate
                    while IFS= read -r failed_task; do
                        [[ -z "$failed_task" ]] && continue
                        local failed_agent=""
                        if [[ "$failed_task" == result:* ]]; then
                            local failed_result="${failed_task#result:}"
                            failed_agent=$(awk '/^# Agent: / { sub(/^# Agent: /, ""); print; exit }' "$failed_result" 2>/dev/null || true)
                            failed_agent="${failed_agent%% *}"
                            if [[ -z "$failed_agent" ]]; then
                                local failed_base
                                failed_base=$(basename "$failed_result" .md)
                                if [[ "$failed_base" == *-tangle-* ]]; then
                                    failed_agent="${failed_base%%-tangle-*}"
                                fi
                            fi
                            # Result-file retries are output-quality retries, not provider
                            # availability failures. Keep the same provider by default.
                            [[ "${OCTOPUS_TANGLE_RETRY_SWITCH_PROVIDER:-false}" == "true" && -n "$failed_agent" ]] && lock_provider "$failed_agent"
                        else
                            failed_agent="${failed_task%%:*}"
                            [[ -n "$failed_agent" ]] && lock_provider "$failed_agent"
                        fi
                    done <<< "$FAILED_SUBTASKS"
                    if ! retry_failed_subtasks "$task_group" "$quality_retry_count"; then
                        log ERROR "Tangle retry supervision failed; stopping validation before revalidation or delivery"
                        # Status 75 is nonrecoverable retry supervision failure,
                        # distinct from an ordinary quality-gate failure (1).
                        return 75
                    fi
                    sleep 3
                    continue  # Re-validate
                else
                    log ERROR "Max retries ($(quality_retry_limit)) exceeded. Proceeding with ${quality_success_rate}%"
                fi
                ;;
            escalate)
                # Human decision required
                echo ""
                echo -e "${YELLOW}${_BOX_TOP}${NC}"
                echo -e "${YELLOW}║  🐙 Branching: Escalate Path (human review)               ║${NC}"
                echo -e "${YELLOW}${_BOX_BOT}${NC}"
                echo -e "${YELLOW}Quality gate FAILED. Manual review required.${NC}"
                echo -e "${YELLOW}Results at: ${RESULTS_DIR}/tangle-validation-${task_group}.md${NC}"
                # Claude Code v2.1.9: CI mode auto-fails on escalation
                if [[ "$CI_MODE" == "true" ]]; then
                    log ERROR "CI mode: Quality gate FAILED - aborting (no human review available)"
                    echo "::error::Quality gate failed in tangle phase - manual review required"
                    return 1
                fi
                read -p "Continue anyway? (y/n) " -n 1 -r
                echo
                if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                    log ERROR "User declined to continue after quality gate failure"
                    return 1
                fi
                ;;
            abort)
                # Abort workflow
                echo ""
                echo -e "${RED}${_BOX_TOP}${NC}"
                echo -e "${RED}║  🐙 Branching: Abort Path (quality gate failed)           ║${NC}"
                echo -e "${RED}${_BOX_BOT}${NC}"
                log ERROR "Quality gate FAILED with ${quality_success_rate}%. Aborting workflow."
                return 1
                ;;
        esac

        echo ""
        echo -e "${gate_color}${_BOX_TOP}${NC}"
        echo -e "${gate_color}║  Quality Gate: ${gate_status} (${quality_success_rate}% effective success)${NC}"
        echo -e "${gate_color}${_BOX_BOT}${NC}"

        if [[ "$gate_status" == "FAILED" ]]; then
            log WARN "Quality gate failed. Review failures before proceeding to delivery."
            echo -e "${RED}Review results at: $validation_file${NC}"
        fi

        log INFO "Validation complete: $validation_file"
        echo ""

        # Exit loop - validation complete
        break
    done

    # Return non-zero if gate failed (but don't exit)
    [[ "$gate_status" != "FAILED" ]]
}

# ═══════════════════════════════════════════════════════════════════════════
# RED TEAM - Adversarial Security Review
# Octopus squeezes prey to test for weaknesses
# ═══════════════════════════════════════════════════════════════════════════

squeeze_test() {
    local prompt="$1"
    local task_group
    task_group=$(date +%s)

    echo ""
    echo -e "${RED}${_BOX_TOP}${NC}"
    echo -e "${RED}║  🦑 SQUEEZE - Adversarial Security Review                 ║${NC}"
    echo -e "${RED}║  Blue Team defends, Red Team attacks                      ║${NC}"
    echo -e "${RED}${_BOX_BOT}${NC}"
    echo ""

    log INFO "Starting red team security review"

    if [[ "$DRY_RUN" == "true" ]]; then
        log INFO "[DRY-RUN] Would squeeze test: $prompt"
        log INFO "[DRY-RUN] Phase 1: Blue Team implements secure solution (Codex)"
        log INFO "[DRY-RUN] Phase 2: Red Team finds vulnerabilities (Antigravity)"
        log INFO "[DRY-RUN] Phase 3: Remediation of found issues (Codex)"
        log INFO "[DRY-RUN] Phase 4: Validation of fixes (Codex-Review)"
        return 0
    fi

    # Require every primary provider and the shared fallback before dispatch.
    local OCTOPUS_PREFLIGHT_PROVIDERS=codex,agy,claude
    preflight_check false "" non-roster-dispatch || return 1

    mkdir -p "$RESULTS_DIR" "$LOGS_DIR"

    # Constraint to prevent agentic file exploration
    local no_explore_constraint="IMPORTANT: Do NOT read, explore, or modify any files. Do NOT run any shell commands. Just output your response as TEXT directly. This is a security review exercise, not a coding session."

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 1: Blue Team Implementation
    # ═══════════════════════════════════════════════════════════════════════
    echo ""
    echo -e "${BLUE}[Phase 1/4] Blue Team: Implementing secure solution...${NC}"
    echo ""

    local blue_impl
    blue_impl=$(run_agent_sync "codex" "
$no_explore_constraint

You are BLUE TEAM (defender). Implement this with security as top priority:
$prompt

Focus on these security measures:
- Input validation and sanitization
- Authentication and authorization checks
- SQL injection prevention (parameterized queries)
- XSS prevention (output encoding)
- CSRF protection where applicable
- Secure defaults (fail closed, not open)
- Least privilege principle
- Proper error handling (no sensitive info leakage)

Output production-ready secure code with security comments." 180 "backend-architect" "squeeze") || {
        log WARN "Codex failed for blue team implementation, falling back to Claude"
        echo -e " ${YELLOW}⚠${NC}  Codex unavailable — falling back to Claude"
        blue_impl=$(run_agent_sync "claude-sonnet" "
$no_explore_constraint

You are BLUE TEAM (defender). Implement this with security as top priority:
$prompt

Focus on: input validation, auth checks, SQL injection prevention, XSS prevention, CSRF protection, secure defaults, least privilege, proper error handling.

Output production-ready secure code with security comments." 180 "backend-architect" "squeeze") || { log ERROR "Squeeze fallback failed"; return 1; }
    }

    if [[ ! "${blue_impl}" =~ [^[:space:]] ]]; then
        log ERROR "Squeeze stopped: Blue Team implementation returned no output"
        return 1
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 2: Red Team Attack
    # ═══════════════════════════════════════════════════════════════════════
    echo ""
    echo -e "${RED}[Phase 2/4] Red Team: Finding vulnerabilities...${NC}"
    echo ""

    local red_attack
    red_attack=$(run_agent_sync "agy" "
$no_explore_constraint

You are RED TEAM (attacker/penetration tester). Find security vulnerabilities in this code:

$blue_impl

For EACH vulnerability found, document:
VULN: [Vulnerability type - e.g., SQL Injection, XSS, CSRF, etc.]
CWE: [CWE ID if applicable - e.g., CWE-89]
LOCATION: [Specific line/function affected]
ATTACK: [How to exploit this vulnerability]
PROOF: [Example malicious input or attack payload]
SEVERITY: [Critical|High|Medium|Low]

Find at least 5 issues. If the code is genuinely secure, explain specifically why each common vulnerability is mitigated.

Be thorough - check for:
- Injection flaws (SQL, NoSQL, OS command, LDAP)
- Broken authentication/session management
- Sensitive data exposure
- XML/XXE attacks
- Broken access control
- Security misconfiguration
- XSS (stored, reflected, DOM)
- Insecure deserialization
- Using components with known vulnerabilities
- Insufficient logging/monitoring" 180 "security-auditor" "squeeze") || {
        log WARN "Antigravity failed for red team attack, falling back to Claude"
        echo -e " ${YELLOW}⚠${NC}  Antigravity unavailable — falling back to Claude"
        red_attack=$(run_agent_sync "claude-sonnet" "
$no_explore_constraint

You are RED TEAM (attacker/penetration tester). Find security vulnerabilities in this code:

$blue_impl

For EACH vulnerability, document: VULN, CWE, LOCATION, ATTACK vector, PROOF (payload), SEVERITY.
Find at least 5 issues. Check for injection, auth, XSS, CSRF, access control, misconfig." 180 "security-auditor" "squeeze") || { log ERROR "Squeeze fallback failed"; return 1; }
    }

    if [[ ! "${red_attack}" =~ [^[:space:]] ]]; then
        log ERROR "Squeeze stopped: Red Team review returned no output"
        return 1
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 3: Remediation
    # ═══════════════════════════════════════════════════════════════════════
    echo ""
    echo -e "${YELLOW}[Phase 3/4] Remediation: Fixing vulnerabilities...${NC}"
    echo ""

    local remediation
    remediation=$(run_agent_sync "codex" "
$no_explore_constraint

Fix ALL vulnerabilities found by Red Team.

ORIGINAL CODE:
$blue_impl

VULNERABILITIES FOUND BY RED TEAM:
$red_attack

For EACH vulnerability:
1. Apply the fix
2. Add a comment explaining the fix: // FIXED: [vulnerability] - [what was changed]

Output the COMPLETE fixed code with all security improvements applied." 180 "implementer" "squeeze") || {
        log WARN "Codex failed for remediation, falling back to Claude"
        echo -e " ${YELLOW}⚠${NC}  Codex unavailable for remediation — falling back to Claude"
        remediation=$(run_agent_sync "claude-sonnet" "
$no_explore_constraint

Fix ALL vulnerabilities found by Red Team.

ORIGINAL CODE:
$blue_impl

VULNERABILITIES FOUND:
$red_attack

For EACH vulnerability: apply the fix and add a comment. Output the COMPLETE fixed code." 180 "implementer" "squeeze") || { log ERROR "Squeeze fallback failed"; return 1; }
    }

    if [[ ! "${remediation}" =~ [^[:space:]] ]]; then
        log ERROR "Squeeze stopped: remediation returned no output"
        return 1
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 4: Validation
    # ═══════════════════════════════════════════════════════════════════════
    echo ""
    echo -e "${GREEN}[Phase 4/4] Validation: Verifying all fixes...${NC}"
    echo ""

    local validation
    validation=$(run_agent_sync "codex-review" "
$no_explore_constraint

Verify all vulnerabilities have been properly fixed.

ORIGINAL VULNERABILITIES FOUND:
$red_attack

REMEDIATED CODE:
$remediation

For each original vulnerability, verify:
- [ ] FIXED - vulnerability is properly mitigated
- [ ] STILL PRESENT - vulnerability still exists (explain why)

Create a checklist showing the status of each fix.

FINAL VERDICT:
- SECURE: All vulnerabilities fixed
- NEEDS MORE WORK: Some vulnerabilities remain (list them)

If any issues remain, provide specific guidance on how to fix them." 120 "code-reviewer" "squeeze") || {
        log WARN "Codex-review failed for validation, falling back to Claude"
        echo -e " ${YELLOW}⚠${NC}  Codex-review unavailable — falling back to Claude"
        validation=$(run_agent_sync "claude-sonnet" "
$no_explore_constraint

Verify all vulnerabilities have been properly fixed. VULNERABILITIES: $red_attack

REMEDIATED CODE: $remediation

Create a checklist: FIXED or STILL PRESENT for each. Give FINAL VERDICT: SECURE or NEEDS MORE WORK." 120 "code-reviewer" "squeeze") || { log ERROR "Squeeze fallback failed"; return 1; }
    }

    if [[ ! "${validation}" =~ [^[:space:]] ]]; then
        log ERROR "Squeeze stopped: validation returned no output"
        return 1
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # Save results
    # ═══════════════════════════════════════════════════════════════════════
    local result_file="$RESULTS_DIR/squeeze-${task_group}.md"
    cat > "$result_file" << EOF
# Red Team Security Review

**Generated:** $(date)

---

## Task
$prompt

---

## Phase 1: Blue Team Implementation
$blue_impl

---

## Phase 2: Red Team Findings
$red_attack

---

## Phase 3: Remediation
$remediation

---

## Phase 4: Validation
$validation
EOF

    echo ""
    echo -e "${GREEN}${_BOX_TOP}${NC}"
    echo -e "${GREEN}║  ✓ Red Team exercise complete                            ║${NC}"
    echo -e "${GREEN}${_BOX_BOT}${NC}"
    echo ""
    echo -e "  Result: ${CYAN}$result_file${NC}"
    echo ""

    # v8.18.0: Record security finding
    write_structured_decision \
        "security-finding" \
        "squeeze_test" \
        "Red team exercise completed: ${prompt:0:80}" \
        "" \
        "high" \
        "Blue Team defense + Red Team attack + Remediation + Validation" \
        "" 2>/dev/null || true

    # v8.18.0: Earn skill from security exercise
    earn_skill \
        "security-${prompt:0:30}" \
        "squeeze_test" \
        "Red team security review pattern" \
        "When implementing security-sensitive features" \
        "Blue→Red→Remediate→Validate for: ${prompt:0:60}" 2>/dev/null || true

    # Record usage
    record_agent_call "squeeze" "multi-model" "$prompt" "squeeze" "red-team" "0"
}
