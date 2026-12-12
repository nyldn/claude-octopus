#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal=$1 pid
    for pid in $(jobs -p); do
        wait "$pid"
    done
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Public reference integrity
set +e
(
prepare_group public-reference-integrity || exit 1
set +uo pipefail
# Test that live public references resolve to installed commands, skills, or files.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "public reference integrity"

VALID_NAMES="$TEST_TMP_DIR/valid-octo-names"
REFERENCES="$TEST_TMP_DIR/public-octo-references"

jq -r '.commands[] | split("/")[-1] | sub("[.]md$"; "")' \
  "$PROJECT_ROOT/.claude-plugin/plugin.json" > "$VALID_NAMES"

# Claude Code exposes registered plugin skills by their installed skill name.
# Older lifecycle skills also document the name without the skill- prefix.
jq -r '.skills[] | split("/")[-1]' \
  "$PROJECT_ROOT/.claude-plugin/plugin.json" >> "$VALID_NAMES"
jq -r '.skills[] | split("/")[-1] | sub("^skill-"; "")' \
  "$PROJECT_ROOT/.claude-plugin/plugin.json" >> "$VALID_NAMES"

# Frontmatter aliases are explicit compatibility entries. The retired shell
# workflow name "ink" is intentionally excluded from slash-command validity.
for command_file in "$PROJECT_ROOT"/commands/*.md; do
  awk '
    NR == 1 && $0 == "---" { frontmatter = 1; next }
    frontmatter && $0 == "---" { exit }
    frontmatter && /^aliases:/ { aliases = 1; next }
    frontmatter && aliases && /^[[:space:]]+-[[:space:]]+/ {
      sub(/^[[:space:]]+-[[:space:]]+/, "")
      print
      next
    }
    frontmatter && aliases && !/^[[:space:]]/ { aliases = 0 }
  ' "$command_file"
done | grep -vx 'ink' >> "$VALID_NAMES"

# Hook-level aliases are compatibility entries only when their destination is
# still a registered command. Parse the authoritative case table rather than
# maintaining another hand-written alias list.
ALIAS_TABLE="$TEST_TMP_DIR/compatibility-aliases"
awk '
  /octo_alias_for[(][)]/ { in_aliases = 1; next }
  in_aliases && /^[[:space:]]*esac/ { exit }
  in_aliases && /[)] echo "/ {
    line = $0
    sub(/^[[:space:]]*/, "", line)
    split(line, parts, ") echo \"")
    aliases = parts[1]
    target = parts[2]
    sub(/\".*/, "", target)
    print aliases "|" target
  }
' "$PROJECT_ROOT/hooks/user-prompt-submit.sh" > "$ALIAS_TABLE"
while IFS= read -r alias_entry; do
  aliases="${alias_entry%|*}"
  target="${alias_entry##*|}"
  if grep -Fxq "$target" "$VALID_NAMES"; then
    printf '%s\n' "$aliases" | tr '|' '\n'
  fi
done < "$ALIAS_TABLE" >> "$VALID_NAMES"

sort -u "$VALID_NAMES" -o "$VALID_NAMES"

