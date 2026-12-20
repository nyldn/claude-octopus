#!/usr/bin/env bash
# scripts/lib/extensions.sh — Safe discovery, validation, and loading library
# for third-party Octopus extensions (custom review perspectives & provider
# adapters).
#
# Bash 3.2 compatible. Source-guarded. Zero stderr noise on empty/missing dirs.
# Requires a descriptor-capable python3 (O_DIRECTORY/O_NOFOLLOW/dir_fd) for
# untrusted extension reads and fails closed when unavailable.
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

# Shared jq manifest & prompt-bundle validation definitions.
# Rejects BOTH C0 (U+0000-U+001F) and C1 (U+007F-U+009F, including U+009B CSI)
# across all manifest strings and escapes control characters in diagnostics.
_OCTO_EXT_JQ_VALIDATOR_DEFS='
def no_ctrl:
    (type == "string") and (([explode[] | select(. < 32 or (. >= 127 and . <= 159))] | length) == 0);
def sanitize_ctrl:
    explode
    | map(
        if (. < 32 or (. >= 127 and . <= 159)) then
            "\\u" + (
                [(. / 4096 | floor), ((. / 256 | floor) % 16), ((. / 16 | floor) % 16), (. % 16)]
                | map("0123456789abcdef"[.:.+1])
                | join("")
            )
        else
            [.] | implode
        end
    )
    | join("");
def sanitize_token:
    tojson | sanitize_ctrl;
def kebab:
    no_ctrl and (test("\\n") | not) and test("\\A[a-z0-9][a-z0-9-]{1,62}\\z");
def semver:
    no_ctrl and (test("\\n") | not) and test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?\\z");
def safe_str($min; $max):
    no_ctrl and ((length >= $min) and (length <= $max));
def allowed_keys($allowed):
    ((keys - $allowed) | length) == 0;
def bad_keys($allowed):
    (keys - $allowed) | map(sanitize_token) | join(", ");
def valid_hint:
    (. == "claude" or . == "codex" or . == "agy" or . == "perplexity" or . == "any");
def valid_cap:
    (. == "review" or . == "research" or . == "implement" or . == "debate");
def valid_relpath:
    safe_str(1; 256)
    and (startswith("/") | not)
    and (endswith("/") | not)
    and (contains("\\") | not)
    and (contains("//") | not)
    and (test("(^|/)\\.\\.($|/)") | not)
    and (test("(^|/)\\.$") | not);
