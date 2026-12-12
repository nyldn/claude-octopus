#!/usr/bin/env bash
# Opt-in per-suite fixture isolation (Bash 3.2 compatible). Source it after
# test-framework.sh (or with TEST_TMP_DIR/TMPDIR set), then:
#
#   fixture_isolate                  # private HOME, XDG, TMPDIR, mock PATH,
#                                    # workspace, logs and reports
#   fixture_mock_command NAME BODY   # executable stub on the mock PATH
#   fixture_template_seal DIR        # freeze a shared read-only template
#   fixture_template_clone DIR DEST  # writable copy; the template is untouched
#
# fixture_isolate exports FIXTURE_ROOT, FIXTURE_WORKSPACE, FIXTURE_LOGS,
# FIXTURE_REPORTS and FIXTURE_MOCK_BIN. Everything lives under one root that
# the framework's TEST_TMP_DIR cleanup removes.

# An indexed array, so a caller's IFS cannot merge entries and skip a check.
_FIXTURE_SUBDIRS=(home tmp xdg xdg/config xdg/cache xdg/state workspace logs reports mock-bin)

# Refuse a fixture root whose existing parts are symlinks, non-directories or
# resolve outside the root (an absent part is fine; mkdir creates it).
_fixture_check_root() {
    local root="$1" phys sub
    phys="$(CDPATH='' cd -P -- "$root" && pwd -P)" || return 1
    if [[ "$phys" == *:* ]]; then
        echo "fixture_isolate: refusing root containing ':' (cannot be a PATH entry): $phys" >&2
        return 1
    fi
    for sub in "${_FIXTURE_SUBDIRS[@]}"; do
        if [[ -L "$root/$sub" ]] || { [[ -e "$root/$sub" ]] && { [[ ! -d "$root/$sub" ]] \
            || [[ "$(CDPATH='' cd -P -- "$root/$sub" && pwd -P)" != "$phys/$sub" ]]; }; }; then
            echo "fixture_isolate: refusing redirected or non-directory path: $root/$sub" >&2
            return 1
        fi
    done
}

# Remove every exact $1 entry from PATH.
_fixture_path_remove() {
    local p=":$PATH:"
    while [[ "$p" == *":$1:"* ]]; do p="${p//":$1:"/:}"; done
    p="${p#:}"
    PATH="${p%:}"
}

# Create and export an isolated environment under $1 (default
# $TEST_TMP_DIR/fixture, else a new directory in $TMPDIR).
fixture_isolate() {
    local root="${1:-}" base sub
    if [[ -z "$root" ]]; then
        if [[ -n "${TEST_TMP_DIR:-}" ]]; then
            root="$TEST_TMP_DIR/fixture"
        else
            base="${TMPDIR:-/tmp}"
            case "$base" in /*) ;; *) base="$(pwd -P)/$base" ;; esac
            root="$(mktemp -d "${base%/}/octo-fixture.XXXXXX")" || return 1
        fi
    fi
    case "$root" in /*) ;; *) root="$(pwd -P)/$root" ;; esac
    # Strip trailing slashes so -L sees a symlink passed as "link/".
    while [[ "$root" == */ && "$root" != / ]]; do root="${root%/}"; done
    if [[ "$root" == *:* ]]; then
        echo "fixture_isolate: refusing root containing ':' (cannot be a PATH entry): $root" >&2
        return 1
    fi
    if [[ -L "$root" ]]; then
        echo "fixture_isolate: refusing symlink: $root" >&2
        return 1
    fi
    if [[ -e "$root" && ! -d "$root" ]]; then
        echo "fixture_isolate: not a directory: $root" >&2
        return 1
    fi
    if [[ -d "$root" ]]; then _fixture_check_root "$root" || return 1; fi
    (umask 077 && for sub in "${_FIXTURE_SUBDIRS[@]}"; do mkdir -p "$root/$sub" || exit 1; done) \
        || return 1
    _fixture_check_root "$root" || return 1
    FIXTURE_ROOT="$root"
    FIXTURE_WORKSPACE="$root/workspace"
    FIXTURE_LOGS="$root/logs"
    FIXTURE_REPORTS="$root/reports"
    FIXTURE_MOCK_BIN="$root/mock-bin"
    HOME="$root/home"
    XDG_CONFIG_HOME="$root/xdg/config"
    XDG_CACHE_HOME="$root/xdg/cache"
    XDG_STATE_HOME="$root/xdg/state"
    TMPDIR="$root/tmp"
    # Drop the previous fixture's stubs so they cannot leak into this one.
    if [[ -n "${_FIXTURE_ISOLATION_MANAGED_MOCK_BIN:-}" \
          && "$_FIXTURE_ISOLATION_MANAGED_MOCK_BIN" != "$FIXTURE_MOCK_BIN" ]]; then
        _fixture_path_remove "$_FIXTURE_ISOLATION_MANAGED_MOCK_BIN"
    fi
    _FIXTURE_ISOLATION_MANAGED_MOCK_BIN="$FIXTURE_MOCK_BIN"
    case ":$PATH:" in
        *":$FIXTURE_MOCK_BIN:"*) ;;
        *) PATH="$FIXTURE_MOCK_BIN:$PATH" ;;
    esac
    export FIXTURE_ROOT FIXTURE_WORKSPACE FIXTURE_LOGS FIXTURE_REPORTS \
        FIXTURE_MOCK_BIN HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME \
        TMPDIR PATH
}

