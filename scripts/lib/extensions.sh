#!/usr/bin/env bash
# scripts/lib/extensions.sh — Safe discovery, validation, and loading library
# for third-party Octopus extensions (custom review perspectives & provider
# adapters).
#
# Bash 3.2 compatible. Source-guarded. Zero stderr noise on empty/missing dirs.
#
# Discovery locations (project-local overrides user-global by extension id):
#   1. ${OCTOPUS_EXTENSIONS_DIR:-${HOME}/.claude-octopus/extensions}
#   2. ${PROJECT_EXTENSIONS_DIR-.claude-octopus/extensions}
#      (set OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true or PROJECT_EXTENSIONS_DIR=""
#       to disable project-local extension discovery)
#
# Public functions:
#   octo_extensions_validate_manifest <manifest_path> [discovery_root]
#   octo_extensions_discover [--json]
#   octo_extensions_list_perspectives [--json]
#   octo_extensions_get_perspective [--json] <perspective_id>
#   octo_extensions_skipped_count

if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    [[ -n "${_OCTOPUS_EXTENSIONS_LOADED:-}" ]] && return 0
    _OCTOPUS_EXTENSIONS_LOADED=true
fi

OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES="${OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES:-16384}"
OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES="${OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES:-65536}"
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

# Lexical safety check for relative paths inside an extension or discovery root.
_octo_ext_validate_relpath() {
    local LC_ALL=C
    local rel="${1:-}"

    [[ -n "$rel" ]] || return 1

    case "$rel" in
        /*|*/|*//*|*\\*) return 1 ;;
        ..|../*|*/..|*/../*|.|*/.) return 1 ;;
    esac

    if [[ "$rel" == *[[:cntrl:]]* ]]; then
        return 1
    fi

    return 0
}

# Backward-compatible alias for lexical prompt_file validation.
_octo_ext_validate_prompt_relpath() {
    _octo_ext_validate_relpath "${1:-}"
}

