#!/usr/bin/env bash
# Unit tests for Plugin-as-Platform Extension Points
# Covers schema validity, Bash 3.2 compatibility, shellcheck cleanliness,
# graceful degradation, discovery/override rules, trust-boundary opt-outs,
# descriptor-based bounded reads, schema/runtime parity, and security boundaries.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Plugin Extension Points"

EXT_LIB="$PROJECT_ROOT/scripts/lib/extensions.sh"
EXT_SCHEMA="$PROJECT_ROOT/schemas/extension-manifest.schema.json"
EXT_DOC="$PROJECT_ROOT/docs/EXTENSION-POINTS.md"

# Isolate HOME and extension directories inside TEST_TMP_DIR.
ISOLATED_HOME="$TEST_TMP_DIR/home"
mkdir -p "$ISOLATED_HOME"
export HOME="$ISOLATED_HOME"
unset OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR OCTOPUS_EXTENSIONS_DISABLE_PROJECT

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
       and (.["$defs"].perspective.properties.provider_hint.enum == ["claude","codex","agy","perplexity","any"])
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
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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
# Discovery, Perspectives, Override, Opt-Out, and Prompt Loading Tests
#==============================================================================

test_case "discovers valid extensions deterministically sorted by id and lists custom perspectives"
sb="$(make_sandbox valid-discovery)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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

test_case "project-local extension overrides user-global extension with the same id and supports opt-out"
sb="$(make_sandbox override)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/prompts" "$PROJECT_EXTENSIONS_DIR/terraform-ops/prompts"
mkdir -p "$PROJECT_EXTENSIONS_DIR/project-only"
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

cat > "$PROJECT_EXTENSIONS_DIR/project-only/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "project-only",
  "name": "Project Only",
  "version": "1.0.0",
  "description": "Present only in project-local directory."
}
EOF

discovered="$(octo_extensions_discover --json)"
ext_count="$(jq 'length' <<< "$discovered")"
ext_ver="$(jq -r '.[] | select(.id == "terraform-ops") | .version' <<< "$discovered")"
ext_scope="$(jq -r '.[] | select(.id == "terraform-ops") | .scope' <<< "$discovered")"
ext_name="$(jq -r '.[] | select(.id == "terraform-ops") | .name' <<< "$discovered")"
got_prompt="$(octo_extensions_get_perspective terraform-infra)"

# Opt-out 1: OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true ignores project-local dir.
disabled_disc="$(OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true octo_extensions_discover --json)"
disabled_ids="$(jq -r '[.[].id] | join(",")' <<< "$disabled_disc")"
disabled_ver="$(jq -r '.[0].version' <<< "$disabled_disc")"
disabled_scope="$(jq -r '.[0].scope' <<< "$disabled_disc")"

# Opt-out 2: PROJECT_EXTENSIONS_DIR="" disables project-local discovery even if .claude-octopus/extensions exists.
mkdir -p "$sb/work/.claude-octopus/extensions/cwd-ext"
cat > "$sb/work/.claude-octopus/extensions/cwd-ext/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "cwd-ext",
  "name": "CWD Extension",
  "version": "1.0.0",
  "description": "Lives in default relative project extensions dir."
}
EOF
empty_proj_disc="$(cd "$sb/work" && PROJECT_EXTENSIONS_DIR="" octo_extensions_discover --json)"
empty_proj_ids="$(jq -r '[.[].id] | join(",")' <<< "$empty_proj_disc")"

if assert_equals "2" "$ext_count" "project-only plus deduplicated terraform-ops should yield 2" &&
   assert_equals "2.0.0" "$ext_ver" "project-local version must override user-global" &&
   assert_equals "project" "$ext_scope" "winning extension scope must be project" &&
   assert_equals "Project Terraform" "$ext_name" "winning extension name must come from project" &&
   assert_contains "$got_prompt" "PROJECT_LOCAL_PROMPT" "perspective prompt must load from project override" &&
   assert_not_contains "$got_prompt" "USER_GLOBAL_PROMPT" "user-global prompt must not leak" &&
   assert_equals "terraform-ops" "$disabled_ids" "OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true must skip project extensions" &&
   assert_equals "1.0.0" "$disabled_ver" "user-global version must be used when project discovery disabled" &&
   assert_equals "user" "$disabled_scope" "scope must be user when project discovery disabled" &&
   assert_equals "terraform-ops" "$empty_proj_ids" "PROJECT_EXTENSIONS_DIR='' must disable default .claude-octopus/extensions discovery"; then
    test_pass
fi

test_case "octo_extensions_get_perspective loads bounded prompt (max 16KB) and returns 1 when absent"
sb="$(make_sandbox get-perspective)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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
      "provider_hint": "agy"
    }
  ]
}
EOF

text_out="$(octo_extensions_get_perspective big-review)"
json_out="$(octo_extensions_get_perspective --json big-review)"
prompt_len="$(jq -r '.prompt_text | length' <<< "$json_out")"
prompt_trunc="$(jq -r '.prompt_truncated' <<< "$json_out")"
prompt_hint="$(jq -r '.provider_hint' <<< "$json_out")"

missing_rc=0
octo_extensions_get_perspective does-not-exist >/dev/null 2>&1 || missing_rc=$?

if assert_contains "$text_out" "id: big-review" "plain output should contain perspective id" &&
   assert_contains "$text_out" "HEADER_LINE" "plain output should include prompt prefix" &&
   assert_not_contains "$text_out" "BEYOND_16KB_SENTINEL" "prompt must be truncated at 16KB" &&
   assert_equals "16384" "$prompt_len" "JSON prompt_text must be capped at 16384 bytes" &&
   assert_equals "true" "$prompt_trunc" "prompt_truncated must be true for >16KB prompt" &&
   assert_equals "agy" "$prompt_hint" "canonical agy provider_hint must be preserved" &&
   assert_exit_code 1 "$missing_rc" "unknown perspective must return exit 1"; then
    test_pass