PUBLIC_SURFACES=(
  "$PROJECT_ROOT"/commands/*.md
  "$PROJECT_ROOT/docs/COMMAND-REFERENCE.md"
)

for surface in "${PUBLIC_SURFACES[@]}"; do
  grep -Eo '/octo:[A-Za-z0-9_-]+' "$surface" || true
done | sed 's#^/octo:##' | sort -u > "$REFERENCES"

test_case "Every live /octo reference resolves"
unresolved="$(comm -23 "$REFERENCES" "$VALID_NAMES" | grep -vx 'doctor' || true)"
if [[ -z "$unresolved" ]]; then
  test_pass
else
  test_fail "unresolved slash commands: $(printf '%s' "$unresolved" | tr '\n' ' ')"
fi

test_case "Retired /octo:doctor appears only in its documented explanation"
doctor_lines="$(grep -RFn '/octo:doctor' "${PUBLIC_SURFACES[@]}" || true)"
if [[ "$(printf '%s\n' "$doctor_lines" | sed '/^$/d' | wc -l | tr -d ' ')" -eq 1 ]] &&
   printf '%s\n' "$doctor_lines" | grep -Fq 'intentionally leaves `/octo:doctor` unregistered'; then
  test_pass
else
  test_fail "retired /octo:doctor must appear once in docs/COMMAND-REFERENCE.md"
fi

test_case "Shell workflow aliases are not presented as slash commands"
if grep -RFn '/octo:ink' "${PUBLIC_SURFACES[@]}" >/dev/null; then
  test_fail "ink is a shell workflow alias; present the registered /octo:deliver command instead"
else
  test_pass
fi

test_case "Plugin command, skill, and hook paths resolve"
missing_paths=0
while IFS= read -r relative_path; do
  relative_path="${relative_path#./}"
  if [[ ! -e "$PROJECT_ROOT/$relative_path" ]]; then
    printf 'missing manifest path: %s\n' "$relative_path"
    missing_paths=$((missing_paths + 1))
  fi
done < <(
  jq -r '.commands[], .skills[], (.hooks | if type == "array" then .[] elif type == "string" then . else empty end)' "$PROJECT_ROOT/.claude-plugin/plugin.json"
)
if [[ "$missing_paths" -eq 0 ]]; then
  test_pass
else
  test_fail "$missing_paths plugin manifest path(s) do not resolve"
fi

for skill_tree in skills .claude/skills codex-skills; do
    test_case "$skill_tree Content Pipeline uses available integrations and generates its interview questions"
    pipeline="$PROJECT_ROOT/$skill_tree/skill-content-pipeline/SKILL.md"
    missing_skills=0
    while IFS= read -r skill_name; do
        if [[ ! -f "$PROJECT_ROOT/$skill_tree/$skill_name/SKILL.md" ]]; then
            printf 'missing Content Pipeline skill: %s\n' "$skill_name"
            missing_skills=$((missing_skills + 1))
        fi
    done < <(sed -nE 's/^### With ([a-z0-9-]+)$/\1/p; s/^- \*\*([a-z0-9-]+)\*\* - .*/\1/p' "$pipeline" | sort -u)
    if [[ "$missing_skills" -eq 0 ]] &&
       grep -Fq '## Stage 5: Interview Question Generation' "$pipeline" &&
       grep -Fq 'content-interview-{timestamp}.md' "$pipeline"; then
        test_pass
    else
        test_fail "Content Pipeline references unavailable skills or omits its interview stage or output"
    fi
    test_case "$skill_tree Content Pipeline uses the host's PDF reader"
    pdf_section="$(sed -n '/^\*\*For Local PDFs:\*\*$/,/^### /p' "$pipeline")"
    if [[ "$pdf_section" != *'read_file'* &&
          "$pdf_section" == *'Claude Code'*'`Read`'*'`pages`'* &&
          "$pdf_section" == *'document reader exposed by the current host'* &&
          "$pdf_section" == *'ask for the relevant pages as text'* ]]; then
        test_pass
    else
        test_fail "PDF guidance must name the native Claude tool and provide a fallback for other hosts"
    fi
done

test_case "Installed-root script and skill references resolve"
REFERENCE_PATHS="$TEST_TMP_DIR/installed-root-paths"
for surface in "${PUBLIC_SURFACES[@]}"; do
  grep -Eho '(claude-octopus/plugin|CLAUDE_PLUGIN_ROOT}|OCTO_ROOT})/[.A-Za-z0-9_/-]+' "$surface" || true
done |
  sed -E 's#^(claude-octopus/plugin|CLAUDE_PLUGIN_ROOT}|OCTO_ROOT})/##' |
  sort -u > "$REFERENCE_PATHS"

missing_references=0
while IFS= read -r relative_path; do
  [[ -n "$relative_path" ]] || continue
  if [[ ! -e "$PROJECT_ROOT/$relative_path" ]]; then
    printf 'missing installed-root reference: %s\n' "$relative_path"
    missing_references=$((missing_references + 1))
  fi
done < "$REFERENCE_PATHS"

if [[ "$missing_references" -eq 0 ]]; then
  test_pass
else
  test_fail "$missing_references installed-root reference(s) do not resolve"
fi

test_case "Generated Cursor command sources resolve"
missing_generated=0
while IFS= read -r command_name; do
  generated_name="octo-${command_name}.md"
  [[ "$command_name" == "octo" ]] && generated_name="octo.md"
  if [[ ! -f "$PROJECT_ROOT/.cursor-plugin/commands/$generated_name" ]]; then
    printf 'missing generated Cursor command: %s\n' "$generated_name"
    missing_generated=$((missing_generated + 1))
  fi
done < <(jq -r '.commands[] | split("/")[-1] | sub("[.]md$"; "")' "$PROJECT_ROOT/.claude-plugin/plugin.json")

# Cursor deliberately has a Doctor adapter generated from skill-doctor. It is
# not evidence that Claude Code registers the retired /octo:doctor command.
if [[ ! -f "$PROJECT_ROOT/.cursor-plugin/commands/octo-doctor.md" ]]; then
  printf 'missing generated Cursor Doctor adapter\n'
  missing_generated=$((missing_generated + 1))
fi

if [[ "$missing_generated" -eq 0 ]]; then
  test_pass
else
  test_fail "$missing_generated generated command source(s) do not resolve"
fi

test_summary
)
group_status=$?
set -e
record_group public-reference-integrity "$group_status"