# Descriptor-based safe bounded file reader eliminating TOCTOU between path
# containment checks, regular-file verification, size checks, and content reads.
#
# Usage: _octo_ext_read_contained_file <root_dir> <rel_path> <max_bytes> [reject|truncate]
# Exit codes:
#   0 = regular file contained under root_dir read completely (<= max_bytes)
#   2 = file exceeded max_bytes and mode="truncate"; exact first max_bytes written
#   1 = rejected (symlink, traversal, non-regular file, missing, or > max_bytes in reject mode)
_octo_ext_read_contained_file() {
    local root_dir="${1:-}"
    local rel_path="${2:-}"
    local max_bytes="${3:-}"
    local mode="${4:-reject}"

    if [[ -z "$root_dir" || -z "$rel_path" ]]; then
        printf 'safe read failed: root_dir and rel_path are required\n' >&2
        return 1
    fi

    if [[ ! "$max_bytes" =~ ^[0-9]+$ ]]; then
        printf 'safe read failed: invalid max_bytes: %s\n' "$max_bytes" >&2
        return 1
    fi

    if [[ "$mode" != "reject" && "$mode" != "truncate" ]]; then
        printf 'safe read failed: invalid read mode: %s\n' "$mode" >&2
        return 1
    fi

    if ! _octo_ext_validate_relpath "$rel_path"; then
        printf 'safe read failed: unsafe relative path: %s\n' "$rel_path" >&2
        return 1
    fi

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$root_dir" "$rel_path" "$max_bytes" "$mode" <<'PY'
import errno
import os
import stat
import sys


def fail(msg):
    sys.stderr.write("safe read failed: " + msg + "\n")
    sys.exit(1)


if len(sys.argv) != 5:
    fail("invalid arguments")

root_dir = sys.argv[1]
rel_path = sys.argv[2]
try:
    max_bytes = int(sys.argv[3])
except ValueError:
    fail("invalid max_bytes")
mode = sys.argv[4]

if max_bytes < 0 or mode not in ("reject", "truncate"):
    fail("invalid reader options")

if not root_dir or not rel_path:
    fail("empty root_dir or rel_path")
if rel_path.startswith("/") or rel_path.endswith("/") or "\\" in rel_path or "//" in rel_path:
    fail("unsafe relative path: " + rel_path)
if any((ord(c) < 32 or ord(c) == 127) for c in rel_path):
    fail("control character in relative path")

raw_segments = rel_path.split("/")
segments = []
for idx, seg in enumerate(raw_segments):
    if seg in ("", ".."):
        fail("unsafe path segment in: " + rel_path)
    if seg == ".":
        if idx == len(raw_segments) - 1:
            fail("unsafe trailing dot segment in: " + rel_path)
        continue
    segments.append(seg)

if not segments:
    fail("empty path segments: " + rel_path)

dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
file_flags = (
    os.O_RDONLY
    | os.O_NOFOLLOW
    | getattr(os, "O_NONBLOCK", 0)
    | getattr(os, "O_CLOEXEC", 0)
)

dfd = -1
fd = -1
try:
    try:
        dfd = os.open(root_dir, dir_flags)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            fail("root directory must not be a symlink: " + root_dir)
        fail("cannot open root directory: " + root_dir)

    for seg in segments[:-1]:
        try:
            next_dfd = os.open(seg, dir_flags, dir_fd=dfd)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                fail("symlink rejected in path: " + rel_path)
            fail("cannot open directory segment: " + rel_path)
        os.close(dfd)
        dfd = next_dfd

    try:
        fd = os.open(segments[-1], file_flags, dir_fd=dfd)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            fail("symlink rejected: " + rel_path)
        fail("cannot open file: " + rel_path)

    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        fail("not a regular file: " + rel_path)

    target = max_bytes + 1
    chunks = []
    total = 0
    while total < target:
        chunk = os.read(fd, target - total)
        if not chunk:
            break
        chunks.append(chunk)
        total += len(chunk)
    data = b"".join(chunks)

    if len(data) > max_bytes:
        if mode == "truncate":
            sys.stdout.buffer.write(data[:max_bytes])
            sys.stdout.buffer.flush()
            sys.exit(2)
        fail("file exceeds maximum size of %d bytes: %s" % (max_bytes, rel_path))

    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()
    sys.exit(0)
finally:
    if fd >= 0:
        os.close(fd)
    if dfd >= 0:
        os.close(dfd)
PY
        return $?
    fi

    # Safe Bash fallback when python3 is unavailable: reject symlinks on root
    # and every intermediate/final path component, verify regular file (-f),
    # confirm canonical containment, and perform a single bounded read.
    local real_root cur rem seg is_last real_target tmp_buf limit actual_bytes

    if [[ -L "$root_dir" || ! -d "$root_dir" ]]; then
        printf 'safe read failed: root directory missing or symlinked: %s\n' "$root_dir" >&2
        return 1
    fi

    real_root="$(_octo_ext_canonical_path "$root_dir")" || {
        printf 'safe read failed: cannot resolve root directory: %s\n' "$root_dir" >&2
        return 1
    }

    cur="$real_root"
    rem="$rel_path"
    while [[ -n "$rem" ]]; do
        if [[ "$rem" == */* ]]; then
            seg="${rem%%/*}"
            rem="${rem#*/}"
            is_last=false
        else
            seg="$rem"
            rem=""
            is_last=true
        fi

        if [[ -z "$seg" || "$seg" == ".." ]]; then
            printf 'safe read failed: unsafe path segment: %s\n' "$rel_path" >&2
            return 1
        fi
        if [[ "$seg" == "." ]]; then
            if [[ "$is_last" == true ]]; then
                printf 'safe read failed: unsafe trailing dot segment: %s\n' "$rel_path" >&2
                return 1
            fi
            continue
        fi

        cur="${cur}/${seg}"
        if [[ -L "$cur" ]]; then
            printf 'safe read failed: symlink rejected in path: %s\n' "$rel_path" >&2
            return 1
        fi

        if [[ "$is_last" == true ]]; then
            if [[ ! -f "$cur" ]]; then
                printf 'safe read failed: not a regular file: %s\n' "$rel_path" >&2
                return 1
            fi
        else
            if [[ ! -d "$cur" ]]; then
                printf 'safe read failed: directory not found: %s\n' "$rel_path" >&2
                return 1
            fi
        fi
    done

    real_target="$(_octo_ext_canonical_path "$cur")" || {
        printf 'safe read failed: cannot resolve file: %s\n' "$rel_path" >&2
        return 1
    }
    if ! _octo_ext_path_within_root "$real_root" "$real_target"; then
        printf 'safe read failed: path escapes root: %s\n' "$rel_path" >&2
        return 1
    fi

    tmp_buf="$(mktemp "${TMPDIR:-/tmp}/octo-ext-read.XXXXXX" 2>/dev/null)" || {
        printf 'safe read failed: cannot allocate read buffer\n' >&2
        return 1
    }

    limit=$((max_bytes + 1))
    if ! head -c "$limit" < "$cur" > "$tmp_buf" 2>/dev/null; then
        rm -f "$tmp_buf" 2>/dev/null || true
        printf 'safe read failed: cannot read file: %s\n' "$rel_path" >&2
        return 1
    fi

    actual_bytes="$(wc -c < "$tmp_buf" | tr -d '[:space:]')"
    if [[ "$actual_bytes" -gt "$max_bytes" ]]; then
        if [[ "$mode" == "truncate" ]]; then
            if [[ "$max_bytes" -gt 0 ]]; then
                head -c "$max_bytes" < "$tmp_buf"
            fi
            rm -f "$tmp_buf" 2>/dev/null || true
            return 2
        fi
        rm -f "$tmp_buf" 2>/dev/null || true
        printf 'safe read failed: file exceeds maximum size of %s bytes: %s\n' "$max_bytes" "$rel_path" >&2
        return 1
    fi

    cat "$tmp_buf"
    rm -f "$tmp_buf" 2>/dev/null || true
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
    case "${OCTOPUS_EXTENSIONS_DISABLE_PROJECT:-}" in
        true|TRUE|1)
            return 0
            ;;
    esac
    if [[ "${PROJECT_EXTENSIONS_DIR+set}" == "set" ]]; then
        printf '%s\n' "$PROJECT_EXTENSIONS_DIR"
    else
        printf '%s\n' ".claude-octopus/extensions"
    fi
}

