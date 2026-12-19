#!/usr/bin/env bash
# Factory command generation, cost approval, and metadata.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

factory_command_generation_cases() {
    # Regression coverage for Factory/Cursor command generation and portable roots.



    test_suite "Factory command generation"

    GENERATOR="$PROJECT_ROOT/scripts/build-factory-skills.sh"

    test_case "check-mode temporary output is cleaned on exit and termination"
    if grep -Eq "trap 'rm -rf \"\\\$CHECK_ROOT\"' EXIT INT TERM" "$GENERATOR"; then
        test_pass
    else
        test_fail "Factory check root is not trapped for EXIT, INT, and TERM"
    fi

    test_case "commands without descriptions reach the explicit skip path"
    fixture="$TEST_TMP_DIR/factory-fixture"
    mkdir -p "$fixture/scripts" "$fixture/commands" "$fixture/.claude/agents" \
        "$fixture/.claude/skills/skill-doctor" "$fixture/.cursor-plugin/commands" \
        "$fixture/adapters/factory/.factory-plugin"
    printf '%s\n' '{"name":"claude-octopus"}' > "$fixture/adapters/factory/.factory-plugin/plugin.json"
    mkdir -p "$fixture/portable"
    printf '%s\n' '# Portable fixture' > "$fixture/portable/OCTOPUS.md"
    cp "$GENERATOR" "$fixture/scripts/build-factory-skills.sh"
    # Sourced by --clean for its output paths; run directly for skill targets.
    cat > "$fixture/scripts/build-codex-skills.sh" <<'STUB'
#!/usr/bin/env bash
STUB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="$STUB_ROOT/codex-skills"
NATIVE_OUTPUT_DIR="$STUB_ROOT/skills"
prepare_target_dir() { rm -rf "$1"; mkdir -p "$1"; }
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
if [[ "${1:-} ${2:-}" == "--target portable" ]]; then
    doctor="$STUB_ROOT/portable-skills/skill-doctor/SKILL.md"
    if [[ "${3:-}" == --check ]]; then
        [[ -f "$doctor" ]]
        exit
    fi
    mkdir -p "${doctor%/*}"
    printf -- '---\nname: skill-doctor\ndescription: Fixture Doctor\n---\n' > "$doctor"
fi
exit 0
STUB
    chmod +x "$fixture/scripts/build-codex-skills.sh"
    cat > "$fixture/commands/valid.md" <<'COMMAND'
---
description: "[advanced] A valid command"
argument-hint: "[--format json]"
---

# Valid
COMMAND
    cat > "$fixture/commands/runner.md" <<'COMMAND'
---
description: Runner fixture
---

"$CLAUDE_PLUGIN_ROOT/scripts/orchestrate.sh" run
Read `${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/.claude/skills/x.md`.
Read `${CLAUDE_PLUGIN_ROOT}/.claude/skills/skill-doctor/SKILL.md`.
Feature: $ARGUMENTS.feature
Agent(subagent_type: "feature-dev:code-reviewer")
COMMAND
    cat > "$fixture/commands/missing.md" <<'COMMAND'
---
allowed-tools: Bash
---

# Missing description
COMMAND
    cat > "$fixture/commands/escaped.md" <<'COMMAND'
---
description: "Path C:\\temp\\octo; line\nnext; tab\tstop; snowman \u2603"
argument-hint: "quote: \"yes\"; slash: \\"
---

# Escaped metadata
COMMAND
    cat > "$fixture/.claude/skills/skill-doctor/SKILL.md" <<'SKILL'
---
name: skill-doctor
description: Fixture Doctor
---

# Doctor
SKILL
    cat > "$fixture/.claude/agents/reviewer.md" <<'AGENT'
---
description: "Review fixture changes"
model: opus
---

# Reviewer
AGENT
    if output="$(bash "$fixture/scripts/build-factory-skills.sh" 2>&1)" &&
       [[ "$output" == *"SKIP (no description): missing.md"* ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-valid.md" ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-escaped.md" ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-doctor.md" ]] &&
       [[ ! -e "$fixture/.cursor-plugin/commands/octo-missing.md" ]] &&
       grep -Fq 'description: "[advanced] A valid command"' \
           "$fixture/.cursor-plugin/commands/octo-valid.md" &&
       grep -Fq 'argument-hint: "[--format json]"' \
           "$fixture/.cursor-plugin/commands/octo-valid.md" &&
       grep -Fq 'description: "Path C:\\temp\\octo; line next; tab stop; snowman ☃"' \
           "$fixture/.cursor-plugin/commands/octo-escaped.md" &&
       grep -Fq 'argument-hint: "quote: \"yes\"; slash: \\"' \
           "$fixture/.cursor-plugin/commands/octo-escaped.md" &&
       grep -Fq 'allowed-tools: Bash, Read, Glob, Grep, AskUserQuestion' \
           "$fixture/.cursor-plugin/commands/octo-doctor.md" &&
       grep -Fq 'description: "Review fixture changes"' \
           "$fixture/agents/droids/octo-reviewer.md"; then
        test_pass
    else
        test_fail "generation skipped a valid command or complete Doctor adapter: $output"
    fi

    test_case "unsupported YAML escapes fail explicitly"
    cat > "$fixture/commands/invalid-escape.md" <<'COMMAND'
---
description: "invalid \q escape"
---

# Invalid escape
COMMAND
    if invalid_output="$(bash "$fixture/scripts/build-factory-skills.sh" 2>&1)"; then
        test_fail "Factory generation accepted an unsupported YAML escape"
    elif [[ "$invalid_output" == *'unsupported YAML escape \q'* ]]; then
        test_pass
    else
        test_fail "Factory generation failed without an actionable YAML escape error: $invalid_output"
    fi
    rm -f "$fixture/commands/invalid-escape.md"
    if ! bash "$fixture/scripts/build-factory-skills.sh" >/dev/null 2>&1; then
        test_fail "Factory fixture did not recover after removing invalid metadata"
    fi

    test_case "generated command descriptions do not retain source quote characters"
    if grep -R -E '^(description|argument-hint): "\\".*\\""$' \
        "$PROJECT_ROOT/.cursor-plugin/commands" >/dev/null 2>&1; then
        test_fail "generated command metadata contains literal leading and trailing quotes"
    else
        test_pass
    fi

    test_case "check mode accepts generated output without modifying it"
    before_check="$(find "$fixture/.cursor-plugin/commands" -type f -exec cksum {} \; | sort)"
    if check_output="$(bash "$fixture/scripts/build-factory-skills.sh" --check 2>&1)" &&
       [[ "$(find "$fixture/.cursor-plugin/commands" -type f -exec cksum {} \; | sort)" == "$before_check" ]]; then
        test_pass
    else
        test_fail "Factory --check failed or modified generated output: ${check_output:-<empty>}"
    fi

    factory_pkg="$fixture/adapters/factory"
    runtime_ref="$(sed -n "s/^FACTORY_RUNTIME_ROOT='\(.*\)'\$/\1/p" "$GENERATOR")"
    package_ref="\${DROID_PLUGIN_ROOT:-$runtime_ref/adapters/factory}"
    test_case "adapters/factory gets portable skills, droids, and runtime-rooted commands"
    if [[ -f "$factory_pkg/skills/skill-doctor/SKILL.md" ]] &&
       [[ -f "$factory_pkg/droids/octo-reviewer.md" ]] &&
       [[ -f "$factory_pkg/commands/octo-doctor.md" ]] &&
       grep -Fq "\"$runtime_ref/scripts/orchestrate.sh\" run" "$factory_pkg/commands/octo-runner.md" &&
       grep -Fq "$runtime_ref/.claude/skills/x.md" "$factory_pkg/commands/octo-runner.md" &&
       ! grep -q 'CLAUDE_PLUGIN_ROOT' "$factory_pkg/commands/octo-runner.md" &&
       grep -q 'CLAUDE_PLUGIN_ROOT/scripts' "$fixture/.cursor-plugin/commands/octo-runner.md"; then
        test_pass
    else
        test_fail "adapters/factory was not generated with runtime-rooted commands"
    fi

    test_case "Factory commands use packaged skills, \$ARGUMENTS, and Droid subagents"
    if [[ -n "$runtime_ref" ]] &&
       grep -Fq "$package_ref/skills/skill-doctor/SKILL.md" "$factory_pkg/commands/octo-runner.md" &&
       grep -Fxq 'Feature: $ARGUMENTS' "$factory_pkg/commands/octo-runner.md" &&
       grep -Fq 'subagent_type: "octo-code-reviewer"' "$factory_pkg/commands/octo-runner.md" &&
       ! grep -Fq '.claude/skills/skill-doctor' "$factory_pkg/commands/octo-runner.md"; then
        test_pass
    else
        test_fail "Factory command rewrites missing in octo-runner.md"
    fi

    test_case "Factory droids replace bare Claude model aliases with inherit"
    if grep -Fxq 'model: inherit' "$factory_pkg/droids/octo-reviewer.md" &&
       grep -Fxq 'model: inherit' "$fixture/agents/droids/octo-reviewer.md"; then
        test_pass
    else
        test_fail "bare model alias survived in Factory droids"
    fi

    test_case "Factory package carries portable/OCTOPUS.md and an index README"
    if cmp -s "$fixture/portable/OCTOPUS.md" "$factory_pkg/portable/OCTOPUS.md" &&
       grep -Fq '](portable/OCTOPUS.md)' "$factory_pkg/README.md" &&
       grep -Fq '](skills/INDEX.md)' "$factory_pkg/README.md" &&
       grep -Fq '](commands/octo-runner.md)' "$factory_pkg/README.md" &&
       grep -Fq '](droids/octo-reviewer.md)' "$factory_pkg/README.md"; then
        test_pass
    else
        test_fail "adapters/factory/portable/OCTOPUS.md or README.md index missing"
    fi

    test_case "check mode rejects a stale package README or portable copy"
    readme_ok=true
    printf 'stale\n' >> "$factory_pkg/README.md"
    bash "$fixture/scripts/build-factory-skills.sh" --check >/dev/null 2>&1 && readme_ok=false
    bash "$fixture/scripts/build-factory-skills.sh" >/dev/null 2>&1
    printf 'stale\n' >> "$factory_pkg/portable/OCTOPUS.md"
    bash "$fixture/scripts/build-factory-skills.sh" --check >/dev/null 2>&1 && readme_ok=false
    bash "$fixture/scripts/build-factory-skills.sh" >/dev/null 2>&1
    if $readme_ok; then test_pass; else test_fail "--check accepted a stale README.md or portable/OCTOPUS.md"; fi

    test_case "runtime root resolves a cache-only Claude Code install and skips stale roots"
    cache_home="$TEST_TMP_DIR/cache home"
    cache_runtime="$cache_home/.claude/plugins/cache/nyldn-plugins/octo/9.9.9"
    stale_root="$TEST_TMP_DIR/stale root"
    noisy_bin="$TEST_TMP_DIR/noisy bin"
    mkdir -p "$cache_runtime/scripts" "$stale_root/scripts/orchestrate.sh" "$noisy_bin"
    printf '#!/bin/sh\n' > "$cache_runtime/scripts/orchestrate.sh"
    chmod +x "$cache_runtime/scripts/orchestrate.sh"
    printf '#!/bin/sh\necho "%s"\nexit 4\n' "$stale_root" > "$noisy_bin/octopus"
    chmod +x "$noisy_bin/octopus"
    resolved="$(env -i PATH="$noisy_bin:/usr/bin:/bin" HOME="$cache_home" OCTOPUS_PLUGIN_ROOT="$stale_root" \
        "$BASH" -c "printf '%s' \"$runtime_ref\"" 2>/dev/null)"
    fallback="$(env -i PATH=/usr/bin:/bin HOME="$TEST_TMP_DIR/no home" "$BASH" -c "printf '%s' \"$runtime_ref\"" 2>/dev/null)"
    if [[ "$resolved" == "$cache_runtime" && "$fallback" == "$TEST_TMP_DIR/no home/.claude-octopus/plugin" ]]; then
        test_pass
    else
        test_fail "runtime root resolved to '${resolved}' (fallback '${fallback}')"
    fi

    test_case "check mode compares adapters/factory against fresh output"
    printf 'stale\n' >> "$factory_pkg/commands/octo-runner.md"
    if bash "$fixture/scripts/build-factory-skills.sh" --check >/dev/null 2>&1; then
        test_fail "Factory --check accepted a stale adapters/factory command"
    else
        test_pass
    fi
    bash "$fixture/scripts/build-factory-skills.sh" >/dev/null 2>&1

    test_case "symlinked output and adapter parents are refused in write, check, and clean modes"
    mkdir -p "$fixture/skills" "$fixture/codex-skills"
    printf 'sentinel\n' > "$fixture/skills/.keep"
    printf 'sentinel\n' > "$fixture/codex-skills/.keep"
    symlink_refused=true
    for link_rel in skills codex-skills portable-skills adapters adapters/factory; do
        outside="$TEST_TMP_DIR/outside-${link_rel//\//-}"
        rm -rf "$outside"
        cp -R "$fixture/$link_rel" "$outside"
        mv "$fixture/$link_rel" "$fixture/$link_rel.saved"
        ln -s "$outside" "$fixture/$link_rel"
        before="$(cd "$outside" && find . | LC_ALL=C sort && find . -type f -exec cksum {} \; | LC_ALL=C sort)"
        for mode in "" --check --clean; do
            if bash "$fixture/scripts/build-factory-skills.sh" $mode >/dev/null 2>&1; then
                symlink_refused=false
            fi
        done
        after="$(cd "$outside" && find . | LC_ALL=C sort && find . -type f -exec cksum {} \; | LC_ALL=C sort)"
        [[ "$before" == "$after" && -L "$fixture/$link_rel" ]] || symlink_refused=false
        rm "$fixture/$link_rel"
        mv "$fixture/$link_rel.saved" "$fixture/$link_rel"
    done
    if [[ "$symlink_refused" == true ]]; then
        test_pass
    else
        test_fail "build-factory-skills.sh used or modified a symlinked output or adapters parent"
    fi

    test_case "clean mode removes generated Factory mirrors and keeps the manifest"
    if bash "$fixture/scripts/build-factory-skills.sh" --clean >/dev/null 2>&1 &&
       [[ ! -e "$factory_pkg/skills" && ! -e "$factory_pkg/commands" && ! -e "$factory_pkg/droids" ]] &&
       [[ ! -e "$fixture/.cursor-plugin/commands" && ! -e "$fixture/agents/droids" ]] &&
       [[ -f "$factory_pkg/.factory-plugin/plugin.json" ]]; then
        test_pass
    else
        test_fail "--clean left generated Factory output or removed the Factory manifest"
    fi

    test_case "portable commands resolve the installed plugin root"
    portable_failures=""
    for command_file in usage whats-new; do
        if ! grep -Fq '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}' \
            "$PROJECT_ROOT/commands/${command_file}.md"; then
            portable_failures+="${command_file} has no installed-root fallback"$'\n'
        fi
    done
    if [[ -z "$portable_failures" ]]; then
        test_pass
    else
        test_fail "$portable_failures"
    fi

    test_case "whats-new describes only outstanding unrecorded choices"
    if grep -Eqi 'revisit(s|ed|ing)? (a )?choice|revisit a settled choice' \
        "$PROJECT_ROOT/commands/whats-new.md"; then
        test_fail "whats-new promises a revisit path that the ledger excludes"
    else
        test_pass
    fi

    test_summary
}

