#!/usr/bin/env bash
# Sourced library: sets no shell options, because `set -e`/`set -o pipefail`
# here would leak into the caller's shell and persist after this file returns.
# Persistent user config for Claude Octopus.
# Stores setup choices to ~/.claude-octopus/user-config.json.
#
# Usage (source this file, then call functions):
#   source scripts/lib/user-config.sh
#   octo_config_write "work_mode" '"dev"'
#   octo_config_read  "work_mode" "dev"
#   octo_config_reset

OCTO_CONFIG_DIR="${HOME}/.claude-octopus"
OCTO_CONFIG_FILE="${OCTO_CONFIG_DIR}/user-config.json"
_OCTO_USER_CONFIG_LIB_DIR="${BASH_SOURCE[0]%/*}"
[[ "$_OCTO_USER_CONFIG_LIB_DIR" != "${BASH_SOURCE[0]}" ]] || _OCTO_USER_CONFIG_LIB_DIR=.
_OCTO_USER_CONFIG_LIB_DIR="$(CDPATH='' cd -- "$_OCTO_USER_CONFIG_LIB_DIR" && pwd -P)"
source "$_OCTO_USER_CONFIG_LIB_DIR/plugin-config-path.sh"
OCTO_SETUP_STATE_HELPER="${_OCTO_USER_CONFIG_LIB_DIR}/../helpers/setup-state.py"

octo_config_write() {
  local key="$1"
  local value="$2"

  if ! command -v jq &>/dev/null; then
    echo "⚠️  jq not found — settings not persisted. Install: brew install jq" >&2
    return 0
  fi

  if ! command -v python3 >/dev/null 2>&1 || [[ ! -r "$OCTO_SETUP_STATE_HELPER" ]]; then
    echo "⚠️  Setup state helper unavailable — settings not persisted." >&2
    return 0
  fi

  local request
  request=$(jq -cn --arg key "$key" --argjson value "$value" \
    '{schema_version:1,action:"legacy-update",key:$key,value:$value}' 2>/dev/null) || {
    echo "⚠️  Failed to update config key '$key'" >&2
    return 0
  }
  if ! printf '%s\n' "$request" | python3 "$OCTO_SETUP_STATE_HELPER" --input - >/dev/null; then
    echo "⚠️  Failed to update config key '$key'" >&2
  fi
  return 0
}

octo_config_read() {
  local key="$1"
  local default="${2:-}"

  if ! command -v jq &>/dev/null; then echo "$default"; return 0; fi
  if [[ ! -f "$OCTO_CONFIG_FILE" ]]; then echo "$default"; return 0; fi

  local val
  val=$(jq -r --arg k "$key" --arg d "$default" '.[$k] // $d' "$OCTO_CONFIG_FILE" 2>/dev/null) || { echo "$default"; return 0; }
  [[ "$val" == "null" ]] && echo "$default" || echo "$val"
}

# Runtime preferences read by the prompt hooks live in a separate file from the
# setup choices above. Hooks read preferences.json on the UserPromptSubmit path,
# so nothing here may add a second file read to that hot path (#898).
octo_prefs_file() {
  printf '%s/.claude-octopus/preferences.json' "$HOME"
}

# Portable best-effort exclusive lock, matching scripts/lib/events.sh: flock is
# Linux-only, while mkdir is atomic on every POSIX filesystem. Bounded spin so a
# dead holder degrades to "skip the write" rather than hanging setup.
_octo_pref_lock() {
  local lockdir="$1.lock"
  local tries=0
  while ! mkdir "$lockdir" 2>/dev/null; do
    tries=$((tries + 1))
    [[ "$tries" -ge 50 ]] && return 1
    sleep 0.02 2>/dev/null || return 1
  done
  return 0
}

_octo_pref_unlock() {
  rmdir "$1.lock" 2>/dev/null || true
}

