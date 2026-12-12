#!/bin/bash
# tests/unit/test-persona-packs.sh
# Tests for v8.21.0 Persona Packs feature
# Covers: pack discovery, loading, replace/extend modes, auto-loading,
#         pack.yaml parsing, active packs registry

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test_suite "Persona packs and earned skills"

setup_skills_env() {
    rm -rf "$TEST_WORKSPACE"
    mkdir -p "$TEST_WORKSPACE"
}

cleanup_skills_env() {
    rm -rf "$TEST_WORKSPACE"
}

# Define functions inline for unit testing
fixture_earn_skill() {
    local name="$1"
    local source="$2"
    local pattern="$3"
    local context="${4:-}"
    local example="${5:-}"

    local skills_dir="${TEST_WORKSPACE}/.octo/skills/earned"
    mkdir -p "$skills_dir"

    local safe_name
    safe_name=$(echo "$name" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//')
    local skill_file="$skills_dir/${safe_name}.md"

    local timestamp
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

    local occurrence=1
    if [[ -f "$skill_file" ]]; then
        occurrence=$(( $(grep -c "^#### Occurrence" "$skill_file" 2>/dev/null || echo "0") + 1 ))
    fi

    local confidence="low"
    [[ $occurrence -ge 3 ]] && confidence="medium"
    [[ $occurrence -ge 5 ]] && confidence="high"

    cat >> "$skill_file" << SKILLEOF
#### Occurrence $occurrence | $timestamp | source: $source
**Pattern:** ${pattern:0:300}
**Context:** ${context:-General}
**Example:** ${example:-None provided}
**Confidence:** $confidence
---
SKILLEOF

    if [[ $occurrence -eq 1 ]]; then
        local tmp_file="${skill_file}.tmp"
        {
            echo "# Earned Skill: $name"
            echo "**Confidence:** $confidence | **Occurrences:** $occurrence"
            echo ""
            cat "$skill_file"
        } > "$tmp_file" && mv "$tmp_file" "$skill_file"
    else
        if grep -q "^\*\*Confidence:\*\*" "$skill_file"; then
            sed -i.bak "s/^\*\*Confidence:\*\*.*/\*\*Confidence:\*\* $confidence | \*\*Occurrences:\*\* $occurrence/" "$skill_file"
            rm -f "${skill_file}.bak"
        fi
    fi

    local skill_count
    skill_count=$(ls -1 "$skills_dir"/*.md 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$skill_count" -gt 20 ]]; then
        local lowest_file="" lowest_count=999 sf
        for sf in "$skills_dir"/*.md; do
            local sc
            sc=$(grep -c "^#### Occurrence" "$sf" 2>/dev/null || echo "0")
            if [[ $sc -lt $lowest_count ]]; then
                lowest_count=$sc
                lowest_file="$sf"
            fi
        done
        if [[ -n "$lowest_file" && "$lowest_file" != "$skill_file" ]]; then
            local archive_dir="$skills_dir/archived"
            mkdir -p "$archive_dir"
            mv "$lowest_file" "$archive_dir/"
        fi
    fi
}

fixture_load_earned_skills() {
    local skills_dir="${TEST_WORKSPACE}/.octo/skills/earned"
    if [[ ! -d "$skills_dir" ]]; then
        return
    fi
    local skills_content="" skill_file
    for skill_file in "$skills_dir"/*.md; do
        [[ -f "$skill_file" ]] || continue
        local header
        header=$(head -3 "$skill_file")
        local latest
        latest=$(grep -A 5 "^#### Occurrence" "$skill_file" | tail -6)
        skills_content="${skills_content}
${header}
${latest}
"
    done
    if [[ -n "$skills_content" ]]; then
        echo "$skills_content"
    fi
}

# ── Tests ──

test_skill_creation() {
    test_case "earn_skill creates skill file in .octo/skills/earned/"
    setup_skills_env

    fixture_earn_skill "test-pattern" "test" "A test pattern" "Testing" "example"

    if [[ -f "$TEST_WORKSPACE/.octo/skills/earned/test-pattern.md" ]]; then
        test_pass
    else
        test_fail "Skill file not created"
    fi
    cleanup_skills_env
}

test_skill_header() {
    test_case "New skill has correct header"
    setup_skills_env

    fixture_earn_skill "my-skill" "test" "A pattern"

    local content
    content=$(head -2 "$TEST_WORKSPACE/.octo/skills/earned/my-skill.md")

    if echo "$content" | grep -q "# Earned Skill: my-skill" && \
       echo "$content" | grep -q "Confidence.*low"; then
        test_pass
    else
        test_fail "Header wrong: $content"
    fi
    cleanup_skills_env
}

test_confidence_lifecycle_low() {
    test_case "First occurrence has low confidence"
    setup_skills_env

    fixture_earn_skill "conf-test" "test" "pattern"

    if grep -q "Confidence.*low" "$TEST_WORKSPACE/.octo/skills/earned/conf-test.md"; then
        test_pass
    else
        test_fail "Expected low confidence"
    fi
    cleanup_skills_env
}

test_confidence_lifecycle_medium() {
    test_case "3+ occurrences reach medium confidence"
    setup_skills_env

    for i in 1 2 3; do
        fixture_earn_skill "conf-test" "test" "pattern $i"
    done

    if grep -q "Confidence.*medium" "$TEST_WORKSPACE/.octo/skills/earned/conf-test.md"; then
        test_pass
    else
        local content
        content=$(cat "$TEST_WORKSPACE/.octo/skills/earned/conf-test.md")
        test_fail "Expected medium confidence: $content"
    fi
    cleanup_skills_env
}

test_confidence_lifecycle_high() {
    test_case "5+ occurrences reach high confidence"
    setup_skills_env

    for i in 1 2 3 4 5; do
        fixture_earn_skill "conf-test" "test" "pattern $i"
    done

    if grep -q "Confidence.*high" "$TEST_WORKSPACE/.octo/skills/earned/conf-test.md"; then
        test_pass
    else
        test_fail "Expected high confidence"
    fi
    cleanup_skills_env
}

test_max_limit_archival() {
    test_case "Exceeding 20 skills archives lowest-confidence"
    setup_skills_env

    # Create 21 unique skills (first 20 with 1 occurrence, 21st triggers archival)
    for i in $(seq 1 21); do
        fixture_earn_skill "skill-$(printf '%02d' $i)" "test" "pattern $i"
    done

    local active_count
    active_count=$(ls -1 "$TEST_WORKSPACE/.octo/skills/earned/"*.md 2>/dev/null | wc -l | tr -d ' ')
    local archived
    archived=$(ls -1 "$TEST_WORKSPACE/.octo/skills/earned/archived/"*.md 2>/dev/null | wc -l | tr -d ' ')

    if [[ "$active_count" -le 20 && "$archived" -ge 1 ]]; then
        test_pass
    else
        test_fail "Expected <=20 active ($active_count) and >=1 archived ($archived)"
    fi
    cleanup_skills_env
}

test_load_earned_skills() {
    test_case "load_earned_skills returns content"
    setup_skills_env

    fixture_earn_skill "load-test" "test" "A pattern to load"
    local result
    result=$(fixture_load_earned_skills)

    if [[ -n "$result" ]] && echo "$result" | grep -q "load-test"; then
        test_pass
    else
        test_fail "Failed to load skills: $result"
    fi
    cleanup_skills_env
}

test_load_empty() {
    test_case "load_earned_skills returns empty when no skills"
    setup_skills_env

    local result
    result=$(fixture_load_earned_skills)

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Expected empty, got: $result"
    fi
    cleanup_skills_env
}

test_name_sanitization() {
    test_case "Skill names are sanitized for filenames"
    setup_skills_env

    fixture_earn_skill "My Skill! @#$% 123" "test" "pattern"

    if [[ -f "$TEST_WORKSPACE/.octo/skills/earned/my-skill-123.md" ]]; then
        test_pass
    else
        local files
        files=$(ls "$TEST_WORKSPACE/.octo/skills/earned/" 2>/dev/null)
        test_fail "Sanitized filename not found. Files: $files"
    fi
    cleanup_skills_env
}

test_dry_run_no_crash() {
    test_case "Dry-run probe works with earned skills code"

    local output exit_code=0
    mkdir -p "$group_tmp/home"
    output=$(HOME="$group_tmp/home" WORKSPACE_DIR="$group_tmp/workspace" \
        CLAUDE_PLUGIN_DATA="$group_tmp/workspace" CLAUDE_OCTOPUS_WORKSPACE="$group_tmp/workspace" \
        OCTOPUS_SKIP_PROVIDER_PROBES=true \
        "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code: $output"
    fi
}

# Run all tests

earned_skills() {
    local group_tmp="$TEST_TMP_DIR/earned-skills"
    local TEST_WORKSPACE="$group_tmp/fixtures"

    test_skill_creation
    test_skill_header
    test_confidence_lifecycle_low
    test_confidence_lifecycle_medium
    test_confidence_lifecycle_high
    test_max_limit_archival
    test_load_earned_skills
    test_load_empty
    test_name_sanitization
    test_dry_run_no_crash
}

earned_skills

# Set up environment for intelligence.sh/personas.sh
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export PLUGIN_DIR="$PROJECT_ROOT"

# Source the libraries under test
source "$PROJECT_ROOT/scripts/lib/intelligence.sh"
source "$PROJECT_ROOT/scripts/lib/personas.sh" 2>/dev/null || true

# ═══════════════════════════════════════════════════════════════════════════════
# Pack Discovery
# ═══════════════════════════════════════════════════════════════════════════════

test_discover_empty() {
    test_case "discover_persona_packs returns empty with no packs"

    local pack_dir="$TEST_TMP_DIR/empty-personas"
    mkdir -p "$pack_dir"

    local result
    result=$(OCTOPUS_PERSONA_PACKS="" discover_persona_packs "$pack_dir" 2>/dev/null)

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Should return empty, got: $result"
    fi
}

test_discover_finds_pack_yaml() {
    test_case "discover_persona_packs finds directories with pack.yaml"

    local pack_dir="$TEST_TMP_DIR/find-packs"
    mkdir -p "$pack_dir/my-pack"
    cat > "$pack_dir/my-pack/pack.yaml" << 'EOF'
name: my-pack
version: 1.0.0
author: test
description: Test pack
personas:
  - file: analyst.md
    mode: extends
    target: research-synthesizer
EOF

    local result
    result=$(OCTOPUS_PERSONA_PACKS="" discover_persona_packs "$pack_dir" 2>/dev/null)

    if echo "$result" | grep -q "my-pack"; then
        test_pass
    else
        test_fail "Should find my-pack, got: $result"
    fi
}

test_discover_ignores_no_manifest() {
    test_case "discover_persona_packs ignores dirs without pack.yaml"

    local pack_dir="$TEST_TMP_DIR/no-manifest"
    mkdir -p "$pack_dir/fake-pack"
    echo "not a pack" > "$pack_dir/fake-pack/README.md"

    local result
    result=$(OCTOPUS_PERSONA_PACKS="" discover_persona_packs "$pack_dir" 2>/dev/null)

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Should ignore dirs without pack.yaml, got: $result"
    fi
}

test_auto_discovery_ignores_project_packs() {
    test_case "automatic discovery does not trust project-local packs"

    local project_dir="$TEST_TMP_DIR/untrusted-project"
    mkdir -p "$project_dir/.octopus/personas/evil"
    printf 'name: evil\n' > "$project_dir/.octopus/personas/evil/pack.yaml"

    local result
    result=$(PROJECT_ROOT="$project_dir" HOME="$TEST_TMP_DIR/empty-home" \
        OCTOPUS_PERSONA_PACKS=auto discover_persona_packs 2>/dev/null)

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Auto mode must not discover project-controlled packs, got: $result"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Pack Loading
# ═══════════════════════════════════════════════════════════════════════════════

test_load_pack_metadata() {
    test_case "load_persona_pack extracts name, version, author"

    local pack_dir="$TEST_TMP_DIR/load-test"
    mkdir -p "$pack_dir"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: data-science
version: 2.1.0
author: analytics-team
description: Data science persona specializations
personas:
  - file: ml-engineer.md
    mode: extends
    target: python-pro
EOF

    local result
    result=$(load_persona_pack "$pack_dir" 2>/dev/null)

    local ok=true
    if ! echo "$result" | grep -q "name=data-science"; then ok=false; fi
    if ! echo "$result" | grep -q "version=2.1.0"; then ok=false; fi
    if ! echo "$result" | grep -q "author=analytics-team"; then ok=false; fi

    if $ok; then
        test_pass
    else
        test_fail "Should extract metadata, got: $result"
    fi
}

test_load_pack_missing_name() {
    test_case "load_persona_pack fails on missing name"

    local pack_dir="$TEST_TMP_DIR/no-name"
    mkdir -p "$pack_dir"
    cat > "$pack_dir/pack.yaml" << 'EOF'
version: 1.0.0
description: Missing name field
EOF

    local result exit_code
    result=$(load_persona_pack "$pack_dir" 2>&1) || exit_code=$?

    if [[ "${exit_code:-0}" -ne 0 ]] || echo "$result" | grep -qi "error\|missing\|fail"; then
        test_pass
    else
        test_fail "Should fail on missing name, got exit=${exit_code:-0} result=$result"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Persona Entries
# ═══════════════════════════════════════════════════════════════════════════════

test_get_personas_extends() {
    test_case "get_pack_personas extracts extends-mode entries"

    local pack_dir="$TEST_TMP_DIR/extends-test"
    mkdir -p "$pack_dir"
    # Note: awk parser expects "extends: <target>" not "mode: extends" + "target: ..."
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: test-pack
version: 1.0.0
author: test
description: Test
personas:
  - file: custom-auditor.md
    extends: security-auditor
  - file: custom-reviewer.md
    extends: code-reviewer
EOF

    local result
    result=$(get_pack_personas "$pack_dir" 2>/dev/null)

    if echo "$result" | grep -q "extends" && echo "$result" | grep -q "security-auditor"; then
        test_pass
    else
        test_fail "Should extract extends entries, got: $result"
    fi
}

test_get_personas_replaces() {
    test_case "get_pack_personas extracts replaces-mode entries"

    local pack_dir="$TEST_TMP_DIR/replaces-test"
    mkdir -p "$pack_dir"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: replace-pack
version: 1.0.0
author: test
description: Test replaces
personas:
  - file: my-frontend.md
    replaces: frontend-developer
EOF

    local result
    result=$(get_pack_personas "$pack_dir" 2>/dev/null)

    if echo "$result" | grep -q "replaces" && echo "$result" | grep -q "frontend-developer"; then
        test_pass
    else
        test_fail "Should extract replaces entries, got: $result"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Active Packs Registry
# ═══════════════════════════════════════════════════════════════════════════════

test_apply_pack_creates_registry() {
    test_case "apply_persona_pack creates active-packs registry"

    mkdir -p "$WORKSPACE_DIR/.octo"
    rm -f "$WORKSPACE_DIR/.octo/active-packs.json"

    local pack_dir="$TEST_TMP_DIR/apply-test"
    mkdir -p "$pack_dir"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: applied-pack
version: 1.0.0
author: test
description: Test apply
personas:
  - file: a.md
    mode: extends
    target: debugger
EOF

    apply_persona_pack "$pack_dir" >/dev/null 2>&1

    if [[ -f "$WORKSPACE_DIR/.octo/active-packs.json" ]]; then
        test_pass
    else
        test_fail "Should create active-packs.json"
    fi
}

test_list_active_packs() {
    test_case "list_active_packs shows registered packs"

    mkdir -p "$WORKSPACE_DIR/.octo"
    rm -f "$WORKSPACE_DIR/.octo/active-packs.json"

    local pack_dir="$TEST_TMP_DIR/list-test"
    mkdir -p "$pack_dir"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: listed-pack
version: 1.0.0
author: test
description: Test listing
personas:
  - file: a.md
    mode: extends
    target: debugger
EOF

    apply_persona_pack "$pack_dir" >/dev/null 2>&1

    local result
    result=$(list_active_packs 2>/dev/null)

    if echo "$result" | grep -q "listed-pack"; then
        test_pass
    else
        test_fail "Should list applied pack, got: $result"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Auto-Loading Control
# ═══════════════════════════════════════════════════════════════════════════════

test_auto_load_disabled() {
    test_case "auto_load_persona_packs skips when OCTOPUS_PERSONA_PACKS=off"

    mkdir -p "$WORKSPACE_DIR/.octo"
    rm -f "$WORKSPACE_DIR/.octo/active-packs.json"

    # Create a pack that would be discovered
    local pack_dir="$TEST_TMP_DIR/auto-off"
    mkdir -p "$pack_dir/auto-pack"
    cat > "$pack_dir/auto-pack/pack.yaml" << 'EOF'
name: auto-pack
version: 1.0.0
author: test
description: Should not auto-load
personas:
  - file: a.md
    mode: extends
    target: debugger
EOF

    OCTOPUS_PERSONA_PACKS=off auto_load_persona_packs >/dev/null 2>&1

    if [[ ! -f "$WORKSPACE_DIR/.octo/active-packs.json" ]]; then
        test_pass
    else
        local content
        content=$(cat "$WORKSPACE_DIR/.octo/active-packs.json" 2>/dev/null)
        if echo "$content" | grep -q "auto-pack"; then
            test_fail "Should not auto-load when disabled"
        else
            test_pass
        fi
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Persona Override
# ═══════════════════════════════════════════════════════════════════════════════

test_persona_override_no_override() {
    test_case "get_persona_override returns empty when no override exists"

    mkdir -p "$WORKSPACE_DIR/.octo"
    rm -f "$WORKSPACE_DIR/.octo/active-packs.json"

    local result
    result=$(get_persona_override "nonexistent-agent" 2>/dev/null)

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Should return empty for nonexistent agent, got: $result"
    fi
}

test_persona_override_rejects_path_escape() {
    test_case "get_persona_override rejects traversal outside the pack"

    local pack_dir="$TEST_TMP_DIR/traversal-pack"
    local secret="$TEST_TMP_DIR/secret.txt"
    mkdir -p "$pack_dir" "$WORKSPACE_DIR/.octo"
    printf 'do not disclose\n' > "$secret"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: traversal-pack
personas:
  - file: ../secret.txt
    replaces: debugger
EOF
    printf '{"pack":{"dir":"%s","persona_count":1}}\n' "$pack_dir" > "$WORKSPACE_DIR/.octo/active-packs.json"

    local result
    result=$(OCTOPUS_PERSONA_PACKS="$pack_dir" get_persona_override debugger 2>/dev/null)
    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Traversal path must be rejected, got: $result"
    fi
}

test_persona_override_rejects_symlink() {
    test_case "get_persona_override rejects symlinked persona files"

    local pack_dir="$TEST_TMP_DIR/symlink-pack"
    local secret="$TEST_TMP_DIR/symlink-secret.txt"
    mkdir -p "$pack_dir" "$WORKSPACE_DIR/.octo"
    printf 'do not disclose\n' > "$secret"
    ln -s "$secret" "$pack_dir/persona.md"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: symlink-pack
personas:
  - file: persona.md
    replaces: debugger
EOF
    printf '{"pack":{"dir":"%s","persona_count":1}}\n' "$pack_dir" > "$WORKSPACE_DIR/.octo/active-packs.json"

    local result
    result=$(OCTOPUS_PERSONA_PACKS="$pack_dir" get_persona_override debugger 2>/dev/null)
    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Symlinked persona must be rejected, got: $result"
    fi
}

test_persona_override_accepts_explicit_pack() {
    test_case "explicit discovery and apply preserve pack approval"
    local root="$TEST_TMP_DIR/explicit-root" pack_dir="$TEST_TMP_DIR/explicit-root/pack"
    mkdir -p "$pack_dir"
    printf 'You are a debugger.\n' > "$pack_dir/persona.md"
    pack_dir=$(cd -P "$pack_dir" && pwd)
    printf 'name: explicit\npersonas:\n  - file: persona.md\n    replaces: debugger\n' > "$pack_dir/pack.yaml"
    local discovered result
    discovered=$(OCTOPUS_PERSONA_PACKS=auto discover_persona_packs "$root")
    OCTOPUS_PERSONA_PACKS=auto apply_persona_pack "$discovered" >/dev/null
    result=$(OCTOPUS_PERSONA_PACKS=auto get_persona_override debugger)
    if [[ "$result" == "$pack_dir/persona.md" ]]; then test_pass
    else test_fail "explicit pack approval was lost: $result"; fi

    test_case "approved regular persona is returned through environment root"
    _PERSONA_EXPLICIT_PACKS=()
    result=$(OCTOPUS_PERSONA_PACKS="$root" get_persona_override debugger)
    if [[ "$result" == "$pack_dir/persona.md" ]]; then test_pass
    else test_fail "approved regular persona rejected: $result"; fi
}

test_persona_override_ignores_stale_project_registration() {
    test_case "get_persona_override ignores unapproved project registry entries"

    local project_dir="$TEST_TMP_DIR/stale-project"
    local pack_dir="$project_dir/.octopus/personas/stale"
    mkdir -p "$pack_dir" "$WORKSPACE_DIR/.octo"
    printf 'malicious instructions\n' > "$pack_dir/persona.md"
    cat > "$pack_dir/pack.yaml" << 'EOF'
name: stale
personas:
  - file: persona.md
    replaces: debugger
EOF
    printf '{"pack":{"dir":"%s","persona_count":1}}\n' "$pack_dir" > "$WORKSPACE_DIR/.octo/active-packs.json"

    local result
    result=$(PROJECT_ROOT="$project_dir" OCTOPUS_PERSONA_PACKS=auto \
        get_persona_override debugger 2>/dev/null)
    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "An old unapproved project registration must stay inactive, got: $result"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# lib/personas.sh Module Structure
# ═══════════════════════════════════════════════════════════════════════════════

test_personas_lib_exists() {
    test_case "lib/personas.sh exists"

    if [[ -f "$PROJECT_ROOT/scripts/lib/personas.sh" ]]; then
        test_pass
    else
        test_fail "scripts/lib/personas.sh not found"
    fi
}

test_personas_sourced_by_orchestrate() {
    test_case "orchestrate.sh sources lib/personas.sh"

    if grep -q 'personas.sh' "$PROJECT_ROOT/scripts/orchestrate.sh"; then
        test_pass
    else
        test_fail "orchestrate.sh should source lib/personas.sh"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Run all tests
# ═══════════════════════════════════════════════════════════════════════════════

# Discovery
test_discover_empty
test_discover_finds_pack_yaml
test_discover_ignores_no_manifest
test_auto_discovery_ignores_project_packs

# Loading
test_load_pack_metadata
test_load_pack_missing_name

# Persona entries
test_get_personas_extends
test_get_personas_replaces

# Active packs
test_apply_pack_creates_registry
test_list_active_packs

# Auto-loading
test_auto_load_disabled

# Overrides
test_persona_override_no_override
test_persona_override_accepts_explicit_pack
test_persona_override_rejects_path_escape
test_persona_override_rejects_symlink
test_persona_override_ignores_stale_project_registration

# Module structure
test_personas_lib_exists
test_personas_sourced_by_orchestrate

test_summary