factory_cost_approval_cases() {
    test_suite "Factory workflow cost approval"

    mkdir -p "$TEST_TMP_DIR/plugin/scripts" "$TEST_TMP_DIR/bin"
    cat > "$TEST_TMP_DIR/plugin/scripts/orchestrate.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' invoked >> "$FACTORY_TEST_DISPATCH.count"
printf '%s\n' "$@" > "$FACTORY_TEST_DISPATCH"
printf '%s\n' "${OCTOPUS_FACTORY_SHOW_EVIDENCE:-}" > "$FACTORY_TEST_DISPATCH.evidence"
printf '%s\n' "${OCTOPUS_FACTORY_SATISFACTION_TARGET:-}" > "$FACTORY_TEST_DISPATCH.target"
STUB
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_TMP_DIR/bin/codex"
    chmod +x "$TEST_TMP_DIR/plugin/scripts/orchestrate.sh" "$TEST_TMP_DIR/bin/codex"

    # Exercise the published Bash recipes using a spec and an inert dispatcher.
    cd "$TEST_TMP_DIR"
    printf '# Factory spec\n' > '<spec_path>'
    export CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/plugin"
    export FACTORY_TEST_DISPATCH="$TEST_TMP_DIR/dispatched"
    export PATH="$TEST_TMP_DIR/bin:$PATH"
    mkdir -p "$TEST_TMP_DIR/droid-cache"
    for surface in .claude/skills/skill-factory/SKILL.md skills/skill-factory/SKILL.md \
        codex-skills/skill-factory/SKILL.md commands/factory.md .cursor-plugin/commands/octo-factory.md \
        adapters/factory/commands/octo-factory.md; do
        # Droid points CLAUDE_PLUGIN_ROOT at a cache without scripts/; the runtime is separate.
        if [[ "$surface" == adapters/factory/* ]]; then
            export OCTOPUS_PLUGIN_ROOT="$TEST_TMP_DIR/plugin"
            export CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache"
        fi
        operations=(factory)
        [[ "$surface" == *SKILL.md ]] && operations+=(spawn)
        for operation in "${operations[@]}"; do
            recipe="$TEST_TMP_DIR/$operation.sh"
            awk -v operation="$operation" '
            /^\140\140\140bash$/ { body = ""; found = 0; in_block = 1; next }
            /^\140\140\140$/ && in_block { if (found) print body; in_block = 0; next }
            in_block {
                body = body $0 "\n"
                if (operation == "spawn" && /orchestrate\.sh.* spawn /) found = 1
                if (operation == "factory" && /factory --spec /) found = 1
            }
        ' "$PROJECT_ROOT/$surface" > "$recipe"
            approvals=(decline '' skip approve approve-ci)
            [[ "$operation" != factory ]] || approvals+=(approve-spec)
            for approval in "${approvals[@]}"; do
                test_case "$surface $operation with approval '${approval:-missing}'"
                rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count" \
                    "$FACTORY_TEST_DISPATCH.evidence" "$FACTORY_TEST_DISPATCH.target"
                rc=0
                inherited_target='' stale_target='' custom_target=''
                recipe_approval="$approval"
                if [[ "$approval" == approve-spec ]]; then
                    recipe_approval=approve
                elif [[ "$operation" == factory ]]; then
                    inherited_target=0.94
                    stale_target=0.86
                    [[ "$approval" != approve-ci ]] || custom_target=0.990
                fi
                rendered_recipe="$recipe"
                if [[ -n "$custom_target" ]]; then
                    rendered_recipe="$TEST_TMP_DIR/confirmed-target.sh"
                    sed "s/^factory_custom_target=''$/factory_custom_target='$custom_target'/" "$recipe" > "$rendered_recipe"
                fi
                FACTORY_CUSTOM_SATISFACTION_TARGET="$stale_target" \
                    OCTOPUS_FACTORY_SATISFACTION_TARGET="$inherited_target" \
                    FACTORY_COST_APPROVAL="$recipe_approval" bash -e "$rendered_recipe" > output 2>&1 || rc=$?
                case "$approval" in
                    approve|approve-ci|approve-spec)
                        expected_ci=false
                        actual_ci=false
                        [[ "$operation:$approval" == factory:approve-ci ]] && expected_ci=true
                        grep -qx -- --ci "$FACTORY_TEST_DISPATCH" 2>/dev/null && actual_ci=true
                        expected_evidence=false
                        actual_evidence=false
                        [[ "$operation" == factory ]] && expected_evidence=true
                        grep -qx true "$FACTORY_TEST_DISPATCH.evidence" 2>/dev/null && actual_evidence=true
                        if [[ "$rc" == 0 && -s "$FACTORY_TEST_DISPATCH" &&
                              -s "$FACTORY_TEST_DISPATCH.count" &&
                              "$(cat "$FACTORY_TEST_DISPATCH.count")" == invoked &&
                              "$(head -n 1 "$FACTORY_TEST_DISPATCH")" == "$operation" &&
                              "$actual_ci" == "$expected_ci" &&
                              "$actual_evidence" == "$expected_evidence" &&
                              "$(cat "$FACTORY_TEST_DISPATCH.target")" == "${custom_target:-$inherited_target}" ]]; then
                            test_pass
                        else
                            test_fail "expected one approved $operation dispatch with the matching CI flag, evidence setting and target"
                        fi
                        ;;
                    *)
                        if [[ "$rc" != 0 && ! -e "$FACTORY_TEST_DISPATCH" &&
                              ! -e "$FACTORY_TEST_DISPATCH.count" ]]; then
                            test_pass
                        else
                            test_fail "expected the recipe to stop before dispatch"
                        fi
                        ;;
                esac
            done
            if [[ "$operation" == factory ]]; then
                for invalid_target in 0.799 0.991; do
                    test_case "$surface refuses a custom target of $invalid_target before dispatch"
                    rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count"
                    rendered_recipe="$TEST_TMP_DIR/invalid-target.sh"
                    sed "s/^factory_custom_target=''$/factory_custom_target='$invalid_target'/" "$recipe" > "$rendered_recipe"
                    if FACTORY_COST_APPROVAL=approve bash -e "$rendered_recipe" > output 2>&1 ||
                       [[ -e "$FACTORY_TEST_DISPATCH" || -e "$FACTORY_TEST_DISPATCH.count" ]] ||
                       ! grep -Fq 'Factory custom target must be a decimal from 0.80 to 0.99.' output; then
                        test_fail "an invalid custom target should stop the workflow"
                    else
                        test_pass
                    fi
                done
            fi
        done
    done

    test_case "adapters/factory octo-factory resolves runtime via octopus on PATH only"
    empty_home="$TEST_TMP_DIR/empty-factory-home"
    mkdir -p "$empty_home"
    cat > "$TEST_TMP_DIR/bin/octopus" <<STUB
#!/usr/bin/env bash
[[ "\${1:-}" == root ]] && printf '%s\n' "$TEST_TMP_DIR/plugin"
STUB
    chmod +x "$TEST_TMP_DIR/bin/octopus"
    step15="$TEST_TMP_DIR/factory-step15.sh"
    awk '
        /^### Step 1\.5:/ { in_step = 1; next }
        in_step && /^\140\140\140bash$/ { in_block = 1; next }
        in_step && in_block && /^\140\140\140$/ { exit }
        in_block { print }
    ' "$PROJECT_ROOT/adapters/factory/commands/octo-factory.md" > "$step15"
    rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count" "$FACTORY_TEST_DISPATCH.evidence"
    step15_out="$(env -u OCTOPUS_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u OCTO_ROOT \
        HOME="$empty_home" CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" \
        DROID_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" PATH="$TEST_TMP_DIR/bin:/usr/bin:/bin" \
        bash -e "$step15" 2>&1 || true)"
    path_dispatch_rc=0
    env -u OCTOPUS_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u OCTO_ROOT \
        HOME="$empty_home" CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" \
        DROID_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" PATH="$TEST_TMP_DIR/bin:/usr/bin:/bin" \
        FACTORY_COST_APPROVAL=approve FACTORY_TEST_DISPATCH="$FACTORY_TEST_DISPATCH" \
        bash -e "$TEST_TMP_DIR/factory.sh" > output 2>&1 || path_dispatch_rc=$?
    if [[ "$step15_out" == *"plugin-root:ok"* && "$path_dispatch_rc" == 0 &&
          "$(cat "$FACTORY_TEST_DISPATCH.count" 2>/dev/null || true)" == invoked ]]; then
        test_pass
    else
        test_fail "octo-factory with only octopus on PATH failed: step15='$step15_out' rc=$path_dispatch_rc"
    fi

    test_case "adapters/factory octo-factory ignores noisy stdout from failing octopus root"
    noisy_bin="$TEST_TMP_DIR/noisy-bin"
    fallback_home="$TEST_TMP_DIR/fallback-factory-home"
    mkdir -p "$noisy_bin" "$fallback_home/.claude-octopus"
    ln -s "$TEST_TMP_DIR/plugin" "$fallback_home/.claude-octopus/plugin"
    cat > "$noisy_bin/octopus" <<'STUB'
#!/usr/bin/env bash
echo "diagnostic error on stdout"
exit 1
STUB
    chmod +x "$noisy_bin/octopus"
    rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count" "$FACTORY_TEST_DISPATCH.evidence"
    noisy_step15="$(env -u OCTOPUS_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u OCTO_ROOT \
        HOME="$fallback_home" CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" \
        DROID_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" PATH="$noisy_bin:/usr/bin:/bin" \
        bash -e "$step15" 2>&1 || true)"
    noisy_rc=0
    env -u OCTOPUS_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u OCTO_ROOT \
        HOME="$fallback_home" CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" \
        DROID_PLUGIN_ROOT="$TEST_TMP_DIR/droid-cache" PATH="$noisy_bin:/usr/bin:/bin" \
        FACTORY_COST_APPROVAL=approve FACTORY_TEST_DISPATCH="$FACTORY_TEST_DISPATCH" \
        bash -e "$TEST_TMP_DIR/factory.sh" > output 2>&1 || noisy_rc=$?
    if [[ "$noisy_step15" == *"plugin-root:ok"* && "$noisy_rc" == 0 &&
          "$(cat "$FACTORY_TEST_DISPATCH.count" 2>/dev/null || true)" == invoked ]]; then
        test_pass
    else
        test_fail "noisy failing octopus shim broke home fallback: step15='$noisy_step15' rc=$noisy_rc"
    fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
factory_metadata_cases() {
    test_suite "Factory Session Metadata"

    log() { :; }
    OCTOPUS_FACTORY_HOLDOUT_RATIO=0.20
    OCTOPUS_FACTORY_MAX_RETRIES=1
    OCTOPUS_FACTORY_SATISFACTION_TARGET=""

    # shellcheck source=scripts/lib/factory-spec.sh
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"

    SPEC="$TEST_TMP_DIR/factory-spec.md"
    cat > "$SPEC" <<'SPEC'
# Factory specification

Complexity: complicated
Satisfaction Target: 0.90

## Behaviors
### Produce the requested artifact
SPEC

    test_case "session metadata persists effective positional factory parameters"
    RUN_DIR="$TEST_TMP_DIR/effective"
    mkdir -p "$RUN_DIR"
    if target=$(parse_factory_spec "$SPEC" "$RUN_DIR" '{"level":"Mature"}' 0.35 3) &&
       [[ "$target" == "0.90" ]] &&
       jq -e '.holdout_ratio == 0.35 and .max_retries == 3 and .maturity.level == "Mature"' \
           "$RUN_DIR/session.json" >/dev/null; then
        test_pass
    else
        test_fail "session.json did not preserve the effective run parameters"
    fi

    for previous_session in absent present; do
        test_case "a short write preserves initial Factory session evidence ($previous_session)"
        if (
            cd "$TEST_TMP_DIR" || exit 1
            run_dir="short-write-$previous_session"
            mkdir -- "$run_dir" || exit 1
            cp -- "$SPEC" "$run_dir/spec.md" || exit 1
            if [[ "$previous_session" == present ]]; then
                parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 1 --use-saved-spec >/dev/null || exit 1
                cp -- "$run_dir/session.json" "$run_dir/previous.json" || exit 1
            fi
            jq() {
                if [[ "$1" == -n ]]; then
                    touch "$run_dir/write-attempted" || return 2
                    printf '%s' '{"status":' || return 2
                    return 42
                fi
                command jq "$@"
            }
            status=0
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.35 3 --use-saved-spec) || status=$?
            unset -f jq
            [[ "$status" == 1 && -z "$target" && -f "$run_dir/write-attempted" ]] || exit 1
            [[ -z "$(find "$run_dir" -maxdepth 1 -name '.session.*' -print -quit)" ]] || exit 1
            if [[ "$previous_session" == present ]]; then
                cmp -s "$run_dir/previous.json" "$run_dir/session.json" || exit 1
            else
                [[ ! -e "$run_dir/session.json" ]] || exit 1
            fi
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.35 3 --use-saved-spec) &&
                [[ "$target" == 0.90 ]] &&
                jq -e '.status == "initialized" and .max_retries == 3' "$run_dir/session.json" >/dev/null
        ); then
            test_pass
        else
            test_fail "partial metadata was published or a retry could not complete"
        fi
    done

    test_case "invalid maturity JSON is rejected before session metadata is written"
    RUN_DIR="$TEST_TMP_DIR/invalid-maturity"
    mkdir -p "$RUN_DIR"
    if parse_factory_spec "$SPEC" "$RUN_DIR" '{bad json' 0.20 1 >/dev/null 2>&1 ||
       [[ -e "$RUN_DIR/session.json" ]]; then
        test_fail "malformed maturity metadata should fail without writing session.json"
    else
        test_pass
    fi

    test_case "multiple top-level maturity JSON values are rejected"
    RUN_DIR="$TEST_TMP_DIR/multiple-maturity-values"
    mkdir -p "$RUN_DIR"
    if parse_factory_spec "$SPEC" "$RUN_DIR" '{} {}' 0.20 1 >/dev/null 2>&1 ||
       [[ -e "$RUN_DIR/session.json" ]]; then
        test_fail "multiple JSON documents should fail without writing session.json"
    else
        test_pass
    fi

    test_case "invalid ratios and retries are rejected before session metadata is written"
    invalid_values_rejected=true
    for values in '1.5 1' 'word 1' '0.20 -1' '0.20 1.5' \
        '0.20 9007199254740992' '0.20 0009007199254740993' '0.20 18446744073709551616'; do
        read -r ratio retries <<<"$values"
        RUN_DIR="$TEST_TMP_DIR/invalid-${ratio//[^A-Za-z0-9]/_}-${retries//[^A-Za-z0-9]/_}"
        mkdir -p "$RUN_DIR"
        if parse_factory_spec "$SPEC" "$RUN_DIR" '{}' "$ratio" "$retries" >/dev/null 2>&1 ||
           [[ -e "$RUN_DIR/session.json" ]]; then
            invalid_values_rejected=false
        fi
    done
    if [[ "$invalid_values_rejected" == "true" ]]; then
        test_pass
    else
        test_fail "invalid holdout ratio or retry count reached session.json"
    fi

    test_case "session metadata preserves the largest exact retry limit with leading zeros"
    RUN_DIR="$TEST_TMP_DIR/exact-retry-limit"
    mkdir -p "$RUN_DIR"
    if parse_factory_spec "$SPEC" "$RUN_DIR" '{}' 0.20 0009007199254740991 >/dev/null &&
       python3 -I -c 'import json, sys; assert json.load(sys.stdin)["max_retries"] == 9007199254740991' \
           < "$RUN_DIR/session.json"; then
        test_pass
    else
        test_fail "the largest exact retry limit did not round-trip through session.json"
    fi

    test_case "omitted maturity data no longer reads a dynamically scoped caller variable"
    RUN_DIR="$TEST_TMP_DIR/no-dynamic-scope"
    mkdir -p "$RUN_DIR"
    call_without_maturity_argument() {
        local maturity_json='{bad json'
        parse_factory_spec "$SPEC" "$RUN_DIR"
    }
    if call_without_maturity_argument >/dev/null &&
       jq -e '.maturity == {}' "$RUN_DIR/session.json" >/dev/null; then
        test_pass
    else
        test_fail "parse_factory_spec still inherited maturity_json from its caller"
    fi

    if (shopt -s localvar_inherit) 2>/dev/null; then
        test_case "Factory preserves the explicit target with local variable inheritance"
        RUN_DIR="$TEST_TMP_DIR/target-inheritance"
        mkdir -p "$RUN_DIR"
        if (
            shopt -s localvar_inherit
            target_field=:0.82
            target=$(OCTOPUS_FACTORY_SATISFACTION_TARGET=0.94 parse_factory_spec "$SPEC" "$RUN_DIR") &&
                [[ "$target" == 0.94 ]] &&
                jq -e '.satisfaction_target == 0.94' "$RUN_DIR/session.json" >/dev/null
        ); then
            test_pass
        else
            test_fail "the caller's target_field replaced the explicit override"
        fi
    fi

    test_case "Factory derives its target from the spec snapshot it validated"
    if (
        RUN_DIR="$TEST_TMP_DIR/target-snapshot"
        mkdir -p "$RUN_DIR"
        printf '## Acceptance Definition\nSatisfaction Target: 0.97\n' > "$RUN_DIR/spec.md"
        _factory_spec_dispatch_is_lossless() {
            printf '## Acceptance Definition\nSatisfaction Target: 0.92\n' > "$RUN_DIR/spec.md"
        }
        unset OCTOPUS_FACTORY_SATISFACTION_TARGET
        target=$(parse_factory_spec "$SPEC" "$RUN_DIR" '{}' 0.20 1 --use-saved-spec) &&
            [[ "$target" == 0.97 ]] &&
            jq -e '.satisfaction_target == 0.97' "$RUN_DIR/session.json" >/dev/null
    ); then
        test_pass
    else
        test_fail "Factory took its target from a second read of the archive"
    fi

    test_case "session metadata round-trips paths and a spec without listed behaviors"
    RUN_DIR="$TEST_TMP_DIR/run with spaces"
    quoted_spec="$TEST_TMP_DIR/"$'spec "quoted" \\ path\nnext line.md'
    mkdir -p "$RUN_DIR"
    printf '## Purpose\nKeep the original specification.\n## Constraints\nKeep paths literal.\n' > "$quoted_spec"
    if parse_factory_spec "$quoted_spec" "$RUN_DIR" '{}' 0.20 1 >/dev/null &&
       jq -e --arg spec "$quoted_spec" '.spec_path == $spec and .behavior_count == 3' \
           "$RUN_DIR/session.json" >/dev/null &&
       cmp -s "$quoted_spec" "$RUN_DIR/spec.md"; then
        test_pass
    else
        test_fail "session metadata or archived spec lost the original input"
    fi

    for obstruction in spec.md session.json; do
        test_case "Factory stops before scoring when $obstruction cannot be saved"
        if (
            # shellcheck source=scripts/lib/factory.sh
            source "$PROJECT_ROOT/scripts/lib/factory.sh"
            project="$TEST_TMP_DIR/blocked-${obstruction%.md}"
            mkdir -p "$project"
            cd "$project"
            # Decorate only the run directory returned to the real Factory pipeline.
            mktemp() {
                local run
                run=$(command mktemp "$@") || return
                if [[ -d "$run" ]]; then
                    mkdir -- "$run/$obstruction" || return
                fi
                printf '%s\n' "$run"
            }
            jq() {
                command jq "$@" || return
                if [[ "$1" == -n ]]; then
                    touch session-encoded
                fi
            }
            score_nlspec_quality() {
                touch scoring-started
                printf '0|FAIL\n'
            }
            log() { printf '%s\n' "$*" >&2; }
            MAGENTA='' GREEN='' NC='' CYAN='' YELLOW='' RED='' _BOX_TOP='' _BOX_BOT=''
            rc=0
            factory_run "$quoted_spec" 0.20 1 true > output 2>&1 || rc=$?
            blocked=(.octo/factory/*/"$obstruction")
            [[ "$rc" == 1 && ! -e scoring-started && -d "${blocked[0]}" ]] || exit 1
            [[ -z "$(find "${blocked[0]}" -mindepth 1 -print -quit)" ]] || exit 1
            if [[ "$obstruction" == session.json ]]; then
                [[ -f session-encoded ]] &&
                    grep -Fq 'Could not save Factory session metadata' output &&
                    ! compgen -G '.octo/factory/*/.session.*' >/dev/null
            else
                [[ ! -e session-encoded ]] && grep -Fq 'Could not save Factory spec' output
            fi
        ); then
            test_pass
        else
            test_fail "Factory did not reach and reject the $obstruction obstruction before scoring"
        fi
    done

    for scorecard_case in complete missing malformed partial out-of-range invalid-verdict wrong-target mismatched-composite multiple; do
        test_case "Factory report publication checks a $scorecard_case scorecard"
        if (
            run_dir="$TEST_TMP_DIR/scorecard-$scorecard_case"
            mkdir -p "$run_dir"
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 1) || exit 1
            scores="$run_dir/satisfaction-scores.json"
            valid_scorecard='{"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":0,"quality":1,"composite":0.75,"satisfaction_target":0.9,"verdict":"FAIL"}'
            case "$scorecard_case" in
                complete) printf '%s\n' "$valid_scorecard" > "$scores" ;;
                malformed) printf '%s\n' '{"composite":' > "$scores" ;;
                partial) jq 'del(.holdout_pass_rate)' <<< "$valid_scorecard" > "$scores" ;;
                out-of-range) jq '.quality = 1.5' <<< "$valid_scorecard" > "$scores" ;;
                invalid-verdict) jq '.verdict = "UNKNOWN"' <<< "$valid_scorecard" > "$scores" ;;
                wrong-target) jq '.satisfaction_target = 0.5' <<< "$valid_scorecard" > "$scores" ;;
                mismatched-composite) jq '.behavior_coverage = 0.5' <<< "$valid_scorecard" > "$scores" ;;
                multiple) printf '%s\n%s\n' "$valid_scorecard" '{}' > "$scores" ;;
            esac
            if [[ "$scorecard_case" == complete ]]; then
                generate_factory_report "$run_dir" "$target" &&
                    jq -e '.status == "completed" and .verdict == "FAIL" and .composite_score == 0.75' \
                        "$run_dir/session.json" >/dev/null &&
                    grep -Fq '0.75 / 0.90 target' "$run_dir/factory-report.md"
            else
                ! generate_factory_report "$run_dir" "$target" &&
                    [[ ! -e "$run_dir/factory-report.md" ]] &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            fi
        ); then
            test_pass
        else
            test_fail "Factory published inconsistent report or session state for a $scorecard_case scorecard"
        fi
    done

    for session_phase in initialization completion; do
        test_case "Factory session $session_phase refuses a concurrent session writer"
        if (
            run_dir="$TEST_TMP_DIR/session-lock-$session_phase"
            mkdir -p "$run_dir" || exit 1
            if [[ "$session_phase" == completion ]]; then
                parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 0 >/dev/null || exit 1
                cp "$run_dir/session.json" "$run_dir/initial.json" || exit 1
                printf '%s\n' '{"composite":1,"verdict":"PASS","satisfaction_target":0.90,"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":1,"quality":1}' \
                    > "$run_dir/satisfaction-scores.json" || exit 1
            fi
            python3 -I - "$run_dir" bash -c '
                log() { :; }
                source "$1" || exit 2
                if [[ "$2" == initialization ]]; then
                    parse_factory_spec "$3" "$4" "{}" 0.20 0
                else
                    generate_factory_report "$4" 0.90
                fi
            ' bash "$PROJECT_ROOT/scripts/lib/factory-spec.sh" "$session_phase" "$SPEC" "$run_dir" <<'PY_LOCK'
import fcntl
import os
import subprocess
import sys

directory = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY)
try:
    fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
    sys.exit(subprocess.run(sys.argv[2:]).returncode)