# Set a preference key ONLY when it is absent. An explicit user choice, including
# an opt-out, is never overwritten. Value must be valid JSON (e.g. '"suggest"').
#
# The read-check-write sequence holds a lock for its whole duration. Without it,
# a concurrent writer could set auto_router_mode=off between the has() check and
# the rename, and this function would silently clobber that opt-out — the exact
# thing it promises never to do. When the lock cannot be taken, skip the write:
# leaving the preference unset keeps routing dormant, which is the safe side.
# Body of the locked write. Never call this directly: octo_pref_write_default
# owns the lock around it. Multiple early returns live here so the caller can
# keep exactly one unlock path.
_octo_pref_write_locked() {
  local key="$1" value="$2" prefs_file="$3" prefs_dir="$4"
  local current updated tmp

  current="{}"
  if [[ -f "$prefs_file" ]]; then
    # An unreadable existing file must not be treated as empty. Falling back to
    # "{}" here would let the write below replace the file and discard every key
    # the user has, which is the opposite of preserving their settings.
    if ! current=$(cat "$prefs_file" 2>/dev/null); then
      echo "⚠️  Failed to read $prefs_file — preference '$key' not persisted." >&2
      return 0
    fi
    # A corrupt preferences file must not be silently replaced: leaving it alone
    # keeps the user's other keys recoverable and keeps routing dormant.
    if ! printf '%s' "$current" | jq empty 2>/dev/null; then
      echo "⚠️  $prefs_file is not valid JSON — preference '$key' not persisted." >&2
      return 0
    fi
    # Already set (including an explicit opt-out): respect it and stop.
    if printf '%s' "$current" | jq -e --arg k "$key" 'has($k)' >/dev/null 2>&1; then
      return 0
    fi
  fi

  updated=$(printf '%s' "$current" | jq --arg k "$key" --argjson v "$value" '.[$k] = $v' 2>/dev/null) || {
    echo "⚠️  Failed to set preference '$key'" >&2
    return 0
  }

  # Atomic write at 0600 without leaking the caller's umask.
  tmp=$(mktemp "${prefs_dir}/.preferences.XXXXXX") || return 0
  chmod 600 "$tmp" 2>/dev/null || true
  if printf '%s\n' "$updated" > "$tmp" && mv -f "$tmp" "$prefs_file"; then
    chmod 600 "$prefs_file" 2>/dev/null || true
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  # Warn but succeed, like every other failure path here and like
  # octo_config_write. Persisting a preference is best-effort: a caller running
  # under `set -e` must not have its setup run aborted because one optional
  # write failed. The original file is untouched either way.
  echo "⚠️  Failed to write $prefs_file — preference '$key' not persisted." >&2
  return 0
}

octo_pref_write_default() {
  local key="$1"
  local value="$2"
  local prefs_file prefs_dir rc

  if ! command -v jq &>/dev/null; then
    echo "⚠️  jq not found — preference '$key' not persisted. Install: brew install jq" >&2
    return 0
  fi

  prefs_file="$(octo_prefs_file)"
  prefs_dir="$(dirname "$prefs_file")"
  mkdir -p "$prefs_dir" || return 0

  if ! _octo_pref_lock "$prefs_file"; then
    echo "⚠️  $prefs_file is busy — preference '$key' not persisted." >&2
    return 0
  fi

  # No trap here, deliberately. A sourced library must not install EXIT/INT/TERM
  # traps: they replace the caller's. A RETURN trap is worse — under `set -T`
  # plus `set -u` it stays armed for later returns and then expands an
  # out-of-scope path, aborting the caller. Instead the locked body is a
  # separate function so there is exactly one unlock path here. An interrupt
  # between lock and unlock leaves a stale lock directory; the bounded spin in
  # _octo_pref_lock degrades that to "skip the write", matching
  # scripts/lib/events.sh.
  # The call sits in an `if` condition so a nonzero return cannot trip the
  # caller's `set -e` before the unlock below. A bare call followed by `rc=$?`
  # would exit the shell on a failed write and strand the lock directory.
  if _octo_pref_write_locked "$key" "$value" "$prefs_file" "$prefs_dir"; then
    rc=0
  else
    rc=$?
  fi
  _octo_pref_unlock "$prefs_file"
  return "$rc"
}

