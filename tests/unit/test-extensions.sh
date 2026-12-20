#!/usr/bin/env bash
# Unit tests for Plugin-as-Platform Extension Points
# Covers schema validity, Bash 3.2 compatibility, shellcheck cleanliness,
# graceful degradation, discovery/override rules, prompt loading, and security boundaries.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Plugin Extension Points"

EXT_LIB="$PROJECT_ROOT/scripts/lib/extensions.sh"
EXT_SCHEMA="$PROJECT_ROOT/schemas/extension-manifest.schema.json"
EXT_DOC="$PROJECT_ROOT/docs/EXTENSION-POINTS.md"

# Isolate HOME and extension directories inside TEST_TMP_DIR.
ISOLATED_HOME="$TEST_TMP_DIR/home"
mkdir -p "$ISOLATED_HOME"
export HOME="$ISOLATED_HOME"
unset OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

cleanup_extensions_test() {
    rm -rf "$TEST_TMP_DIR"
}
after_all "cleanup_extensions_test"

# Helper to create a fresh sandbox root per test case.
make_sandbox() {
    local name="$1"
    local dir="$TEST_TMP_DIR/sandbox-${name}"
    rm -rf "$dir"
    mkdir -p "$dir"
    printf '%s\n' "$dir"
}

#==============================================================================
# Static Quality & Schema Tests
#==============================================================================

test_case "scripts/lib/extensions.sh is Bash 3.2 compliant (bash -n and no Bash 4+ constructs)"
if assert_file_exists "$EXT_LIB" "scripts/lib/extensions.sh must exist" &&
   bash -n "$EXT_LIB" &&
   ! grep -En '(^|[^#a-zA-Z0-9_])(declare[[:space:]]+-[a-zA-Z]*[An]|local[[:space:]]+-[a-zA-Z]*n|mapfile|readarray)\b' "$EXT_LIB" &&
   ! grep -En '\$\{[A-Za-z_][A-Za-z0-9_]*(\^\^|,,)' "$EXT_LIB"; then
    test_pass
else
    test_fail "scripts/lib/extensions.sh failed Bash 3.2 compliance check"
fi

test_case "scripts/lib/extensions.sh passes shellcheck -S warning with 0 warnings"
if command -v shellcheck >/dev/null 2>&1; then
    sc_out=""
    sc_rc=0
    sc_out="$(shellcheck -S warning "$EXT_LIB" 2>&1)" || sc_rc=$?
    if [[ "$sc_rc" -eq 0 && -z "$sc_out" ]]; then
        test_pass
    else
        test_fail "shellcheck reported warnings (exit $sc_rc): $sc_out"
    fi
else
    test_skip "shellcheck not installed"
fi

test_case "schemas/extension-manifest.schema.json is valid JSON matching Draft 2020-12 contract"
if assert_file_exists "$EXT_SCHEMA" "schemas/extension-manifest.schema.json must exist" &&
   jq empty "$EXT_SCHEMA" &&
   jq -e '
       .["$schema"] == "https://json-schema.org/draft/2020-12/schema"
       and .type == "object"
       and .additionalProperties == false
       and (.required | index("schema_version") != null)
       and (.required | index("id") != null)
       and (.required | index("name") != null)
       and (.required | index("version") != null)
       and (.required | index("description") != null)
       and .properties.schema_version.const == "1.0"
       and .["$defs"].kebabId.pattern == "^[a-z0-9][a-z0-9-]{1,62}$"
       and .["$defs"].perspective.additionalProperties == false
       and (.["$defs"].perspective.properties.provider_hint.enum == ["claude","codex","gemini","perplexity","any"])
       and .["$defs"].provider.additionalProperties == false
       and (.["$defs"].provider.properties.capabilities.items.enum == ["review","research","implement","debate"])
   ' "$EXT_SCHEMA" >/dev/null; then
    test_pass
else
    test_fail "schemas/extension-manifest.schema.json failed structural validation"
fi

test_case "scripts/lib/extensions.sh is source-guarded and idempotent when sourced twice"
# shellcheck source=/dev/null
if source "$EXT_LIB" && source "$EXT_LIB" && [[ "${_OCTOPUS_EXTENSIONS_LOADED:-}" == "true" ]]; then
    test_pass
else
    test_fail "scripts/lib/extensions.sh source guard did not behave idempotently"
fi

#==============================================================================
# Graceful Degradation Tests
#==============================================================================