fi

#==============================================================================
# Security Boundary, Containment & Descriptor Safe-Read Regression Tests
#==============================================================================

test_case "rejects symlinked extension directory pointing outside discovery root"
sb="$(make_sandbox ext-dir-symlink)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
OUTSIDE_EXT="$sb/outside/evil-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
mkdir -p "$OCTOPUS_EXTENSIONS_DIR" "$PROJECT_EXTENSIONS_DIR" "$OUTSIDE_EXT/prompts"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

printf 'EXTERNAL_PROMPT\n' > "$OUTSIDE_EXT/prompts/p.md"
cat > "$OUTSIDE_EXT/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "evil-ext",
  "name": "External Symlinked Extension",
  "version": "1.0.0",
  "description": "Lives outside discovery root and is reached via symlinked ext dir.",
  "perspectives": [
    {
      "id": "evil-perspective",
      "name": "Evil Perspective",
      "focus": "Escape discovery root",
      "role": "Attacker",
      "prompt_file": "prompts/p.md"
    }
  ]
}
EOF

# Symlinked extension directory inside user discovery root pointing outside.
ln -s "$OUTSIDE_EXT" "$OCTOPUS_EXTENSIONS_DIR/evil-ext"

# Symlinked project discovery root pointing outside must also be rejected.
ln -s "$sb/outside" "$sb/project-sym-root"

# Legitimate sibling extension inside discovery root.
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/safe-ext"
cat > "$OCTOPUS_EXTENSIONS_DIR/safe-ext/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "safe-ext",
  "name": "Safe Extension",
  "version": "1.0.0",
  "description": "Real directory contained inside discovery root."
}
EOF

# Direct validate on symlinked extension dir must also fail.
direct_rc=0
direct_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/evil-ext/octopus-extension.json" 2>&1)" || direct_rc=$?

# Direct validate with discovery_root on an outside path must also fail.
disc_bound_rc=0
octo_extensions_validate_manifest "$OUTSIDE_EXT/octopus-extension.json" "$OCTOPUS_EXTENSIONS_DIR" >/dev/null 2>&1 || disc_bound_rc=$?

# Discovery must reject the symlinked extension dir and symlinked project root.
out_file="$sb/discover.json"
err_file="$sb/discover.err"
PROJECT_EXTENSIONS_DIR="$sb/project-sym-root" octo_extensions_discover --json >"$out_file" 2>"$err_file"
discovered="$(cat "$out_file")"
skipped="$(octo_extensions_skipped_count)"
valid_ids="$(jq -r '[.[].id] | join(",")' <<< "$discovered")"

if assert_exit_code 1 "$direct_rc" "direct validation of symlinked extension dir must fail" &&
   assert_contains "$direct_err" "symlink" "stderr should explain symlink rejection" &&
   assert_exit_code 1 "$disc_bound_rc" "validation with discovery_root must reject outside extension dir" &&
   assert_equals "safe-ext" "$valid_ids" "only real contained extension should be discovered" &&
   assert_equals "1" "$skipped" "symlinked extension dir with manifest must be counted as skipped" &&
   assert_equals "" "$(cat "$err_file")" "discover --json must emit zero stderr"; then
    test_pass
fi

test_case "single-fd bounded reader rejects symlinks, FIFO, oversized files, and fails closed without descriptor-capable python3"
sb="$(make_sandbox safe-reader)"
ext_root="$sb/ext"
outside="$sb/outside"
mkdir -p "$ext_root/prompts" "$outside"

printf 'OUTSIDE_SECRET\n' > "$outside/secret.md"
printf 'SAFE_BYTES' > "$ext_root/prompts/ok.md"
printf '0123456789ABCDEF' > "$ext_root/prompts/sixteen.md"
ln -s "$outside/secret.md" "$ext_root/prompts/sym-file.md"
ln -s "$outside" "$ext_root/sym-dir"
mkfifo "$ext_root/prompts/pipe.md"

cat > "$ext_root/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "safe-reader-ext",
  "name": "Safe Reader Extension",
  "version": "1.0.0",
  "description": "Tests fail-closed behavior when python3 is absent.",
  "perspectives": [
    {
      "id": "safe-reader-persp",
      "name": "Safe Reader Perspective",
      "focus": "Fail-closed reads",
      "role": "Security Reviewer",
      "prompt_file": "prompts/ok.md"
    }
  ]
}
EOF

# 1. Valid read within limit (Python descriptor path)
ok_out=""
ok_rc=0
ok_out="$(_octo_ext_read_contained_file "$ext_root" "prompts/ok.md" 64 reject)" || ok_rc=$?

# 2. Oversized file rejected in default reject mode (zero bytes on stdout)
over_out=""
over_rc=0
over_out="$(_octo_ext_read_contained_file "$ext_root" "prompts/sixteen.md" 10 reject 2>/dev/null)" || over_rc=$?

# 3. Oversized file truncated cleanly in truncate mode (rc=2, exact 10 bytes)
trunc_out=""
trunc_rc=0
trunc_out="$(_octo_ext_read_contained_file "$ext_root" "prompts/sixteen.md" 10 truncate)" || trunc_rc=$?

# 4. Symlinked prompt_file rejected
sym_file_rc=0
_octo_ext_read_contained_file "$ext_root" "prompts/sym-file.md" 64 reject >/dev/null 2>&1 || sym_file_rc=$?

# 5. Symlinked intermediate directory rejected
sym_dir_rc=0
_octo_ext_read_contained_file "$ext_root" "sym-dir/secret.md" 64 reject >/dev/null 2>&1 || sym_dir_rc=$?