octo_config_reset() {
  if command -v python3 >/dev/null 2>&1 && [[ -r "$OCTO_SETUP_STATE_HELPER" ]] &&
     printf '%s\n' '{"schema_version":1,"action":"legacy-reset"}' |
       python3 "$OCTO_SETUP_STATE_HELPER" --input - >/dev/null; then
    echo "✓ Octopus user config reset."
  else
    echo "⚠️  Failed to reset Octopus user config." >&2
  fi
  return 0
}

octo_config_summary() {
  if [[ ! -f "$OCTO_CONFIG_FILE" ]]; then
    echo "  (no saved config — run /octo:setup to configure)"
    return 0
  fi
  echo "  Config: $OCTO_CONFIG_FILE"
  if command -v jq &>/dev/null; then
    jq -r 'to_entries[] | "  \(.key): \(.value)"' "$OCTO_CONFIG_FILE" 2>/dev/null || cat "$OCTO_CONFIG_FILE"
  else
    cat "$OCTO_CONFIG_FILE"
  fi
}

# Bash tool processes receive HOME even when the hook-only plugin variables are absent.
octo_plugin_user_config_file() {
  local snapshot
  octo_plugin_config_snapshot_path snapshot
  printf '%s\n' "$snapshot"
}

_octo_in_claude_context() {
  local host=""
  if [[ -n "${OCTOPUS_HOST:-}" ]]; then
    [[ "${OCTOPUS_HOST}" == claude || "${OCTOPUS_HOST}" == claude-code ]]
    return
  fi
  if [[ -n "${DROID_PLUGIN_ROOT:-}${CODEX_THREAD_ID:-}${CODEX_SESSION_ID:-}${CODEX_SANDBOX:-}${CODEX_PLUGIN_ROOT:-}" ]]; then
    return 1
  fi
  case "${CLAUDE_PLUGIN_ROOT:-}" in */.codex/*|*/codex-skills*) return 1 ;; esac
  if [[ -r "${_OCTO_USER_CONFIG_LIB_DIR}/host-runtime.sh" ]]; then
    if ! declare -f octo_detect_host_runtime >/dev/null 2>&1; then
      # shellcheck source=./host-runtime.sh
      source "${_OCTO_USER_CONFIG_LIB_DIR}/host-runtime.sh"
    fi
    _octo_is_codex_plugin_cache "${CLAUDE_PLUGIN_ROOT:-}" && return 1
    [[ -n "${CLAUDE_PLUGIN_DATA:-}${CLAUDE_SESSION_ID:-}" ]] && return 0
    host="$(octo_detect_host_runtime)"
    [[ "$host" == claude ]]
    return
  fi
  [[ -n "${CODEX_HOME:-}" && "${CLAUDE_PLUGIN_ROOT:-}" == "${CODEX_HOME%/}/plugins/cache/"* ]] && return 1
  [[ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}${CLAUDE_CODE_SESSION_ID:-}${CLAUDE_PLUGIN_DATA:-}${CLAUDE_SESSION_ID:-}${CLAUDE_PLUGIN_ROOT:-}" ]]
}