test_case "graceful degradation when extension directories do not exist (empty [] and zero stderr)"
sb="$(make_sandbox missing-dirs)"
OCTOPUS_EXTENSIONS_DIR="$sb/no-user-ext"
PROJECT_EXTENSIONS_DIR="$sb/no-project-ext"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

err_file="$sb/stderr.log"
rc=0
out="$(octo_extensions_discover --json 2>"$err_file")" || rc=$?
err_text="$(cat "$err_file")"

p_rc=0
p_out="$(octo_extensions_list_perspectives --json 2>>"$err_file")" || p_rc=$?
err_text_after="$(cat "$err_file")"

if assert_exit_code 0 "$rc" "discover should exit 0 on missing dirs" &&
   assert_equals "[]" "$out" "discover --json should return [] on missing dirs" &&
   assert_equals "" "$err_text" "discover should emit zero stderr on missing dirs" &&
   assert_exit_code 0 "$p_rc" "list_perspectives should exit 0 on missing dirs" &&
   assert_equals "[]" "$p_out" "list_perspectives --json should return [] on missing dirs" &&
   assert_equals "" "$err_text_after" "list_perspectives should emit zero stderr on missing dirs"; then
    test_pass
fi

test_case "graceful degradation when extension directories exist but are empty"
sb="$(make_sandbox empty-dirs)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR" "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

err_file="$sb/stderr.log"
rc=0
out="$(octo_extensions_discover --json 2>"$err_file")" || rc=$?
err_text="$(cat "$err_file")"

if assert_exit_code 0 "$rc" "discover should exit 0 on empty dirs" &&
   assert_equals "[]" "$out" "discover --json should return [] on empty dirs" &&
   assert_equals "" "$err_text" "discover should emit zero stderr on empty dirs"; then
    test_pass
fi

#==============================================================================
# Discovery, Perspectives, Override, and Prompt Loading Tests
#==============================================================================

test_case "discovers valid extensions deterministically sorted by id and lists custom perspectives"
sb="$(make_sandbox valid-discovery)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts" "$OCTOPUS_EXTENSIONS_DIR/alpha-sec"
mkdir -p "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

cat > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts/terraform-infra.md" <<'EOF'
Inspect Terraform modules for destructive changes, wildcard IAM policies, and unpinned versions.
EOF

cat > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "terraform-ops",
  "name": "Terraform Operations",
  "version": "1.2.0",
  "description": "Infrastructure review perspective for Terraform plans and modules.",
  "perspectives": [
    {
      "id": "terraform-infra",
      "name": "Terraform Infrastructure Review",
      "focus": "State safety, IAM least privilege, and blast radius",
      "role": "Infrastructure Reviewer",
      "prompt_file": "prompts/terraform-infra.md",
      "provider_hint": "claude"
    }
  ],
  "providers": [
    {
      "id": "tf-plan-adapter",
      "name": "Terraform Plan Adapter",
      "capabilities": ["review"],
      "command_hint": "tf-plan-adapter --json"
    }
  ]
}
EOF

cat > "$OCTOPUS_EXTENSIONS_DIR/alpha-sec/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "alpha-sec",
  "name": "Alpha Security",
  "version": "0.1.0",
  "description": "Minimal security review perspective without custom prompt file.",
  "perspectives": [
    {
      "id": "alpha-threat",
      "name": "Alpha Threat Model",
      "focus": "Trust boundaries and privilege escalation",
      "role": "Security Architect"
    }
  ]
}
EOF

discovered="$(octo_extensions_discover --json)"
perspectives="$(octo_extensions_list_perspectives --json)"

ids_sorted="$(jq -r '[.[].id] | join(",")' <<< "$discovered")"
p_count="$(jq 'length' <<< "$perspectives")"
tf_ext_id="$(jq -r '.[] | select(.id == "terraform-infra") | .extension_id' <<< "$perspectives")"
tf_hint="$(jq -r '.[] | select(.id == "terraform-infra") | .provider_hint' <<< "$perspectives")"
tf_prompt_path="$(jq -r '.[] | select(.id == "terraform-infra") | .prompt_path' <<< "$perspectives")"
alpha_hint="$(jq -r '.[] | select(.id == "alpha-threat") | .provider_hint' <<< "$perspectives")"
alpha_prompt_path="$(jq -r '.[] | select(.id == "alpha-threat") | .prompt_path' <<< "$perspectives")"