finally:
    os.close(directory)
PY_LOCK
            [[ $? -eq 1 ]] || exit 1
            if [[ "$session_phase" == completion ]]; then
                [[ -s "$run_dir/factory-report.md" ]] &&
                    cmp -s "$run_dir/initial.json" "$run_dir/session.json" || exit 1
            else
                [[ ! -e "$run_dir/session.json" ]] || exit 1
            fi
            ! compgen -G "$run_dir/.session.*" >/dev/null
        ); then
            test_pass
        else
            test_fail "Factory modified session metadata while another writer held the lock"
        fi
    done

    for clock_case in changed unavailable; do
        test_case "Factory report uses the completion session timestamp when the shell clock is $clock_case"
        if (
            run_dir="$TEST_TMP_DIR/completion-clock-$clock_case"
            mkdir -p "$run_dir" || exit 1
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 0) || exit 1
            printf '%s\n' '{"composite":1,"verdict":"PASS","satisfaction_target":0.90,"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":1,"quality":1}' \
                > "$run_dir/satisfaction-scores.json"
            date() {
                [[ "$clock_case" == changed ]] || return 42
                printf '%s\n' '2000-01-01T00:00:00Z'
            }
            generate_factory_report "$run_dir" "$target" || exit 1
            completed_at=$(jq -er '.completed_at | strings | select(length > 0)' "$run_dir/session.json") || exit 1
            grep -Fxq "**Completed:** $completed_at" "$run_dir/factory-report.md"
        ); then
            test_pass
        else
            test_fail "Factory report and completion session timestamp differ with the $clock_case shell clock"
        fi
    done

    test_case "Factory report identifies the configured ratio and points to the actual holdout"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory.sh"
        run_dir="$TEST_TMP_DIR/custom-holdout-report"
        mkdir -p "$run_dir" || exit 1
        target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.95 1) || exit 1
        for scenario in {1..5}; do
            printf '### Scenario %s: Check\nGiven input %s\n' "$scenario" "$scenario"
        done > "$run_dir/scenarios-all.md"
        split_holdout_scenarios "$run_dir/scenarios-all.md" "$run_dir" 0.95 || exit 1
        printf '%s\n' '{"composite":1,"verdict":"PASS","satisfaction_target":0.90,"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":1,"quality":1}' \
            > "$run_dir/satisfaction-scores.json"
        generate_factory_report "$run_dir" "$target" || exit 1
        grep -Fq '# Factory Holdout Scenarios (4 of 5)' "$run_dir/scenarios-holdout.md" &&
            grep -Fxq '**Requested holdout ratio:** 0.95' "$run_dir/factory-report.md" &&
            grep -Fq '| scenarios-holdout.md | Blind holdout scenarios |' "$run_dir/factory-report.md" &&
            ! grep -Fq '80/20 split' "$run_dir/factory-report.md"
    ); then
        test_pass
    else
        test_fail "Factory report did not distinguish the configured ratio from the rounded split"
    fi

    for target_case in \
        generated-markdown bold-label-colon integer invalid-negative invalid-tail empty \
        overridden fenced-example indented-code nested-fence stacked-list-fence \
        stacked-list-target bare-list-target bare-ordered-list-target \
        ordered-paragraph-continuation ordered-paragraph-start \
        ordered-start-after-blank empty-marker-in-paragraph empty-marker-after-blank \
        empty-list-then-code padded-list-code thematic-break-code \
        nested-thematic-break-code inline-backticks multiline-inline-code \
        different-tick-length unmatched-tick escaped-tick blank-breaks-span \
        heading-breaks-span parent-list-target crlf-parent-list-target tab-list-target \
        tab-indented-code paragraph-target list-paragraph-target code-after-paragraph \
        code-after-heading heading-target nested-heading-target text-with-hashes \
        acceptance-field list-inline-peer list-continued-peer closed-section \
        setext-peer setext-level-one list-setext-peer setext-peer-target \
        setext-parent-target setext-subordinate-target setext-acceptance-one \
        setext-acceptance-two setext-acceptance-empty nested-setext-acceptance \
        unmatched-value-marker unmatched-opening-label unmatched-closing-label \
        legacy-field legacy-no-colon legacy-malformed-number legacy-prose comment-peer \
        comment-target comment-example-fence list-comment-outdent single-line-comment \
        fenced-comment comment-annotation comment-annotations comment-trailing-text \
        unterminated-annotation inline-comment-backtick inline-comment-target \
        code-span-comment-marker lazy-list-paragraph lazy-nested-list-paragraph \
        lazy-list-blank-boundary lazy-list-heading-boundary \
        lazy-list-empty-ordered-marker lazy-list-ordered-continuation \
        lazy-list-empty-bullet lazy-list-thematic-boundary ordered-sibling-target \
        nested-ordered-sibling-target different-ordered-delimiter ten-digit-list-marker \
        nine-digit-list-marker annotated-heading annotated-setext-heading \
        annotated-heading-with-text short-html-comments short-comment-close \
        short-comment-close-extra-dash multiline-annotation \
        multiline-annotations multiline-annotation-with-text \
        reference-inside-span standalone-link-reference empty-sibling-bullet \
        pre-example pre-example-single-line pre-example-list-outdent \
        html-block-heading html-block-target html-block-closing-tag html-block-list-outdent \
        html-block-blank-line html-like-autolink \
        html-standalone-heading html-standalone-attributes html-standalone-closing-tag \
        html-standalone-list-outdent html-compact-pre-tag \
        quote-lazy quote-lazy-nested quote-lazy-in-list quote-lazy-list-item \
        quote-blank quote-heading-boundary quote-ordered-boundary quote-setext \
        quote-fenced-code quote-html-block quote-indented-code \
        quote-ordered-continuation quote-ordered-sibling-code \
        html-inline-tag html-incomplete-tag html-processing-instruction html-declaration html-cdata \
        autolink-inside-span email-autolink-inside-span whole-bold-field
    do
        test_case "Factory parses the specification's satisfaction target ($target_case)"
        if (
            spec="$TEST_TMP_DIR/target-$target_case.md"
            run_dir="$TEST_TMP_DIR/target-$target_case"
            mkdir -p "$run_dir"
            expected=0.97
            before='' after='' acceptance='## Acceptance Definition'
            case "$target_case" in
                generated-markdown) field='- **Satisfaction Target**: 0.97' ;;
                bold-label-colon) field='- **Satisfaction Target:** 0.97' ;;
                integer) field='Satisfaction Target: 1'; expected=1 ;;
                invalid-negative) field='Satisfaction Target: -0.5'; expected=invalid ;;
                invalid-tail) field='Satisfaction Target: 0.90.5'; expected=invalid ;;
                empty) field='Satisfaction Target:'; expected=invalid ;;
                fenced-example)
                    before=$'~~~markdown\n- **Satisfaction Target**: 0.20\n~~~'
                    field=$'```markdown\nSatisfaction Target: invalid\n```\n- **Satisfaction Target**: 0.97'
                    ;;
                indented-code)
                    before=$'    ``` markdown example without a closing delimiter'
                    field='Satisfaction Target: 0.97'
                    ;;
                nested-fence)
                    field=$'- Example:\n    ```markdown\n    Satisfaction Target: 0.20\n    ```\n- **Satisfaction Target**: 0.97'
                    ;;
                stacked-list-fence)
                    field=$'- - ```markdown\n    Satisfaction Target: 0.20\n    ```\n\nSatisfaction Target: 0.97'
                    ;;
                stacked-list-target)
                    field='- - Satisfaction Target: 0.97'
                    ;;
                bare-list-target)
                    field=$'-\n    Satisfaction Target: 0.97'
                    ;;
                bare-ordered-list-target)
                    field=$'1.\n    Satisfaction Target: 0.97'
                    ;;
                ordered-paragraph-continuation)
                    field=$'A note.\n2. Policy example\n\n    Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                ordered-paragraph-start)
                    field=$'A note.\n1. Policy\n\n    Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                    ;;
                ordered-start-after-blank)
                    field=$'A note.\n\n2. Policy\n\n    Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                    ;;
                empty-marker-in-paragraph)
                    field=$'A note.\n+\n      Satisfaction Target: 0.97'
                    ;;
                empty-marker-after-blank)
                    field=$'A note.\n\n+\n  Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                    ;;
                empty-list-then-code)
                    field=$'-   \n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                padded-list-code)
                    field=$'-     example code\n\n      Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                thematic-break-code)
                    field=$'- - -\n\n    Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                nested-thematic-break-code)
                    field=$'- * * *\n\n      Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                inline-backticks)
                    before='```example```'
                    field='Satisfaction Target: 0.97'
                    ;;
                multiline-inline-code)
                    field=$'An example is `\nSatisfaction Target: 0.20\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                    ;;
                different-tick-length)
                    field=$'An example is ``with ` inside\nSatisfaction Target: 0.20\n`` in this paragraph.\nSatisfaction Target: 0.97'
                    ;;
                unmatched-tick)
                    field=$'An unmatched ` is text.\nSatisfaction Target: 0.97'
                    ;;
                escaped-tick)
                    field=$'An escaped \\` is text.\nSatisfaction Target: 0.97\n` is unmatched.'
                    ;;
                blank-breaks-span)
                    field=$'An unmatched ` is text.\n\nSatisfaction Target: 0.97\n` is unmatched.'
                    ;;
                heading-breaks-span)
                    field=$'An unmatched ` is text.\n### Thresholds\nSatisfaction Target: 0.97\n` is unmatched.'
                    ;;
                parent-list-target|crlf-parent-list-target)
                    field=$'- Acceptance criteria:\n  - Record the audit log.\n\n  Target policy\n\n    Satisfaction Target: 0.97'
                    ;;
                tab-list-target)
                    field=$'- Acceptance criteria:\n\t- Satisfaction Target: 0.97'
                    ;;
                tab-indented-code)
                    field=$'\tSatisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                paragraph-target)
                    field=$'Target policy\n    Satisfaction Target: 0.97'
                    ;;
                list-paragraph-target)
                    field=$'- Target policy\n      Satisfaction Target: 0.97'
                    ;;
                code-after-paragraph)
                    field=$'Target policy\n\n    Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                code-after-heading)
                    field=$'### Thresholds\n    Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                heading-target)
                    field='### Satisfaction Target: 0.97 ###'
                    ;;
                nested-heading-target)
                    field='- ### Satisfaction Target 0.97 ###'
                    ;;
                text-with-hashes)
                    field='Satisfaction Target: 0.97 ###'; expected=invalid
                    ;;
                acceptance-field)
                    before='- **Satisfaction Target**: 0.20'
                    field=$'### Thresholds\n- **Satisfaction Target**: 0.97'
                    ;;
                list-inline-peer)
                    field=$'- ## Notes\n- Satisfaction Target: 0.97'
                    ;;
                list-continued-peer)
                    field=$'-\n  ## Notes\n- Satisfaction Target: 0.97'
                    ;;
                closed-section)
                    field='A working result is required.'
                    after=$'## Example\nSatisfaction Target: 0.20'
                    expected=0.85
                    ;;
                comment-peer)
                    field=$'<!--\n## Examples\n-->\nSatisfaction Target: 0.97'
                    ;;
                comment-target)
                    field=$'<!--\n\nSatisfaction Target: 0.20\n-->\nSatisfaction Target: 0.97'
                    ;;
                comment-example-fence)
                    field=$'<!--\n~~~markdown\n-->\nSatisfaction Target: 0.97'
                    ;;
                list-comment-outdent)
                    field=$'- <!--\n  Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                single-line-comment)
                    field=$'<!-- example -->\nSatisfaction Target: 0.97'
                    ;;
                fenced-comment)
                    field=$'~~~markdown\n<!--\n~~~\nSatisfaction Target: 0.97'
                    ;;
                comment-annotation)
                    field='Satisfaction Target: 0.97 <!-- chosen threshold -->'
                    ;;
                comment-annotations)
                    field='- **Satisfaction Target:** 0.97<!-- example --> <!-- second note -->'
                    ;;
                comment-trailing-text)
                    field='Satisfaction Target: 0.97 <!-- example --> invalid'; expected=invalid
                    ;;
                unterminated-annotation)
                    field='Satisfaction Target: 0.97 <!-- missing end'; expected=invalid
                    ;;
                annotated-heading|annotated-setext-heading|annotated-heading-with-text)
                    before='Satisfaction Target: 0.20'
                    field='Satisfaction Target: 0.97'
                    acceptance='## Acceptance Definition <!-- policy --> <!-- context -->'
                    if [[ "$target_case" == annotated-setext-heading ]]; then
                        acceptance=$'Acceptance Definition <!-- policy -->\n-----'
                    elif [[ "$target_case" == annotated-heading-with-text ]]; then
                        acceptance='## Acceptance Definition <!-- policy --> examples'
                        expected=0.20
                    fi
                    ;;
                short-html-comments)
                    field=$'A note <!--> and <!--->\nSatisfaction Target: 0.97\nLoose -->'
                    ;;
                short-comment-close)
                    field=$'A note <!--\nend <!-->\nSatisfaction Target: 0.97\nLoose -->'
                    ;;
                short-comment-close-extra-dash)
                    field=$'A note <!--\nend <!--->\nSatisfaction Target: 0.97\nLoose -->'
                    ;;
                multiline-annotation)
                    field=$'Satisfaction Target: 0.97 <!-- note\ncontinued -->'
                    ;;
                multiline-annotations)
                    field=$'Satisfaction Target: 0.97 <!-- note\ncontinued --> <!-- another\ncontinued -->'
                    ;;
                multiline-annotation-with-text)
                    field=$'Satisfaction Target: 0.97 <!-- note\ncontinued --> unexpected text'
                    expected=invalid
                    ;;
                reference-inside-span)
                    field=$'The example is `\n[note]: /sample\nSatisfaction Target: example\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                    ;;
                standalone-link-reference)
                    field=$'[note]: /sample\n\nSatisfaction Target: 0.97'
                    ;;
                empty-sibling-bullet)
                    field=$'+ Requirements\n+\n      Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                pre-example)
                    field=$'<PRE class="example">\nSatisfaction Target: example\n</PRE>\nSatisfaction Target: 0.97'
                    ;;
                pre-example-single-line)
                    field=$'<pre>Satisfaction Target: example</pre>\nSatisfaction Target: 0.97'
                    ;;
                pre-example-list-outdent)
                    field=$'- <pre>\n  Satisfaction Target: example\nSatisfaction Target: 0.97'
                    ;;
                html-block-heading)
                    field=$'<div>\n## Example heading\n</div>\n\nSatisfaction Target: 0.97'
                    ;;
                html-block-target)
                    field=$'Threshold policy\n <TABLE class="example">\nSatisfaction Target: 0.20\n</TABLE>\nSatisfaction Target: 0.30\n\nSatisfaction Target: 0.97'
                    ;;
                html-block-closing-tag)
                    field=$'</section>\nSatisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                html-block-list-outdent)
                    field=$'- <details>\n  Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                html-block-blank-line)
                    field=$'<div>\nSatisfaction Target: 0.20\n   \nSatisfaction Target: 0.97\n\n</div>'
                    ;;
                html-like-autolink)
                    field=$'<div:example>\nSatisfaction Target: 0.97'
                    ;;
                html-standalone-heading)
                    field=$'<span>\n## Example heading\n</span>\n\nSatisfaction Target: 0.97'
                    ;;
                html-standalone-attributes)
                    field=$'<example-box data-label="a > b" data-kind=sample title=\'example label\' hidden />  \nSatisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                html-standalone-closing-tag)
                    field=$'</span  >\nSatisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                html-standalone-list-outdent)
                    field=$'- <example-box>\n  Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                    ;;
                html-compact-pre-tag)
                    field=$'<pre/>\nSatisfaction Target: 0.97'
                    ;;
                html-inline-tag)
                    field=$'The example is `\n<span title="example">\nSatisfaction Target: example\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                    ;;
                html-incomplete-tag)
                    field=$'<span title="unclosed>\nSatisfaction Target: 0.97'
                    ;;
                html-processing-instruction)
                    field=$'<?example\n## Example heading\n?>\nSatisfaction Target: 0.97'
                    ;;
                html-declaration)
                    field=$'<!EXAMPLE\n## Example heading\n>\nSatisfaction Target: 0.97'
                    ;;
                html-cdata)
                    field=$'<![CDATA[\n## Example heading\n]]>\nSatisfaction Target: 0.97'
                    ;;
                quote-lazy)
                    field=$'> Example target:\nSatisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                quote-lazy-nested)
                    field=$'> > Example target:\n=\nSatisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                quote-lazy-in-list)
                    field=$'- > Example target:\n  Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                quote-lazy-list-item)
                    field=$'> - Example target:\nSatisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                quote-blank)
                    field=$'> Example target:\n>\nSatisfaction Target: 0.97'
                    ;;
                quote-heading-boundary)
                    field=$'> Example target:\n### Satisfaction Target: 0.97'
                    ;;
                quote-ordered-boundary)
                    field=$'> Example target:\n2. Satisfaction Target: 0.97'
                    ;;
                quote-setext)
                    field=$'> Example target:\n> ---\nSatisfaction Target: 0.97'
                    ;;
                quote-fenced-code)
                    field=$'> ```\n> Example target:\nSatisfaction Target: 0.97'
                    ;;
                quote-html-block)
                    field=$'> <pre>\n> Example target:\nSatisfaction Target: 0.97'
                    ;;
                quote-indented-code)
                    field=$'>     Example target:\nSatisfaction Target: 0.97'
                    ;;
                quote-ordered-continuation)
                    field=$'> Example target:\n> 2. ``` language\nSatisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                quote-ordered-sibling-code)
                    field=$'> 1. Example target:\n> 2. ``` language\n>    Example output\nSatisfaction Target: 0.97'
                    ;;
                autolink-inside-span)
                    field=$'The example is `\n<https://example.test>\nSatisfaction Target: example\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                    ;;
                email-autolink-inside-span)
                    field=$'The example is `\n<example@example.test>\nSatisfaction Target: example\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                    ;;
                whole-bold-field)
                    field='**Satisfaction Target: 0.97**'
                    ;;
                inline-comment-backtick)
                    field=$'A note <!-- ` -->\nSatisfaction Target: 0.97\n` is unmatched.'
                    ;;
                inline-comment-target)
                    field=$'A note <!--\nSatisfaction Target: 0.20\nEnd of comment. -->\nSatisfaction Target: 0.97'
                    ;;
                code-span-comment-marker)
                    field=$'An example is `<!-- ` followed by prose.\nSatisfaction Target: 0.97\nThe loose marker --> is text.'
                    ;;
                lazy-list-paragraph)
                    field=$'- Target policy\ncontinued here\n\n    Satisfaction Target: 0.97'
                    ;;
                lazy-nested-list-paragraph)
                    field=$'- Policy\n  - Target policy\n  continued here\n\n      Satisfaction Target: 0.97'
                    ;;
                lazy-list-blank-boundary)
                    field=$'- Target policy\n\nSeparate paragraph.\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
                lazy-list-heading-boundary)
                    field=$'- Target policy\n## Separate section\nSatisfaction Target: 0.20'
                    expected=0.85
                    ;;
                lazy-list-empty-ordered-marker|lazy-list-ordered-continuation|lazy-list-empty-bullet)
                    marker='2.'
                    case "$target_case" in
                        lazy-list-ordered-continuation) marker='2. Policy example' ;;
                        lazy-list-empty-bullet) marker='+' ;;
                    esac
                    printf -v field -- '- Target policy\n%s\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97' "$marker"
                    expected=0.20
                    ;;
                lazy-list-thematic-boundary)
                    field=$'- Target policy\n---\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                    ;;
            ordered-sibling-target)
                field=$'1. All tests pass.\n2. Satisfaction Target: 0.97'
                ;;
            nested-ordered-sibling-target)
                field=$'- Target policy\n  1) All tests pass.\n  2) Satisfaction Target: 0.97'
                ;;
            different-ordered-delimiter)
                field=$'1. Target policy\n2) Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
                ten-digit-list-marker)
                    field=$'\n1234567890. Example\n\n              Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                    ;;
                nine-digit-list-marker)
                    field=$'\n123456789. Threshold\n\n           Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                    ;;
                setext-peer|setext-level-one)
                    field='No explicit target.'
                    after=$'\nNotes\n-----\nSatisfaction Target: 0.20'
                    if [[ "$target_case" == setext-level-one ]]; then
                        after=${after/-----/=====}
                    fi
                    expected=0.85
                    ;;
                list-setext-peer)
                    field=$'- Notes\n  -----\n- Satisfaction Target: 0.97'
                    ;;
                setext-peer-target)
                    field=$'No explicit target.\nSatisfaction Target: 0.20\n-------------------------'
                    expected=0.85
                    ;;
                setext-parent-target)
                    field=$'Satisfaction Target: 0.20\n========================='
                    expected=0.85
                    ;;
                setext-subordinate-target)
                    acceptance='# Acceptance Definition'
                    field=$'Satisfaction Target: 0.97\n-------------------------'
                    ;;
                setext-acceptance-one|setext-acceptance-two)
                    before='Satisfaction Target: 0.20'
                    acceptance=$'  Acceptance Definition  \n-----'
                    if [[ "$target_case" == setext-acceptance-one ]]; then
                        acceptance=${acceptance/-----/=====}
                    fi
                    field='Satisfaction Target: 0.97'
                    ;;
                setext-acceptance-empty)
                    before='Satisfaction Target: 0.20'
                    acceptance=$'Acceptance Definition\n-----'
                    field='A working result is required.'
                    after=$'## Examples\nSatisfaction Target: 0.30'
                    expected=0.85
                    ;;
                nested-setext-acceptance)
                    before='Satisfaction Target: 0.97'
                    acceptance=$'- Acceptance Definition\n  -----'
                    field='Satisfaction Target: 0.20'
                    ;;
                unmatched-value-marker)
                    field='Satisfaction Target:** 0.20'; expected=invalid
                    ;;
                unmatched-opening-label)
                    field='**Satisfaction Target: 0.97'; expected=invalid
                    ;;
                unmatched-closing-label)
                    field='Satisfaction Target**: 0.97'; expected=invalid
                    ;;
                legacy-field)
                    acceptance=''
                    field='Satisfaction Target: 0.97'
                    ;;
                legacy-no-colon)
                    acceptance=''
                    field='Satisfaction Target 0.97'
                    ;;
                legacy-malformed-number)
                    acceptance=''
                    field='Satisfaction Target 0.97 pending'; expected=invalid
                    ;;
                legacy-prose)
                    acceptance=''
                    field='Satisfaction Target depends on deployment'; expected=0.85
                    ;;
                overridden)
                    field='Satisfaction Target: unknown'
                    OCTOPUS_FACTORY_SATISFACTION_TARGET=0.97
                    ;;
            esac
            printf '## Purpose\nBuild the fixture.\n%s\n## Behaviors\n### Produce output\n%s\n%s\n%s\n' \
                "$before" "$acceptance" "$field" "$after" > "$spec"
            if [[ "$target_case" == crlf-parent-list-target ]]; then
                awk '{printf "%s\r\n", $0}' "$spec" > "$spec.crlf" && mv -- "$spec.crlf" "$spec" || exit 1
            fi
            if [[ "$expected" == invalid ]]; then
                ! parse_factory_spec "$spec" "$run_dir" >/dev/null && [[ ! -e "$run_dir/session.json" ]]
            else
                actual=$(parse_factory_spec "$spec" "$run_dir") &&
                    [[ "$actual" == "$expected" ]] &&
                    jq -e --arg expected "$expected" '.satisfaction_target == ($expected | tonumber)' \
                        "$run_dir/session.json" >/dev/null
            fi
        ); then
            test_pass
        else
            test_fail "Factory started with the wrong target or rejected a valid target"
        fi
    done

    for target_source in spec environment; do
        test_case "Factory rejects an invalid $target_source target without logging its contents"
        if (
            spec="$TEST_TMP_DIR/invalid-target-$target_source.md"
            run_dir="$TEST_TMP_DIR/invalid-target-$target_source"
            mkdir -p "$run_dir"
            invalid_target='invalid-target-fixture'
            log() { printf '%s\n' "$*" >&2; }
            if [[ "$target_source" == spec ]]; then
                printf '## Acceptance Definition\nSatisfaction Target: %s\n' "$invalid_target" > "$spec"
            else
                printf '## Acceptance Definition\nSatisfaction Target: 0.97\n' > "$spec"
                OCTOPUS_FACTORY_SATISFACTION_TARGET="$invalid_target"
            fi
            if parse_factory_spec "$spec" "$run_dir" > /dev/null 2> "$run_dir/diagnostic"; then
                exit 1
            fi
            [[ ! -e "$run_dir/session.json" ]] &&
                grep -Fq 'Factory satisfaction target must be numeric and between 0 and 1' "$run_dir/diagnostic" &&
                ! grep -Fq "$invalid_target" "$run_dir/diagnostic"
        ); then
            test_pass
        else
            test_fail "Factory must reject the target without including its contents in the diagnostic"
        fi
    done

    test_summary
}

run_isolated_test_groups --supervised \
    factory_command_generation_cases \
    factory_cost_approval_cases \
    factory_metadata_cases