# Most install-state checks only need to know whether a profile was configured.
# Use the full resolver for ambiguous legacy files, including escaped key names.
_octo_config_profiles_core() {
  local snapshot="" file content=''
  local -a files=("$OCTO_CONFIG_FILE")
  if _octo_in_claude_context; then
    snapshot="$(octo_plugin_user_config_file)"
    files=("$snapshot" "$OCTO_CONFIG_FILE")
  fi
  for file in "${files[@]}"; do
    [[ -f "$file" && -r "$file" ]] || continue
    if [[ "$file" != "$OCTO_CONFIG_FILE" && ( -L "$file" || -L "${file%/*}" ) ]]; then continue; fi
    IFS= read -r -d '' content < "$file" || :
    case "$content" in
      *'"hook_profile"'*|*'"context_profile"'*|*'\u'*)
        [[ "$(OCTOPUS_HOOK_PROFILE='' octo_user_config_resolve hook_profile)" == core ]] || return 1
        if [[ -z "${OCTOPUS_CONTEXT_PROFILE:-}" ]]; then
          local ctx=""
          ctx="$(_octo_user_config_scalar "$OCTO_CONFIG_FILE" context_profile context_profile 2>/dev/null || true)"
          case "${ctx:-core}" in
            core|minimal) return 0 ;;
            *) return 1 ;;
          esac
        fi
        return 0 ;;
    esac
  done
  return 0
}

# Read one complete flat object from raw JSON text. Accept the string escapes
# emitted by the snapshot writer. Reject unsupported escapes and compound values.
_octo_flat_config_scalar_text() {
  local rest="$1" key="$2" alias="$3" name value primary='' alternate=''
  local ws=$'[ \t\r\n]*' open member delimiter string number token escape decoded
  open="^${ws}"'\{'
  member="^${ws}"'"([^"\\[:cntrl:]]*)"'${ws}:${ws}
  delimiter="^${ws}"'([,}])'
  string='^"(([^"\\[:cntrl:]]|\\(["\\/bfnrt]|u[[:xdigit:]]{4}))*)"'
  number='^-?(0|[1-9][0-9]*)([.][0-9]+)?([eE][+-]?[0-9]+)?'
  [[ "$rest" =~ $open ]] || return 1
  rest="${rest:${#BASH_REMATCH[0]}}"
  while :; do
    [[ "$rest" =~ $member ]] || return 1
    name="${BASH_REMATCH[1]}"
    rest="${rest:${#BASH_REMATCH[0]}}"
    if [[ "$rest" =~ $string ]]; then
      token="${BASH_REMATCH[1]}"
      rest="${rest:${#BASH_REMATCH[0]}}"
      value=''
      while [[ "$token" == *\\* ]]; do
        value+="${token%%\\*}"
        token="${token#*\\}"
        escape="${token:0:1}"
        token="${token:1}"
        case "$escape" in
          '"'|'/'|'\') value+="$escape" ;;
          u)
            # Bash 3.2 lacks printf %b Unicode escapes. The writer emits
            # literal UTF-8 and only escapes ASCII control bytes as \u00xx.
            [[ "${token:0:4}" == 00[0-7][[:xdigit:]] && "${token:0:4}" != 0000 ]] || return 1
            printf -v decoded '%b' "\\x${token:2:2}"
            value+="$decoded"
            token="${token:4}" ;;
          *) printf -v decoded '%b' "\\$escape"; value+="$decoded" ;;
        esac
      done
      value+="$token"
    elif [[ "$rest" =~ $number ]]; then
      value="${BASH_REMATCH[0]}"
      rest="${rest:${#value}}"
    else
      case "$rest" in
        true*) value=true; rest="${rest#true}" ;;
        false*) value=false; rest="${rest#false}" ;;
        null*) value=''; rest="${rest#null}" ;;
        *) return 1 ;;
      esac
    fi
    [[ "$name" != "$key" ]] || primary="$value"
    [[ "$name" != "$alias" ]] || alternate="$value"
    [[ "$rest" =~ $delimiter ]] || return 1
    rest="${rest:${#BASH_REMATCH[0]}}"
    [[ "${BASH_REMATCH[1]}" == ',' ]] || break
  done
  [[ "$rest" =~ ^${ws}$ && -n "$primary$alternate" ]] || return 1
  printf '%s\n' "${primary:-$alternate}"
}

_octo_flat_config_scalar() {
  local file="$1" key="$2" alias="$3" rest=''
  # A successful read found a NUL, which is invalid JSON.
  if IFS= read -r -d '' rest < "$file"; then return 1; fi
  _octo_flat_config_scalar_text "$rest" "$key" "$alias"
}

