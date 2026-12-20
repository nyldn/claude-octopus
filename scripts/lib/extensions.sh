#!/usr/bin/env bash
# scripts/lib/extensions.sh — Safe discovery, validation, and loading of
# third-party Octopus extensions (custom review perspectives & provider adapters).
#
# Bash 3.2 compatible. Source-guarded. Zero stderr noise on empty/missing dirs.
#
# Discovery locations (project-local overrides user-global by extension id):
#   1. ${OCTOPUS_EXTENSIONS_DIR:-${HOME}/.claude-octopus/extensions}
#   2. ${PROJECT_EXTENSIONS_DIR:-.claude-octopus/extensions}
#
# Public functions:
#   octo_extensions_validate_manifest <manifest_path>
#   octo_extensions_discover [--json]
#   octo_extensions_list_perspectives [--json]
#   octo_extensions_get_perspective [--json] <perspective_id>
#   octo_extensions_skipped_count

if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    [[ -n "${_OCTOPUS_EXTENSIONS_LOADED:-}" ]] && return 0
    _OCTOPUS_EXTENSIONS_LOADED=true
fi

OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES=16384
OCTOPUS_EXTENSIONS_SKIPPED_COUNT=0

# Return the last discovery pass's count of invalid skipped manifests.
octo_extensions_skipped_count() {
    printf '%s\n' "${OCTOPUS_EXTENSIONS_SKIPPED_COUNT:-0}"
}

