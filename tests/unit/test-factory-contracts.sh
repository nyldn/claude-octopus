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
            for approval in decline '' skip approve approve-ci; do
                test_case "$surface $operation with approval '${approval:-missing}'"
                rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count" "$FACTORY_TEST_DISPATCH.evidence"
                rc=0
                FACTORY_COST_APPROVAL="$approval" bash -e "$recipe" > output 2>&1 || rc=$?
                case "$approval" in
                    approve|approve-ci)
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
                              "$actual_evidence" == "$expected_evidence" ]]; then
                            test_pass
                        else
                            test_fail "expected one approved $operation dispatch and the matching CI flag and evidence setting"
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

    local complexity_case declaration preamble expected_class expected_target override marker
    for complexity_case in clear complicated complex missing prose explicit override commented fenced meta-precedence legacy \
        annotated annotated-meta annotation-with-visible-suffix inline-comment literal-comment-opener \
        reopened-comment consecutive-comments legacy-consecutive-comments multiline-annotation \
        unmatched-inline-comment list-comment-dedent unmatched-then-matched-inline-comments \
        multiline-annotation-suffix multiline-code-comment multiline-code-declaration unmatched-backtick \
        list-fence ordered-list-fence list-fence-dedent thematic-break setext-heading list-atx-heading ordered-list-atx-heading \
        ordered-paragraph-continuation list-continuation-fence indented-code \
        indented-code-preamble padded-list-code list-comment tabbed-list-comment tabbed-list-code seven-hash-text \
        nested-heading partial-list-dedent nested-declaration lazy-list list-ended-by-blank \
        same-line-nested-list raw-pre-block \
        quoted-fence lazy-quote lazy-quote-code nested-quote quoted-list alternating-quoted-list \
        quoted-pre-block unclosed-quoted-pre quote-fence-dedent quote-fence-literal-marker \
        quote-list-fence-close quote-list-continuation-fence quote-list-continuation-pre \
        quote-list-continuation-comment quote-list-continuation-fence-close quote-pre-dedent quote-comment-dedent quote-comment-close \
        quoted-indented-code quoted-indented-continuation quote-ended-by-heading \
        quoted-new-code-item quoted-new-prose-item nested-quote-indented-code nested-quote-indented-prose \
        later-list-atx-heading atx-heading-comment atx-heading-closed-comment; do
        test_case "only the declared Factory complexity sets the default target ($complexity_case)"
        declaration='' preamble=$'## Meta\n' expected_class=complex expected_target=0.85 override=''
        case "$complexity_case" in
            clear) declaration='- Complexity: clear'; expected_class=clear; expected_target=0.95 ;;
            complicated) declaration=$'- COMPLEXITY:\tComplicated\r'; expected_class=complicated; expected_target=0.90 ;;
            complex)
                preamble=$'Complexity: clear\n\n## Meta\n'
                declaration='- Complexity: complex'
                ;;
            missing) declaration='- Complexity: unclear' ;;
            explicit) declaration=$'Complexity: clear\nSatisfaction Target: 0.97'; expected_class=clear; expected_target=0.97 ;;
            override) declaration=$'Complexity: complicated\nSatisfaction Target: 0.97'; expected_class=complicated; expected_target=0.98; override=0.98 ;;
            commented)
                preamble=$'<!--\nComplexity: complex\n-->\n## Meta\n<!--\nComplexity: complicated\n-->\n'
                declaration='- Complexity: clear'; expected_class=clear; expected_target=0.95
                ;;
            fenced)
                preamble=$'~~~~markdown\n## Meta\nComplexity: complex\n~~~\n~~~~\n## Meta\n'
                declaration='- Complexity: complicated'; expected_class=complicated; expected_target=0.90
                ;;
            meta-precedence)
                preamble=$'Complexity: complex\n\n## Meta\n'
                declaration='- Complexity: clear'; expected_class=clear; expected_target=0.95
                ;;
            legacy)
                preamble=''
                declaration='Complexity: complicated'; expected_class=complicated; expected_target=0.90
                ;;
            annotated)
                declaration='- Complexity: clear <!-- assessed -->'; expected_class=clear; expected_target=0.95
                ;;
            annotated-meta)
                preamble=$'## Meta <!-- heading note -->\n'
                declaration='- Complexity: complicated <!-- first --> <!-- second -->'
                expected_class=complicated; expected_target=0.90
                ;;
            annotation-with-visible-suffix)
                declaration='- Complexity: clear <!-- note --> or complicated <!-- note -->'
                ;;
            inline-comment)
                declaration=$'Notes <!-- old note --> before this <!--\nComplexity: complicated\n-->\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            unmatched-inline-comment)
                declaration=$'Notes <!-- unfinished\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-comment-dedent)
                declaration=$'- Example:\n\n  <!--\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            unmatched-then-matched-inline-comments)
                declaration=$'Notes <!-- unfinished\nMore <!-- unfinished\n\n- Complexity: clear <!--\nreal annotation\n-->'
                expected_class=clear; expected_target=0.95
                ;;
            literal-comment-opener)
                declaration=$'Notes: use ``literal ` <!--``, then set the field.\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            reopened-comment)
                declaration=$'<!-- old\n--> <!-- new\nComplexity: complicated\n-->\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            consecutive-comments)
                declaration=$'<!-- old --> <!-- new\nComplexity: complicated\n-->\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            legacy-consecutive-comments)
                preamble=''
                declaration=$'<!-- old --> <!-- new\nComplexity: complicated\n-->\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            multiline-annotation)
                declaration=$'- Complexity: clear <!--\nassessment note\n-->'
                expected_class=clear; expected_target=0.95
                ;;
            multiline-annotation-suffix)
                declaration=$'- Complexity: clear <!--\nassessment note\n--> or complicated'
                ;;
            multiline-code-comment)
                declaration=$'Notes: `literal\ncontinued <!--`\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            multiline-code-declaration)
                declaration=$'Notes: `literal\nComplexity: complicated\ncontinued`\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            unmatched-backtick)
                declaration=$'Notes: unmatched ` before a comment <!--\nComplexity: complicated\n-->\n\nLiteral `\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-fence)
                declaration=$'- ```markdown\n  Complexity: complex\n  ```\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            ordered-list-fence)
                declaration=$'1. ~~~markdown\n   Complexity: complex\n   ~~~\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-fence-dedent)
                declaration=$'- ```markdown\n  Complexity: complicated\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            thematic-break)
                declaration=$'Notes: `literal\n***\nComplexity: complicated\ncontinued`\n- Complexity: clear'
                expected_class=complicated; expected_target=0.90
                ;;
            setext-heading)
                declaration=$'Notes: `literal\n===\nComplexity: complicated\ncontinued`\n- Complexity: clear'
                expected_class=complicated; expected_target=0.90
                ;;
            list-atx-heading|ordered-list-atx-heading)
                marker='-'
                if [[ "$complexity_case" == ordered-list-atx-heading ]]; then marker='1.'; fi
                declaration="$marker"$' ### Example `literal\nComplexity: complicated\ncontinued`'
                expected_class=complicated; expected_target=0.90
                ;;
            ordered-paragraph-continuation)
                declaration=$'Notes: `literal\n2. <!--\nComplexity: complicated\ncontinued`\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-continuation-fence)
                declaration=$'- Example:\n\n  ```markdown\n  Complexity: complicated\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            indented-code|indented-code-preamble)
                if [[ "$complexity_case" == indented-code-preamble ]]; then preamble=''; fi
                declaration=$'\n    <!--\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            padded-list-code)
                declaration=$'-     <!--\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-comment)
                declaration=$'-    <!--\n     Complexity: complicated\n     -->\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            tabbed-list-comment)
                declaration=$'- \t<!--\n    Complexity: complicated\n    -->\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            tabbed-list-code)
                declaration=$'- \t \t<!--\n\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            seven-hash-text)
                declaration=$'Notes: `literal\n####### not a heading\nComplexity: complicated\ncontinued`\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            nested-heading)
                declaration=$'- Example\n\n  ## Example heading\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            partial-list-dedent)
                declaration=$'- Example\n  - Nested item\n\n  ## Example heading\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            nested-declaration)
                declaration=$'- Example\n  - Complexity: complicated\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            lazy-list)
                declaration=$'- Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            list-ended-by-blank)
                declaration=$'- Example:\n\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            same-line-nested-list)
                declaration=$'- - Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            raw-pre-block)
                declaration=$'<PRE class="example">\n## Another section\nComplexity: complicated\n</PRE>\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-fence)
                declaration=$'> ```markdown\n> <!--\n> ```\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            lazy-quote)
                declaration=$'> Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            lazy-quote-code)
                declaration=$'> Notes: `literal\ncontinued <!--`\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            nested-quote)
                declaration=$'> > Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-list)
                declaration=$'> - Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            alternating-quoted-list)
                declaration=$'> - > Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-pre-block)
                declaration=$'> <pre>\n> Example code\n> </pre>\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            unclosed-quoted-pre)
                declaration=$'> <pre>\n> Example code\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-fence-dedent)
                declaration=$'> > ~~~\n> Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-fence-literal-marker)
                declaration=$'> ~~~\n> - ~~~\n> Example:\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-list-fence-close)
                declaration=$'> - ~~~\n>   ~~~\n>   Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-list-continuation-fence)
                declaration=$'> - Example\n>\n>   ~~~\n> Outer paragraph:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-list-continuation-pre)
                declaration=$'> - Example\n>\n>   <pre>\n> Outer paragraph:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-list-continuation-comment)
                declaration=$'> - Example\n>\n>   <!--\n> Outer paragraph:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-list-continuation-fence-close)
                declaration=$'> - Example\n>\n>   ~~~\n>   Example code\n>   ~~~\n>   A list paragraph:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-pre-dedent)
                declaration=$'> > <pre>\n> Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-comment-dedent)
                declaration=$'> <!--\n> Example\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-comment-close)
                declaration=$'> <!--\n> -->\n> Example:\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-indented-code)
                declaration=$'>     Example code\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-indented-continuation)
                declaration=$'> Example:\n>     More prose in the same paragraph.\nComplexity: complicated\n\n- Complexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-new-code-item)
                declaration=$'> - Example:\n> -     Example code\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quoted-new-prose-item)
                declaration=$'> - Example:\n> - Other prose\nComplexity: clear'
                ;;
            later-list-atx-heading)
                declaration=$'- Notes: `literal\n    ### Example\nComplexity: clear\ncontinued`'
                expected_class=clear; expected_target=0.95
                ;;
            atx-heading-comment|atx-heading-closed-comment)
                declaration=$'### Notes <!--\nComplexity: clear\n-->'
                if [[ "$complexity_case" == atx-heading-closed-comment ]]; then
                    declaration=$'### Notes <!-- heading annotation -->\nComplexity: clear'
                fi
                expected_class=clear; expected_target=0.95
                ;;
            nested-quote-indented-code)
                declaration=$'> Example:\n> >     Example code\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            nested-quote-indented-prose)
                declaration=$'> > Example:\n> >     Continued prose\nComplexity: complicated\n\nComplexity: clear'
                expected_class=clear; expected_target=0.95
                ;;
            quote-ended-by-heading)
                preamble=$'> Example:\n## Meta\n'
                declaration='Complexity: clear'; expected_class=clear; expected_target=0.95
                ;;
        esac
        RUN_DIR="$TEST_TMP_DIR/complexity-$complexity_case"
        mkdir -p "$RUN_DIR"
        printf '# NLSpec\n\n%s%s\n\n## Purpose\nExplain the complexity and keep a clear audit trail.\n' \
            "$preamble" "$declaration" > "$RUN_DIR/input.md"
        if target=$(OCTOPUS_FACTORY_SATISFACTION_TARGET="$override" \
                parse_factory_spec "$RUN_DIR/input.md" "$RUN_DIR") &&
           [[ "$target" == "$expected_target" ]] &&
           jq -e --arg complexity "$expected_class" --argjson target "$expected_target" \
               '.complexity == $complexity and .satisfaction_target == $target' \
               "$RUN_DIR/session.json" >/dev/null; then
            test_pass
        else
            test_fail "expected complexity $expected_class and satisfaction target $expected_target"
        fi
    done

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

    test_summary
}

run_isolated_test_groups --supervised \
    factory_command_generation_cases \
    factory_cost_approval_cases \
    factory_metadata_cases