# Reference integrity absolute urls
set +e
(
prepare_group reference-integrity-absolute-urls || exit 1
set +uo pipefail
# Regression: server-root-absolute asset URLs must not be reported as missing files.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "reference integrity absolute urls"

run_hook_in() {
    local workspace="$1"
    local fake_home="$TEST_TMP_DIR/home"
    mkdir -p "$fake_home/.claude-octopus/results"
    printf '## Status: PASS\n' > "$fake_home/.claude-octopus/results/tangle-validation-test.md"
    ( cd "$workspace" && HOME="$fake_home" bash "$PROJECT_ROOT/hooks/quality-gate.sh" \
        <<<'{"tool_input":{"command":"bash orchestrate.sh"}}' 2>&1 )
}

test_case "server-absolute refs served by a web framework are not flagged"
workspace="$TEST_TMP_DIR/absolute"
mkdir -p "$workspace/src/app/static"
printf '<html><head><link rel="stylesheet" href="/static/styles.css"></head><body><script src="/static/app.js"></script></body></html>\n' \
    > "$workspace/src/app/static/index.html"
printf 'body{}\n' > "$workspace/src/app/static/styles.css"
printf 'void 0;\n' > "$workspace/src/app/static/app.js"
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "references missing" "server-absolute refs must not be flagged" && test_pass

test_case "genuinely missing relative script refs are still flagged"
workspace="$TEST_TMP_DIR/relative-script"
mkdir -p "$workspace/src/app"
printf '<html><body><script src="nope.js"></script></body></html>\n' > "$workspace/src/app/index.html"
output="$(run_hook_in "$workspace")"
assert_contains "$output" "references missing script: nope.js" "missing relative script refs must still be flagged" && test_pass

test_case "genuinely missing relative stylesheet refs are still flagged"
workspace="$TEST_TMP_DIR/relative-stylesheet"
mkdir -p "$workspace/src/app"
printf '<html><head><link rel="stylesheet" href="nope.css"></head></html>\n' > "$workspace/src/app/index.html"
output="$(run_hook_in "$workspace")"
assert_contains "$output" "references missing stylesheet: nope.css" "missing relative stylesheet refs must still be flagged" && test_pass

test_summary
)
group_status=$?
set -e
record_group reference-integrity-absolute-urls "$group_status"