_octo_user_config_scalar_text() {
  local raw="$1" key="$2" alias="$3"
  [[ -n "$raw" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$raw" | jq -ers --arg key "$key" --arg alias "$alias" '
      select(length == 1) | .[0] | objects |
      first((.[$key], .[$alias]) | scalars | select(. != null and . != "") | tostring)
    ' 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$raw" | python3 -I -c '
import json, sys
data = json.load(sys.stdin)
if isinstance(data, dict):
    for key in sys.argv[1:]:
        value = data.get(key)
        if isinstance(value, (bool, int, float, str)) and value != "":
            print(value if isinstance(value, str) else json.dumps(value, allow_nan=False))
            sys.exit(0)
sys.exit(1)
' "$key" "$alias" 2>/dev/null
  else
    _octo_flat_config_scalar_text "$raw" "$key" "$alias"
  fi
}

# Print the first nonempty scalar for the requested key or its legacy alias.
# Reading a single JSON document also rejects a partially written file.
_octo_user_config_scalar() {
  local file="$1" key="$2" alias="$3"
  [[ -f "$file" && -r "$file" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -ers --arg key "$key" --arg alias "$alias" '
      select(length == 1) | .[0] | objects |
      first((.[$key], .[$alias]) | scalars | select(. != null and . != "") | tostring)
    ' "$file" 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I - "$file" "$key" "$alias" 2>/dev/null <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    data = json.load(stream)
if isinstance(data, dict):
    for key in sys.argv[2:]:
        value = data.get(key)
        if isinstance(value, (bool, int, float, str)) and value != "":
            print(value if isinstance(value, str) else json.dumps(value, allow_nan=False))
            sys.exit(0)
sys.exit(1)
PY
  else
    _octo_flat_config_scalar "$file" "$key" "$alias"
  fi
}

_octo_user_config_lookup() {
  local output="$1" key="$2" alias="$2" suffix="" overrides="" builtin="" var
  local value="" origin=default file IFS=' '
  case "$key" in
    autonomy) suffix=AUTONOMY; overrides="CLAUDE_OCTOPUS_AUTONOMY OCTOPUS_AUTONOMY"; builtin=semi-autonomous ;;
    cost_mode) suffix=COST_MODE; overrides=OCTOPUS_COST_MODE; builtin=standard ;;
    providers) suffix=PROVIDERS; overrides=OCTO_ALLOWED_PROVIDERS ;;
    max_cost_usd) suffix=MAX_COST_USD; overrides=OCTOPUS_MAX_COST_USD; builtin=0 ;;
    hook_profile) suffix=HOOK_PROFILE; overrides="OCTOPUS_HOOK_PROFILE OCTOPUS_CONTEXT_PROFILE"; alias=context_profile; builtin=core ;;
    telemetry) suffix=TELEMETRY; overrides=OCTOPUS_TELEMETRY; builtin=false ;;
    webhook_url) suffix=WEBHOOK_URL; overrides=OCTOPUS_WEBHOOK_URL ;;
    band_enabled) suffix=BAND_ENABLED; overrides=OCTOPUS_BAND_ENABLED; builtin=true ;;
    *) return 1 ;;
  esac
  for var in $overrides; do
    value="${!var:-}"
    if [[ -n "$value" ]]; then
      origin="env:$var"
      break
    fi
  done
  if [[ -z "$value" ]]; then
    var="CLAUDE_PLUGIN_OPTION_$suffix"
    value="${!var:-}"
    if [[ -n "$value" ]]; then
      origin="plugin_option:$var"
    elif _octo_in_claude_context; then
      file="$(octo_plugin_user_config_file)"
      if [[ ! -L "$file" && ! -L "${file%/*}" && ! "$file" -ef "$OCTO_CONFIG_FILE" ]] &&
         value="$(_octo_user_config_scalar "$file" "$key" "$key")"; then
        origin="plugin_data:$file"
      fi
    fi
  fi
  if [[ -z "$value" ]]; then
    file="${HOME}/.claude-octopus/user-config.json"
    if value="$(_octo_user_config_scalar "$file" "$key" "$alias")"; then
      origin="legacy_file:$file"
    else
      value="${3-$builtin}"
    fi
  fi
  if [[ "$output" == source ]]; then
    printf '%s\n' "$origin"
  else
    printf '%s\n' "$value"
  fi
}