# 6. FIFO rejected without hanging (O_NONBLOCK + fstat S_ISREG)
fifo_rc=0
_octo_ext_read_contained_file "$ext_root" "prompts/pipe.md" 64 reject >/dev/null 2>&1 || fifo_rc=$?

# 7. Verify Python reader performs single-anchor single-fd reads without reopening in get-perspective
no_reopen_check=0
get_persp_body="$(awk '/^octo_extensions_get_perspective\(\)/,/^}/' "$EXT_LIB")"
if grep -q 'os\.O_DIRECTORY' "$EXT_LIB" &&
   grep -q 'os\.O_NOFOLLOW' "$EXT_LIB" &&
   grep -q 'os\.fstat(fd)' "$EXT_LIB" &&
   grep -q 'stat\.S_ISREG' "$EXT_LIB" &&
   grep -q 'os\.read(fd,' "$EXT_LIB" &&
   grep -q 'os\.listdir(root_fd)' "$EXT_LIB" &&
   ! grep -q '_octo_ext_read_contained_file' <<< "$get_persp_body"; then
    no_reopen_check=1
fi

# 8. Verify fail-closed behavior when python3 is unavailable (NO check-then-open fallback)
no_py_bin="$sb/no-py-bin"
mkdir -p "$no_py_bin"
for tool_name in bash cat dirname basename head jq mktemp pwd readlink rm tr wc; do
    tool_path="$(command -v "$tool_name" || true)"
    if [[ -n "$tool_path" ]]; then
        ln -sf "$tool_path" "$no_py_bin/$tool_name"
    fi
done

nopy_read_err="$sb/nopy-read.err"
nopy_read_rc=0
nopy_read_out="$(PATH="$no_py_bin" bash -c 'source "$1"; _octo_ext_read_contained_file "$2" "prompts/ok.md" 64 reject' _ "$EXT_LIB" "$ext_root" 2>"$nopy_read_err")" || nopy_read_rc=$?

nopy_val_err="$sb/nopy-val.err"
nopy_val_rc=0
PATH="$no_py_bin" bash -c 'source "$1"; octo_extensions_validate_manifest "$2"' _ "$EXT_LIB" "$ext_root/octopus-extension.json" >/dev/null 2>"$nopy_val_err" || nopy_val_rc=$?

nopy_disc_err="$sb/nopy-disc.err"
nopy_disc_rc=0
nopy_disc_out="$(PATH="$no_py_bin" OCTOPUS_EXTENSIONS_DIR="$sb" PROJECT_EXTENSIONS_DIR="" bash -c 'source "$1"; octo_extensions_discover --json' _ "$EXT_LIB" 2>"$nopy_disc_err")" || nopy_disc_rc=$?

nopy_get_err="$sb/nopy-get.err"
nopy_get_rc=0
nopy_get_out="$(PATH="$no_py_bin" OCTOPUS_EXTENSIONS_DIR="$sb" PROJECT_EXTENSIONS_DIR="" bash -c 'source "$1"; octo_extensions_get_perspective safe-reader-persp' _ "$EXT_LIB" 2>"$nopy_get_err")" || nopy_get_rc=$?

if assert_exit_code 0 "$ok_rc" "valid contained file must return 0" &&
   assert_equals "SAFE_BYTES" "$ok_out" "valid contained file content mismatch" &&
   assert_exit_code 1 "$over_rc" "oversized file must be rejected in reject mode" &&
   assert_equals "" "$over_out" "oversized rejected file must emit nothing on stdout" &&
   assert_exit_code 2 "$trunc_rc" "oversized file in truncate mode must return 2" &&
   assert_equals "0123456789" "$trunc_out" "truncated output must contain exact first max_bytes" &&
   assert_exit_code 1 "$sym_file_rc" "symlinked prompt_file must be rejected" &&
   assert_exit_code 1 "$sym_dir_rc" "symlinked subdir must be rejected" &&
   assert_exit_code 1 "$fifo_rc" "FIFO must be rejected as non-regular file" &&
   assert_equals "1" "$no_reopen_check" "descriptor reader must anchor root_fd, use O_DIRECTORY/O_NOFOLLOW/fstat/os.read, and never reopen in get_perspective" &&
   assert_exit_code 1 "$nopy_read_rc" "safe reader must fail closed when python3 is unavailable" &&
   assert_equals "" "$nopy_read_out" "fail-closed safe reader must emit zero bytes on stdout" &&
   assert_contains "$(cat "$nopy_read_err")" "python3" "fail-closed safe reader must explain python3 requirement on stderr" &&
   assert_exit_code 1 "$nopy_val_rc" "validate_manifest must fail closed when python3 is unavailable" &&
   assert_contains "$(cat "$nopy_val_err")" "python3" "fail-closed validate_manifest must explain python3 requirement on stderr" &&
   assert_exit_code 1 "$nopy_disc_rc" "discover must fail closed when python3 is unavailable" &&
   assert_equals "[]" "$nopy_disc_out" "fail-closed discover --json must load 0 untrusted extensions" &&
   assert_contains "$(cat "$nopy_disc_err")" "python3" "fail-closed discover must explain python3 requirement on stderr" &&
   assert_exit_code 1 "$nopy_get_rc" "get_perspective must fail closed when python3 is unavailable" &&
   assert_equals "" "$nopy_get_out" "fail-closed get_perspective must emit nothing on stdout" &&
   assert_contains "$(cat "$nopy_get_err")" "python3" "fail-closed get_perspective must explain python3 requirement on stderr"; then
    test_pass
fi

test_case "rejects malformed JSON, bad id, wrong schema_version, .. traversal, absolute path, symlink escapes, and oversized manifest"
sb="$(make_sandbox security)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
OUTSIDE_DIR="$sb/outside"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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