# Validate an already-captured manifest snapshot file and verify containment of
# every declared prompt_file relative to prompt_base_root + prompt_prefix.
_octo_ext_validate_manifest_snapshot() {
    local manifest_label="$1"
    local snap_file="$2"
    local prompt_base_root="$3"
    local prompt_prefix="${4:-}"
    local jq_result pf pf_rc
    local max_prompt_bytes="${OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES:-16384}"

    if ! jq -s -e 'length == 1' "$snap_file" >/dev/null 2>&1; then
        printf 'invalid manifest: malformed JSON: %s\n' "$manifest_label" >&2
        return 1
    fi

    jq_result="$(jq -r '
        def no_ctrl: (type == "string") and (([explode[] | select(. < 32 or . == 127)] | length) == 0);
        def kebab: no_ctrl and (test("\\n") | not) and test("\\A[a-z0-9][a-z0-9-]{1,62}\\z");
        def semver: no_ctrl and (test("\\n") | not) and test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?\\z");
        def safe_str($min; $max): no_ctrl and ((length >= $min) and (length <= $max));
        def allowed_keys($allowed): ((keys - $allowed) | length) == 0;
        def bad_keys($allowed): (keys - $allowed) | join(", ");
        def valid_hint: (. == "claude" or . == "codex" or . == "agy" or . == "perplexity" or . == "any");
        def valid_cap: (. == "review" or . == "research" or . == "implement" or . == "debate");
        def valid_relpath:
            safe_str(1; 256)
            and (startswith("/") | not)
            and (endswith("/") | not)
            and (contains("\\") | not)
            and (contains("//") | not)
            and (test("(^|/)\\.\\.($|/)") | not)
            and (test("(^|/)\\.$") | not);

        if type != "object" then
            "top-level JSON value must be an object"
        elif (allowed_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"]) | not) then
            "unknown top-level field(s): " + bad_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"])
        elif (.schema_version != "1.0") then
            "schema_version must be \"1.0\""
        elif ((has("id") | not) or (.id | kebab | not)) then
            "id must be a kebab-case string matching ^[a-z0-9][a-z0-9-]{1,62}$"
        elif ((has("name") | not) or (.name | safe_str(1; 100) | not)) then
            "name must be a non-empty string (1-100 chars) without ASCII control characters"
        elif ((has("version") | not) or (.version | semver | not)) then
            "version must be a valid SemVer 2.0.0 string"
        elif ((has("description") | not) or (.description | safe_str(1; 300) | not)) then
            "description must be a non-empty string (1-300 chars) without ASCII control characters"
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
                    elif ((has("name") | not) or (.name | safe_str(1; 100) | not)) then
                        "perspective name must be a non-empty string (1-100 chars) without ASCII control characters"
                    elif ((has("focus") | not) or (.focus | safe_str(1; 300) | not)) then
                        "perspective focus must be a non-empty string (1-300 chars) without ASCII control characters"
                    elif ((has("role") | not) or (.role | safe_str(1; 120) | not)) then
                        "perspective role must be a non-empty string (1-120 chars) without ASCII control characters"
                    elif (has("provider_hint") and (.provider_hint | valid_hint | not)) then
                        "perspective provider_hint must be one of claude|codex|agy|perplexity|any"
                    elif (has("prompt_file") and (.prompt_file | valid_relpath | not)) then
                        "perspective prompt_file must be a safe relative path without .. traversal, leading /, or control characters"
                    else
                        empty
                    end
                ] + [
                    ((.perspectives // []) | map(select(type == "object") | .id // empty)) as $pids |
                    if (($pids | length) != ($pids | unique | length)) then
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
                    elif ((has("name") | not) or (.name | safe_str(1; 100) | not)) then
                        "provider name must be a non-empty string (1-100 chars) without ASCII control characters"
                    elif ((has("capabilities") | not) or (.capabilities | type != "array") or (.capabilities | length < 1)) then
                        "provider capabilities must be a non-empty array"
                    elif ((.capabilities | all(valid_cap)) | not) then
                        "provider capabilities must contain only review|research|implement|debate"
                    elif ((.capabilities | length) != (.capabilities | unique | length)) then
                        "provider capabilities must be unique"
                    elif ((has("command_hint") | not) or (.command_hint | safe_str(1; 256) | not)) then
                        "provider command_hint must be a non-empty string (1-256 chars) without ASCII control characters"
                    else
                        empty
                    end
                ] + [
                    ((.providers // []) | map(select(type == "object") | .id // empty)) as $prids |
                    if (($prids | length) != ($prids | unique | length)) then
                        "duplicate provider id in manifest"
                    else
                        empty
                    end
                ]
            ) | if length > 0 then .[0] else "OK" end
        end
    ' "$snap_file" 2>/dev/null)" || {
        printf 'invalid manifest: validation failed for %s\n' "$manifest_label" >&2
        return 1
    }

    if [[ "$jq_result" != "OK" ]]; then
        printf 'invalid manifest (%s): %s\n' "$manifest_label" "$jq_result" >&2
        return 1
    fi

    # Descriptor-based containment check for every declared prompt_file.
    while IFS= read -r pf; do
        [[ -n "$pf" ]] || continue
        if ! _octo_ext_validate_relpath "$pf"; then
            printf 'invalid manifest (%s): unsafe prompt_file path: %s\n' "$manifest_label" "$pf" >&2
            return 1
        fi
        pf_rc=0
        _octo_ext_read_contained_file "$prompt_base_root" "${prompt_prefix}${pf}" "$max_prompt_bytes" truncate >/dev/null 2>&1 || pf_rc=$?
        if [[ "$pf_rc" -ne 0 && "$pf_rc" -ne 2 ]]; then
            printf 'invalid manifest (%s): prompt_file missing, symlinked, or not a regular file: %s\n' "$manifest_label" "$pf" >&2
            return 1
        fi
    done < <(jq -r '.perspectives[]? | select(.prompt_file != null and .prompt_file != "") | .prompt_file' "$snap_file" 2>/dev/null)

    return 0
}

# Build a normalized JSON record directly from an already-validated manifest
# snapshot file without re-reading the untrusted manifest from disk.
_octo_ext_build_manifest_record_from_snapshot() {
    local snap_file="$1"
    local scope="$2"
    local real_ext_root="$3"
    local real_manifest="$4"

    jq -c \
        --arg scope "$scope" \
        --arg root "$real_ext_root" \
        --arg manifest_path "$real_manifest" \
        '
        . as $m
        | {
            schema_version: $m.schema_version,
            id: $m.id,
            name: $m.name,
            version: $m.version,
            description: $m.description,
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
                            ($root + "/" + (.prompt_file | split("/") | map(select(. != ".")) | join("/")))
                        else
                            null
                        end
                    )
                }
            ],
            providers: ($m.providers // [])
        }
        ' "$snap_file" 2>/dev/null
}