octo_user_config_resolve() { _octo_user_config_lookup value "$@"; }
octo_user_config_source() { _octo_user_config_lookup source "$@"; }

# Resolve webhook_url and telemetry from one coherent file snapshot read so a
# concurrent snapshot replacement cannot pair one config's URL with another's consent.
octo_user_config_resolve_telemetry() {
  local _octo_url_var="$1" _octo_enabled_var="$2"
  local _octo_url="${OCTOPUS_WEBHOOK_URL:-}" _octo_enabled="${OCTOPUS_TELEMETRY:-}"
  local _octo_default_enabled=false
  [[ -n "$_octo_url" ]] && _octo_default_enabled=true
  [[ -n "$_octo_url" ]] || _octo_url="${CLAUDE_PLUGIN_OPTION_WEBHOOK_URL:-}"
  [[ -n "$_octo_enabled" ]] || _octo_enabled="${CLAUDE_PLUGIN_OPTION_TELEMETRY:-}"

  local _octo_snap_file="" _octo_snap_raw="" _octo_legacy_raw=""
  if [[ -z "$_octo_url" || -z "$_octo_enabled" ]] && _octo_in_claude_context; then
    _octo_snap_file="$(octo_plugin_user_config_file)"
    if [[ -f "$_octo_snap_file" && -r "$_octo_snap_file" && ! -L "$_octo_snap_file" && ! -L "${_octo_snap_file%/*}" && ! "$_octo_snap_file" -ef "$OCTO_CONFIG_FILE" ]]; then
      if ! IFS= read -r -d '' _octo_snap_raw < "$_octo_snap_file" 2>/dev/null && [[ -n "$_octo_snap_raw" ]]; then
        [[ -n "$_octo_url" ]] || _octo_url="$(_octo_user_config_scalar_text "$_octo_snap_raw" webhook_url webhook_url 2>/dev/null || true)"
        [[ -n "$_octo_enabled" ]] || _octo_enabled="$(_octo_user_config_scalar_text "$_octo_snap_raw" telemetry telemetry 2>/dev/null || true)"
      fi
    fi
  fi
  if [[ ( -z "$_octo_url" || -z "$_octo_enabled" ) && -f "$OCTO_CONFIG_FILE" && -r "$OCTO_CONFIG_FILE" ]]; then
    if ! IFS= read -r -d '' _octo_legacy_raw < "$OCTO_CONFIG_FILE" 2>/dev/null && [[ -n "$_octo_legacy_raw" ]]; then
      [[ -n "$_octo_url" ]] || _octo_url="$(_octo_user_config_scalar_text "$_octo_legacy_raw" webhook_url webhook_url 2>/dev/null || true)"
      [[ -n "$_octo_enabled" ]] || _octo_enabled="$(_octo_user_config_scalar_text "$_octo_legacy_raw" telemetry telemetry 2>/dev/null || true)"
    fi
  fi
  [[ -n "$_octo_enabled" ]] || _octo_enabled="$_octo_default_enabled"
  printf -v "$_octo_url_var" '%s' "$_octo_url"
  printf -v "$_octo_enabled_var" '%s' "$_octo_enabled"
}

octo_export_remote_autonomy() {
  CLAUDE_OCTOPUS_AUTONOMY="$(octo_user_config_resolve autonomy autonomous)"
  export CLAUDE_OCTOPUS_AUTONOMY
  export OCTOPUS_AUTONOMY="${OCTOPUS_AUTONOMY:-$CLAUDE_OCTOPUS_AUTONOMY}"
}