if assert_equals "alpha-sec,terraform-ops" "$ids_sorted" "extensions must be sorted by id" &&
   assert_equals "2" "$p_count" "should list both registered perspectives" &&
   assert_equals "terraform-ops" "$tf_ext_id" "terraform-infra should link to terraform-ops" &&
   assert_equals "claude" "$tf_hint" "terraform-infra should preserve provider_hint" &&
   assert_file_exists "$tf_prompt_path" "resolved prompt_path must exist" &&
   assert_equals "any" "$alpha_hint" "omitted provider_hint should default to any" &&
   assert_equals "null" "$alpha_prompt_path" "omitted prompt_file should resolve prompt_path to null"; then
    test_pass
fi

test_case "project-local extension overrides user-global extension with the same id"
sb="$(make_sandbox override)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts" "$PROJECT_EXTENSIONS_DIR/terraform-ops/prompts"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

printf 'USER_GLOBAL_PROMPT\n' > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts/p.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "terraform-ops",
  "name": "User Terraform",
  "version": "1.0.0",
  "description": "User-global Terraform extension.",
  "perspectives": [
    {
      "id": "terraform-infra",
      "name": "User Terraform Review",
      "focus": "Generic Terraform checks",
      "role": "User Reviewer",
      "prompt_file": "prompts/p.md",
      "provider_hint": "codex"
    }
  ]
}
EOF

printf 'PROJECT_LOCAL_PROMPT\n' > "$PROJECT_EXTENSIONS_DIR/terraform-ops/prompts/p.md"
cat > "$PROJECT_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "terraform-ops",
  "name": "Project Terraform",
  "version": "2.0.0",
  "description": "Project-local Terraform override.",
  "perspectives": [
    {
      "id": "terraform-infra",
      "name": "Project Terraform Review",
      "focus": "Strict production Terraform checks",
      "role": "Project Reviewer",
      "prompt_file": "prompts/p.md",
      "provider_hint": "claude"
    }
  ]
}
EOF

discovered="$(octo_extensions_discover --json)"
ext_count="$(jq 'length' <<< "$discovered")"
ext_ver="$(jq -r '.[0].version' <<< "$discovered")"
ext_scope="$(jq -r '.[0].scope' <<< "$discovered")"
ext_name="$(jq -r '.[0].name' <<< "$discovered")"
got_prompt="$(octo_extensions_get_perspective terraform-infra)"

if assert_equals "1" "$ext_count" "duplicate extension id must deduplicate to 1" &&
   assert_equals "2.0.0" "$ext_ver" "project-local version must override user-global" &&
   assert_equals "project" "$ext_scope" "winning extension scope must be project" &&
   assert_equals "Project Terraform" "$ext_name" "winning extension name must come from project" &&
   assert_contains "$got_prompt" "PROJECT_LOCAL_PROMPT" "perspective prompt must load from project override" &&
   assert_not_contains "$got_prompt" "USER_GLOBAL_PROMPT" "user-global prompt must not leak"; then
    test_pass
fi

test_case "octo_extensions_get_perspective loads bounded prompt (max 16KB) and returns 1 when absent"
sb="$(make_sandbox get-perspective)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/big-ext/prompts" "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

# Create a 20000-byte prompt file (> 16384 byte cap) with a trailing sentinel beyond 16KB.
python3 - "$OCTOPUS_EXTENSIONS_DIR/big-ext/prompts/large.md" <<'PY'
import sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write("HEADER_LINE\n")
    f.write("A" * 19900)
    f.write("\nBEYOND_16KB_SENTINEL\n")
PY

cat > "$OCTOPUS_EXTENSIONS_DIR/big-ext/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "big-ext",
  "name": "Big Prompt Extension",
  "version": "1.0.0",
  "description": "Tests 16KB prompt truncation safety cap.",
  "perspectives": [
    {
      "id": "big-review",
      "name": "Big Review",
      "focus": "Bounded prompt enforcement",
      "role": "Reviewer",
      "prompt_file": "prompts/large.md",
      "provider_hint": "gemini"
    }
  ]
}
EOF

text_out="$(octo_extensions_get_perspective big-review)"
json_out="$(octo_extensions_get_perspective --json big-review)"
prompt_len="$(jq -r '.prompt_text | length' <<< "$json_out")"
prompt_trunc="$(jq -r '.prompt_truncated' <<< "$json_out")"