# Validate a single octopus-extension.json manifest file.
# Optional second argument discovery_root enforces extension dir containment
# strictly inside discovery_root.
# Returns 0 if valid; returns 1 with a clear reason on stderr if invalid.
octo_extensions_validate_manifest() {
    local manifest_path="${1:-}"
    local discovery_root="${2:-}"
    local ext_root_raw manifest_base real_ext_root real_disc_root
    local snap_file max_manifest_bytes rc=0

    if [[ -z "$manifest_path" ]]; then
        printf 'invalid manifest: manifest path is required\n' >&2
        return 1
    fi

    if [[ "$manifest_path" == */ ]]; then
        printf 'invalid manifest: not a regular file: %s\n' "$manifest_path" >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        printf 'invalid manifest: jq is required for validation\n' >&2
        return 1
    fi

    ext_root_raw="$(dirname -- "$manifest_path")"
    manifest_base="$(basename -- "$manifest_path")"

    if [[ -L "$ext_root_raw" ]]; then
        printf 'invalid manifest: extension directory must not be a symlink: %s\n' "$ext_root_raw" >&2
        return 1
    fi

    if [[ ! -d "$ext_root_raw" ]]; then
        printf 'invalid manifest: extension directory not found: %s\n' "$ext_root_raw" >&2
        return 1
    fi

    if [[ -L "$manifest_path" ]]; then
        printf 'invalid manifest: symlink rejected: %s\n' "$manifest_path" >&2
        return 1
    fi

    if [[ ! -e "$manifest_path" ]]; then
        printf 'invalid manifest: file not found: %s\n' "$manifest_path" >&2
        return 1
    fi

    real_ext_root="$(_octo_ext_canonical_path "$ext_root_raw")" || {
        printf 'invalid manifest: cannot resolve extension root: %s\n' "$ext_root_raw" >&2
        return 1
    }

    if [[ -n "$discovery_root" ]]; then
        real_disc_root="$(_octo_ext_canonical_path "$discovery_root")" || {
            printf 'invalid manifest: cannot resolve discovery root: %s\n' "$discovery_root" >&2
            return 1
        }
        if ! _octo_ext_path_within_root "$real_disc_root" "$real_ext_root"; then
            printf 'invalid manifest: extension directory escapes discovery root: %s\n' "$ext_root_raw" >&2
            return 1
        fi
    fi

    snap_file="$(mktemp "${TMPDIR:-/tmp}/octo-ext-manifest.XXXXXX" 2>/dev/null)" || {
        printf 'invalid manifest: failed to allocate temp snapshot\n' >&2
        return 1
    }

    max_manifest_bytes="${OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES:-65536}"
    if ! _octo_ext_read_contained_file "$real_ext_root" "$manifest_base" "$max_manifest_bytes" reject >"$snap_file"; then
        rm -f "$snap_file" 2>/dev/null || true
        printf 'invalid manifest: cannot safely read: %s\n' "$manifest_path" >&2
        return 1
    fi

    if ! _octo_ext_validate_manifest_snapshot "$manifest_path" "$snap_file" "$real_ext_root" ""; then
        rc=1
    fi

    rm -f "$snap_file" 2>/dev/null || true
    return "$rc"
}