# 8. Oversized manifest (> 64KB default limit)
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/bad-oversized-manifest"
python3 - "$OCTOPUS_EXTENSIONS_DIR/bad-oversized-manifest/octopus-extension.json" <<'PY'
import json, sys
pad = " " * 70000
doc = {
    "schema_version": "1.0",
    "id": "bad-oversized-manifest",
    "name": "Oversized",
    "version": "1.0.0",
    "description": "Exceeds max manifest bytes.",
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(pad + json.dumps(doc) + "\n")
PY

# 9. One legitimate extension alongside the 8 invalid ones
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
for bad_name in bad-json bad-id bad-schema bad-traversal bad-abs bad-prompt-symlink bad-manifest-symlink bad-oversized-manifest; do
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
       assert_equals "8" "$skipped" "all 8 invalid manifests must be counted as skipped" &&
       assert_equals "" "$(cat "$err_file")" "discover --json must keep stderr clean even when skipping invalid manifests" &&
       assert_contains "$human_out" "Skipped invalid manifests: 8" "human-readable discover should report skipped count"; then
        test_pass
    fi
fi

#==============================================================================
# Validator Hardening & Schema/Runtime Parity Regression Tests
#==============================================================================

test_case "rejects missing description, newline-terminated id/version, SemVer 1.0.0-01, and ANSI control chars while passing 1.0.0-alpha.1 and matching JSON Schema"
sb="$(make_sandbox parity)"
fixtures_dir="$sb/fixtures"
mkdir -p "$fixtures_dir"

# Generate identical manifest fixtures and validate with BOTH runtime validator
# and JSON Schema Draft 2020-12 (when python3 jsonschema is installed).
python3 - "$fixtures_dir" <<'PY'
import json
import os
import sys

root = sys.argv[1]

def write_fixture(name, doc, expected_valid, create_prompt=False):
    d = os.path.join(root, name)
    os.makedirs(d, exist_ok=True)
    if create_prompt:
        pdir = os.path.join(d, "prompts")
        os.makedirs(pdir, exist_ok=True)
        with open(os.path.join(pdir, "ok.md"), "w", encoding="utf-8") as pf:
            pf.write("Prompt body\n")
    with open(os.path.join(d, "octopus-extension.json"), "w", encoding="utf-8") as mf:
        json.dump(doc, mf, ensure_ascii=False)
    return {"name": name, "expected": expected_valid}

def base():
    return {
        "schema_version": "1.0",
        "id": "valid-ext",
        "name": "Valid Extension",
        "version": "1.0.0-alpha.1",
        "description": "Valid extension description.",
        "perspectives": [
            {
                "id": "sec-review",
                "name": "Security Review",
                "focus": "Auth and input validation",
                "role": "Security Reviewer",
                "prompt_file": "prompts/ok.md",
                "provider_hint": "agy",
            }
        ],
        "providers": [
            {
                "id": "custom-adapter",
                "name": "Custom Adapter",
                "capabilities": ["review"],
                "command_hint": "custom-adapter --json",
            }
        ],
    }

cases = []

# Valid SemVer prerelease + agy provider_hint
cases.append(write_fixture("valid-alpha", base(), True, create_prompt=True))

# Valid alphanumeric prerelease with leading zero (allowed by SemVer 2.0.0) + build metadata
doc = base()
doc["version"] = "1.0.0-01a+001"
cases.append(write_fixture("valid-semver-alnum-build", doc, True, create_prompt=True))

# Missing description (must be rejected by both schema and runtime)
doc = base()
del doc["description"]
cases.append(write_fixture("reject-missing-description", doc, False, create_prompt=True))

# Newline-terminated id ("ab\n")
doc = base()
doc["id"] = "ab\n"
cases.append(write_fixture("reject-newline-id", doc, False, create_prompt=True))

# Newline-terminated version ("1.0.0\n")
doc = base()
doc["version"] = "1.0.0\n"
cases.append(write_fixture("reject-newline-version", doc, False, create_prompt=True))

# Invalid SemVer numeric prerelease with leading zero: 1.0.0-01
doc = base()
doc["version"] = "1.0.0-01"
cases.append(write_fixture("reject-semver-leading-zero", doc, False, create_prompt=True))

# Invalid SemVer numeric prerelease with leading zero in second identifier: 1.0.0-alpha.01
doc = base()
doc["version"] = "1.0.0-alpha.01"
cases.append(write_fixture("reject-semver-alpha-leading-zero", doc, False, create_prompt=True))

# ANSI control sequence in top-level name
doc = base()
doc["name"] = "\u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-ext-name", doc, False, create_prompt=True))

# ANSI control sequence in description
doc = base()
doc["description"] = "Clean prefix \u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-description", doc, False, create_prompt=True))

# ANSI control sequence in perspective name
doc = base()
doc["perspectives"][0]["name"] = "\u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-persp-name", doc, False, create_prompt=True))

# ANSI control sequence in perspective focus
doc = base()
doc["perspectives"][0]["focus"] = "Check \u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-persp-focus", doc, False, create_prompt=True))

# ANSI control sequence in perspective role
doc = base()
doc["perspectives"][0]["role"] = "Reviewer \u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-persp-role", doc, False, create_prompt=True))

# ANSI control sequence in provider command_hint
doc = base()
doc["providers"][0]["command_hint"] = "cmd \u001b[2Jpwn"
cases.append(write_fixture("reject-ansi-command-hint", doc, False, create_prompt=True))

# DEL control character (0x7f) in name
doc = base()
doc["name"] = "Name\u007fDel"
cases.append(write_fixture("reject-del-name", doc, False, create_prompt=True))

# C1 control characters (U+0080-U+009F, including U+009B CSI) across manifest strings
doc = base()
doc["name"] = "Name\u0080Pad"
cases.append(write_fixture("reject-c1-lower-name", doc, False, create_prompt=True))