# Resolve a file or directory to its canonical physical path (macOS + Linux).
# Avoids GNU-only realpath flags by walking symlinks with readlink and cd -P.
_octo_ext_canonical_path() {
    local target="${1:-}"
    local dir base link depth=0

    [[ -n "$target" ]] || return 1
    [[ -e "$target" ]] || return 1

    while [[ -L "$target" ]]; do
        depth=$((depth + 1))
        if [[ "$depth" -gt 40 ]]; then
            return 1
        fi
        dir="$(cd -P -- "$(dirname -- "$target")" 2>/dev/null && pwd -P)" || return 1
        link="$(readlink -- "$target" 2>/dev/null)" || return 1
        case "$link" in
            /*) target="$link" ;;
            *)  target="${dir}/${link}" ;;
        esac
    done

    if [[ -d "$target" ]]; then
        (cd -P -- "$target" 2>/dev/null && pwd -P)
        return $?
    fi

    [[ -e "$target" ]] || return 1
    dir="$(cd -P -- "$(dirname -- "$target")" 2>/dev/null && pwd -P)" || return 1
    base="$(basename -- "$target")"
    if [[ "$dir" == "/" ]]; then
        printf '/%s\n' "$base"
    else
        printf '%s/%s\n' "$dir" "$base"
    fi
}

# Verify canonical candidate path lies strictly inside canonical root directory.
_octo_ext_path_within_root() {
    local root="${1:-}"
    local candidate="${2:-}"

    [[ -n "$root" && -n "$candidate" ]] || return 1

    while [[ "$root" != "/" && "$root" == */ ]]; do
        root="${root%/}"
    done

    if [[ "$root" == "/" ]]; then
        [[ "$candidate" == /* && "$candidate" != "/" ]]
        return $?
    fi

    [[ "$candidate" == "${root}/"* ]]
}

# Lexical safety check for relative prompt_file paths.
_octo_ext_validate_prompt_relpath() {
    local rel="${1:-}"

    [[ -n "$rel" ]] || return 1

    case "$rel" in
        /*)           return 1 ;;
        *\\*)         return 1 ;;
        ..|../*|*/..|*/../*) return 1 ;;
    esac

    return 0
}

_octo_ext_user_dir() {
    if [[ -n "${OCTOPUS_EXTENSIONS_DIR:-}" ]]; then
        printf '%s\n' "$OCTOPUS_EXTENSIONS_DIR"
    elif [[ -n "${HOME:-}" ]]; then
        printf '%s\n' "${HOME}/.claude-octopus/extensions"
    fi
}

_octo_ext_project_dir() {
    printf '%s\n' "${PROJECT_EXTENSIONS_DIR:-.claude-octopus/extensions}"
}

# Validate a single octopus-extension.json manifest file.
# Returns 0 if valid; returns 1 with a clear reason on stderr if invalid.
octo_extensions_validate_manifest() {
    local manifest_path="${1:-}"
    local ext_root_raw real_ext_root real_manifest jq_result
    local pf candidate real_prompt

    if [[ -z "$manifest_path" ]]; then
        printf 'invalid manifest: manifest path is required\n' >&2
        return 1
    fi

    if [[ -L "$manifest_path" && ! -e "$manifest_path" ]]; then
        printf 'invalid manifest: broken symlink: %s\n' "$manifest_path" >&2
        return 1
    fi

    if [[ ! -e "$manifest_path" ]]; then
        printf 'invalid manifest: file not found: %s\n' "$manifest_path" >&2
        return 1
    fi

    if [[ ! -f "$manifest_path" ]]; then
        printf 'invalid manifest: not a regular file: %s\n' "$manifest_path" >&2
        return 1
    fi

    ext_root_raw="$(dirname -- "$manifest_path")"
    real_ext_root="$(_octo_ext_canonical_path "$ext_root_raw")" || {
        printf 'invalid manifest: cannot resolve extension root: %s\n' "$ext_root_raw" >&2
        return 1
    }

    real_manifest="$(_octo_ext_canonical_path "$manifest_path")" || {
        printf 'invalid manifest: cannot resolve manifest path (possible symlink loop): %s\n' "$manifest_path" >&2
        return 1
    }

    if ! _octo_ext_path_within_root "$real_ext_root" "$real_manifest"; then
        printf 'invalid manifest: symlink escapes extension root: %s\n' "$manifest_path" >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        printf 'invalid manifest: jq is required for validation\n' >&2
        return 1
    fi

    if ! jq -e . "$real_manifest" >/dev/null 2>&1; then
        printf 'invalid manifest: malformed JSON: %s\n' "$manifest_path" >&2
        return 1
    fi

    jq_result="$(jq -r '
        def kebab: (type == "string") and test("^[a-z0-9][a-z0-9-]{1,62}$");
        def semver: (type == "string") and test("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?$");
        def str_len($min; $max): (type == "string") and ((length >= $min) and (length <= $max));
        def allowed_keys($allowed): ((keys - $allowed) | length) == 0;
        def bad_keys($allowed): (keys - $allowed) | join(", ");
        def valid_hint: (. == "claude" or . == "codex" or . == "gemini" or . == "perplexity" or . == "any");
        def valid_cap: (. == "review" or . == "research" or . == "implement" or . == "debate");
        def valid_relpath:
            str_len(1; 256)
            and (([explode[] | select(. < 32)] | length) == 0)
            and (startswith("/") | not)
            and (contains("\\") | not)
            and (test("(^|/)\\.\\.($|/)") | not);

        if type != "object" then
            "top-level JSON value must be an object"
        elif (allowed_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"]) | not) then
            "unknown top-level field(s): " + bad_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"])
        elif (.schema_version != "1.0") then
            "schema_version must be \"1.0\""
        elif ((has("id") | not) or (.id | kebab | not)) then
            "id must be a kebab-case string matching ^[a-z0-9][a-z0-9-]{1,62}$"
        elif ((has("name") | not) or (.name | str_len(1; 100) | not)) then
            "name must be a non-empty string (1-100 chars)"
        elif ((has("version") | not) or (.version | semver | not)) then
            "version must be a valid SemVer string"
        elif (has("description") and (.description | str_len(1; 300) | not)) then
            "description must be a non-empty string (1-300 chars)"
        elif (has("perspectives") and (.perspectives | type != "array")) then
            "perspectives must be an array"
        elif (has("providers") and (.providers | type != "array")) then
            "providers must be an array"
        else
            (
                [
                    (.perspectives // [])[] |
                    if type != "object" then
                        "each perspective must be an object"
                    elif (allowed_keys(["id", "name", "focus", "role", "prompt_file", "provider_hint"]) | not) then
                        "unknown perspective field(s): " + bad_keys(["id", "name", "focus", "role", "prompt_file", "provider_hint"])
                    elif ((has("id") | not) or (.id | kebab | not)) then
                        "perspective id must be kebab-case matching ^[a-z0-9][a-z0-9-]{1,62}$"
                    elif ((has("name") | not) or (.name | str_len(1; 100) | not)) then
                        "perspective name must be a non-empty string (1-100 chars)"
                    elif ((has("focus") | not) or (.focus | str_len(1; 300) | not)) then
                        "perspective focus must be a non-empty string (1-300 chars)"
                    elif ((has("role") | not) or (.role | str_len(1; 120) | not)) then
                        "perspective role must be a non-empty string (1-120 chars)"
                    elif (has("provider_hint") and (.provider_hint | valid_hint | not)) then
                        "perspective provider_hint must be one of claude|codex|gemini|perplexity|any"
                    elif (has("prompt_file") and (.prompt_file | valid_relpath | not)) then
                        "perspective prompt_file must be a safe relative path without .. traversal or leading /"
                    else
                        empty
                    end
                ] + [
                    if (((.perspectives // []) | map(.id) | length) != ((.perspectives // []) | map(.id) | unique | length)) then
                        "duplicate perspective id in manifest"
                    else
                        empty
                    end
                ] + [
                    (.providers // [])[] |
                    if type != "object" then
                        "each provider must be an object"
                    elif (allowed_keys(["id", "name", "capabilities", "command_hint"]) | not) then
                        "unknown provider field(s): " + bad_keys(["id", "name", "capabilities", "command_hint"])
                    elif ((has("id") | not) or (.id | kebab | not)) then
                        "provider id must be kebab-case matching ^[a-z0-9][a-z0-9-]{1,62}$"
                    elif ((has("name") | not) or (.name | str_len(1; 100) | not)) then
                        "provider name must be a non-empty string (1-100 chars)"
                    elif ((has("capabilities") | not) or (.capabilities | type != "array") or (.capabilities | length < 1)) then
                        "provider capabilities must be a non-empty array"
                    elif ((.capabilities | all(valid_cap)) | not) then
                        "provider capabilities must contain only review|research|implement|debate"
                    elif ((.capabilities | length) != (.capabilities | unique | length)) then
                        "provider capabilities must be unique"
                    elif ((has("command_hint") | not) or (.command_hint | str_len(1; 256) | not)) then
                        "provider command_hint must be a non-empty string (1-256 chars)"
                    else
                        empty
                    end
                ] + [
                    if (((.providers // []) | map(.id) | length) != ((.providers // []) | map(.id) | unique | length)) then
                        "duplicate provider id in manifest"
                    else
                        empty
                    end
                ]
            ) | if length > 0 then .[0] else "OK" end
        end
    ' "$real_manifest" 2>/dev/null)" || {
        printf 'invalid manifest: validation failed for %s\n' "$manifest_path" >&2
        return 1
    }

    if [[ "$jq_result" != "OK" ]]; then
        printf 'invalid manifest (%s): %s\n' "$manifest_path" "$jq_result" >&2
        return 1
    fi

    # Filesystem containment verification for every declared prompt_file.
    while IFS= read -r pf; do
        [[ -n "$pf" ]] || continue
        if ! _octo_ext_validate_prompt_relpath "$pf"; then
            printf 'invalid manifest (%s): unsafe prompt_file path: %s\n' "$manifest_path" "$pf" >&2
            return 1
        fi
        candidate="${real_ext_root}/${pf}"
        if [[ -L "$candidate" && ! -e "$candidate" ]]; then
            printf 'invalid manifest (%s): prompt_file is a broken symlink: %s\n' "$manifest_path" "$pf" >&2
            return 1
        fi
        if [[ ! -f "$candidate" ]]; then
            printf 'invalid manifest (%s): prompt_file not found or not a regular file: %s\n' "$manifest_path" "$pf" >&2
            return 1
        fi
        real_prompt="$(_octo_ext_canonical_path "$candidate")" || {
            printf 'invalid manifest (%s): cannot resolve prompt_file: %s\n' "$manifest_path" "$pf" >&2
            return 1
        }
        if ! _octo_ext_path_within_root "$real_ext_root" "$real_prompt"; then
            printf 'invalid manifest (%s): prompt_file symlink escapes extension root: %s\n' "$manifest_path" "$pf" >&2
            return 1
        fi
    done < <(jq -r '.perspectives[]? | select(.prompt_file != null and .prompt_file != "") | .prompt_file' "$real_manifest" 2>/dev/null)

    return 0
}

# Build a normalized JSON object for one already-validated manifest.
_octo_ext_load_valid_manifest_json() {
    local manifest_path="$1"
    local scope="$2"
    local real_ext_root real_manifest prompt_map pf resolved_pf

    real_ext_root="$(_octo_ext_canonical_path "$(dirname -- "$manifest_path")")" || return 1
    real_manifest="$(_octo_ext_canonical_path "$manifest_path")" || return 1

    prompt_map="{}"
    while IFS= read -r pf; do
        [[ -n "$pf" ]] || continue
        resolved_pf="$(_octo_ext_canonical_path "${real_ext_root}/${pf}")" || return 1
        _octo_ext_path_within_root "$real_ext_root" "$resolved_pf" || return 1
        prompt_map="$(jq -c --arg k "$pf" --arg v "$resolved_pf" '. + {($k): $v}' <<< "$prompt_map")" || return 1
    done < <(jq -r '.perspectives[]? | select(.prompt_file != null and .prompt_file != "") | .prompt_file' "$real_manifest" 2>/dev/null)

    jq -c \
        --arg scope "$scope" \
        --arg root "$real_ext_root" \
        --arg manifest_path "$real_manifest" \
        --argjson prompt_map "$prompt_map" \
        '
        . as $m
        | {
            schema_version: $m.schema_version,
            id: $m.id,
            name: $m.name,
            version: $m.version,
            description: ($m.description // ""),
            scope: $scope,
            root: $root,
            manifest_path: $manifest_path,
            perspectives: [
                ($m.perspectives // [])[] | {
                    extension_id: $m.id,
                    id: .id,
                    name: .name,
                    focus: .focus,
                    role: .role,
                    provider_hint: (.provider_hint // "any"),
                    prompt_file: (.prompt_file // null),
                    prompt_path: (
                        if (.prompt_file // "") != "" then
                            ($prompt_map[.prompt_file] // null)
                        else
                            null
                        end
                    )
                }
            ],
            providers: ($m.providers // [])
        }
        ' "$real_manifest" 2>/dev/null
}

# Scan a single extensions directory and append valid JSON objects to a stream file.
# Updates OCTOPUS_EXTENSIONS_SKIPPED_COUNT for invalid manifests found.
_octo_ext_scan_dir() {
    local search_dir="$1"
    local scope="$2"
    local out_file="$3"
    local entry manifest record

    [[ -n "$search_dir" && -d "$search_dir" ]] || return 0

    for entry in "$search_dir"/*; do
        [[ -e "$entry" || -L "$entry" ]] || break
        [[ -d "$entry" ]] || continue
        manifest="${entry}/octopus-extension.json"
        if [[ ! -e "$manifest" && ! -L "$manifest" ]]; then
            continue
        fi
        if octo_extensions_validate_manifest "$manifest" 2>/dev/null; then
            if record="$(_octo_ext_load_valid_manifest_json "$manifest" "$scope")"; then
                printf '%s\n' "$record" >> "$out_file"
            else
                OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
            fi
        else
            OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
        fi
    done
}

# Discover valid installed extensions across user-global and project-local dirs.
# Project-local extensions override user-global extensions with the same id.
# Output is sorted deterministically by extension id.
# Always degrades gracefully (exit 0, [] in --json mode, zero stderr noise).
octo_extensions_discover() {
    local json_mode=false
    local arg user_dir project_dir real_user_dir="" real_project_dir=""
    local tmp_stream merged_json

    for arg in "$@"; do
        case "$arg" in
            --json) json_mode=true ;;
            *) ;;
        esac
    done

    OCTOPUS_EXTENSIONS_SKIPPED_COUNT=0

    if ! command -v jq >/dev/null 2>&1; then
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return 0
    fi

    user_dir="$(_octo_ext_user_dir)"
    project_dir="$(_octo_ext_project_dir)"

    if [[ -n "$user_dir" && -d "$user_dir" ]]; then
        real_user_dir="$(_octo_ext_canonical_path "$user_dir" 2>/dev/null || true)"
    fi
    if [[ -n "$project_dir" && -d "$project_dir" ]]; then
        real_project_dir="$(_octo_ext_canonical_path "$project_dir" 2>/dev/null || true)"
    fi

    if [[ -z "$real_user_dir" && -z "$real_project_dir" ]]; then
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return 0
    fi

    tmp_stream="$(mktemp "${TMPDIR:-/tmp}/octo-ext-discover.XXXXXX" 2>/dev/null)" || {
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return 0
    }

    # Scan user-global first, then project-local so project overrides user by id.
    # Avoid scanning the same physical directory twice when PWD == HOME.
    if [[ -n "$real_user_dir" && "$real_user_dir" != "$real_project_dir" ]]; then
        _octo_ext_scan_dir "$real_user_dir" "user" "$tmp_stream"
    fi
    if [[ -n "$real_project_dir" ]]; then
        _octo_ext_scan_dir "$real_project_dir" "project" "$tmp_stream"
    fi

    if [[ -s "$tmp_stream" ]]; then
        merged_json="$(jq -s '
            reduce .[] as $item ({}; .[$item.id] = $item)
            | to_entries
            | sort_by(.key)
            | map(.value)
        ' "$tmp_stream" 2>/dev/null)" || merged_json="[]"
    else
        merged_json="[]"
    fi

    rm -f "$tmp_stream" 2>/dev/null || true

    if [[ "$json_mode" == true ]]; then
        printf '%s\n' "$merged_json"
        return 0
    fi

    jq -r '
        .[] |
        "\(.id)\t\(.version)\t\(.scope)\t\(.name)\t(\(.perspectives | length) perspectives, \(.providers | length) providers)"
    ' <<< "$merged_json" 2>/dev/null || true

    if [[ "$OCTOPUS_EXTENSIONS_SKIPPED_COUNT" -gt 0 ]]; then
        printf 'Skipped invalid manifests: %d\n' "$OCTOPUS_EXTENSIONS_SKIPPED_COUNT"
    fi

    return 0
}

# List all registered custom review perspectives across valid extensions.
octo_extensions_list_perspectives() {
    local json_mode=false
    local arg discovered perspectives_json

    for arg in "$@"; do
        case "$arg" in
            --json) json_mode=true ;;
            *) ;;
        esac
    done

    if ! command -v jq >/dev/null 2>&1; then
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return 0
    fi

    discovered="$(octo_extensions_discover --json)"
    perspectives_json="$(jq '
        [
            .[] | .perspectives[]? | {
                extension_id,
                id,
                name,
                focus,
                role,
                provider_hint,
                prompt_path
            }
        ] | sort_by(.id, .extension_id)
    ' <<< "$discovered" 2>/dev/null)" || perspectives_json="[]"

    if [[ "$json_mode" == true ]]; then
        printf '%s\n' "$perspectives_json"
        return 0
    fi

    jq -r '.[] | "\(.id)\t\(.extension_id)\t\(.provider_hint)\t\(.name)\t\(.role)"' <<< "$perspectives_json" 2>/dev/null || true
    return 0
}

# Print metadata and safe bounded prompt text (max 16KB) for a custom perspective.
# Returns 1 if perspective_id is missing or not registered.
octo_extensions_get_perspective() {
    local json_mode=false
    local perspective_id=""
    local arg discovered match
    local ext_id p_id p_name p_focus p_role p_hint p_path ext_root
    local real_prompt file_bytes truncated prompt_json
    local max_bytes="${OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES:-16384}"

    for arg in "$@"; do
        case "$arg" in
            --json) json_mode=true ;;
            *)
                if [[ -z "$perspective_id" ]]; then
                    perspective_id="$arg"
                fi
                ;;
        esac
    done

    if [[ -z "$perspective_id" ]]; then
        printf 'octo_extensions_get_perspective: perspective_id is required\n' >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        printf 'octo_extensions_get_perspective: jq is required\n' >&2
        return 1
    fi

    discovered="$(octo_extensions_discover --json)"
    match="$(jq -c --arg pid "$perspective_id" '
        [
            .[] as $ext
            | ($ext.perspectives // [])[]
            | select(.id == $pid)
            | . + { _ext_root: $ext.root, _scope_rank: (if $ext.scope == "project" then 0 else 1 end) }
        ]
        | sort_by(._scope_rank, .extension_id)
        | .[0] // empty
    ' <<< "$discovered" 2>/dev/null)"

    if [[ -z "$match" ]]; then
        printf 'octo_extensions_get_perspective: perspective not found: %s\n' "$perspective_id" >&2
        return 1
    fi

    ext_id="$(jq -r '.extension_id' <<< "$match")"
    p_id="$(jq -r '.id' <<< "$match")"
    p_name="$(jq -r '.name' <<< "$match")"
    p_focus="$(jq -r '.focus' <<< "$match")"
    p_role="$(jq -r '.role' <<< "$match")"
    p_hint="$(jq -r '.provider_hint' <<< "$match")"
    p_path="$(jq -r '.prompt_path // ""' <<< "$match")"
    ext_root="$(jq -r '._ext_root' <<< "$match")"

    truncated=false
    real_prompt=""

    if [[ -n "$p_path" ]]; then
        if [[ ! -f "$p_path" ]]; then
            printf 'octo_extensions_get_perspective: prompt file missing: %s\n' "$p_path" >&2
            return 1
        fi
        real_prompt="$(_octo_ext_canonical_path "$p_path")" || {
            printf 'octo_extensions_get_perspective: cannot resolve prompt file: %s\n' "$p_path" >&2
            return 1
        }
        if ! _octo_ext_path_within_root "$ext_root" "$real_prompt"; then
            printf 'octo_extensions_get_perspective: prompt file escapes extension root: %s\n' "$p_path" >&2
            return 1
        fi
        file_bytes="$(wc -c < "$real_prompt" | tr -d '[:space:]')"
        if [[ "$file_bytes" -gt "$max_bytes" ]]; then
            truncated=true
        fi
    fi

    if [[ "$json_mode" == true ]]; then
        if [[ -n "$real_prompt" ]]; then
            prompt_json="$(head -c "$max_bytes" "$real_prompt" | jq -Rs .)"
        else
            prompt_json="null"
        fi
        jq -n \
            --arg extension_id "$ext_id" \
            --arg id "$p_id" \
            --arg name "$p_name" \
            --arg focus "$p_focus" \
            --arg role "$p_role" \
            --arg provider_hint "$p_hint" \
            --arg prompt_path "$real_prompt" \
            --argjson prompt_text "$prompt_json" \
            --argjson prompt_truncated "$truncated" \
            '{
                extension_id: $extension_id,
                id: $id,
                name: $name,
                focus: $focus,
                role: $role,
                provider_hint: $provider_hint,
                prompt_path: (if $prompt_path == "" then null else $prompt_path end),
                prompt_text: $prompt_text,
                prompt_truncated: $prompt_truncated
            }'
        return 0
    fi

    printf 'id: %s\n' "$p_id"
    printf 'extension_id: %s\n' "$ext_id"
    printf 'name: %s\n' "$p_name"
    printf 'role: %s\n' "$p_role"
    printf 'focus: %s\n' "$p_focus"
    printf 'provider_hint: %s\n' "$p_hint"
    printf 'prompt_path: %s\n' "$real_prompt"
    if [[ -n "$real_prompt" ]]; then
        printf '%s\n' '---'
        head -c "$max_bytes" "$real_prompt"
        printf '\n'
    fi

    return 0
}

# Direct CLI entry point.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    _octo_ext_cmd="${1:-discover}"
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "$_octo_ext_cmd" in
        discover)          octo_extensions_discover "$@" ;;
        list-perspectives) octo_extensions_list_perspectives "$@" ;;
        get-perspective)   octo_extensions_get_perspective "$@" ;;
        validate)          octo_extensions_validate_manifest "$@" ;;
        *)
            printf 'Usage: %s {discover [--json]|list-perspectives [--json]|get-perspective [--json] <id>|validate <manifest_path>}\n' "$0" >&2
            exit 1
            ;;
    esac
fi