# Reference integrity shell source
set +e
(
prepare_group reference-integrity-shell-source || exit 1
set +uo pipefail
# Regression: jq/awk program lines such as `. as $x` inside a shell script are not `source` statements.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "reference integrity shell source"

run_hook_in() {
    local workspace="$1"
    local fake_home="$TEST_TMP_DIR/home"
    mkdir -p "$fake_home/.claude-octopus/results"
    printf '## Status: PASS\n' > "$fake_home/.claude-octopus/results/tangle-validation-test.md"
    ( cd "$workspace" && HOME="$fake_home" bash "$PROJECT_ROOT/hooks/quality-gate.sh" \
        <<<'{"tool_input":{"command":"bash orchestrate.sh"}}' 2>&1 )
}

test_case "jq filter lines starting with a dot are not flagged as sourced files"
workspace="$TEST_TMP_DIR/jq-dot"
mkdir -p "$workspace/scripts"
cat > "$workspace/scripts/report.sh" <<'EOF'
#!/usr/bin/env bash
jq '
	.items[]
	|
		. as $item
		| select(. != null)
		. as [$first, $second]
		| select($first != null)
' input.json
awk '
  . ~ /x/ { print }
' input.txt
EOF
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file" "jq '. as \$x' lines must not be flagged" && test_pass

test_case "a path argument continued onto its own line is not flagged as a sourced file"
workspace="$TEST_TMP_DIR/continued-dot-argument"
mkdir -p "$workspace/scripts"
cat > "$workspace/scripts/scan.sh" <<'EOF'
#!/usr/bin/env bash
workspace_paths=$(grep -rn "\.claude-octopus" \
  --include="*.sh" --include="*.js" \
  --exclude-dir=.git --exclude-dir=tests \
  . 2>/dev/null | \
  grep -v "~/" || true)
find \
    . -name '*.md'
grep -rn foo $(git ls-files) \
  . 2>/dev/null
EOF
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file" "a continued '. 2>/dev/null' argument line must not be flagged" && test_pass

test_case "an empty continuation line keeps the continued command's arguments"
workspace="$TEST_TMP_DIR/empty-continuation"
mkdir -p "$workspace/scripts"
cat > "$workspace/scripts/scan.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' \
  \
  . 2>/dev/null
EOF
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file" "'.' after an empty continuation line is still an argument" && test_pass

test_case "a reserved word used as an argument does not start a command"
workspace="$TEST_TMP_DIR/keyword-argument"
mkdir -p "$workspace/scripts"
cat > "$workspace/scripts/scan.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' then \
  . 2>/dev/null
EOF
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file" "'then' as a printf argument must not make '.' a command" && test_pass

test_case "a source statement after a continued command is still flagged"
workspace="$TEST_TMP_DIR/source-after-continuation"
mkdir -p "$workspace/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'grep -rn foo \' '  . 2>/dev/null' 'source ./lib/after-continuation.sh' 'echo trailing\\' '. ./lib/after-escaped-backslash.sh' > "$workspace/scripts/run.sh"
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file: 2" "the continued argument line must not be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-continuation.sh" "a source after the continued command must be flagged" || true
assert_contains "$output" "after-escaped-backslash.sh" "an escaped trailing backslash must not continue the line" && test_pass

test_case "a source continued after a command separator or keyword is still flagged"
workspace="$TEST_TMP_DIR/source-after-separator"
mkdir -p "$workspace/scripts"
cat > "$workspace/scripts/run.sh" <<'EOF'
#!/usr/bin/env bash
true && \
  source ./lib/after-and.sh
false || \
  source ./lib/after-or.sh
true ; \
  source ./lib/after-semicolon.sh
printf 'x\n' | \
  source ./lib/after-pipe.sh
if true; then \
  . ./lib/after-then.sh
fi
true && \
  \
  source ./lib/after-empty-continuation.sh
FOO=bar \
  source ./lib/after-assignment.sh
stamp=$(date) \
  source ./lib/after-substitution-assignment.sh
case "${1:-}" in
  setup) \
    source ./lib/after-case-pattern.sh ;;
esac
load_helpers() { \
  source ./lib/after-function-definition.sh; }