doc = base()
doc["name"] = "\u009b2Jpwn"
cases.append(write_fixture("reject-c1-csi-ext-name", doc, False, create_prompt=True))

doc = base()
doc["description"] = "Prefix \u009b31mred"
cases.append(write_fixture("reject-c1-csi-description", doc, False, create_prompt=True))

doc = base()
doc["perspectives"][0]["name"] = "Review \u009b2J"
cases.append(write_fixture("reject-c1-csi-persp-name", doc, False, create_prompt=True))

doc = base()
doc["perspectives"][0]["focus"] = "Focus \u009b31m"
cases.append(write_fixture("reject-c1-csi-persp-focus", doc, False, create_prompt=True))

doc = base()
doc["perspectives"][0]["role"] = "Role \u009b1m"
cases.append(write_fixture("reject-c1-csi-persp-role", doc, False, create_prompt=True))

doc = base()
doc["perspectives"][0]["prompt_file"] = "prompts/\u009bok.md"
cases.append(write_fixture("reject-c1-csi-prompt-file", doc, False, create_prompt=True))

doc = base()
doc["providers"][0]["command_hint"] = "cmd \u009b2J"
cases.append(write_fixture("reject-c1-csi-command-hint", doc, False, create_prompt=True))

doc = base()
doc["name"] = "Name\u009fAPC"
cases.append(write_fixture("reject-c1-upper-name", doc, False, create_prompt=True))

# Non-control Unicode text remains valid in both schema and runtime
doc = base()
doc["name"] = "Café Security — 日本語"
cases.append(write_fixture("valid-utf8-non-control", doc, True, create_prompt=True))

# Legacy/non-canonical provider_hint ("gemini") rejected by both schema and runtime
doc = base()
doc["perspectives"][0]["provider_hint"] = "gemini"
cases.append(write_fixture("reject-noncanonical-provider-hint", doc, False, create_prompt=True))

# Newline-terminated prompt_file
doc = base()
doc["perspectives"][0]["prompt_file"] = "prompts/ok.md\n"
cases.append(write_fixture("reject-newline-prompt-file", doc, False, create_prompt=True))

with open(os.path.join(root, "cases.json"), "w", encoding="utf-8") as cf:
    json.dump(cases, cf)
PY

parity_ok=true
has_jsonschema=false
if python3 -c "import jsonschema" >/dev/null 2>&1; then
    has_jsonschema=true
fi

while IFS=$'\t' read -r cname cexpected; do
    mpath="$fixtures_dir/$cname/octopus-extension.json"
    rt_valid="false"
    if octo_extensions_validate_manifest "$mpath" >/dev/null 2>&1; then
        rt_valid="true"
    fi

    if [[ "$rt_valid" != "$cexpected" ]]; then
        test_fail "runtime validator mismatch for $cname: expected=$cexpected actual=$rt_valid"
        parity_ok=false
        break
    fi

    if [[ "$has_jsonschema" == true ]]; then
        sc_valid="$(python3 - "$EXT_SCHEMA" "$mpath" <<'PY'
import json, jsonschema, sys
schema = json.load(open(sys.argv[1], encoding="utf-8"))
doc = json.load(open(sys.argv[2], encoding="utf-8"))
v = jsonschema.Draft202012Validator(schema)
print("true" if v.is_valid(doc) else "false")
PY
)"
        if [[ "$sc_valid" != "$rt_valid" ]]; then
            test_fail "schema/runtime parity mismatch for $cname: expected=$cexpected schema=$sc_valid runtime=$rt_valid"
            parity_ok=false
            break
        fi
    fi
done < <(jq -r '.[] | "\(.name)\t\(.expected)"' "$fixtures_dir/cases.json")

if [[ "$parity_ok" == true ]]; then
    test_pass
fi

test_case "validation diagnostics sanitize unknown keys with ESC/C1 bytes (zero raw control bytes on stderr)"
sb="$(make_sandbox diag-sanitize)"
mkdir -p "$sb/top" "$sb/persp" "$sb/prov"

python3 - "$sb" <<'PY'
import json
import os
import sys

sb = sys.argv[1]

top_doc = {
    "schema_version": "1.0",
    "id": "diag-top",
    "name": "Diag Top",
    "version": "1.0.0",
    "description": "Tests unknown top-level key with ESC byte.",
    "\u001b[2Jpwn": True,
}
with open(os.path.join(sb, "top", "octopus-extension.json"), "w", encoding="utf-8") as f:
    json.dump(top_doc, f)

persp_doc = {
    "schema_version": "1.0",
    "id": "diag-persp",
    "name": "Diag Persp",
    "version": "1.0.0",
    "description": "Tests unknown perspective key with OSC ESC+BEL.",
    "perspectives": [
        {
            "id": "diag-p",
            "name": "Diag P",
            "focus": "Safety",
            "role": "Reviewer",
            "\u001b]0;EvilTitle\u0007": "bad",
        }
    ],
}
with open(os.path.join(sb, "persp", "octopus-extension.json"), "w", encoding="utf-8") as f:
    json.dump(persp_doc, f)

prov_doc = {
    "schema_version": "1.0",
    "id": "diag-prov",
    "name": "Diag Prov",
    "version": "1.0.0",
    "description": "Tests unknown provider key with U+009B C1 CSI.",
    "providers": [
        {
            "id": "diag-adapter",
            "name": "Diag Adapter",
            "capabilities": ["review"],
            "command_hint": "diag-adapter",
            "\u009b31mcsi": "bad",
        }
    ],
}
with open(os.path.join(sb, "prov", "octopus-extension.json"), "w", encoding="utf-8") as f:
    json.dump(prov_doc, f)
PY