# Scan a single canonical discovery root and append valid JSON objects to a
# stream file. Reads each manifest once via descriptor-based safe read, then
# validates and consumes that exact snapshot without re-reading from disk.
# Updates OCTOPUS_EXTENSIONS_SKIPPED_COUNT for invalid/rejected extensions.
_octo_ext_scan_dir() {
    local search_dir="$1"
    local scope="$2"
    local out_file="$3"
    local snap_file="$4"
    local entry entry_name real_entry manifest rel_manifest record
    local max_manifest_bytes="${OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES:-65536}"

    [[ -n "$search_dir" && -d "$search_dir" && ! -L "$search_dir" ]] || return 0

    for entry in "$search_dir"/*; do
        [[ -e "$entry" || -L "$entry" ]] || break

        # Reject any symlinked extension directory (never treat an external
        # symlink target as a trusted extension root).
        if [[ -L "$entry" ]]; then
            if [[ -d "$entry" ]] && { [[ -e "${entry}/octopus-extension.json" || -L "${entry}/octopus-extension.json" ]]; }; then
                OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
            fi
            continue
        fi

        [[ -d "$entry" ]] || continue

        real_entry="$(_octo_ext_canonical_path "$entry" 2>/dev/null)" || {
            OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
            continue
        }
        if ! _octo_ext_path_within_root "$search_dir" "$real_entry"; then
            OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
            continue
        fi

        entry_name="$(basename -- "$entry")"
        manifest="${entry}/octopus-extension.json"
        if [[ ! -e "$manifest" && ! -L "$manifest" ]]; then
            continue
        fi

        rel_manifest="${entry_name}/octopus-extension.json"
        : > "$snap_file"
        if ! _octo_ext_read_contained_file "$search_dir" "$rel_manifest" "$max_manifest_bytes" reject >"$snap_file" 2>/dev/null; then
            OCTOPUS_EXTENSIONS_SKIPPED_COUNT=$((OCTOPUS_EXTENSIONS_SKIPPED_COUNT + 1))
            continue
        fi

        if _octo_ext_validate_manifest_snapshot "$manifest" "$snap_file" "$search_dir" "${entry_name}/" 2>/dev/null; then
            if record="$(_octo_ext_build_manifest_record_from_snapshot "$snap_file" "$scope" "$real_entry" "${real_entry}/octopus-extension.json")"; then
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
# Project-local extensions override user-global extensions with the same id
# unless disabled via OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true or
# PROJECT_EXTENSIONS_DIR="".
# Output is sorted deterministically by extension id.
# Always degrades gracefully (exit 0, [] in --json mode, zero stderr noise).
octo_extensions_discover() {
    local json_mode=false
    local arg user_dir project_dir real_user_dir="" real_project_dir="" real_pwd=""
    local tmp_stream snap_file merged_json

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
    if [[ -n "$project_dir" && ! -L "$project_dir" && -d "$project_dir" ]]; then
        real_project_dir="$(_octo_ext_canonical_path "$project_dir" 2>/dev/null || true)"
        if [[ -n "$real_project_dir" && "$project_dir" != /* ]]; then
            real_pwd="$(pwd -P 2>/dev/null || true)"
            if [[ -z "$real_pwd" ]] || ! _octo_ext_path_within_root "$real_pwd" "$real_project_dir"; then
                real_project_dir=""
            fi
        fi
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
    snap_file="$(mktemp "${TMPDIR:-/tmp}/octo-ext-snap.XXXXXX" 2>/dev/null)" || {
        rm -f "$tmp_stream" 2>/dev/null || true
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return 0
    }

    # Scan user-global first, then project-local so project overrides user by id.
    # Avoid scanning the same physical directory twice when PWD == HOME.
    if [[ -n "$real_user_dir" && "$real_user_dir" != "$real_project_dir" ]]; then
        _octo_ext_scan_dir "$real_user_dir" "user" "$tmp_stream" "$snap_file"
    fi
    if [[ -n "$real_project_dir" ]]; then
        _octo_ext_scan_dir "$real_project_dir" "project" "$tmp_stream" "$snap_file"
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

    rm -f "$tmp_stream" "$snap_file" 2>/dev/null || true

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
# Reads prompt_file once via descriptor-based safe read (zero TOCTOU reopen).
# Returns 1 if perspective_id is missing or not registered.
octo_extensions_get_perspective() {
    local json_mode=false
    local perspective_id=""
    local arg discovered match
    local ext_id p_id p_name p_focus p_role p_hint p_file p_path ext_root
    local truncated prompt_json prompt_tmp read_rc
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
    p_file="$(jq -r '.prompt_file // ""' <<< "$match")"
    p_path="$(jq -r '.prompt_path // ""' <<< "$match")"
    ext_root="$(jq -r '._ext_root' <<< "$match")"

    truncated=false
    prompt_tmp=""

    if [[ -n "$p_file" ]]; then
        prompt_tmp="$(mktemp "${TMPDIR:-/tmp}/octo-ext-prompt.XXXXXX" 2>/dev/null)" || {
            printf 'octo_extensions_get_perspective: failed to allocate prompt buffer\n' >&2
            return 1
        }
        read_rc=0
        _octo_ext_read_contained_file "$ext_root" "$p_file" "$max_bytes" truncate >"$prompt_tmp" || read_rc=$?
        if [[ "$read_rc" -eq 0 ]]; then
            truncated=false
        elif [[ "$read_rc" -eq 2 ]]; then
            truncated=true
        else
            rm -f "$prompt_tmp" 2>/dev/null || true
            printf 'octo_extensions_get_perspective: cannot safely read prompt file: %s\n' "$p_file" >&2
            return 1
        fi
    fi

    if [[ "$json_mode" == true ]]; then
        if [[ -n "$prompt_tmp" ]]; then
            prompt_json="$(jq -Rs . < "$prompt_tmp")"
            rm -f "$prompt_tmp" 2>/dev/null || true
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
            --arg prompt_path "$p_path" \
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
    printf 'prompt_path: %s\n' "$p_path"
    if [[ -n "$prompt_tmp" ]]; then
        printf '%s\n' '---'
        cat "$prompt_tmp"
        printf '\n'
        rm -f "$prompt_tmp" 2>/dev/null || true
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
            printf 'Usage: %s {discover [--json]|list-perspectives [--json]|get-perspective [--json] <id>|validate <manifest_path> [discovery_root]}\n' "$0" >&2
            exit 1
            ;;
    esac
fi