EOF
output="$(run_hook_in "$workspace")"
assert_contains "$output" "sources missing file: ./lib/after-and.sh" "a source after '&& \\' must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-or.sh" "a source after '|| \\' must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-semicolon.sh" "a source after '; \\' must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-pipe.sh" "a source after '| \\' must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-then.sh" "a source after 'then \\' must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-empty-continuation.sh" "an empty continuation line must keep the command position" || true
assert_contains "$output" "sources missing file: ./lib/after-assignment.sh" "a source after an assignment prefix must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-substitution-assignment.sh" "a source after a command-substitution assignment must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-case-pattern.sh" "a source after a case pattern must be flagged" || true
assert_contains "$output" "sources missing file: ./lib/after-function-definition.sh" "a source opening a function body must be flagged" && test_pass

test_case "genuinely missing relative sourced files are still flagged"
workspace="$TEST_TMP_DIR/missing-source"
mkdir -p "$workspace/scripts"
printf '#!/usr/bin/env bash\nsource ./lib/common.sh\n. helpers.sh\n. bootstrap\n. as\n' > "$workspace/scripts/run.sh"
output="$(run_hook_in "$workspace")"
assert_contains "$output" "sources missing file: ./lib/common.sh" "missing ./lib/common.sh must still be flagged" && test_pass

test_case "missing dot-sourced file with an extension is still flagged"
assert_contains "$output" "helpers.sh" "missing helpers.sh must still be flagged" && test_pass

test_case "missing extensionless dot-sourced files are still flagged"
assert_contains "$output" "sources missing file: bootstrap" "missing extensionless bootstrap must still be flagged" && test_pass

test_case "dot-sourced file named as is not mistaken for a jq binder"
assert_contains "$output" "sources missing file: as" "plain '. as' must still be treated as shell sourcing" && test_pass

test_case "dot-sourced file named as with arguments is not mistaken for a jq binder"
workspace="$TEST_TMP_DIR/as-with-argument"
mkdir -p "$workspace/scripts"
printf '#!/usr/bin/env bash\n. as "$item"\n' > "$workspace/scripts/run.sh"
output="$(run_hook_in "$workspace")"
assert_contains "$output" "sources missing file: as" "'. as \$item' must still be treated as shell sourcing" && test_pass

test_case "existing sourced files are not flagged"
workspace="$TEST_TMP_DIR/present-source"
mkdir -p "$workspace/scripts/lib" "$workspace/scripts/shared files"
printf 'true\n' > "$workspace/scripts/lib/common.sh"
printf 'true\n' > "$workspace/scripts/bootstrap"
printf 'true\n' > "$workspace/scripts/shared files/double quoted.sh"
printf 'true\n' > "$workspace/scripts/shared files/single quoted.sh"
printf '#!/usr/bin/env bash\nsource lib/common.sh first-argument\n. bootstrap second-argument\nsource "shared files/double quoted.sh"\n. '\''shared files/single quoted.sh'\'' first-argument\n' > "$workspace/scripts/run.sh"
output="$(run_hook_in "$workspace")"
assert_not_contains "$output" "sources missing file" "present sourced files must not be flagged" && test_pass

test_case "adjacent text after a quoted source target remains part of the path"
workspace="$TEST_TMP_DIR/quoted-suffix"
mkdir -p "$workspace/scripts/shared files"
printf 'true\n' > "$workspace/scripts/shared files/double quoted.sh"
printf 'true\n' > "$workspace/scripts/shared files/single quoted.sh"
printf '#!/usr/bin/env bash\nsource "shared files/double quoted.sh".bak\n. '\''shared files/single quoted.sh'\''.bak\n' > "$workspace/scripts/run.sh"
output="$(run_hook_in "$workspace")"
assert_contains "$output" "sources missing file: shared files/double quoted.sh.bak" "double-quoted adjacent suffix must be retained" || true
assert_contains "$output" "sources missing file: shared files/single quoted.sh.bak" "single-quoted adjacent suffix must be retained" && test_pass

test_summary
)
group_status=$?
set -e
record_group reference-integrity-shell-source "$group_status"

(( group_failures == 0 ))