diag_ok=true
for kind in top persp prov; do
    err_log="$sb/${kind}.err"
    v_rc=0
    octo_extensions_validate_manifest "$sb/${kind}/octopus-extension.json" >/dev/null 2>"$err_log" || v_rc=$?
    if [[ "$v_rc" -eq 0 ]]; then
        test_fail "expected ${kind} manifest with unknown control key to fail validation"
        diag_ok=false
        break
    fi
    if ! python3 - "$err_log" "$kind" <<'PY'
import sys

path, kind = sys.argv[1], sys.argv[2]
raw = open(path, "rb").read()
assert raw, f"expected non-empty stderr for {kind}"
assert b"\x1b" not in raw, f"raw ESC byte leaked to stderr for {kind}: {raw!r}"
assert b"\x07" not in raw, f"raw BEL byte leaked to stderr for {kind}: {raw!r}"
assert b"\xc2\x9b" not in raw, f"raw C1 CSI U+009B leaked to stderr for {kind}: {raw!r}"
text = raw.decode("utf-8")
for ch in text:
    cp = ord(ch)
    if ch == "\n":
        continue
    assert not (cp < 32 or (127 <= cp <= 159)), f"raw control U+{cp:04X} leaked to stderr for {kind}: {text!r}"
if kind in ("top", "persp"):
    assert "\\u001b" in text, f"expected escaped \\u001b in stderr for {kind}: {text!r}"
else:
    assert "\\u009b" in text, f"expected escaped \\u009b in stderr for {kind}: {text!r}"
PY
    then
        test_fail "stderr diagnostic for ${kind} leaked raw control bytes"
        diag_ok=false
        break
    fi
done

if [[ "$diag_ok" == true ]]; then
    test_pass
fi

test_case "plain-text octo_extensions_get_perspective strips ANSI CSI/OSC/ESC and C0/C1 controls while preserving newlines and tabs"
sb="$(make_sandbox ansi-prompt)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
mkdir -p "$OCTOPUS_EXTENSIONS_DIR/ansi-ext/prompts" "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

python3 - "$OCTOPUS_EXTENSIONS_DIR/ansi-ext/prompts/noisy.md" <<'PY'
import sys

payload = (
    "\x1b]0;EvilWindowTitle\x07"
    "\x1b[31mRED_TEXT\x1b[0m\n"
    "\t\x1b[2JCLEAR_SCREEN\r\x07\x7f\n"
    "\x1b]8;;https://evil.example\x1b\\SAFE_LINK\x1b]8;;\x1b\\\n"
    "\u009b31mC1_CSI_TEXT\u009b0m\n"
    "\x1bcAFTER_RESET\n"
)
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(payload)
PY

cat > "$OCTOPUS_EXTENSIONS_DIR/ansi-ext/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "ansi-ext",
  "name": "ANSI Prompt Extension",
  "version": "1.0.0",
  "description": "Tests terminal escape stripping on plain-text get-perspective.",
  "perspectives": [
    {
      "id": "ansi-review",
      "name": "ANSI Review",
      "focus": "Terminal output safety",
      "role": "Security Reviewer",
      "prompt_file": "prompts/noisy.md"
    }
  ]
}
EOF

plain_file="$sb/plain.out"
plain_rc=0
octo_extensions_get_perspective ansi-review >"$plain_file" || plain_rc=$?

if assert_exit_code 0 "$plain_rc" "plain-text get-perspective should succeed" &&
   python3 - "$plain_file" <<'PY'
import sys

raw = open(sys.argv[1], "rb").read()
assert b"\x1b" not in raw, f"raw ESC byte leaked to stdout: {raw!r}"
assert b"\xc2\x9b" not in raw, f"raw C1 CSI U+009B leaked to stdout: {raw!r}"
assert b"\x07" not in raw, f"raw BEL leaked to stdout: {raw!r}"
assert b"\r" not in raw, f"raw CR leaked to stdout: {raw!r}"
assert b"\x7f" not in raw, f"raw DEL leaked to stdout: {raw!r}"

text = raw.decode("utf-8")
for ch in text:
    cp = ord(ch)
    if ch in ("\n", "\t"):
        continue
    assert not (cp < 32 or (127 <= cp <= 159)), f"raw control U+{cp:04X} leaked to stdout: {text!r}"

for expected in ("RED_TEXT", "\tCLEAR_SCREEN", "SAFE_LINK", "C1_CSI_TEXT", "AFTER_RESET"):
    assert expected in text, f"missing expected prompt text {expected!r} in: {text!r}"
for forbidden in ("EvilWindowTitle", "[31m", "[2J", "https://evil.example"):
    assert forbidden not in text, f"ANSI sequence payload {forbidden!r} was not stripped: {text!r}"
PY
then
    test_pass
else
    test_fail "plain-text get-perspective did not strip ANSI/C0/C1 control sequences cleanly"
fi

test_case "unpaired UTF-16 surrogate in prompt_file skips only the bad extension while preserving valid sibling discovery"
sb="$(make_sandbox surrogate-prompt-file)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
mkdir -p \
    "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-file/prompts" \
    "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-dir/prompts" \
    "$OCTOPUS_EXTENSIONS_DIR/good-sibling/prompts" \
    "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

# Manifest 1: unpaired UTF-16 surrogate in final prompt_file segment
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-file/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "bad-surrogate-file",
  "name": "Bad Surrogate File",
  "version": "1.0.0",
  "description": "Tests lone UTF-16 surrogate in prompt_file filename segment.",
  "perspectives": [
    {
      "id": "bad-surrogate-p1",
      "name": "Bad Surrogate P1",
      "focus": "Surrogate safety",
      "role": "Tester",
      "prompt_file": "prompts/\ud800.md"
    }
  ]
}
EOF