def validate_bundle:
    if (.manifest_ok != true) then
        (.manifest_error // "malformed JSON")
    else
        (.prompts // {}) as $prompts
        | (.manifest)
        | if type != "object" then
            "top-level JSON value must be an object"
          elif (allowed_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"]) | not) then
            "unknown top-level field(s): " + bad_keys(["schema_version", "id", "name", "version", "description", "perspectives", "providers"])
          elif (.schema_version != "1.0") then
            "schema_version must be \"1.0\""
          elif ((has("id") | not) or (.id | kebab | not)) then
            "id must be a kebab-case string matching ^[a-z0-9][a-z0-9-]{1,62}$"
          elif ((has("name") | not) or (.name | safe_str(1; 100) | not)) then
            "name must be a non-empty string (1-100 chars) without C0/C1 control characters"
          elif ((has("version") | not) or (.version | semver | not)) then
            "version must be a valid SemVer 2.0.0 string"
          elif ((has("description") | not) or (.description | safe_str(1; 300) | not)) then
            "description must be a non-empty string (1-300 chars) without C0/C1 control characters"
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
                        "perspective name must be a non-empty string (1-100 chars) without C0/C1 control characters"
                    elif ((has("focus") | not) or (.focus | safe_str(1; 300) | not)) then
                        "perspective focus must be a non-empty string (1-300 chars) without C0/C1 control characters"
                    elif ((has("role") | not) or (.role | safe_str(1; 120) | not)) then
                        "perspective role must be a non-empty string (1-120 chars) without C0/C1 control characters"
                    elif (has("provider_hint") and (.provider_hint | valid_hint | not)) then
                        "perspective provider_hint must be one of claude|codex|agy|perplexity|any"
                    elif (has("prompt_file") and (.prompt_file | valid_relpath | not)) then
                        "perspective prompt_file must be a safe relative path without .. traversal, leading /, or C0/C1 control characters"
                    elif (has("prompt_file") and (($prompts[.prompt_file].ok // false) | not)) then
                        "prompt_file missing, symlinked, or not a regular file: " + (.prompt_file | sanitize_token)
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
                        "provider name must be a non-empty string (1-100 chars) without C0/C1 control characters"
                    elif ((has("capabilities") | not) or (.capabilities | type != "array") or (.capabilities | length < 1)) then
                        "provider capabilities must be a non-empty array"
                    elif ((.capabilities | all(valid_cap)) | not) then
                        "provider capabilities must contain only review|research|implement|debate"
                    elif ((.capabilities | length) != (.capabilities | unique | length)) then
                        "provider capabilities must be unique"
                    elif ((has("command_hint") | not) or (.command_hint | safe_str(1; 256) | not)) then
                        "provider command_hint must be a non-empty string (1-256 chars) without C0/C1 control characters"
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
    end;
'

# Return the last discovery pass's count of invalid skipped manifests.
octo_extensions_skipped_count() {
    printf '%s\n' "${OCTOPUS_EXTENSIONS_SKIPPED_COUNT:-0}"
}

# Sanitize untrusted values (paths, keys, IDs) before emitting stderr diagnostics
# so raw C0 (U+0000-U+001F) and C1 (U+007F-U+009F) control bytes never reach stderr.
_octo_ext_sanitize_diag() {
    local raw="${1:-}"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$raw" | jq -Rsr '
            explode
            | map(
                if (. < 32 or (. >= 127 and . <= 159)) then
                    "\\u" + (
                        [(. / 4096 | floor), ((. / 256 | floor) % 16), ((. / 16 | floor) % 16), (. % 16)]
                        | map("0123456789abcdef"[.:.+1])
                        | join("")
                    )
                else
                    [.] | implode
                end
            )
            | join("")
        ' 2>/dev/null && return 0
    fi
    printf '%s' "$raw" | LC_ALL=C tr -cd '\040-\176'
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
# Requires a descriptor-capable python3 (O_DIRECTORY/O_NOFOLLOW/dir_fd) and
# fails closed whenever unavailable (no check-then-open fallback).
#
# Usage: _octo_ext_read_contained_file <root_dir> <rel_path> <max_bytes> [reject|truncate]
# Exit codes:
#   0 = regular file contained under root_dir read completely (<= max_bytes)
#   2 = file exceeded max_bytes and mode="truncate"; exact first max_bytes written
#   1 = rejected or descriptor-capable python3 unavailable (fail-closed)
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
        printf 'safe read failed: invalid max_bytes: %s\n' "$(_octo_ext_sanitize_diag "$max_bytes")" >&2
        return 1
    fi

    if [[ "$mode" != "reject" && "$mode" != "truncate" ]]; then
        printf 'safe read failed: invalid read mode: %s\n' "$(_octo_ext_sanitize_diag "$mode")" >&2
        return 1
    fi

    if ! _octo_ext_validate_relpath "$rel_path"; then
        printf 'safe read failed: unsafe relative path: %s\n' "$(_octo_ext_sanitize_diag "$rel_path")" >&2
        return 1
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        printf 'safe read failed: descriptor-capable python3 is required (fail-closed)\n' >&2
        return 1
    fi

    python3 - "$root_dir" "$rel_path" "$max_bytes" "$mode" <<'PY'
import errno
import os
import stat
import sys


def sanitize_diag(value):
    out = []
    for ch in str(value):
        cp = ord(ch)
        if cp < 32 or (127 <= cp <= 159) or (0xD800 <= cp <= 0xDFFF):
            out.append("\\u%04x" % cp)
        else:
            out.append(ch)
    return "".join(out)


def fail(msg):
    sys.stderr.write("safe read failed: " + sanitize_diag(msg) + "\n")
    sys.exit(1)


def is_symlink_open_error(exc, name, dir_fd=None):
    if exc.errno == errno.ELOOP:
        return True
    if exc.errno == errno.ENOTDIR:
        try:
            st = os.lstat(name, dir_fd=dir_fd) if dir_fd is not None else os.lstat(name)
            return stat.S_ISLNK(st.st_mode)
        except OSError:
            return False
    return False


if (
    not hasattr(os, "O_DIRECTORY")
    or not hasattr(os, "O_NOFOLLOW")
    or os.open not in getattr(os, "supports_dir_fd", set())
):
    fail("descriptor-capable python3 (O_DIRECTORY/O_NOFOLLOW/dir_fd) is required (fail-closed)")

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
if any((ord(c) < 32 or (127 <= ord(c) <= 159) or (0xD800 <= ord(c) <= 0xDFFF)) for c in rel_path):
    fail("control or surrogate character in relative path")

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
        if is_symlink_open_error(exc, root_dir):
            fail("root directory must not be a symlink: " + root_dir)
        fail("cannot open root directory: " + root_dir)

    for seg in segments[:-1]:
        try:
            next_dfd = os.open(seg, dir_flags, dir_fd=dfd)
        except (UnicodeEncodeError, ValueError, OSError) as exc:
            if isinstance(exc, OSError) and is_symlink_open_error(exc, seg, dir_fd=dfd):
                fail("symlink rejected in path: " + rel_path)
            fail("cannot open directory segment: " + rel_path)
        os.close(dfd)
        dfd = next_dfd

    try:
        fd = os.open(segments[-1], file_flags, dir_fd=dfd)
    except (UnicodeEncodeError, ValueError, OSError) as exc:
        if isinstance(exc, OSError) and exc.errno == errno.ELOOP:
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

# Single-anchor single-read descriptor tool for both single-manifest validation
# ("read-single") and full discovery + prompt snapshot capture ("scan-roots").
# Anchors directory fds with O_RDONLY|O_DIRECTORY|O_NOFOLLOW and reads each
# manifest and all declared bounded prompt files in ONE pass (zero reopen).
# Fails closed whenever descriptor-capable python3 is unavailable.
_octo_ext_anchored_snapshot_reader() {
    local op="${1:-}"
    local fail_prefix="octo_extensions_discover"
    if [[ "$op" == "read-single" ]]; then
        fail_prefix="invalid manifest"
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        printf '%s: descriptor-capable python3 is required (fail-closed)\n' "$fail_prefix" >&2
        return 1
    fi

    python3 - "$@" <<'PY'
import errno
import json
import os
import stat
import sys


def sanitize_diag(value):
    out = []
    for ch in str(value):
        cp = ord(ch)
        if cp < 32 or (127 <= cp <= 159) or (0xD800 <= cp <= 0xDFFF):
            out.append("\\u%04x" % cp)
        else:
            out.append(ch)
    return "".join(out)


def is_symlink_open_error(exc, name, dir_fd=None):
    if exc.errno == errno.ELOOP:
        return True
    if exc.errno == errno.ENOTDIR:
        try:
            st = os.lstat(name, dir_fd=dir_fd) if dir_fd is not None else os.lstat(name)
            return stat.S_ISLNK(st.st_mode)
        except OSError:
            return False
    return False


MAX_MANIFEST_JSON_DEPTH = 64


def has_surrogate_str(value):
    return any(0xD800 <= ord(ch) <= 0xDFFF for ch in value)


def inspect_json_safety(value, max_depth=MAX_MANIFEST_JSON_DEPTH):
    stack = [(value, 0)]
    while stack:
        cur, depth = stack.pop()
        if depth > max_depth:
            return "excessive JSON nesting depth"
        if isinstance(cur, str):
            if has_surrogate_str(cur):
                return "unpaired UTF-16 surrogate"
        elif isinstance(cur, list):
            next_depth = depth + 1
            if next_depth > max_depth:
                return "excessive JSON nesting depth"
            for item in cur:
                stack.append((item, next_depth))
        elif isinstance(cur, dict):
            next_depth = depth + 1
            if next_depth > max_depth:
                return "excessive JSON nesting depth"
            for k, v in cur.items():
                if isinstance(k, str) and has_surrogate_str(k):
                    return "unpaired UTF-16 surrogate"
                stack.append((v, next_depth))
    return None


def reject_json_constant(token):
    raise ValueError("non-standard JSON constant: " + token)


def parse_safe_relpath(rel_path):
    if not isinstance(rel_path, str) or not rel_path or len(rel_path) > 256:
        return None
    if rel_path.startswith("/") or rel_path.endswith("/") or "\\" in rel_path or "//" in rel_path:
        return None
    if any(
        (ord(ch) < 32 or (127 <= ord(ch) <= 159) or (0xD800 <= ord(ch) <= 0xDFFF))
        for ch in rel_path
    ):
        return None
    raw_segments = rel_path.split("/")
    segments = []
    for idx, seg in enumerate(raw_segments):
        if seg in ("", ".."):
            return None
        if seg == ".":
            if idx == len(raw_segments) - 1:
                return None
            continue
        segments.append(seg)
    return segments if segments else None


def read_fd_bounded(fd, max_bytes):
    target = max_bytes + 1
    chunks = []
    total = 0
    while total < target:
        chunk = os.read(fd, target - total)
        if not chunk:
            break
        chunks.append(chunk)
        total += len(chunk)
    return b"".join(chunks)


def read_prompt_from_ext_fd(ext_fd, rel_path, max_bytes, dir_flags, file_flags):
    segments = parse_safe_relpath(rel_path)
    if segments is None:
        return {"ok": False, "text": None, "truncated": False, "error": "unsafe prompt_file path"}

    cur_fd = ext_fd
    opened_intermediate = False
    fd = -1
    try:
        for seg in segments[:-1]:
            try:
                next_fd = os.open(seg, dir_flags, dir_fd=cur_fd)
            except (UnicodeEncodeError, ValueError, OSError):
                return {"ok": False, "text": None, "truncated": False, "error": "cannot open prompt directory"}
            if opened_intermediate:
                os.close(cur_fd)
            cur_fd = next_fd
            opened_intermediate = True

        try:
            fd = os.open(segments[-1], file_flags, dir_fd=cur_fd)
        except (UnicodeEncodeError, ValueError, OSError):
            return {"ok": False, "text": None, "truncated": False, "error": "cannot open prompt file"}

        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return {"ok": False, "text": None, "truncated": False, "error": "prompt is not a regular file"}

        data = read_fd_bounded(fd, max_bytes)
        truncated = len(data) > max_bytes
        if truncated:
            data = data[:max_bytes]
        text = data.decode("utf-8", errors="replace")
        return {"ok": True, "text": text, "truncated": truncated, "error": None}
    finally:
        if fd >= 0:
            os.close(fd)
        if opened_intermediate and cur_fd >= 0:
            os.close(cur_fd)


def read_prompts_for_manifest(ext_fd, manifest_obj, max_prompt_bytes, dir_flags, file_flags):
    prompts = {}
    if isinstance(manifest_obj, dict) and isinstance(manifest_obj.get("perspectives"), list):
        seen_pf = set()
        for persp in manifest_obj["perspectives"]:
            if isinstance(persp, dict):
                pf = persp.get("prompt_file")
                if isinstance(pf, str) and pf != "" and pf not in seen_pf:
                    seen_pf.add(pf)
                    prompts[pf] = read_prompt_from_ext_fd(
                        ext_fd, pf, max_prompt_bytes, dir_flags, file_flags
                    )
    return prompts


def open_discovery_root(path, is_project, dir_flags):
    if not path:
        return (-1, None, None)

    trimmed = path if path == "/" else path.rstrip("/")
    if not trimmed:
        return (-1, None, None)

    if is_project and not trimmed.startswith("/"):
        segments = parse_safe_relpath(trimmed)
        if segments is None:
            return (-1, None, None)
        cur_fd = -1
        try:
            cur_fd = os.open(".", dir_flags)
            for seg in segments:
                next_fd = os.open(seg, dir_flags, dir_fd=cur_fd)
                os.close(cur_fd)
                cur_fd = next_fd
            st = os.fstat(cur_fd)
            real_root = os.path.realpath(trimmed)
            real_pwd = os.path.realpath(".")
            pwd_prefix = "/" if real_pwd == "/" else real_pwd.rstrip("/") + "/"
            if not real_root.startswith(pwd_prefix):
                os.close(cur_fd)
                return (-1, None, None)
            real_st = os.stat(real_root)
            if (real_st.st_dev, real_st.st_ino) != (st.st_dev, st.st_ino):
                os.close(cur_fd)
                return (-1, None, None)
            return (cur_fd, real_root, (st.st_dev, st.st_ino))
        except OSError:
            if cur_fd >= 0:
                os.close(cur_fd)
            return (-1, None, None)

    fd = -1
    try:
        fd = os.open(trimmed, dir_flags)
        st = os.fstat(fd)
        real_root = os.path.realpath(trimmed)
        real_st = os.stat(real_root)
        if (real_st.st_dev, real_st.st_ino) != (st.st_dev, st.st_ino):
            os.close(fd)
            return (-1, None, None)
        return (fd, real_root, (st.st_dev, st.st_ino))
    except OSError:
        if fd >= 0:
            os.close(fd)
        return (-1, None, None)


def main():
    if len(sys.argv) < 2:
        sys.stderr.write("octo_extensions_discover: missing reader operation\n")
        sys.exit(1)

    op = sys.argv[1]
    prefix = "invalid manifest" if op == "read-single" else "octo_extensions_discover"

    def fail(msg):
        sys.stderr.write(prefix + ": " + sanitize_diag(msg) + "\n")
        sys.exit(1)

    if (
        not hasattr(os, "O_DIRECTORY")
        or not hasattr(os, "O_NOFOLLOW")
        or os.open not in getattr(os, "supports_dir_fd", set())
        or (op == "scan-roots" and os.listdir not in getattr(os, "supports_fd", set()))
    ):
        fail("descriptor-capable python3 (O_DIRECTORY/O_NOFOLLOW/dir_fd) is required (fail-closed)")

    dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    file_flags = (
        os.O_RDONLY
        | os.O_NOFOLLOW
        | getattr(os, "O_NONBLOCK", 0)
        | getattr(os, "O_CLOEXEC", 0)
    )

    if op == "read-single":
        if len(sys.argv) != 6:
            fail("invalid arguments")
        manifest_path = sys.argv[2]
        discovery_root = sys.argv[3]
        try:
            max_manifest_bytes = int(sys.argv[4])
            max_prompt_bytes = int(sys.argv[5])
        except ValueError:
            fail("invalid byte limit")
        if max_manifest_bytes < 0 or max_prompt_bytes < 0:
            fail("invalid byte limit")

        if not manifest_path:
            fail("manifest path is required")
        if manifest_path.endswith("/"):
            fail("not a regular file: " + manifest_path)

        ext_root_raw = os.path.dirname(manifest_path) or "."
        manifest_base = os.path.basename(manifest_path)
        if manifest_base in ("", ".", ".."):
            fail("not a regular file: " + manifest_path)

        disc_fd = -1
        ext_fd = -1
        mfd = -1
        try:
            try:
                ext_lstat = os.lstat(ext_root_raw)
            except OSError:
                fail("extension directory not found: " + ext_root_raw)

            if stat.S_ISLNK(ext_lstat.st_mode):
                fail("extension directory must not be a symlink: " + ext_root_raw)
            if not stat.S_ISDIR(ext_lstat.st_mode):
                fail("extension directory not found: " + ext_root_raw)

            if discovery_root:
                try:
                    disc_fd = os.open(discovery_root, dir_flags)
                except OSError as exc:
                    if is_symlink_open_error(exc, discovery_root):
                        fail("discovery root must not be a symlink: " + discovery_root)
                    fail("cannot resolve discovery root: " + discovery_root)

                real_disc = os.path.realpath(discovery_root)
                real_ext = os.path.realpath(ext_root_raw)
                disc_prefix = "/" if real_disc == "/" else real_disc.rstrip("/") + "/"
                if not real_ext.startswith(disc_prefix) or real_ext == real_disc:
                    fail("extension directory escapes discovery root: " + ext_root_raw)

                abs_disc = os.path.abspath(discovery_root).rstrip("/")
                abs_ext = os.path.abspath(ext_root_raw).rstrip("/")
                abs_prefix = "/" if abs_disc == "" else abs_disc + "/"
                if abs_ext.startswith(abs_prefix):
                    rel_ext = abs_ext[len(abs_prefix):]
                else:
                    rel_ext = os.path.relpath(real_ext, real_disc)

                ext_segments = parse_safe_relpath(rel_ext)
                if ext_segments is None:
                    fail("extension directory escapes discovery root: " + ext_root_raw)

                cur_fd = disc_fd
                for seg in ext_segments:
                    try:
                        next_fd = os.open(seg, dir_flags, dir_fd=cur_fd)
                    except OSError as exc:
                        if is_symlink_open_error(exc, seg, dir_fd=cur_fd):
                            fail("extension directory must not be a symlink: " + ext_root_raw)
                        fail("extension directory not found: " + ext_root_raw)
                    if cur_fd != disc_fd:
                        os.close(cur_fd)
                    cur_fd = next_fd
                ext_fd = cur_fd

                ext_fst = os.fstat(ext_fd)
                if (ext_fst.st_dev, ext_fst.st_ino) != (ext_lstat.st_dev, ext_lstat.st_ino):
                    fail("extension directory changed during validation: " + ext_root_raw)
            else:
                try:
                    ext_fd = os.open(ext_root_raw, dir_flags)
                except OSError as exc:
                    if is_symlink_open_error(exc, ext_root_raw):
                        fail("extension directory must not be a symlink: " + ext_root_raw)
                    fail("extension directory not found: " + ext_root_raw)

            try:
                mfd = os.open(manifest_base, file_flags, dir_fd=ext_fd)
            except OSError as exc:
                if exc.errno == errno.ELOOP:
                    fail("symlink rejected: " + manifest_path)
                if exc.errno == errno.ENOENT:
                    fail("file not found: " + manifest_path)
                fail("cannot safely read: " + manifest_path)

            mst = os.fstat(mfd)
            if not stat.S_ISREG(mst.st_mode):
                fail("not a regular file: " + manifest_path)

            raw_manifest = read_fd_bounded(mfd, max_manifest_bytes)
            os.close(mfd)
            mfd = -1

            if len(raw_manifest) > max_manifest_bytes:
                fail("manifest exceeds maximum size of %d bytes: %s" % (max_manifest_bytes, manifest_path))

            manifest_ok = False
            manifest_error = None
            manifest_obj = None
            prompts = {}

            try:
                manifest_text = raw_manifest.decode("utf-8")
                manifest_obj = json.loads(manifest_text, parse_constant=reject_json_constant)
                safety_err = inspect_json_safety(manifest_obj)
                if safety_err is not None:
                    manifest_obj = None
                    manifest_error = "malformed JSON: " + safety_err
                else:
                    manifest_ok = True
            except (UnicodeDecodeError, json.JSONDecodeError, ValueError, RecursionError) as exc:
                manifest_obj = None
                if isinstance(exc, RecursionError):
                    manifest_error = "malformed JSON: excessive JSON nesting depth"
                else:
                    manifest_error = "malformed JSON"

            if manifest_ok:
                try:
                    prompts = read_prompts_for_manifest(
                        ext_fd, manifest_obj, max_prompt_bytes, dir_flags, file_flags
                    )
                except (UnicodeEncodeError, ValueError, OSError):
                    manifest_ok = False
                    manifest_obj = None
                    manifest_error = "invalid prompt_file path"
                    prompts = {}

            bundle = {
                "manifest_ok": manifest_ok,
                "manifest_error": manifest_error,
                "manifest": manifest_obj,
                "prompts": prompts,
            }
            sys.stdout.write(json.dumps(bundle, ensure_ascii=True) + "\n")
        finally:
            if mfd >= 0:
                os.close(mfd)
            if ext_fd >= 0 and ext_fd != disc_fd:
                os.close(ext_fd)
            if disc_fd >= 0:
                os.close(disc_fd)
        return

    if op == "scan-roots":
        if len(sys.argv) != 6:
            fail("invalid arguments")
        user_dir = sys.argv[2]
        project_dir = sys.argv[3]
        try:
            max_manifest_bytes = int(sys.argv[4])
            max_prompt_bytes = int(sys.argv[5])
        except ValueError:
            fail("invalid byte limit")
        if max_manifest_bytes < 0 or max_prompt_bytes < 0:
            fail("invalid byte limit")

        user_fd = -1
        project_fd = -1
        try:
            user_fd, user_real, user_key = open_discovery_root(user_dir, False, dir_flags)
            project_fd, project_real, project_key = open_discovery_root(project_dir, True, dir_flags)

            roots = []
            # Scan user-global first, then project-local so project overrides user by id.
            # Avoid scanning the same physical directory twice when PWD == HOME.
            if user_fd >= 0 and (project_fd < 0 or user_key != project_key):
                roots.append(("user", user_fd, user_real))
            if project_fd >= 0:
                roots.append(("project", project_fd, project_real))

            candidates = []
            fs_skipped = 0

            for scope, root_fd, real_root in roots:
                try:
                    entries = sorted(os.listdir(root_fd))
                except OSError:
                    continue

                for entry_name in entries:
                    if not entry_name or entry_name.startswith("."):
                        continue

                    ext_fd = -1
                    mfd = -1
                    try:
                        try:
                            ext_fd = os.open(entry_name, dir_flags, dir_fd=root_fd)
                        except OSError as exc:
                            if is_symlink_open_error(exc, entry_name, dir_fd=root_fd):
                                # Never open/read symlinked extension dir; only count as
                                # skipped if it points to a dir with a manifest entry.
                                try:
                                    target_dir = os.path.join(real_root, entry_name)
                                    target_manifest = os.path.join(target_dir, "octopus-extension.json")
                                    if os.path.isdir(target_dir) and (
                                        os.path.exists(target_manifest)
                                        or os.path.islink(target_manifest)
                                    ):
                                        fs_skipped += 1
                                except OSError:
                                    pass
                            continue

                        try:
                            os.lstat("octopus-extension.json", dir_fd=ext_fd)
                        except OSError as exc:
                            if exc.errno == errno.ENOENT:
                                continue
                            fs_skipped += 1
                            continue

                        if has_surrogate_str(entry_name):
                            fs_skipped += 1
                            continue

                        try:
                            mfd = os.open("octopus-extension.json", file_flags, dir_fd=ext_fd)
                        except OSError:
                            fs_skipped += 1
                            continue

                        mst = os.fstat(mfd)
                        if not stat.S_ISREG(mst.st_mode):
                            fs_skipped += 1
                            continue

                        raw_manifest = read_fd_bounded(mfd, max_manifest_bytes)
                        os.close(mfd)
                        mfd = -1

                        if len(raw_manifest) > max_manifest_bytes:
                            fs_skipped += 1
                            continue

                        try:
                            manifest_text = raw_manifest.decode("utf-8")
                            manifest_obj = json.loads(
                                manifest_text, parse_constant=reject_json_constant
                            )
                        except (
                            UnicodeDecodeError,
                            json.JSONDecodeError,
                            ValueError,
                            RecursionError,
                        ):
                            fs_skipped += 1
                            continue

                        if inspect_json_safety(manifest_obj) is not None:
                            fs_skipped += 1
                            continue

                        try:
                            prompts = read_prompts_for_manifest(
                                ext_fd, manifest_obj, max_prompt_bytes, dir_flags, file_flags
                            )
                        except (UnicodeEncodeError, ValueError, OSError):
                            fs_skipped += 1
                            continue

                        ext_root_path = (
                            "/" + entry_name
                            if real_root == "/"
                            else real_root.rstrip("/") + "/" + entry_name
                        )
                        candidates.append(
                            {
                                "scope": scope,
                                "root": ext_root_path,
                                "manifest_path": ext_root_path + "/octopus-extension.json",
                                "manifest_ok": True,
                                "manifest_error": None,
                                "manifest": manifest_obj,
                                "prompts": prompts,
                            }
                        )
                    finally:
                        if mfd >= 0:
                            os.close(mfd)
                        if ext_fd >= 0:
                            os.close(ext_fd)

            sys.stdout.write(
                json.dumps({"candidates": candidates, "fs_skipped": fs_skipped}, ensure_ascii=True)
                + "\n"
            )
        finally:
            if project_fd >= 0:
                os.close(project_fd)
            if user_fd >= 0:
                os.close(user_fd)
        return

    fail("unknown reader operation: " + op)


if __name__ == "__main__":
    main()
PY
}

# Validate a single octopus-extension.json manifest file.
# Optional second argument discovery_root enforces extension dir containment
# strictly inside discovery_root via anchored O_DIRECTORY|O_NOFOLLOW traversal.
# Returns 0 if valid; returns 1 with a sanitized reason on stderr if invalid.
octo_extensions_validate_manifest() {
    local manifest_path="${1:-}"
    local discovery_root="${2:-}"
    local max_manifest_bytes="${OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES:-65536}"
    local max_prompt_bytes="${OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES:-16384}"
    local bundle_json jq_result safe_label

    if [[ -z "$manifest_path" ]]; then
        printf 'invalid manifest: manifest path is required\n' >&2
        return 1
    fi

    if [[ "$manifest_path" == */ ]]; then
        printf 'invalid manifest: not a regular file: %s\n' "$(_octo_ext_sanitize_diag "$manifest_path")" >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        printf 'invalid manifest: jq is required for validation\n' >&2
        return 1
    fi

    if [[ ! "$max_manifest_bytes" =~ ^[0-9]+$ || ! "$max_prompt_bytes" =~ ^[0-9]+$ ]]; then
        printf 'invalid manifest: invalid byte limit configuration\n' >&2
        return 1
    fi

    bundle_json="$(_octo_ext_anchored_snapshot_reader read-single "$manifest_path" "$discovery_root" "$max_manifest_bytes" "$max_prompt_bytes")" || return 1

    if [[ -z "$bundle_json" ]]; then
        printf 'invalid manifest: descriptor reader returned empty snapshot (fail-closed)\n' >&2
        return 1
    fi

    jq_result="$(jq -r "${_OCTO_EXT_JQ_VALIDATOR_DEFS} validate_bundle" <<< "$bundle_json" 2>/dev/null)" || {
        safe_label="$(_octo_ext_sanitize_diag "$manifest_path")"
        printf 'invalid manifest: validation failed for %s\n' "$safe_label" >&2
        return 1
    }

    if [[ "$jq_result" != "OK" ]]; then
        safe_label="$(_octo_ext_sanitize_diag "$manifest_path")"
        printf 'invalid manifest (%s): %s\n' "$safe_label" "$jq_result" >&2
        return 1
    fi

    return 0
}

# Internal single-anchor discovery + validation + bounded prompt snapshot pass.
# Emits {"extensions": [...], "skipped": N} where each perspective already
# carries its bounded _prompt_text and _prompt_truncated snapshot read from the
# SAME open extension fd (no second pathname reopen in get-perspective).
# Fails closed (nonzero + stderr diagnostic) when discovery dirs exist and a
# descriptor-capable python3 is unavailable.
_octo_ext_discover_snapshot() {
    local user_dir project_dir has_any_dir=false
    local max_manifest_bytes="${OCTOPUS_EXTENSIONS_MAX_MANIFEST_BYTES:-65536}"
    local max_prompt_bytes="${OCTOPUS_EXTENSIONS_MAX_PROMPT_BYTES:-16384}"
    local raw_scan scan_rc=0

    if ! command -v jq >/dev/null 2>&1; then
        printf '{"extensions":[],"skipped":0}\n'
        return 0
    fi

    user_dir="$(_octo_ext_user_dir)"
    project_dir="$(_octo_ext_project_dir)"

    if [[ -n "$user_dir" && ( -e "$user_dir" || -L "$user_dir" ) ]]; then
        has_any_dir=true
    fi
    if [[ -n "$project_dir" && ( -e "$project_dir" || -L "$project_dir" ) ]]; then
        has_any_dir=true
    fi

    if [[ "$has_any_dir" != true ]]; then
        printf '{"extensions":[],"skipped":0}\n'
        return 0
    fi

    if [[ ! "$max_manifest_bytes" =~ ^[0-9]+$ || ! "$max_prompt_bytes" =~ ^[0-9]+$ ]]; then
        printf 'octo_extensions_discover: invalid byte limit configuration\n' >&2
        return 1
    fi

    raw_scan="$(_octo_ext_anchored_snapshot_reader scan-roots "$user_dir" "$project_dir" "$max_manifest_bytes" "$max_prompt_bytes")" || scan_rc=$?
    if [[ "$scan_rc" -ne 0 ]]; then
        return "$scan_rc"
    fi

    if [[ -z "$raw_scan" ]] || ! jq -e 'type == "object" and has("candidates")' <<< "$raw_scan" >/dev/null 2>&1; then
        printf 'octo_extensions_discover: descriptor reader returned invalid snapshot (fail-closed)\n' >&2
        return 1
    fi

    jq -c "${_OCTO_EXT_JQ_VALIDATOR_DEFS}"'
        . as $scan
        | ($scan.candidates // [])
        | reduce .[] as $cand (
            { valid: [], invalid: 0 };
            if ($cand | validate_bundle) == "OK" then
                ($cand.manifest) as $m
                | ($cand.prompts // {}) as $prompts
                | .valid += [{
                    schema_version: $m.schema_version,
                    id: $m.id,
                    name: $m.name,
                    version: $m.version,
                    description: $m.description,
                    scope: $cand.scope,
                    root: $cand.root,
                    manifest_path: $cand.manifest_path,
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
                                    ($cand.root + "/" + (.prompt_file | split("/") | map(select(. != ".")) | join("/")))
                                else
                                    null
                                end
                            ),
                            _prompt_text: (
                                if (.prompt_file // "") != "" then
                                    ($prompts[.prompt_file].text // "")
                                else
                                    null
                                end
                            ),
                            _prompt_truncated: (
                                if (.prompt_file // "") != "" then
                                    ($prompts[.prompt_file].truncated // false)
                                else
                                    false
                                end
                            )
                        }
                    ],
                    providers: ($m.providers // [])
                }]
            else
                .invalid += 1
            end
        )
        | {
            extensions: (
                .valid
                | reduce .[] as $item ({}; .[$item.id] = $item)
                | to_entries
                | sort_by(.key)
                | map(.value)
            ),
            skipped: (($scan.fs_skipped // 0) + .invalid)
        }
    ' <<< "$raw_scan" 2>/dev/null
}

# Print terminal-safe prompt text extracted from a perspective match JSON object.
# Strips ANSI OSC, DCS/SOS/PM/APC, CSI (7-bit & 8-bit U+009B), ESC sequences,
# and all remaining C0 (U+0000-U+001F) and C1 (U+007F-U+009F) control bytes
# except newline (\n) and horizontal tab (\t).
_octo_ext_print_safe_prompt_from_match() {
    if ! command -v python3 >/dev/null 2>&1; then
        printf 'octo_extensions_get_perspective: python3 is required for terminal-safe prompt output (fail-closed)\n' >&2
        return 1
    fi

    python3 -c '
import json
import re
import sys

_TERM_SEQ_RE = re.compile(
    r"(?:\x1b\]|\x9d)[^\x07\x1b\x9c]*(?:\x07|\x1b\\|\x9c)"
    r"|(?:\x1b[PX^_]|[\x90\x98\x9e\x9f])[^\x1b\x9c]*(?:\x1b\\|\x9c)"
    r"|(?:\x1b\[|\x9b)[\x30-\x3f]*[\x20-\x2f]*[\x40-\x7e]"
    r"|\x1b[\x20-\x2f]*[\x30-\x7e]"
)
_TERM_CTRL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")

obj = json.loads(sys.stdin.read())
text = obj.get("_prompt_text")
if isinstance(text, str):
    cleaned = _TERM_SEQ_RE.sub("", text)
    cleaned = _TERM_CTRL_RE.sub("", cleaned)
    sys.stdout.write(cleaned)
    sys.stdout.flush()
'
}

# Discover valid installed extensions across user-global and project-local dirs.
# Project-local extensions override user-global extensions with the same id
# unless disabled via OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true or
# PROJECT_EXTENSIONS_DIR="".
# Output is sorted deterministically by extension id.
# Degrades gracefully (exit 0, [] in --json, zero stderr) when directories are
# empty/missing; fails closed (exit nonzero, [] in --json, clear diagnostic)
# when discovery dirs exist and descriptor-capable python3 is unavailable.
octo_extensions_discover() {
    local json_mode=false
    local arg snapshot_json merged_json snap_rc=0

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

    snapshot_json="$(_octo_ext_discover_snapshot)" || snap_rc=$?
    if [[ "$snap_rc" -ne 0 ]]; then
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return "$snap_rc"
    fi

    OCTOPUS_EXTENSIONS_SKIPPED_COUNT="$(jq -r '.skipped // 0' <<< "$snapshot_json" 2>/dev/null || printf '0')"
    merged_json="$(jq '
        (.extensions // [])
        | map(.perspectives |= map(del(._prompt_text, ._prompt_truncated)))
    ' <<< "$snapshot_json" 2>/dev/null)" || merged_json="[]"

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
    local arg snapshot_json perspectives_json snap_rc=0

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

    snapshot_json="$(_octo_ext_discover_snapshot)" || snap_rc=$?
    if [[ "$snap_rc" -ne 0 ]]; then
        OCTOPUS_EXTENSIONS_SKIPPED_COUNT=0
        if [[ "$json_mode" == true ]]; then
            printf '[]\n'
        fi
        return "$snap_rc"
    fi

    OCTOPUS_EXTENSIONS_SKIPPED_COUNT="$(jq -r '.skipped // 0' <<< "$snapshot_json" 2>/dev/null || printf '0')"
    perspectives_json="$(jq '
        [
            (.extensions // [])[] | .perspectives[]? | {
                extension_id,
                id,
                name,
                focus,
                role,
                provider_hint,
                prompt_path
            }
        ] | sort_by(.id, .extension_id)
    ' <<< "$snapshot_json" 2>/dev/null)" || perspectives_json="[]"

    if [[ "$json_mode" == true ]]; then
        printf '%s\n' "$perspectives_json"
        return 0
    fi

    jq -r '.[] | "\(.id)\t\(.extension_id)\t\(.provider_hint)\t\(.name)\t\(.role)"' <<< "$perspectives_json" 2>/dev/null || true
    return 0
}

# Print metadata and safe bounded prompt text (max 16KB) for a custom perspective.
# Consumes the exact prompt snapshot captured during the single anchored
# discovery pass (zero second pathname reopen, zero TOCTOU).
# In plain-text mode, strips ANSI CSI/OSC/ESC and C0/C1 control characters
# (except \n and \t) before printing prompt text to stdout.
# Returns 1 if perspective_id is missing, not registered, or reader fails closed.
octo_extensions_get_perspective() {
    local json_mode=false
    local perspective_id=""
    local arg snapshot_json match snap_rc=0
    local ext_id p_id p_name p_focus p_role p_hint p_path has_prompt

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

    snapshot_json="$(_octo_ext_discover_snapshot)" || snap_rc=$?
    if [[ "$snap_rc" -ne 0 ]]; then
        OCTOPUS_EXTENSIONS_SKIPPED_COUNT=0
        return "$snap_rc"
    fi

    OCTOPUS_EXTENSIONS_SKIPPED_COUNT="$(jq -r '.skipped // 0' <<< "$snapshot_json" 2>/dev/null || printf '0')"
    match="$(jq -c --arg pid "$perspective_id" '
        [
            (.extensions // [])[] as $ext
            | ($ext.perspectives // [])[]
            | select(.id == $pid)
            | . + { _scope_rank: (if $ext.scope == "project" then 0 else 1 end) }
        ]
        | sort_by(._scope_rank, .extension_id)
        | .[0] // empty
    ' <<< "$snapshot_json" 2>/dev/null)"

    if [[ -z "$match" ]]; then
        printf 'octo_extensions_get_perspective: perspective not found: %s\n' "$(_octo_ext_sanitize_diag "$perspective_id")" >&2
        return 1
    fi

    if [[ "$json_mode" == true ]]; then
        jq '{
            extension_id: .extension_id,
            id: .id,
            name: .name,
            focus: .focus,
            role: .role,
            provider_hint: .provider_hint,
            prompt_path: .prompt_path,
            prompt_text: ._prompt_text,
            prompt_truncated: ._prompt_truncated
        }' <<< "$match"
        return 0
    fi

    ext_id="$(jq -r '.extension_id' <<< "$match")"
    p_id="$(jq -r '.id' <<< "$match")"
    p_name="$(jq -r '.name' <<< "$match")"
    p_focus="$(jq -r '.focus' <<< "$match")"
    p_role="$(jq -r '.role' <<< "$match")"
    p_hint="$(jq -r '.provider_hint' <<< "$match")"
    p_path="$(jq -r '.prompt_path // ""' <<< "$match")"
    has_prompt="$(jq -r 'if ._prompt_text != null then "true" else "false" end' <<< "$match")"

    printf 'id: %s\n' "$p_id"
    printf 'extension_id: %s\n' "$ext_id"
    printf 'name: %s\n' "$p_name"
    printf 'role: %s\n' "$p_role"
    printf 'focus: %s\n' "$p_focus"
    printf 'provider_hint: %s\n' "$p_hint"
    printf 'prompt_path: %s\n' "$(_octo_ext_sanitize_diag "$p_path")"
    if [[ "$has_prompt" == true ]]; then
        printf '%s\n' '---'
        _octo_ext_print_safe_prompt_from_match <<< "$match" || return 1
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
            printf 'Usage: %s {discover [--json]|list-perspectives [--json]|get-perspective [--json] <id>|validate <manifest_path> [discovery_root]}\n' "$0" >&2
            exit 1
            ;;
    esac
fi