missing_rc=0
octo_extensions_get_perspective does-not-exist >/dev/null 2>&1 || missing_rc=$?

if assert_contains "$text_out" "id: big-review" "plain output should contain perspective id" &&
   assert_contains "$text_out" "HEADER_LINE" "plain output should include prompt prefix" &&
   assert_not_contains "$text_out" "BEYOND_16KB_SENTINEL" "prompt must be truncated at 16KB" &&
   assert_equals "16384" "$prompt_len" "JSON prompt_text must be capped at 16384 bytes" &&
   assert_equals "true" "$prompt_trunc" "prompt_truncated must be true for >16KB prompt" &&
   assert_exit_code 1 "$missing_rc" "unknown perspective must return exit 1"; then
    test_pass
fi

#==============================================================================
# Security Boundary & Validation Rejection Tests
#==============================================================================

test_case "rejects malformed JSON, bad id, wrong schema_version, .. traversal, absolute path, and symlink escapes"
sb="$(make_sandbox security)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
OUTSIDE_DIR="$sb/outside"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR" "$PROJECT_EXTENSIONS_DIR" "$OUTSIDE_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

printf 'TOP_SECRET_OUTSIDE_FILE\n' > "$OUTSIDE_DIR/secret.md"
cat > "$OUTSIDE_DIR/outside-manifest.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "outside-ext",
  "name": "Outside Extension",
  "version": "1.0.0",
  "description": "Lives outside the extension root."
}
EOF

# 1. Malformed JSON
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-json"
printf '{ "schema_version": "1.0", "id": \n' > "$OCTOPUS_EXTENSIONS_DIR/bad-json/octopus-extension.json"

# 2. Bad id (uppercase & underscore)
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-id"
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-id/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "Bad_ID",
  "name": "Bad ID",
  "version": "1.0.0",
  "description": "Invalid identifier."
}
EOF

# 3. Wrong schema_version
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-schema"
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-schema/octopus-extension.json" <<'EOF'
{
  "schema_version": "2.0",
  "id": "bad-schema",
  "name": "Bad Schema",
  "version": "1.0.0",
  "description": "Unsupported schema version."
}
EOF

# 4. Path traversal with .. in prompt_file
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-traversal"
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-traversal/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "bad-traversal",
  "name": "Bad Traversal",
  "version": "1.0.0",
  "description": "Attempts parent directory traversal.",
  "perspectives": [
    {
      "id": "evil-dotdot",
      "name": "Evil DotDot",
      "focus": "Traversal test",
      "role": "Tester",
      "prompt_file": "../../outside/secret.md"
    }
  ]
}
EOF

# 5. Absolute path in prompt_file
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-abs"
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-abs/octopus-extension.json" <<EOF
{
  "schema_version": "1.0",
  "id": "bad-abs",
  "name": "Bad Absolute Path",
  "version": "1.0.0",
  "description": "Attempts absolute prompt_file path.",
  "perspectives": [
    {
      "id": "evil-abs",
      "name": "Evil Abs",
      "focus": "Absolute path test",
      "role": "Tester",
      "prompt_file": "$OUTSIDE_DIR/secret.md"
    }
  ]
}
EOF

# 6. Symlink-escaping prompt_file
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-prompt-symlink/prompts"
ln -s "$OUTSIDE_DIR/secret.md" "$OCTOPUS_EXTENSIONS_DIR/bad-prompt-symlink/prompts/escape.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-prompt-symlink/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "bad-prompt-symlink",
  "name": "Bad Prompt Symlink",
  "version": "1.0.0",
  "description": "Attempts symlink escape via prompt_file.",
  "perspectives": [
    {
      "id": "evil-symlink",
      "name": "Evil Symlink",
      "focus": "Symlink escape test",
      "role": "Tester",
      "prompt_file": "prompts/escape.md"
    }
  ]
}
EOF

# 7. Symlink-escaping octopus-extension.json
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-manifest-symlink"
ln -s "$OUTSIDE_DIR/outside-manifest.json" "$OCTOPUS_EXTENSIONS_DIR/bad-manifest-symlink/octopus-extension.json"