# Write an executable stub NAME whose body is $2 (a bash script fragment).
# The stub is built in a fresh temp file and renamed into place, so nothing is
# ever written or chmod-ed through an existing link.
fixture_mock_command() {
    local name="$1" body="${2:-exit 0}" target tmp
    if [[ -z "${FIXTURE_MOCK_BIN:-}" || -L "$FIXTURE_MOCK_BIN" || ! -d "$FIXTURE_MOCK_BIN" ]]; then
        echo "fixture_mock_command: call fixture_isolate first" >&2
        return 1
    fi
    case "$name" in
        ''|*/*|.|..) echo "fixture_mock_command: invalid name: $name" >&2; return 1 ;;
    esac
    target="$FIXTURE_MOCK_BIN/$name"
    if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
        echo "fixture_mock_command: refusing non-regular target: $target" >&2
        return 1
    fi
    tmp="$(mktemp "$FIXTURE_MOCK_BIN/.mock.XXXXXX")" || return 1
    if ! printf '#!/usr/bin/env bash\n%s\n' "$body" > "$tmp" || ! chmod 755 "$tmp" \
        || ! mv -f "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
}

# Make a template tree read-only so suites can share it without mutating it.
# Only call this on templates you created in a temporary directory.
fixture_template_seal() {
    local template="$1"
    [[ ! -L "$template" ]] || { echo "fixture_template_seal: refusing symlink: $template" >&2; return 1; }
    [[ -d "$template" ]] || { echo "fixture_template_seal: missing: $template" >&2; return 1; }
    chmod -R a-w "$template"
}

# Copy a (sealed) template into DEST, which must not exist and must not lie
# inside the template, and make the copy writable. The template is only read.
fixture_template_clone() {
    local template="$1" dest="$2" src base rest=""
    [[ ! -L "$template" ]] || { echo "fixture_template_clone: refusing symlink: $template" >&2; return 1; }
    [[ -d "$template" ]] || { echo "fixture_template_clone: missing: $template" >&2; return 1; }
    if [[ -e "$dest" || -L "$dest" ]]; then
        echo "fixture_template_clone: destination exists: $dest" >&2
        return 1
    fi
    src="$(CDPATH='' cd -P -- "$template" && pwd -P)" || return 1
    # Resolve the nearest existing ancestor physically; the rest is appended.
    base="$dest"
    case "$base" in /*) ;; *) base="$(pwd -P)/$base" ;; esac
    while [[ ! -d "$base" ]]; do
        rest="/${base##*/}$rest"
        base="${base%/*}"
        [[ -n "$base" ]] || base=/
    done
    case "$rest/" in
        */./*|*/../*) echo "fixture_template_clone: refusing dot segments: $dest" >&2; return 1 ;;
    esac
    base="$(CDPATH='' cd -P -- "$base" && pwd -P)" || return 1
    case "${base%/}$rest/" in
        "${src%/}"/*)
            echo "fixture_template_clone: destination is inside the template: $dest" >&2
            return 1
            ;;
    esac
    mkdir -p "$(dirname "$dest")" || return 1
    cp -R "$template" "$dest" || return 1
    chmod -R u+w "$dest"
}