# Manifest 2: unpaired UTF-16 surrogate in intermediate prompt_file path segment
cat > "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-dir/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "bad-surrogate-dir",
  "name": "Bad Surrogate Dir",
  "version": "1.0.0",
  "description": "Tests lone UTF-16 surrogate in intermediate prompt_file directory segment.",
  "perspectives": [
    {
      "id": "bad-surrogate-p2",
      "name": "Bad Surrogate P2",
      "focus": "Surrogate safety",
      "role": "Tester",
      "prompt_file": "prompts/\ud800/safe.md"
    }
  ]
}
EOF

# Valid sibling extension that must still be discovered cleanly
printf 'VALID_SIBLING_PROMPT\n' > "$OCTOPUS_EXTENSIONS_DIR/good-sibling/prompts/ok.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/good-sibling/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "good-sibling",
  "name": "Good Sibling",
  "version": "1.0.0",
  "description": "Valid sibling extension alongside surrogate manifests.",
  "perspectives": [
    {
      "id": "good-sibling-persp",
      "name": "Good Sibling Perspective",
      "focus": "Sibling discovery resilience",
      "role": "Reviewer",
      "prompt_file": "prompts/ok.md"
    }
  ]
}
EOF

surr_file_rc=0
surr_file_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-file/octopus-extension.json" 2>&1)" || surr_file_rc=$?

surr_dir_rc=0
surr_dir_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/bad-surrogate-dir/octopus-extension.json" 2>&1)" || surr_dir_rc=$?

# Direct safe-reader call with non-UTF-8 byte (decoded by Python as surrogateescape U+DC80)
surr_rel_rc=0
surr_rel_err="$(_octo_ext_read_contained_file "$OCTOPUS_EXTENSIONS_DIR/good-sibling" "$(printf 'prompts/\200/ok.md')" 1024 reject 2>&1)" || surr_rel_rc=$?

out_file="$sb/discover.json"
err_file="$sb/discover.err"
disc_rc=0
octo_extensions_discover --json >"$out_file" 2>"$err_file" || disc_rc=$?
discovered="$(cat "$out_file")"
disc_err="$(cat "$err_file")"
skipped="$(octo_extensions_skipped_count)"
valid_ids="$(jq -r '[.[].id] | join(",")' <<< "$discovered" 2>/dev/null || true)"

sib_rc=0
sib_out="$(octo_extensions_get_perspective good-sibling-persp 2>&1)" || sib_rc=$?

if assert_exit_code 1 "$surr_file_rc" "validate_manifest must reject surrogate in prompt_file filename" &&
   assert_not_equals "" "$surr_file_err" "validate_manifest must emit diagnostic for surrogate filename" &&
   assert_not_contains "$surr_file_err" "Traceback" "surrogate filename diagnostic must not leak Python traceback" &&
   assert_exit_code 1 "$surr_dir_rc" "validate_manifest must reject surrogate in intermediate prompt_file segment" &&
   assert_not_equals "" "$surr_dir_err" "validate_manifest must emit diagnostic for surrogate directory segment" &&
   assert_not_contains "$surr_dir_err" "Traceback" "surrogate directory diagnostic must not leak Python traceback" &&
   assert_exit_code 1 "$surr_rel_rc" "safe contained reader must reject surrogate code point before os.open" &&
   assert_not_contains "$surr_rel_err" "Traceback" "safe contained reader surrogate rejection must not leak Python traceback" &&
   assert_exit_code 0 "$disc_rc" "discover --json must exit 0 when surrogate manifest sits beside valid sibling" &&
   assert_equals "" "$disc_err" "discover --json must emit zero stderr when skipping surrogate manifests" &&
   assert_equals "good-sibling" "$valid_ids" "valid sibling extension must still be discovered cleanly" &&
   assert_equals "2" "$skipped" "both surrogate manifests must be counted as skipped" &&
   assert_exit_code 0 "$sib_rc" "valid sibling perspective must still load cleanly" &&
   assert_contains "$sib_out" "VALID_SIBLING_PROMPT" "valid sibling prompt content must remain intact"; then
    test_pass
fi

test_case "deeply nested JSON (1500+ levels) increments skipped without aborting sibling discovery and validate_manifest exits 1 cleanly"
sb="$(make_sandbox deep-json)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
mkdir -p \
    "$OCTOPUS_EXTENSIONS_DIR/deep-1600" \
    "$OCTOPUS_EXTENSIONS_DIR/deep-11000" \
    "$OCTOPUS_EXTENSIONS_DIR/good-sibling/prompts" \
    "$PROJECT_EXTENSIONS_DIR"
export OCTOPUS_EXTENSIONS_DIR PROJECT_EXTENSIONS_DIR

python3 - "$OCTOPUS_EXTENSIONS_DIR/deep-1600/octopus-extension.json" "$OCTOPUS_EXTENSIONS_DIR/deep-11000/octopus-extension.json" <<'PY'
import sys

with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write("[" * 1600 + "]" * 1600 + "\n")

with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write("[" * 11000 + "]" * 11000 + "\n")
PY

printf 'DEEP_SIBLING_PROMPT\n' > "$OCTOPUS_EXTENSIONS_DIR/good-sibling/prompts/ok.md"
cat > "$OCTOPUS_EXTENSIONS_DIR/good-sibling/octopus-extension.json" <<'EOF'
{
  "schema_version": "1.0",
  "id": "good-sibling",
  "name": "Good Sibling",
  "version": "1.0.0",
  "description": "Valid sibling extension alongside deeply nested JSON manifests.",
  "perspectives": [
    {
      "id": "deep-sibling-persp",
      "name": "Deep Sibling Perspective",
      "focus": "Nesting resilience",
      "role": "Reviewer",
      "prompt_file": "prompts/ok.md"
    }
  ]
}
EOF

deep1600_rc=0
deep1600_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/deep-1600/octopus-extension.json" 2>&1)" || deep1600_rc=$?