# 8. One legitimate extension alongside the 7 invalid ones
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/good-ext/prompts"
printf 'SAFE_PROMPT_CONTENT\n' > "$OCTOPUS_EXTENSIONS_DIR/good-ext/prompts/safe.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/good-ext/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "good-ext",
  "name": "Good Extension",
  "version": "1.0.0",
  "description": "Valid extension alongside invalid manifests.",
  "perspectives": [
    {
      "id": "good-review",
      "name": "Good Review",
      "focus": "Clean code",
      "role": "Reviewer",
      "prompt_file": "prompts/safe.md"
    }
  ]
}
EOF

all_rejected=true
for bad_name in bad-json bad-id bad-schema bad-traversal bad-abs bad-prompt-symlink bad-manifest-symlink; do
    v_rc=0
    v_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/$bad_name/octopus-extension.json" 2>&1)" || v_rc=$?
    if [[ "$v_rc" -eq 0 || -z "$v_err" ]]; then
        test_fail "expected $bad_name to fail validation with stderr reason (rc=$v_rc, err=$v_err)"
        all_rejected=false
        break
    fi
done

if [[ "$all_rejected" == true ]]; then
    # Call discover in current shell (capture via file) so OCTOPUS_EXTENSIONS_SKIPPED_COUNT updates.
    out_file="$sb/discover.json"
    err_file="$sb/discover.err"
    octo_extensions_discover --json >"$out_file" 2>"$err_file"
    discovered="$(cat "$out_file")"
    skipped="$(octo_extensions_skipped_count)"
    human_out="$(octo_extensions_discover)"

    valid_ids="$(jq -r '[.[].id] | join(",")' <<< "$discovered")"
    if assert_equals "good-ext" "$valid_ids" "only valid extension should be discovered" &&
       assert_equals "7" "$skipped" "all 7 invalid manifests must be counted as skipped" &&
       assert_equals "" "$(cat "$err_file")" "discover --json must keep stderr clean even when skipping invalid manifests" &&
       assert_contains "$human_out" "Skipped invalid manifests: 7" "human-readable discover should report skipped count"; then
        test_pass
    fi
fi

#==============================================================================
# Direct CLI & Documentation Hygiene Tests
#==============================================================================

test_case "direct CLI invocation of scripts/lib/extensions.sh works end-to-end"
sb="$(make_sandbox cli)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts" "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

printf 'CLI_PROMPT_TEXT\n' > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts/infra.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "terraform-ops",
  "name": "Terraform Ops",
  "version": "1.0.0",
  "description": "Terraform CLI test extension.",
  "perspectives": [
    {
      "id": "terraform-infra",
      "name": "Terraform Infra",
      "focus": "IaC safety",
      "role": "Infra Reviewer",
      "prompt_file": "prompts/infra.md",
      "provider_hint": "claude"
    }
  ]
}
EOF

if bash "$EXT_LIB" validate "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" &&
   cli_disc="$(bash "$EXT_LIB" discover --json)" &&
   cli_persp="$(bash "$EXT_LIB" list-perspectives --json)" &&
   cli_get="$(bash "$EXT_LIB" get-perspective terraform-infra)" &&
   assert_equals "terraform-ops" "$(jq -r '.[0].id' <<< "$cli_disc")" "CLI discover should return terraform-ops" &&
   assert_equals "terraform-infra" "$(jq -r '.[0].id' <<< "$cli_persp")" "CLI list-perspectives should return terraform-infra" &&
   assert_contains "$cli_get" "CLI_PROMPT_TEXT" "CLI get-perspective should print prompt content"; then
    test_pass
fi

test_case "docs/EXTENSION-POINTS.md documents required platform spec sections without forbidden references"
if assert_file_exists "$EXT_DOC" "docs/EXTENSION-POINTS.md must exist" &&
   assert_file_contains "$EXT_DOC" "octopus-extension.json" "doc must reference octopus-extension.json" &&
   assert_file_contains "$EXT_DOC" "extension-manifest.schema.json" "doc must reference schema" &&
   assert_file_contains "$EXT_DOC" "terraform-infra" "doc must include Terraform review perspective example" &&
   assert_file_contains "$EXT_DOC" "scripts/lib/extensions.sh" "doc must show how to validate and inspect extensions" &&
   ! grep -Eiq 'github\.com|strategic-audit|P2-plugin-extension-points' "$EXT_DOC" "$EXT_LIB" "$EXT_SCHEMA"; then
    test_pass
else
    test_fail "docs/EXTENSION-POINTS.md missing required sections or contains forbidden references"
fi

test_summary