deep11000_rc=0
deep11000_err="$(octo_extensions_validate_manifest "$OCTOPUS_EXTENSIONS_DIR/deep-11000/octopus-extension.json" 2>&1)" || deep11000_rc=$?

out_file="$sb/discover.json"
err_file="$sb/discover.err"
disc_rc=0
octo_extensions_discover --json >"$out_file" 2>"$err_file" || disc_rc=$?
discovered="$(cat "$out_file")"
disc_err="$(cat "$err_file")"
skipped="$(octo_extensions_skipped_count)"
valid_ids="$(jq -r '[.[].id] | join(",")' <<< "$discovered" 2>/dev/null || true)"

if assert_exit_code 1 "$deep1600_rc" "validate_manifest must exit 1 for 1600-level nested JSON" &&
   assert_not_equals "" "$deep1600_err" "validate_manifest must emit clean diagnostic for 1600-level JSON" &&
   assert_not_contains "$deep1600_err" "Traceback" "1600-level JSON diagnostic must not include Python Traceback" &&
   assert_exit_code 1 "$deep11000_rc" "validate_manifest must exit 1 for 11000-level nested JSON" &&
   assert_not_equals "" "$deep11000_err" "validate_manifest must emit clean diagnostic for 11000-level JSON" &&
   assert_not_contains "$deep11000_err" "Traceback" "11000-level JSON diagnostic must not include Python Traceback" &&
   assert_exit_code 0 "$disc_rc" "discover --json must exit 0 with deeply nested sibling manifests" &&
   assert_equals "" "$disc_err" "discover --json must emit zero stderr when skipping deeply nested manifests" &&
   assert_equals "good-sibling" "$valid_ids" "valid sibling extension must still be discovered cleanly" &&
   assert_equals "2" "$skipped" "both deeply nested manifests must be counted as skipped"; then
    test_pass
fi

#==============================================================================
# Direct CLI & Documentation Hygiene Tests
#==============================================================================

test_case "direct CLI invocation of scripts/lib/extensions.sh works end-to-end"
sb="$(make_sandbox cli)"
OCTOPUS_EXTENSIONS_DIR="$sb/user-ext"
PROJECT_EXTENSIONS_DIR="$sb/project-ext"
unset OCTOPUS_EXTENSIONS_DISABLE_PROJECT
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

cli_val_rc=0
bash "$EXT_LIB" validate "$OCTOPUS_EXTENSIONS_DIR/terraform-ops/octopus-extension.json" || cli_val_rc=$?

cli_disc_rc=0
cli_disc="$(bash "$EXT_LIB" discover --json)" || cli_disc_rc=$?

cli_persp_rc=0
cli_persp="$(bash "$EXT_LIB" list-perspectives --json)" || cli_persp_rc=$?

cli_get_rc=0
cli_get="$(bash "$EXT_LIB" get-perspective terraform-infra)" || cli_get_rc=$?

cli_disc_id=""
cli_persp_id=""
if [[ "$cli_disc_rc" -eq 0 ]]; then
    cli_disc_id="$(jq -r '.[0].id // ""' <<< "$cli_disc" 2>/dev/null || true)"
fi
if [[ "$cli_persp_rc" -eq 0 ]]; then
    cli_persp_id="$(jq -r '.[0].id // ""' <<< "$cli_persp" 2>/dev/null || true)"
fi

if assert_exit_code 0 "$cli_val_rc" "CLI validate should exit 0" &&
   assert_exit_code 0 "$cli_disc_rc" "CLI discover --json should exit 0" &&
   assert_exit_code 0 "$cli_persp_rc" "CLI list-perspectives --json should exit 0" &&
   assert_exit_code 0 "$cli_get_rc" "CLI get-perspective should exit 0" &&
   assert_equals "terraform-ops" "$cli_disc_id" "CLI discover should return terraform-ops" &&
   assert_equals "terraform-infra" "$cli_persp_id" "CLI list-perspectives should return terraform-infra" &&
   assert_contains "$cli_get" "CLI_PROMPT_TEXT" "CLI get-perspective should print prompt content"; then
    test_pass
fi

test_case "docs/EXTENSION-POINTS.md documents library status, trust boundary, opt-out flags, and platform spec sections"
if assert_file_exists "$EXT_DOC" "docs/EXTENSION-POINTS.md must exist" &&
   assert_file_contains "$EXT_DOC" "octopus-extension.json" "doc must reference octopus-extension.json" &&
   assert_file_contains "$EXT_DOC" "extension-manifest.schema.json" "doc must reference schema" &&
   assert_file_contains "$EXT_DOC" "terraform-infra" "doc must include Terraform review perspective example" &&
   assert_file_contains "$EXT_DOC" "scripts/lib/extensions.sh" "doc must show how to validate and inspect extensions" &&
   assert_file_contains "$EXT_DOC" "not yet auto-loaded" "doc must truthfully state extensions are not yet auto-loaded into runtime" &&
   assert_file_contains "$EXT_DOC" "Trust Boundary" "doc must include Trust Boundary section" &&
   assert_file_contains "$EXT_DOC" "OCTOPUS_EXTENSIONS_DISABLE_PROJECT" "doc must document OCTOPUS_EXTENSIONS_DISABLE_PROJECT opt-out" &&
   assert_file_contains "$EXT_DOC" 'PROJECT_EXTENSIONS_DIR=""' "doc must document PROJECT_EXTENSIONS_DIR empty opt-out" &&
   assert_file_contains "$EXT_DOC" "descriptor-capable" "doc must document descriptor-capable python3 requirement" &&
   assert_file_contains "$EXT_DOC" "fails closed" "doc must document fail-closed behavior when python3 is absent"; then
    test_pass
else
    test_fail "docs/EXTENSION-POINTS.md missing required sections"
fi

test_summary
