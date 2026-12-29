#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Safe github comments
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Regression coverage for fail-closed GitHub comment posting.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=../helpers/test-framework.sh disable=SC1091
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Safe GitHub comment posting"

SAFE_POST="$PROJECT_ROOT/scripts/safe-gh-comment.sh"
GH_ARGS_LOG="$TEST_TMP_DIR/gh-args.log"
GH_BODY_LOG="$TEST_TMP_DIR/gh-body.log"
GH_STDIN_LOG="$TEST_TMP_DIR/gh-stdin.log"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

multiline_match() {
    local pattern="$1"
    shift
    OCTOPUS_TEST_REGEX="$pattern" python3 -c '
import os
from pathlib import Path
import re
import sys

pattern = os.environ["OCTOPUS_TEST_REGEX"].replace("[[:space:]]", r"\s")
targets = [Path(value) for value in sys.argv[1:]]
if targets:
    files = []
    for target in targets:
        if target.is_dir():
            files.extend(path for path in target.rglob("*") if path.is_file())
        elif target.is_file():
            files.append(target)
    data = "\n".join(path.read_text(errors="replace") for path in files)
else:
    data = sys.stdin.read()
try:
    matched = re.search(pattern, data, re.MULTILINE) is not None
except re.error:
    raise SystemExit(2)
raise SystemExit(0 if matched else 1)
' "$@"
}

if [[ -x "$SAFE_POST" ]]; then
    pass "safe GitHub comment helper exists and is executable"
else
    fail "safe GitHub comment helper exists and is executable" \
        "missing executable scripts/safe-gh-comment.sh"
fi

cat > "$MOCK_BIN_DIR/gh" <<'MOCK_GH'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$@" > "$GH_ARGS_LOG"
: > "$GH_BODY_LOG"
: > "$GH_STDIN_LOG"

previous=""
for argument in "$@"; do
    if [[ "$previous" == "--body-file" ]]; then
        cp "$argument" "$GH_BODY_LOG"
    elif [[ "$previous" == "--input" ]]; then
        if [[ "$argument" == "-" ]]; then
            cat > "$GH_STDIN_LOG"
        else
            cp "$argument" "$GH_STDIN_LOG"
        fi
    fi
    previous="$argument"
done

if [[ "${GH_IGNORE_TERM:-}" == "1" ]]; then
    trap '' TERM HUP
fi
if [[ -n "${GH_DELAY_SECONDS:-}" ]]; then
    sleep "$GH_DELAY_SECONDS"
fi
if [[ -n "${GH_COMPLETION_LOG:-}" ]]; then
    : > "$GH_COMPLETION_LOG"
fi
MOCK_GH
chmod +x "$MOCK_BIN_DIR/gh"

export GH_ARGS_LOG GH_BODY_LOG GH_STDIN_LOG

safe_body="$TEST_TMP_DIR/safe-body.md"
command_sentinel="$TEST_TMP_DIR/command-substitution-ran"
# shellcheck disable=SC2016 # Literal command substitution is the regression payload.
printf 'Fixed: complete `env` arguments remain literal, as does $(touch %s).\n' \
    "$command_sentinel" > "$safe_body"

set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$safe_body" \
    > "$TEST_TMP_DIR/safe-output.log" 2>&1
safe_rc=$?
set -e

if [[ "$safe_rc" -eq 0 ]] && cmp -s "$safe_body" "$GH_BODY_LOG" && \
        [[ ! -e "$command_sentinel" ]]; then
    pass "PR comments preserve Markdown command syntax literally through a body file"
else
    fail "PR comments preserve Markdown command syntax literally through a body file" \
        "safe body was not transmitted unchanged"
fi

if [[ -f "$GH_ARGS_LOG" ]] && grep -Fxq -- 'pr' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'comment' "$GH_ARGS_LOG" && \
        grep -Fxq -- '42' "$GH_ARGS_LOG" && \
        grep -Fxq -- '--repo' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'octopus/example' "$GH_ARGS_LOG" && \
        grep -Fxq -- '--body-file' "$GH_ARGS_LOG" && \
        ! grep -Fxq -- '--body' "$GH_ARGS_LOG" && \
        ! grep -Eq -- 'Fixed: complete' "$GH_ARGS_LOG"; then
    pass "PR comments pass body content by file rather than inline text"
else
    fail "PR comments pass body content by file rather than inline text" \
        "GitHub CLI invocation did not use --body-file"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 - < "$safe_body" \
    > "$TEST_TMP_DIR/stdin-output.log" 2>&1
stdin_rc=$?
set -e
if [[ "$stdin_rc" -eq 0 ]] && cmp -s "$safe_body" "$GH_BODY_LOG" && \
        grep -Fxq -- '--body-file' "$GH_ARGS_LOG"; then
    pass "standard-input bodies are privately snapshotted before posting"
else
    fail "standard-input bodies are privately snapshotted before posting" \
        "stdin body was rejected, changed, or posted without a snapshot"
fi

utf8_body="$TEST_TMP_DIR/utf8-body.md"
printf '%s\n' 'Review complete — verified by Claude Octopus 🐙' > "$utf8_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$utf8_body" \
    > "$TEST_TMP_DIR/utf8-output.log" 2>&1
utf8_rc=$?
set -e
if [[ "$utf8_rc" -eq 0 ]] && cmp -s "$utf8_body" "$GH_BODY_LOG"; then
    pass "valid UTF-8 GitHub text remains postable and unchanged"
else
    fail "valid UTF-8 GitHub text remains postable and unchanged" \
        "valid non-ASCII Markdown was rejected or changed"
fi

credential_body="$TEST_TMP_DIR/credential-body.md"
printf 'PERPLEXITY_API_KEY=%s%s\n' 'pplx-' \
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "$credential_body"
: > "$GH_ARGS_LOG"
set +e
credential_output=$(PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$credential_body" 2>&1)
credential_rc=$?
set -e

if [[ "$credential_rc" -eq 65 && ! -s "$GH_ARGS_LOG" && \
        "$credential_output" != *"pplx-"* ]]; then
    pass "credential-shaped content is rejected without invocation or disclosure"
else
    fail "credential-shaped content is rejected without invocation or disclosure" \
        "credential payload was accepted, echoed, or sent to GitHub CLI"
fi

private_key_body="$TEST_TMP_DIR/private-key-body.md"
printf '%s%s\n%s\n%s%s\n' '-----BEGIN ' 'PRIVATE KEY-----' \
    'not-a-real-key-but-the-boundary-must-be-blocked' '-----END ' 'PRIVATE KEY-----' \
    > "$private_key_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$private_key_body" \
    > "$TEST_TMP_DIR/private-key-output.log" 2>&1
private_key_rc=$?
set -e
if [[ "$private_key_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "private-key boundaries fail closed"
else
    fail "private-key boundaries fail closed" \
        "private-key boundary reached GitHub CLI"
fi

short_authorization_body="$TEST_TMP_DIR/short-authorization.md"
printf '%s\n' 'Authorization: Basic dTpw' > "$short_authorization_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$short_authorization_body" \
    > "$TEST_TMP_DIR/short-authorization-output.log" 2>&1
short_authorization_rc=$?
set -e
if [[ "$short_authorization_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "short Authorization credentials fail closed"
else
    fail "short Authorization credentials fail closed" \
        "short Authorization credential reached GitHub CLI"
fi

quoted_authorization_body="$TEST_TMP_DIR/quoted-authorization.md"
printf '%s\n' '{"Authorization":"Basic dTpw"}' > "$quoted_authorization_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$quoted_authorization_body" \
    > "$TEST_TMP_DIR/quoted-authorization-output.log" 2>&1
quoted_authorization_rc=$?
set -e
if [[ "$quoted_authorization_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "quoted JSON authorization headers fail closed"
else
    fail "quoted JSON authorization headers fail closed" \
        "quoted authorization value reached GitHub CLI"
fi

multiline_authorization_body="$TEST_TMP_DIR/multiline-authorization.md"
cat > "$multiline_authorization_body" <<'MULTILINE_AUTHORIZATION'
"Authorization":
  "Basic dTpw"
MULTILINE_AUTHORIZATION
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$multiline_authorization_body" \
    > "$TEST_TMP_DIR/multiline-authorization-output.log" 2>&1
multiline_authorization_rc=$?
set -e
if [[ "$multiline_authorization_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "multiline authorization values fail closed"
else
    fail "multiline authorization values fail closed" \
        "multiline authorization value reached GitHub CLI"
fi

sensitive_assignment_body="$TEST_TMP_DIR/sensitive-assignment.md"
printf 'SERVICE_TOKEN=%s%s\n' 'high-entropy-' \
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "$sensitive_assignment_body"
: > "$GH_ARGS_LOG"
set +e
sensitive_output=$(PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-review 42 "$sensitive_assignment_body" \
    2>&1)
sensitive_rc=$?
set -e

if [[ "$sensitive_rc" -eq 65 && ! -s "$GH_ARGS_LOG" && \
        "$sensitive_output" != *"high-entropy"* ]]; then
    pass "sensitive environment assignments fail closed"
else
    fail "sensitive environment assignments fail closed" \
        "sensitive assignment reached GitHub CLI"
fi

secret_key_body="$TEST_TMP_DIR/secret-key-assignment.md"
printf '%s\n' 'STRIPE_SECRET_KEY=hunter2' > "$secret_key_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$secret_key_body" \
    > "$TEST_TMP_DIR/secret-key-output.log" 2>&1
secret_key_rc=$?
set -e
if [[ "$secret_key_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "SECRET_KEY-suffixed assignments fail closed"
else
    fail "SECRET_KEY-suffixed assignments fail closed" \
        "SECRET_KEY assignment reached GitHub CLI"
fi

stripe_key_body="$TEST_TMP_DIR/stripe-key.md"
printf '%s%s\n' 'sk_' \
    'live_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "$stripe_key_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$stripe_key_body" \
    > "$TEST_TMP_DIR/stripe-key-output.log" 2>&1
stripe_key_rc=$?
set -e
if [[ "$stripe_key_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "Stripe live credential formats fail closed"
else
    fail "Stripe live credential formats fail closed" \
        "Stripe live credential format reached GitHub CLI"
fi

aws_assignment_body="$TEST_TMP_DIR/aws-assignment.md"
printf 'AWS_SECRET_ACCESS_KEY=%s\n' \
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "$aws_assignment_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$aws_assignment_body" \
    > "$TEST_TMP_DIR/aws-output.log" 2>&1
aws_assignment_rc=$?
set -e
if [[ "$aws_assignment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "AWS secret access assignments fail closed"
else
    fail "AWS secret access assignments fail closed" \
        "AWS secret access assignment reached GitHub CLI"
fi

aws_temporary_id_body="$TEST_TMP_DIR/aws-temporary-id.md"
printf 'AWS_ACCESS_KEY_ID=%s%s\n' 'ASIA' \
    'AAAAAAAAAAAAAAAA' > "$aws_temporary_id_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$aws_temporary_id_body" \
    > "$TEST_TMP_DIR/aws-temporary-id-output.log" 2>&1
aws_temporary_id_rc=$?
set -e
if [[ "$aws_temporary_id_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "AWS temporary access-key IDs fail closed"
else
    fail "AWS temporary access-key IDs fail closed" \
        "AWS temporary access-key ID reached GitHub CLI"
fi

bare_assignment_body="$TEST_TMP_DIR/bare-assignment.md"
printf '%s\n' 'TOKEN=hunter2' > "$bare_assignment_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$bare_assignment_body" \
    > "$TEST_TMP_DIR/bare-assignment-output.log" 2>&1
bare_assignment_rc=$?
set -e
if [[ "$bare_assignment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "bare sensitive names with short values fail closed"
else
    fail "bare sensitive names with short values fail closed" \
        "bare short sensitive assignment reached GitHub CLI"
fi

prefixed_assignment_body="$TEST_TMP_DIR/prefixed-assignment.md"
printf '%s\n' '+ SERVICE_PASSWORD=hunter2' > "$prefixed_assignment_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example review-reply 42 9001 "$prefixed_assignment_body" \
    > "$TEST_TMP_DIR/prefixed-assignment-output.log" 2>&1
prefixed_assignment_rc=$?
set -e
if [[ "$prefixed_assignment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "Markdown and diff-prefixed sensitive assignments fail closed"
else
    fail "Markdown and diff-prefixed sensitive assignments fail closed" \
        "prefixed sensitive assignment reached GitHub CLI"
fi

additional_prefix_failures=0
for prefixed_secret in \
    '* SERVICE_TOKEN=hunter2' \
    '1. SERVICE_TOKEN=hunter2' \
    'declare -x SERVICE_TOKEN=hunter2' \
    'Leaked: SERVICE_TOKEN=hunter2'; do
    printf '%s\n' "$prefixed_secret" > "$TEST_TMP_DIR/additional-prefix.md"
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-comment 42 "$TEST_TMP_DIR/additional-prefix.md" \
        > "$TEST_TMP_DIR/additional-prefix-output.log" 2>&1
    additional_prefix_rc=$?
    set -e
    if [[ "$additional_prefix_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
        additional_prefix_failures=$((additional_prefix_failures + 1))
    fi
done
if [[ "$additional_prefix_failures" -eq 4 ]]; then
    pass "generated Markdown and shell prefixes cannot hide sensitive assignments"
else
    fail "generated Markdown and shell prefixes cannot hide sensitive assignments" \
        "only $additional_prefix_failures of 4 prefixed assignments were blocked"
fi

generic_key_body="$TEST_TMP_DIR/generic-key-assignment.md"
printf '%s\n' 'ENCRYPTION_KEY=hunter2' > "$generic_key_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$generic_key_body" \
    > "$TEST_TMP_DIR/generic-key-output.log" 2>&1
generic_key_rc=$?
set -e
if [[ "$generic_key_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "generic KEY-suffixed assignments fail closed"
else
    fail "generic KEY-suffixed assignments fail closed" \
        "generic KEY assignment reached GitHub CLI"
fi

database_url_body="$TEST_TMP_DIR/database-url-assignment.md"
printf '%s\n' 'DATABASE_URL=postgres://user:hunter2@db.internal/app' > "$database_url_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$database_url_body" \
    > "$TEST_TMP_DIR/database-url-output.log" 2>&1
database_url_rc=$?
set -e
if [[ "$database_url_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "database URL assignments with credentials fail closed"
else
    fail "database URL assignments with credentials fail closed" \
        "credentialed database URL assignment reached GitHub CLI"
fi

connection_url_body="$TEST_TMP_DIR/connection-url.md"
printf '%s\n' 'mongodb+srv://user:hunter2@cluster.example/app' > "$connection_url_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$connection_url_body" \
    > "$TEST_TMP_DIR/connection-url-output.log" 2>&1
connection_url_rc=$?
set -e
if [[ "$connection_url_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "embedded credentials in non-HTTP connection URLs fail closed"
else
    fail "embedded credentials in non-HTTP connection URLs fail closed" \
        "credentialed non-HTTP URL reached GitHub CLI"
fi

password_only_url_body="$TEST_TMP_DIR/password-only-url.md"
printf '%s\n' 'redis://:hunter2@redis.internal/0' > "$password_only_url_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$password_only_url_body" \
    > "$TEST_TMP_DIR/password-only-url-output.log" 2>&1
password_only_url_rc=$?
set -e
if [[ "$password_only_url_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "password-only credential URLs fail closed"
else
    fail "password-only credential URLs fail closed" \
        "password-only credential URL reached GitHub CLI"
fi

lowercase_assignment_body="$TEST_TMP_DIR/lowercase-assignment.md"
printf '%s\n' 'service_token=hunter2' > "$lowercase_assignment_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$lowercase_assignment_body" \
    > "$TEST_TMP_DIR/lowercase-assignment-output.log" 2>&1
lowercase_assignment_rc=$?
set -e
if [[ "$lowercase_assignment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "lowercase sensitive assignments fail closed"
else
    fail "lowercase sensitive assignments fail closed" \
        "lowercase sensitive assignment reached GitHub CLI"
fi

concatenated_assignment_body="$TEST_TMP_DIR/concatenated-assignment.md"
printf '%s\n' "SERVICE_TOKEN='example'hunter2" > "$concatenated_assignment_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$concatenated_assignment_body" \
    > "$TEST_TMP_DIR/concatenated-assignment-output.log" 2>&1
concatenated_assignment_rc=$?
set -e
if [[ "$concatenated_assignment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "concatenated sensitive assignments fail closed"
else
    fail "concatenated sensitive assignments fail closed" \
        "concatenated sensitive assignment reached GitHub CLI"
fi

structured_secret_failures=0
for structured_secret in \
        '{"SERVICE_TOKEN":"hunter2"}' \
        'PASSWORD: hunter2'; do
    printf '%s\n' "$structured_secret" > "$TEST_TMP_DIR/structured-secret.md"
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example issue-comment 7 "$TEST_TMP_DIR/structured-secret.md" \
        > "$TEST_TMP_DIR/structured-secret-output.log" 2>&1
    structured_secret_rc=$?
    set -e
    if [[ "$structured_secret_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
        structured_secret_failures=$((structured_secret_failures + 1))
    fi
done
if [[ "$structured_secret_failures" -eq 2 ]]; then
    pass "JSON and YAML sensitive values fail closed"
else
    fail "JSON and YAML sensitive values fail closed" \
        "only $structured_secret_failures of 2 structured secrets were blocked"
fi

common_secret_name_failures=0
common_secret_name_index=0
for common_secret_name_body in \
        '{"apiKey":"hunter2"}' \
        "'SERVICE_TOKEN': 'hunter2'" \
        'SECRET_KEY_BASE=hunter2'; do
    common_secret_name_index=$((common_secret_name_index + 1))
    common_secret_name_file="$TEST_TMP_DIR/common-secret-name-${common_secret_name_index}.md"
    printf '%s\n' "$common_secret_name_body" > "$common_secret_name_file"
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-comment 42 "$common_secret_name_file" \
        > "$TEST_TMP_DIR/common-secret-name-${common_secret_name_index}-output.log" 2>&1
    common_secret_name_rc=$?
    set -e
    if [[ "$common_secret_name_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
        common_secret_name_failures=$((common_secret_name_failures + 1))
    fi
done
if [[ "$common_secret_name_failures" -eq 3 ]]; then
    pass "common camelCase, quoted, and base secret names fail closed"
else
    fail "common camelCase, quoted, and base secret names fail closed" \
        "only $common_secret_name_failures of 3 common secret names were blocked"
fi

prefixed_camel_secret_failures=0
prefixed_camel_secret_index=0
for prefixed_camel_secret_body in \
        '{"stripeApiKey":"hunter2"}' \
        'servicePassword: hunter2' \
        'awsClientSecret=hunter2'; do
    prefixed_camel_secret_index=$((prefixed_camel_secret_index + 1))
    prefixed_camel_secret_file="$TEST_TMP_DIR/prefixed-camel-secret-${prefixed_camel_secret_index}.md"
    printf '%s\n' "$prefixed_camel_secret_body" > "$prefixed_camel_secret_file"
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-comment 42 "$prefixed_camel_secret_file" \
        > "$TEST_TMP_DIR/prefixed-camel-secret-${prefixed_camel_secret_index}-output.log" 2>&1
    prefixed_camel_secret_rc=$?
    set -e
    if [[ "$prefixed_camel_secret_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
        prefixed_camel_secret_failures=$((prefixed_camel_secret_failures + 1))
    fi
done
if [[ "$prefixed_camel_secret_failures" -eq 3 ]]; then
    pass "prefixed camelCase credential names fail closed"
else
    fail "prefixed camelCase credential names fail closed" \
        "only $prefixed_camel_secret_failures of 3 prefixed camelCase names were blocked"
fi

nested_structured_body="$TEST_TMP_DIR/nested-structured-secret.md"
printf '%s\n' '{"config":{"SERVICE_TOKEN":"hunter2"}}' > "$nested_structured_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$nested_structured_body" \
    > "$TEST_TMP_DIR/nested-structured-output.log" 2>&1
nested_structured_rc=$?
set -e
if [[ "$nested_structured_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "nested structured sensitive fields fail closed"
else
    fail "nested structured sensitive fields fail closed" \
        "nested structured secret reached GitHub CLI"
fi

multiline_structured_body="$TEST_TMP_DIR/multiline-structured-secret.md"
cat > "$multiline_structured_body" <<'MULTILINE_STRUCTURED_SECRET'
"SERVICE_TOKEN":
  "hunter2"
MULTILINE_STRUCTURED_SECRET
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$multiline_structured_body" \
    > "$TEST_TMP_DIR/multiline-structured-output.log" 2>&1
multiline_structured_rc=$?
set -e
if [[ "$multiline_structured_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "multiline structured sensitive values fail closed"
else
    fail "multiline structured sensitive values fail closed" \
        "multiline structured secret reached GitHub CLI"
fi

safe_prose_body="$TEST_TMP_DIR/safe-prose.md"
printf '%s\n' 'Use a cache key: a stable composite identifier.' > "$safe_prose_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$safe_prose_body" \
    > "$TEST_TMP_DIR/safe-prose-output.log" 2>&1
safe_prose_rc=$?
set -e
if [[ "$safe_prose_rc" -eq 0 ]] && cmp -s "$safe_prose_body" "$GH_BODY_LOG"; then
    pass "ordinary prose labels are not misclassified as credentials"
else
    fail "ordinary prose labels are not misclassified as credentials" \
        "safe prose label was blocked or changed"
fi

github_actions_placeholder_body="$TEST_TMP_DIR/github-actions-placeholder.md"
printf '%s\n' 'token: ${{ secrets.GITHUB_TOKEN }}' > "$github_actions_placeholder_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$github_actions_placeholder_body" \
    > "$TEST_TMP_DIR/github-actions-placeholder-output.log" 2>&1
github_actions_placeholder_rc=$?
set -e
if [[ "$github_actions_placeholder_rc" -eq 0 ]] && \
        cmp -s "$github_actions_placeholder_body" "$GH_BODY_LOG"; then
    pass "GitHub Actions secret references are accepted as placeholders"
else
    fail "GitHub Actions secret references are accepted as placeholders" \
        "safe GitHub Actions placeholder was blocked or changed"
fi

equality_body="$TEST_TMP_DIR/equality-expression.md"
printf '%s\n' 'The guard checks TOKEN == null before dispatch.' > "$equality_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$equality_body" \
    > "$TEST_TMP_DIR/equality-expression-output.log" 2>&1
equality_rc=$?
set -e
if [[ "$equality_rc" -eq 0 ]] && cmp -s "$equality_body" "$GH_BODY_LOG"; then
    pass "equality expressions are not misclassified as assignments"
else
    fail "equality expressions are not misclassified as assignments" \
        "safe equality expression was blocked or changed"
fi

environment_body="$TEST_TMP_DIR/environment-body.md"
cat > "$environment_body" <<'ENVIRONMENT_BODY'
HOME=/tmp/example
PATH=/usr/bin:/bin
SHELL=/bin/bash
USER=example
PWD=/tmp/project
ENVIRONMENT_BODY
: > "$GH_ARGS_LOG"
set +e
environment_output=$(PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$environment_body" \
    2>&1)
environment_rc=$?
set -e

if [[ "$environment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" && \
        "$environment_output" != *"HOME="* ]]; then
    pass "environment-dump shaped content fails closed"
else
    fail "environment-dump shaped content fails closed" \
        "environment dump reached GitHub CLI"
fi

prefixed_environment_body="$TEST_TMP_DIR/prefixed-environment-body.md"
cat > "$prefixed_environment_body" <<'PREFIXED_ENVIRONMENT_BODY'
* HOME=/tmp/example
* PATH=/usr/bin:/bin
* SHELL=/bin/bash
* USER=example
* PWD=/tmp/project
PREFIXED_ENVIRONMENT_BODY
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$prefixed_environment_body" \
    > "$TEST_TMP_DIR/prefixed-environment-output.log" 2>&1
prefixed_environment_rc=$?
set -e
if [[ "$prefixed_environment_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "Markdown-prefixed environment dumps fail closed"
else
    fail "Markdown-prefixed environment dumps fail closed" \
        "prefixed environment dump reached GitHub CLI"
fi

placeholder_body="$TEST_TMP_DIR/placeholder-body.md"
cat > "$placeholder_body" <<'PLACEHOLDER_BODY'
Use SERVICE_TOKEN=${SERVICE_TOKEN}, API_KEY=<redacted>, or PASSWORD=REDACTED.
PLACEHOLDER_BODY
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$placeholder_body" \
    > "$TEST_TMP_DIR/placeholder-output.log" 2>&1
placeholder_rc=$?
set -e

if [[ "$placeholder_rc" -eq 0 ]] && cmp -s "$placeholder_body" "$GH_BODY_LOG"; then
    pass "explicit credential placeholders remain postable"
else
    fail "explicit credential placeholders remain postable" \
        "safe placeholder documentation was rejected or changed"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-create "fix: safe posting" feature/safe-posting "$safe_body" \
    > "$TEST_TMP_DIR/pr-create-output.log" 2>&1
pr_create_rc=$?
set -e
if [[ "$pr_create_rc" -eq 0 ]] && grep -Fxq -- 'pr' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'create' "$GH_ARGS_LOG" && \
        grep -Fxq -- '--body-file' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'fix: safe posting' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'feature/safe-posting' "$GH_ARGS_LOG"; then
    pass "PR creation uses a validated body file"
else
    fail "PR creation uses a validated body file" \
        "PR creation did not use the safe file-based path"
fi

: > "$GH_ARGS_LOG"
if PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-create "fix: use reviewed base" feature/safe-posting "$safe_body" \
        --base release/trunk >/dev/null 2>&1 &&
        grep -Fxq -- '--base' "$GH_ARGS_LOG" && grep -Fxq -- 'release/trunk' "$GH_ARGS_LOG"; then
    pass "PR creation pins the requested base"
else
    fail "PR creation pins the requested base" "the reviewed base was not sent to GitHub"
fi

: > "$GH_ARGS_LOG"
if PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-create "fix: use reviewed base" feature/safe-posting "$safe_body" \
        --base --draft >/dev/null 2>&1 || [[ -s "$GH_ARGS_LOG" ]]; then
    fail "PR creation rejects an invalid base" "GitHub received an invalid base"
else
    pass "PR creation rejects an invalid base"
fi

valid_head_count=0
for valid_head in 'release/1.2.3+build@4' 'octocat:feature/safe+fast@2'; do
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-create "fix: valid head" "$valid_head" "$safe_body" \
        > "$TEST_TMP_DIR/valid-head-output.log" 2>&1
    valid_head_rc=$?
    set -e
    if [[ "$valid_head_rc" -eq 0 ]] && grep -Fxq -- "$valid_head" "$GH_ARGS_LOG"; then
        valid_head_count=$((valid_head_count + 1))
    fi
done
if [[ "$valid_head_count" -eq 2 ]]; then
    pass "valid Git and fork PR head syntax remains supported"
else
    fail "valid Git and fork PR head syntax remains supported" \
        "only $valid_head_count of 2 valid PR heads were accepted"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-create "security: safe posting" "$safe_body" \
    > "$TEST_TMP_DIR/issue-create-output.log" 2>&1
issue_create_rc=$?
set -e
if [[ "$issue_create_rc" -eq 0 ]] && grep -Fxq -- 'issue' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'create' "$GH_ARGS_LOG" && \
        grep -Fxq -- '--body-file' "$GH_ARGS_LOG"; then
    pass "issue creation uses a validated body file"
else
    fail "issue creation uses a validated body file" \
        "issue creation did not use the safe file-based path"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example review-reply 42 9001 "$safe_body" \
    > "$TEST_TMP_DIR/reply-output.log" 2>&1
reply_rc=$?
set -e

reply_body=""
if [[ -s "$GH_STDIN_LOG" ]]; then
    reply_body=$(jq -r '.body // empty' "$GH_STDIN_LOG" 2>/dev/null || true)
fi
if [[ "$reply_rc" -eq 0 && "$reply_body" == "$(<"$safe_body")" ]] && \
        grep -Fxq -- '--silent' "$GH_ARGS_LOG" && \
        grep -Fxq -- '--input' "$GH_ARGS_LOG" && \
        grep -Fxq -- 'repos/octopus/example/pulls/42/comments/9001/replies' "$GH_ARGS_LOG" && \
        ! grep -Eq -- 'Fixed: complete' "$GH_ARGS_LOG"; then
    pass "review replies use silent JSON input and preserve the body"
else
    fail "review replies use silent JSON input and preserve the body" \
        "review reply did not use the silent JSON path"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example review-reply 42 9001 "$credential_body" \
    > "$TEST_TMP_DIR/reply-credential-output.log" 2>&1
reply_credential_rc=$?
set -e

if [[ "$reply_credential_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "review replies cannot bypass credential rejection"
else
    fail "review replies cannot bypass credential rejection" \
        "credential-shaped review reply reached GitHub CLI"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example review-line 42 deadbeef src/example.sh 19 "$safe_body" \
    > "$TEST_TMP_DIR/review-line-output.log" 2>&1
review_line_rc=$?
set -e

review_line_body=""
review_line_path=""
review_line_number=""
if [[ -s "$GH_STDIN_LOG" ]]; then
    review_line_body=$(jq -r '.body // empty' "$GH_STDIN_LOG" 2>/dev/null || true)
    review_line_path=$(jq -r '.path // empty' "$GH_STDIN_LOG" 2>/dev/null || true)
    review_line_number=$(jq -r '.line // empty' "$GH_STDIN_LOG" 2>/dev/null || true)
fi
if [[ "$review_line_rc" -eq 0 && "$review_line_body" == "$(<"$safe_body")" && \
        "$review_line_path" == "src/example.sh" && "$review_line_number" == "19" ]] && \
        grep -Fxq -- 'repos/octopus/example/pulls/42/comments' "$GH_ARGS_LOG"; then
    pass "inline review findings use validated silent JSON input"
else
    fail "inline review findings use validated silent JSON input" \
        "inline review finding did not use the validated JSON path"
fi

invalid_cases=0
for invalid_invocation in \
    "--repo -R pr-comment 42 $safe_body" \
    "--repo octopus/example pr-comment not-a-number $safe_body" \
    "--repo octopus/example review-reply 42 not-a-number $safe_body" \
    "--repo octopus/example unknown-operation 42 $safe_body"; do
    : > "$GH_ARGS_LOG"
    set +e
    # shellcheck disable=SC2086 # Intentional word splitting for fixed test cases.
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" $invalid_invocation \
        > "$TEST_TMP_DIR/invalid-output.log" 2>&1
    invalid_rc=$?
    set -e
    if [[ "$invalid_rc" -eq 64 && ! -s "$GH_ARGS_LOG" ]]; then
        invalid_cases=$((invalid_cases + 1))
    fi
done
if [[ "$invalid_cases" -eq 4 ]]; then
    pass "invalid repositories, identifiers, and operations fail before GitHub CLI"
else
    fail "invalid repositories, identifiers, and operations fail before GitHub CLI" \
        "only $invalid_cases of 4 hostile argument cases failed safely"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example review-line 42 deadbeef dir/.. 19 "$safe_body" \
    > "$TEST_TMP_DIR/trailing-dotdot-output.log" 2>&1
trailing_dotdot_rc=$?
set -e
if [[ "$trailing_dotdot_rc" -eq 64 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "review paths ending in dot-dot fail before GitHub CLI"
else
    fail "review paths ending in dot-dot fail before GitHub CLI" \
        "trailing path traversal reached GitHub CLI"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$TEST_TMP_DIR/missing-body.md" \
    > "$TEST_TMP_DIR/missing-body-output.log" 2>&1
missing_body_rc=$?
set -e
if [[ "$missing_body_rc" -eq 66 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "missing body files fail before GitHub CLI"
else
    fail "missing body files fail before GitHub CLI" \
        "missing body file did not fail with the input error contract"
fi

oversized_body="$TEST_TMP_DIR/oversized-body.md"
head -c 65537 /dev/zero | tr '\000' 'a' > "$oversized_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$oversized_body" \
    > "$TEST_TMP_DIR/oversized-output.log" 2>&1
oversized_rc=$?
set -e
if [[ "$oversized_rc" -eq 66 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "oversized bodies fail before GitHub CLI"
else
    fail "oversized bodies fail before GitHub CLI" \
        "oversized body did not fail with the input error contract"
fi

if grep -Eq -- 'head -c.*MAX_BODY_BYTES' "$SAFE_POST"; then
    pass "body snapshot reads are hard-bounded before validation"
else
    fail "body snapshot reads are hard-bounded before validation" \
        "missing the positive bounded-read contract"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 - \
    < "$oversized_body" > "$TEST_TMP_DIR/oversized-stdin-output.log" 2>&1
oversized_stdin_rc=$?
set -e
if [[ "$oversized_stdin_rc" -eq 66 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "oversized standard input is bounded before GitHub CLI"
else
    fail "oversized standard input is bounded before GitHub CLI" \
        "oversized stdin reached GitHub CLI or returned $oversized_stdin_rc"
fi

if grep -Eq -- 'grep -Eic -- .*pattern.*body_file.*>/dev/null' "$SAFE_POST" && \
        ! grep -Eq -- 'grep -Ei?q' "$SAFE_POST"; then
    pass "credential matching uses the pipefail-safe counting form"
else
    fail "credential matching uses the pipefail-safe counting form" \
        "body_matches does not use grep -Eic redirected to /dev/null"
fi

binary_body="$TEST_TMP_DIR/binary-body.md"
printf '\377binary-without-a-nul\n' > "$binary_body"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example issue-comment 7 "$binary_body" \
    > "$TEST_TMP_DIR/binary-output.log" 2>&1
binary_rc=$?
set -e
if [[ "$binary_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "non-UTF-8 binary bodies fail closed"
else
    fail "non-UTF-8 binary bodies fail closed" \
        "non-UTF-8 body reached GitHub CLI"
fi

awk_failure_bin="$TEST_TMP_DIR/awk-failure-bin"
awk_failure_count="$TEST_TMP_DIR/awk-failure-count"
mkdir -p "$awk_failure_bin"
cat > "$awk_failure_bin/awk" <<'FAILING_AWK'
#!/usr/bin/env bash
set -euo pipefail
if [[ ! -e "$AWK_FAILURE_COUNT" ]]; then
    : > "$AWK_FAILURE_COUNT"
    exit 2
fi
exec "$REAL_AWK" "$@"
FAILING_AWK
chmod +x "$awk_failure_bin/awk"
export AWK_FAILURE_COUNT="$awk_failure_count"
REAL_AWK=$(command -v awk)
export REAL_AWK
: > "$GH_ARGS_LOG"
set +e
PATH="$awk_failure_bin:$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-comment 42 "$safe_body" \
    > "$TEST_TMP_DIR/awk-failure-output.log" 2>&1
awk_failure_rc=$?
set -e
if [[ "$awk_failure_rc" -eq 70 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "sensitive-assignment scanner errors fail closed"
else
    fail "sensitive-assignment scanner errors fail closed" \
        "scanner failure returned $awk_failure_rc or reached GitHub CLI"
fi

signal_tmp="$TEST_TMP_DIR/signal-tmp"
signal_completion="$TEST_TMP_DIR/signal-completion"
mkdir -p "$signal_tmp"
: > "$GH_ARGS_LOG"
set +e
TMPDIR="$signal_tmp" GH_DELAY_SECONDS=2 GH_IGNORE_TERM=1 \
    GH_COMPLETION_LOG="$signal_completion" \
    PATH="$MOCK_BIN_DIR:$PATH" \
    "$SAFE_POST" --repo octopus/example pr-comment 42 "$safe_body" \
    > "$TEST_TMP_DIR/signal-output.log" 2>&1 &
signal_pid=$!
signal_ready=0
for _ in {1..100}; do
    if [[ -s "$GH_ARGS_LOG" ]]; then
        signal_ready=1
        break
    fi
    sleep 0.02
done
kill -TERM "$signal_pid" 2>/dev/null
wait "$signal_pid"
signal_rc=$?
set -e
signal_temp_count=$(find "$signal_tmp" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d '[:space:]')
if [[ "$signal_ready" -eq 1 && "$signal_rc" -eq 143 && "$signal_temp_count" == "0" && \
        ! -e "$signal_completion" ]]; then
    pass "TERM cleans snapshots and cancels the in-flight GitHub write"
else
    fail "TERM cleans snapshots and cancels the in-flight GitHub write" \
        "ready=$signal_ready, TERM returned $signal_rc with $signal_temp_count snapshots or a completed GitHub write"
fi

launch_race_env="$TEST_TMP_DIR/launch-race-env.sh"
launch_race_completion="$TEST_TMP_DIR/launch-race-completion"
cat > "$launch_race_env" <<'LAUNCH_RACE_ENV'
if [[ "${OCTOPUS_LAUNCH_RACE_TEST:-}" == "1" ]]; then
    set -T
    octopus_launch_race_triggered=0
    trap 'if [[ "$octopus_launch_race_triggered" == "0" && "$BASH_COMMAND" == "child_pid=\$!" ]]; then octopus_launch_race_triggered=1; kill -TERM "$$"; fi' DEBUG
fi
LAUNCH_RACE_ENV
: > "$GH_ARGS_LOG"
set +e
BASH_ENV="$launch_race_env" OCTOPUS_LAUNCH_RACE_TEST=1 \
    GH_DELAY_SECONDS=0.25 GH_IGNORE_TERM=1 \
    GH_COMPLETION_LOG="$launch_race_completion" \
    PATH="$MOCK_BIN_DIR:$PATH" \
    "$SAFE_POST" --repo octopus/example pr-comment 42 "$safe_body" \
    > "$TEST_TMP_DIR/launch-race-output.log" 2>&1
launch_race_rc=$?
for _ in {1..100}; do
    [[ -e "$launch_race_completion" ]] && break
    sleep 0.02
done
set -e
if [[ "$launch_race_rc" -eq 143 && ! -e "$launch_race_completion" ]]; then
    pass "TERM in the launch PID-assignment gap cancels the GitHub write"
else
    fail "TERM in the launch PID-assignment gap cancels the GitHub write" \
        "launch-gap TERM returned $launch_race_rc or left the GitHub write running"
fi

integration_plugin="$TEST_TMP_DIR/integration-plugin"
integration_args="$TEST_TMP_DIR/integration-args.log"
integration_body="$TEST_TMP_DIR/integration-body.log"
integration_source_path="$TEST_TMP_DIR/integration-source-path.log"
mkdir -p "$integration_plugin/scripts"
cat > "$integration_plugin/scripts/safe-gh-comment.sh" <<'INTEGRATION_HELPER'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$INTEGRATION_ARGS"
last_argument=""
for argument in "$@"; do
    last_argument="$argument"
done
printf '%s\n' "$last_argument" > "$INTEGRATION_SOURCE_PATH"
if [[ "$last_argument" == "-" ]]; then
    cat > "$INTEGRATION_BODY"
else
    cp "$last_argument" "$INTEGRATION_BODY"
fi
if [[ -n "${INTEGRATION_DELAY_SECONDS:-}" ]]; then
    sleep "$INTEGRATION_DELAY_SECONDS"
fi
INTEGRATION_HELPER
chmod +x "$integration_plugin/scripts/safe-gh-comment.sh"
export INTEGRATION_ARGS="$integration_args"
export INTEGRATION_BODY="$integration_body"
export INTEGRATION_SOURCE_PATH="$integration_source_path"

# shellcheck source=../../scripts/lib/review.sh disable=SC1091
source "$PROJECT_ROOT/scripts/lib/review.sh"
log() { :; }
set +e
PLUGIN_DIR="$PROJECT_ROOT" CLAUDE_PLUGIN_ROOT="$integration_plugin" \
    review_post_safe_body octopus/example "$(<"$safe_body")" pr-comment 42 \
    > "$TEST_TMP_DIR/integration-output.log" 2>&1
integration_rc=$?
set -e
if [[ "$integration_rc" -eq 0 ]] && cmp -s "$safe_body" "$integration_body" && \
        grep -Fxq -- 'pr-comment' "$integration_args" && \
        grep -Fxq -- '-' "$integration_source_path"; then
    pass "review integration streams bodies through the configured helper"
else
    fail "review integration streams bodies through the configured helper" \
        "review_post_safe_body did not stream through the configured helper"
fi

interrupted_tmp="$TEST_TMP_DIR/interrupted-review-tmp"
mkdir -p "$interrupted_tmp"
: > "$integration_source_path"
set +e
TMPDIR="$interrupted_tmp" INTEGRATION_DELAY_SECONDS=2 \
    PLUGIN_DIR="$PROJECT_ROOT" CLAUDE_PLUGIN_ROOT="$integration_plugin" \
    review_post_safe_body octopus/example "$(<"$safe_body")" pr-comment 42 \
    > "$TEST_TMP_DIR/interrupted-review-output.log" 2>&1 &
interrupted_pid=$!
interrupted_ready=0
for _ in {1..100}; do
    if [[ -s "$integration_source_path" ]]; then
        interrupted_ready=1
        break
    fi
    sleep 0.02
done
kill -TERM "$interrupted_pid" 2>/dev/null
wait "$interrupted_pid" 2>/dev/null
interrupted_rc=$?
set -e
interrupted_file_count=$(find "$interrupted_tmp" -mindepth 1 -type f | wc -l | tr -d '[:space:]')
if [[ "$interrupted_ready" -eq 1 && "$interrupted_rc" -eq 143 && \
        "$interrupted_file_count" == "0" ]]; then
    pass "interrupted review posting leaves no caller-owned body file"
else
    fail "interrupted review posting leaves no caller-owned body file" \
        "ready=$interrupted_ready, interrupted review returned $interrupted_rc with $interrupted_file_count caller files"
fi

batch_findings="$TEST_TMP_DIR/batch-findings.json"
jq -n --arg blocked_detail "$(printf '%s=%s' SERVICE_TOKEN hunter2)" \
    '{findings:[
      {file:"src/blocked.sh",line:7,severity:"normal",title:"Blocked finding",detail:$blocked_detail},
      {file:"src/safe.sh",line:11,severity:"nit",title:"Safe finding",detail:"Use a local variable."}
    ]}' > "$batch_findings"
batch_calls="$TEST_TMP_DIR/batch-calls.log"
batch_posted="$TEST_TMP_DIR/batch-posted.log"
: > "$batch_calls"
: > "$batch_posted"
# shellcheck disable=SC2329 # Invoked indirectly by post_inline_comments.
gh() {
    if [[ "$1 $2" == "repo view" ]]; then
        printf '%s\n' 'octopus/example'
    elif [[ "$1 $2" == "pr view" ]]; then
        printf '%s\n' 'deadbeef'
    fi
}
# shellcheck disable=SC2329 # Invoked indirectly by post_inline_comments.
review_post_safe_body() {
    local body="$2"
    local operation="$3"
    printf '%s\n' "$operation" >> "$batch_calls"
    if [[ "$operation" == "pr-review" || "$body" == *'SERVICE_TOKEN='* ]]; then
        return 65
    fi
    printf '%s\n' "$body" >> "$batch_posted"
}
set +e
post_inline_comments 42 "$batch_findings" \
    > "$TEST_TMP_DIR/batch-output.log" 2>&1
batch_rc=$?
set -e
batch_call_count=$(wc -l < "$batch_calls" | tr -d '[:space:]')
if [[ "$batch_rc" -ne 0 && "$batch_call_count" == "3" ]] && \
        grep -Eq -- 'Safe finding' "$batch_posted" && \
        ! grep -Eq -- 'SERVICE_TOKEN=' "$batch_posted"; then
    pass "blocked review comments do not suppress later safe findings"
else
    fail "blocked review comments do not suppress later safe findings" \
        "batch returned $batch_rc after $batch_call_count calls without safely continuing"
fi
unset -f gh review_post_safe_body

if grep -Eq -- 'safe-gh-comment\.sh' "$PROJECT_ROOT/scripts/lib/review.sh" && \
        ! grep -Eq -- 'gh pr review .*--body|-f body=' "$PROJECT_ROOT/scripts/lib/review.sh" && \
        ! grep -Eq -- '\[\[ "\$response".*post_inline_comments.*\|\| render_terminal_report' \
            "$PROJECT_ROOT/scripts/lib/review.sh"; then
    pass "production review posting uses the safe helper"
else
    fail "production review posting uses the safe helper" \
        "scripts/lib/review.sh still bypasses the safe helper"
fi

instruction_files_ok=0
for instruction_file in "$PROJECT_ROOT/AGENTS.md" "$PROJECT_ROOT/CLAUDE.md"; do
    if grep -Eq -- 'safe-gh-comment\.sh' "$instruction_file"; then
        instruction_files_ok=$((instruction_files_ok + 1))
    fi
done
if [[ "$instruction_files_ok" -eq 2 ]]; then
    pass "repository agent instructions require the safe helper"
else
    fail "repository agent instructions require the safe helper" \
        "one or more agent instruction files omit the safe posting contract"
fi

unsafe_post_pattern='gh[[:space:]]+(pr|issue)[[:space:]]+(create|comment|review)([^\n]*\n){0,12}[^\n]*["\x27]?(--body-file|--body|-b)["\x27]?([ =]|$)|gh[[:space:]]+api([^\n]*\n){0,12}[^\n]*((["\x27]?(-f|-F)["\x27]?[[:space:]]*|["\x27]?(--field|--raw-field)["\x27]?([[:space:]]+|=))["\x27]?body=|--input([ =]|$))'
unsafe_skill_posts=""
if multiline_match "$unsafe_post_pattern" \
        "$PROJECT_ROOT/.claude/skills" "$PROJECT_ROOT/skills"; then
    unsafe_skill_posts="found"
fi
api_alias_matches=0
for api_alias_fixture in \
        'gh api repos/example/issues/1/comments -F body=value' \
        'gh api repos/example/issues/1/comments --raw-field body=value' \
        'gh api repos/example/issues/1/comments --field=body=value' \
        'gh api repos/example/issues/1/comments --raw-field=body=value' \
        'gh api repos/example/issues/1/comments -f "body=$body"' \
        "gh api repos/example/issues/1/comments -F 'body=value'" \
        'gh api repos/example/issues/1/comments --field="body=value"' \
        "gh api repos/example/issues/1/comments --raw-field='body=value'" \
        'gh api repos/example/issues/1/comments "-f" "body=$body"' \
        'gh pr comment 42 "--body" "$body"'; do
    if printf '%s\n' "$api_alias_fixture" | multiline_match "$unsafe_post_pattern"; then
        api_alias_matches=$((api_alias_matches + 1))
    fi
done
safe_skill_files=0
for skill_root in "$PROJECT_ROOT/.claude/skills" "$PROJECT_ROOT/skills"; do
    for skill_name in skill-code-review skill-staged-review flow-deliver skill-finish-branch skill-intake; do
        if grep -Eq -- 'safe-gh-comment\.sh' "$skill_root/$skill_name/SKILL.md"; then
            safe_skill_files=$((safe_skill_files + 1))
        fi
    done
done
if [[ "$api_alias_matches" -eq 10 ]]; then
    pass "unsafe-posting detector matches all known inline body forms"
else
    fail "unsafe-posting detector matches all known inline body forms" \
        "matched $api_alias_matches of 10 detector fixtures"
fi
if [[ -z "$unsafe_skill_posts" && "$safe_skill_files" -eq 10 ]]; then
    pass "GitHub-posting skill guidance uses the safe helper"
else
    fail "GitHub-posting skill guidance uses the safe helper" \
        "unsafe posts=${unsafe_skill_posts:-none}; safe files=$safe_skill_files of 10"
fi

unknown_write_guidance=0
for workflow_file in \
        "$PROJECT_ROOT/.claude/skills/flow-deliver/SKILL.md" \
        "$PROJECT_ROOT/.claude/skills/skill-code-review/SKILL.md" \
        "$PROJECT_ROOT/.claude/skills/skill-staged-review/SKILL.md"; do
    if grep -Fc -- 'GitHub write state is unknown' "$workflow_file" >/dev/null && \
            grep -Eq -- 'gh pr view .*--comments' "$workflow_file"; then
        unknown_write_guidance=$((unknown_write_guidance + 1))
    fi
done
finish_branch_file="$PROJECT_ROOT/.claude/skills/skill-finish-branch/SKILL.md"
if grep -Fc -- 'GitHub write state is unknown' "$finish_branch_file" >/dev/null && \
        grep -Eq -- 'gh pr list .*--head' "$finish_branch_file"; then
    unknown_write_guidance=$((unknown_write_guidance + 1))
fi
if [[ "$unknown_write_guidance" -eq 4 ]]; then
    pass "skill workflows verify unknown GitHub write state before retrying"
else
    fail "skill workflows verify unknown GitHub write state before retrying" \
        "only $unknown_write_guidance of 4 write paths document a read-before-retry check"
fi

if grep -Eq -- 'PR_TITLE=' "$finish_branch_file" && \
        grep -Ec -- 'pr-create "[$]PR_TITLE"' "$finish_branch_file" >/dev/null && \
        ! grep -Eq -- '\[(What changed|Why it changed|description)\]' "$finish_branch_file"; then
    pass "finish-branch PR creation uses completed title and body values"
else
    fail "finish-branch PR creation uses completed title and body values" \
        "finish-branch still sends placeholder-shaped PR content"
fi

creates_temporary_body_file() {
    grep -Eo -- 'mktemp[[:space:]]+[^;|&)]+octopus-(release-pr|deliver-report|review-body|staged-review|pr-body)' "$1" |
        grep -Evc -- '^mktemp[[:space:]]+-d[[:space:]]' >/dev/null
}

snapshot_fixture="$TEST_TMP_DIR/snapshot-directory.sh"
cat > "$snapshot_fixture" <<'SNAPSHOT_DIRECTORY'
dir=$(mktemp -d /tmp/octopus-staged-review.XXXXXX)
SNAPSHOT_DIRECTORY
if creates_temporary_body_file "$snapshot_fixture"; then
    fail "snapshot directories are allowed" "directory creation was treated as a body file"
else
    pass "snapshot directories are allowed"
fi
cat > "$snapshot_fixture" <<'SNAPSHOT_AND_BODY'
dir=$(mktemp -d /tmp/octopus-staged-review.XXXXXX); body=$(mktemp /tmp/octopus-review-body.XXXXXX)
SNAPSHOT_AND_BODY
if creates_temporary_body_file "$snapshot_fixture"; then
    pass "body files beside snapshot directories are rejected"
else
    fail "body files beside snapshot directories are rejected" "file creation was missed"
fi

streaming_guidance_files=0
for streaming_file in "$PROJECT_ROOT/scripts/release.sh" \
        "$PROJECT_ROOT/.claude/skills/flow-deliver/SKILL.md" \
        "$PROJECT_ROOT/.claude/skills/skill-code-review/SKILL.md" \
        "$PROJECT_ROOT/.claude/skills/skill-staged-review/SKILL.md" \
        "$PROJECT_ROOT/.claude/skills/skill-finish-branch/SKILL.md"; do
    if grep -Eq -- 'safe-gh-comment\.sh' "$streaming_file" && \
            grep -Eq -- '<<<' "$streaming_file" && \
            ! creates_temporary_body_file "$streaming_file"; then
        streaming_guidance_files=$((streaming_guidance_files + 1))
    fi
done
if [[ "$streaming_guidance_files" -eq 5 ]]; then
    pass "release and skill posting leaves no caller-owned body files"
else
    fail "release and skill posting leaves no caller-owned body files" \
        "only $streaming_guidance_files of 5 posting paths stream directly to the helper"
fi

if multiline_match '\n___\n\*Multi-AI validation by Claude Octopus' \
        "$PROJECT_ROOT/.claude/skills/flow-deliver/SKILL.md" && \
        multiline_match '\n___\n\*Multi-AI validation by Claude Octopus' \
        "$PROJECT_ROOT/skills/flow-deliver/SKILL.md"; then
    pass "source and portable delivery skills preserve the footer separator"
else
    fail "source and portable delivery skills preserve the footer separator" \
        "delivery footer separator was lost during skill generation"
fi

if grep -Eq -- 'safe-gh-comment\.sh' "$PROJECT_ROOT/scripts/release.sh" && \
        ! multiline_match 'gh pr create([^\n]*\n){0,12}[^\n]*--body([ =]|$)' \
            "$PROJECT_ROOT/scripts/release.sh"; then
    pass "release PR creation uses the outbound credential gate"
else
    fail "release PR creation uses the outbound credential gate" \
        "scripts/release.sh still creates a PR with an inline body"
fi


# PR description updates use the same private validated body contract.
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-edit 1167 "$safe_body" \
    > "$TEST_TMP_DIR/pr-edit-output.log" 2>&1
pr_edit_rc=$?
set -e
if [[ "$pr_edit_rc" -eq 0 ]] && cmp -s "$safe_body" "$GH_BODY_LOG" && \
    python3 - "$GH_ARGS_LOG" "$safe_body" <<'EDIT_ARGS'
from pathlib import Path
import sys
args = Path(sys.argv[1]).read_text().splitlines()
assert args[:6] == ["pr", "edit", "1167", "--repo", "octopus/example", "--body-file"]
assert len(args) == 7 and args[6] != sys.argv[2]
assert "--body" not in args
EDIT_ARGS
then
    pass "PR edits preserve body bytes through a private snapshot with exact repository and PR"
else
    fail "PR edits preserve body bytes through a private snapshot with exact repository and PR" \
        "body or CLI argument contract differs"
fi

: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-edit 1167 - < "$safe_body" \
    > "$TEST_TMP_DIR/pr-edit-stdin-output.log" 2>&1
pr_edit_stdin_rc=$?
set -e
if [[ "$pr_edit_stdin_rc" -eq 0 ]] && cmp -s "$safe_body" "$GH_BODY_LOG"; then
    pass "PR edits accept standard input through the same snapshot validation"
else
    fail "PR edits accept standard input through the same snapshot validation" \
        "stdin body was rejected or changed"
fi

pr_edit_secret="$TEST_TMP_DIR/pr-edit-secret.md"
printf '%s=%s\n' SERVICE_TOKEN hunter2 > "$pr_edit_secret"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-edit 1167 "$pr_edit_secret" \
    > "$TEST_TMP_DIR/pr-edit-secret-output.log" 2>&1
pr_edit_secret_rc=$?
set -e
if [[ "$pr_edit_secret_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "PR edits block credential assignments before any GitHub invocation"
else
    fail "PR edits block credential assignments before any GitHub invocation" \
        "invalid body reached GitHub or returned the wrong rejection status"
fi

pr_edit_control="$TEST_TMP_DIR/pr-edit-control.md"
printf 'Safe prose\001invalid control\n' > "$pr_edit_control"
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-edit 1167 "$pr_edit_control" \
    > "$TEST_TMP_DIR/pr-edit-control-output.log" 2>&1
pr_edit_control_rc=$?
set -e
if [[ "$pr_edit_control_rc" -eq 65 && ! -s "$GH_ARGS_LOG" ]]; then
    pass "PR edits block control characters before any GitHub invocation"
else
    fail "PR edits block control characters before any GitHub invocation" \
        "control body reached GitHub or returned the wrong rejection status"
fi

pr_edit_invalid_count=0
for invalid_pr in 0 -1 01 not-a-pr; do
    : > "$GH_ARGS_LOG"
    set +e
    PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
        --repo octopus/example pr-edit "$invalid_pr" "$safe_body" \
        > "$TEST_TMP_DIR/pr-edit-invalid-output.log" 2>&1
    pr_edit_invalid_rc=$?
    set -e
    if [[ "$pr_edit_invalid_rc" -eq 64 && ! -s "$GH_ARGS_LOG" ]]; then
        pr_edit_invalid_count=$((pr_edit_invalid_count + 1))
    fi
done
: > "$GH_ARGS_LOG"
set +e
PATH="$MOCK_BIN_DIR:$PATH" "$SAFE_POST" \
    --repo octopus/example pr-edit 1167 \
    > "$TEST_TMP_DIR/pr-edit-missing-output.log" 2>&1
pr_edit_missing_rc=$?
set -e
if [[ "$pr_edit_missing_rc" -eq 64 && ! -s "$GH_ARGS_LOG" ]]; then
    pr_edit_invalid_count=$((pr_edit_invalid_count + 1))
fi
if [[ "$pr_edit_invalid_count" -eq 5 ]]; then
    pass "PR edits reject missing bodies and invalid PR identifiers without writes"
else
    fail "PR edits reject missing bodies and invalid PR identifiers without writes" \
        "only $pr_edit_invalid_count of 5 invalid invocations failed safely"
fi

pr_edit_race_bin="$TEST_TMP_DIR/pr-edit-race-bin"
pr_edit_race_source="$TEST_TMP_DIR/pr-edit-race-source.md"
cp "$safe_body" "$pr_edit_race_source"
mkdir -p "$pr_edit_race_bin"
cat > "$pr_edit_race_bin/gh" <<'EDIT_RACE_GH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1 $2 $3 $4 $5 $6" == 'pr edit 1167 --repo octopus/example --body-file' ]]
python3 - "$7" <<'PRIVATE_SNAPSHOT'
from pathlib import Path
import stat
import sys
snapshot = Path(sys.argv[1])
assert stat.S_IMODE(snapshot.stat().st_mode) == 0o600
assert stat.S_IMODE(snapshot.parent.stat().st_mode) == 0o700
PRIVATE_SNAPSHOT
# Change the caller's source after validation, before reading the CLI body file.
mv "$PR_EDIT_RACE_SOURCE" "$PR_EDIT_RACE_SOURCE.original"
printf 'Changed bytes after validation.\n' > "$PR_EDIT_RACE_SOURCE"
cp "$7" "$GH_BODY_LOG"
EDIT_RACE_GH
chmod +x "$pr_edit_race_bin/gh"
set +e
PR_EDIT_RACE_SOURCE="$pr_edit_race_source" PATH="$pr_edit_race_bin:$MOCK_BIN_DIR:$PATH" \
    "$SAFE_POST" --repo octopus/example pr-edit 1167 "$pr_edit_race_source" \
    > "$TEST_TMP_DIR/pr-edit-race-output.log" 2>&1
pr_edit_race_rc=$?
set -e
if [[ "$pr_edit_race_rc" -eq 0 ]] && cmp -s "$safe_body" "$GH_BODY_LOG" && \
    ! cmp -s "$pr_edit_race_source" "$GH_BODY_LOG"; then
    pass "PR edits retain validated bytes when the caller replaces the source file"
else
    fail "PR edits retain validated bytes when the caller replaces the source file" \
        "a source replacement substituted bytes or snapshot permissions were not private"
fi

test_summary
)
group_status=$?
set -e
record_group safe-github-comments "$group_status"

# Finish branch pr publication
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Execute the PR recipe against disposable local remotes and inert GitHub tools.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Branch completion PR publication"
test_case "presented choices agree with execution and quick reference on every host"
if python3 -IB - "$PROJECT_ROOT" <<'PY_CHOICES'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
expected = {1: 'create pr', 2: 'merge locally', 3: 'keep as-is', 4: 'discard'}
complete = True
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    for label, pattern in (
        ('menu', r'^(\d+)\. \*\*([^*]+)\*\*'),
        ('execution', r'^#### Option (\d+): (.+)$'),
        ('quick reference', r'^\| (\d+)\. ([^|]+) \|'),
    ):
        options = [(int(number), action.lower()) for number, action
                   in re.findall(pattern, text, re.M)]
        if dict(options) != expected or len(options) != len(expected):
            print(f'{tree}: {label} has {options!r}', file=sys.stderr)
            complete = False
    if 'Execute Option 1 (Create PR)' not in text:
        print(f'{tree}: the PR example must select option 1', file=sys.stderr)
        complete = False
sys.exit(not complete)
PY_CHOICES
then
    test_pass
else
    test_fail "branch completion choices disagree"
fi

if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" > "$TEST_TMP_DIR/controls.tsv" <<'PY'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
real_git = shutil.which('git')
failures = []
controls = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    pr_option = re.search(r'^(\d+)\. \*\*Create PR\*\*', text, re.M)[1]
    section = text.split(f'#### Option {pr_option}: Create PR', 1)
    if len(section) != 2:
        failures.append(f'{tree}: displayed PR choice has no matching recipe')
        continue
    recipe = re.search(r'```bash\n(.*?)\n```', section[1], re.S)[1]
    for scenario in ('success', 'gh 2.0 fields', 'pinned push', 'narrow fetch refspec', 'remapped upstream', 'different default',
                     'unrelated advance', 'shallow boundary appears',
                     'shallow divergence', 'rewound base',
                     'rewound during creation', 'shared advance', 'shared advance during creation', 'push failed',
                     'detached', 'branch lookup failed',
                     'repository lookup failed', 'empty repository',
                     'empty title', 'empty summary', 'empty reason', 'PR write failed'):
        with tempfile.TemporaryDirectory(prefix='branch-publication-', dir=sys.argv[2]) as tmp:
            temporary = Path(tmp)
            project = temporary / 'project'
            project.mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith('GIT_')}
            environment.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            def git(*args, cwd=project, check=True):
                return subprocess.run([real_git, '-C', str(cwd), *args], env=environment,
                                      text=True, capture_output=True, check=check)
            remote = temporary / 'remote.git'
            git('init', '-q', '--bare', str(remote))
            git('init', '-q', '-b', 'feature')
            git('config', 'core.hooksPath', os.devnull)
            (project / 'source.txt').write_text('committed work\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'before comparison point')
            original_base = git('rev-parse', 'HEAD').stdout.strip()
            git('commit', '-qm', 'reviewed base change', '--allow-empty')
            reviewed_base = git('rev-parse', 'HEAD').stdout.strip()
            (project / 'source.txt').write_text('intermediate work\n')
            git('commit', '-qam', 'intermediate feature change')
            intermediate = git('rev-parse', 'HEAD').stdout.strip()
            (project / 'source.txt').write_text('committed work\n')
            (project / 'reviewed.txt').write_text('reviewed change\n')
            git('add', '.')
            git('commit', '-qm', 'reviewed feature change')
            feature = git('rev-parse', 'HEAD').stdout.strip()
            tree_oid = git('rev-parse', f'{reviewed_base}^{{tree}}').stdout.strip()
            unrelated_advance = git('commit-tree', tree_oid, '-p', reviewed_base, '-m',
                                    'independent target advance').stdout.strip()
            git('remote', 'add', 'origin', str(temporary / 'missing' if scenario == 'push failed' else remote))
            if scenario == 'narrow fetch refspec':
                git('config', 'remote.origin.fetch', '+refs/heads/trunk:refs/remotes/origin/trunk')
                git('config', 'branch.autoSetupRebase', 'remote')
            if scenario == 'remapped upstream':
                git('config', 'remote.origin.fetch', '+refs/heads/trunk:refs/remotes/origin/feature')
                git('config', '--add', 'remote.origin.fetch',
                    '+refs/heads/feature:refs/remotes/origin/published-feature')
                git('push', 'origin', f'{reviewed_base}:refs/heads/trunk')
            if scenario == 'detached':
                git('checkout', '-q', '--detach')
            if scenario == 'shallow divergence':
                (project / '.git/shallow').write_text(original_base + '\n')

            plugin = temporary / 'plugin'
            (plugin / 'scripts').mkdir(parents=True)
            helper = plugin / 'scripts/safe-gh-comment.sh'
            helper.write_text('''#!/usr/bin/env bash
printf 'pr-write\n' >> "$PUBLICATION_LOG"
if [[ "$PUBLICATION_SCENARIO" == 'different default' ]]; then
  if [[ "${7:-}" == --base ]]; then
    printf 'base:%s\n' "${8:-}" >> "$PUBLICATION_LOG"
  fi
fi
[[ "$PUBLICATION_SCENARIO" != 'PR write failed' ]] || exit 19
printf 'https://github.com/fixture/repository/pull/1\n'
''')
            helper.chmod(0o755)
            binary = temporary / 'bin'
            binary.mkdir()
            gh = binary / 'gh'
            gh.write_text('''#!/usr/bin/env bash
if [[ "$1 $2" == 'repo view' ]]; then
  [[ "$PUBLICATION_SCENARIO" != 'repository lookup failed' ]] || exit 17
  [[ "$PUBLICATION_SCENARIO" == 'empty repository' ]] || printf 'fixture/repository\n'
elif [[ "$1 $2" == 'api graphql' ]]; then
  [[ " $* " == *' ref=refs/heads/trunk '* ]] || exit 18
  printf '%s\n' "$GITHUB_BASE_TIP"
elif [[ "$1 $2" == 'pr view' || "$1 $2 $3" == 'api --method GET' ]]; then
  if [[ "$1 $2" == 'pr view' && "$PUBLICATION_SCENARIO" == 'gh 2.0 fields' && " $* " == *RefOid* ]]; then
    printf '%s\n' 'Unknown JSON field: baseRefOid' >&2
    exit 1
  fi
  if [[ "$1" == api && "$4" != repos/fixture/repository/pulls/1 ]]; then exit 64; fi
  base="$GITHUB_BASE_TIP"
  case "$PUBLICATION_SCENARIO" in
    'rewound during creation') base="$GITHUB_OLD_TIP" ;;
    'shared advance during creation') base="$GITHUB_INTERMEDIATE_TIP" ;;
  esac
  printf 'trunk\t%s\t%s\n' "$base" "$REVIEW_HEAD"
elif [[ "$1 $2" == 'pr list' ]]; then
  printf 'recovery-read\n' >> "$PUBLICATION_LOG"
  printf '[]\n'
else
  exit 64
fi
''')
            gh.chmod(0o755)
            log = temporary / 'publication.log'
            base_tip = {'rewound base': original_base, 'shared advance': intermediate,
                        'unrelated advance': unrelated_advance, 'shallow divergence': unrelated_advance,
                        'shallow boundary appears': unrelated_advance}.get(scenario, reviewed_base)
            environment.update(PATH=str(binary) + os.pathsep + environment['PATH'],
                               CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT='',
                               PUBLICATION_LOG=str(log), PUBLICATION_SCENARIO=scenario,
                               BASE_BRANCH='trunk', REVIEW_BASE=reviewed_base, REVIEW_HEAD=feature,
                               GITHUB_BASE_TIP=base_tip, GITHUB_OLD_TIP=original_base,
                               GITHUB_INTERMEDIATE_TIP=intermediate,
                               PR_TITLE='' if scenario == 'empty title' else 'Reviewed change',
                               CHANGE_SUMMARY='' if scenario == 'empty summary' else 'Fix bounded behavior',
                               CHANGE_REASON='' if scenario == 'empty reason' else 'Preserve completion evidence')
            prefix = ''
            if scenario == 'branch lookup failed':
                prefix = '''git() {
  if [[ "$1 $2" == 'branch --show-current' ]]; then return 19; fi
  command git "$@"
}
'''
            elif scenario == 'pinned push':
                prefix = '''git() {
  if [[ "$1" == push ]]; then
    local argument
    for argument in "$@"; do
      if [[ "$argument" == "$REVIEW_HEAD:refs/heads/feature" ]]; then
        command git "$@"
        return $?
      fi
    done
    printf '%s\\n' 'Expected the reviewed commit as the push source' >&2
    return 1
  fi
  command git "$@"
}
'''
            elif scenario == 'shallow boundary appears':
                prefix = '''git() {
  if [[ "$1 $2" == 'merge-base --all' ]]; then
    printf '%s\\n' "$GITHUB_INTERMEDIATE_TIP" > .git/shallow || return 1
    local status=0
    command git "$@" || status=$?
    rm -f -- .git/shallow
    return "$status"
  fi
  command git "$@"
}
'''
            # Do not enable errexit: each documented recipe must stop explicitly.
            result = subprocess.run(['bash', '-c', prefix + recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=environment, text=True,
                                    capture_output=True, timeout=15)
            events = log.read_text().splitlines() if log.exists() else []
            published = git('show-ref', '--verify', 'refs/heads/feature', cwd=remote, check=False).returncode == 0
            if scenario in ('success', 'gh 2.0 fields', 'pinned push', 'narrow fetch refspec', 'remapped upstream',
                            'unrelated advance', 'shallow boundary appears'):
                valid = result.returncode == 0 and published and events == ['pr-write'] and 'completed' in result.stdout
            elif scenario == 'different default':
                valid = (result.returncode == 0 and published and events == ['pr-write', 'base:trunk']
                         and 'completed' in result.stdout)
            elif scenario == 'PR write failed':
                valid = result.returncode != 0 and published and events == ['pr-write', 'recovery-read'] and 'completed' not in result.stdout
            elif scenario in ('rewound during creation', 'shared advance during creation'):
                valid = (result.returncode != 0 and published and events == ['pr-write']
                         and 'completed' not in result.stdout and 'PR was opened' in result.stderr)
            else:
                valid = result.returncode != 0 and not published and not events and 'completed' not in result.stdout
            if result.returncode == 0:
                valid = valid and git('rev-parse', 'refs/heads/feature', cwd=remote).stdout.strip() == feature
                valid = valid and git('config', '--get', 'branch.feature.remote').stdout.strip() == 'origin'
                valid = valid and git('config', '--get', 'branch.feature.merge').stdout.strip() == 'refs/heads/feature'
                if scenario == 'narrow fetch refspec':
                    valid = valid and git('show-ref', '--verify', 'refs/remotes/origin/feature',
                                          check=False).returncode != 0
                    valid = valid and git('config', '--get', 'branch.feature.rebase').stdout.strip() == 'true'
                else:
                    tracking_ref = ('refs/remotes/origin/published-feature' if scenario == 'remapped upstream'
                                    else 'refs/remotes/origin/feature')
                    valid = valid and git('rev-parse', '--symbolic-full-name', '@{upstream}').stdout.strip() == tracking_ref
            valid = valid and git('rev-parse', 'HEAD').stdout.strip() == feature
            valid = valid and git('show-ref', '--verify', 'refs/heads/feature', check=False).returncode == 0
            controls += 1
            label = f'{tree}: {scenario}'
            print(('PASS' if valid else 'FAIL') + '\t' + label)
            if not valid:
                failures.append(f'{label}: rc={result.returncode}, published={published}, events={events}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print(f'PASS\t{controls} production publication controls')
PY
then
    while IFS=$'\t' read -r status label; do
        test_case "$label"
        if [[ "$status" == PASS ]]; then
            test_pass
        else
            test_fail "publication contract violated"
        fi
    done < "$TEST_TMP_DIR/controls.tsv"
else
    cat "$TEST_TMP_DIR/controls.tsv"
    test_case "production publication controls"
    test_fail "recipe continued after failed admission or publication"
fi

test_case "local merge stops on failure and retains the feature branch"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_MERGE'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {key: value for key, value in os.environ.items()
       if not key.startswith('GIT_') and key not in ('BASE_BRANCH', 'REVIEW_BASE', 'REVIEW_HEAD')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

failures = []
controls = 0
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    local_merge = text.split('#### Option 2: Merge Locally', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', local_merge, re.S)[1]
    for scenario in ('detached', 'already on base', 'checkout failed', 'fetch failed', 'offline default',
                     'stale cached default', 'default changed during tests',
                     'merge conflict', 'tests failed', 'success', 'selected base',
                     'missing base', 'missing local base', 'remapped local base', 'missing review',
                     'rewound base', 'different merge base',
                     'local-only destination', 'independent remote advance',
                     'changed before merge', 'changed during fetch', 'destination moved during cleanup',
                     'changed during tests', 'changed during cleanup', 'other worktree',
                     'tracking branch', 'rebasing worktree', 'bisecting worktree',
                     'unrelated detached worktree'):
        controls += 1
        with tempfile.TemporaryDirectory(prefix='branch-merge-', dir=sys.argv[2]) as tmp:
            temporary = Path(tmp)
            project = temporary / 'project'
            project.mkdir()
            remote = temporary / 'remote.git'
            base_branch = 'develop' if scenario in ('selected base', 'stale cached default') else 'main'
            feature_branch = 'main' if scenario == 'stale cached default' else 'feature'
            origin_default = 'main' if scenario == 'stale cached default' else base_branch
            recipe_env = dict(env, CLAUDE_PLUGIN_ROOT=str(root))
            if scenario != 'missing base':
                recipe_env['BASE_BRANCH'] = base_branch

            def git(*args, check=True):
                return subprocess.run(['git', *args], cwd=project, env=env, check=check,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '--bare', '-b', origin_default, str(remote))
            git('init', '-q', '-b', base_branch)
            git('config', 'core.hooksPath', os.devnull)
            source = project / 'source.txt'
            source.write_text('base\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD').stdout.strip()
            git('remote', 'add', 'origin', str(remote))
            git('push', '-qu', 'origin', base_branch)
            git('checkout', '-qb', feature_branch)
            reviewed_base = base
            if scenario == 'rewound base':
                git('commit', '-qm', 'comparison point no longer on the base', '--allow-empty')
                reviewed_base = git('rev-parse', 'HEAD').stdout.strip()
            if scenario == 'different merge base':
                git('commit', '-qm', 'shared feature commit', '--allow-empty')
                git('push', '-q', 'origin', 'HEAD:refs/heads/main')
            if scenario == 'bisecting worktree':
                git('commit', '-qm', 'bisect midpoint', '--allow-empty')
            source.write_text('feature\n')
            git('commit', '-qam', 'feature')
            feature = git('rev-parse', 'HEAD').stdout.strip()
            if scenario == 'stale cached default':
                git('push', '-qu', 'origin', feature_branch)
                git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/develop')
            recipe_env = dict(recipe_env, REVIEW_BASE=reviewed_base)
            if scenario != 'missing review':
                recipe_env = dict(recipe_env, REVIEW_HEAD=feature)
            changed = scenario.startswith('changed ')
            if changed:
                source.write_text('unreviewed feature change\n')
                git('commit', '-qam', 'unreviewed feature change')
                newer = git('rev-parse', 'HEAD').stdout.strip()
                if scenario != 'changed before merge':
                    git('reset', '--hard', feature)
            if scenario in ('tracking branch', 'changed during cleanup'):
                git('update-ref', 'refs/remotes/origin/feature', feature)
                git('config', 'branch.feature.remote', 'origin')
                git('config', 'branch.feature.merge', 'refs/heads/feature')
                git('config', 'branch.feature.child.remote', 'origin')
            if scenario == 'detached':
                git('checkout', '-q', '--detach')
            elif scenario == 'already on base':
                git('checkout', '-q', 'main')
            elif scenario == 'checkout failed':
                source.write_text('unsaved feature edit\n')
            elif scenario == 'offline default':
                git('remote', 'set-url', 'origin', str(temporary / 'missing.git'))
            elif scenario in ('missing local base', 'remapped local base'):
                git('branch', '-d', base_branch)
                if scenario == 'remapped local base':
                    git('config', 'remote.origin.fetch', '+refs/heads/main:refs/remotes/origin/review-base')
                    git('config', 'branch.autoSetupRebase', 'remote')
                    git('fetch', '-q', 'origin')
            elif scenario in ('merge conflict', 'local-only destination', 'independent remote advance'):
                git('checkout', '-q', 'main')
                if scenario == 'merge conflict':
                    source.write_text('other change\n')
                    git('commit', '-qam', 'diverging base')
                else:
                    git('commit', '-qm', 'independent destination change', '--allow-empty')
                base = git('rev-parse', 'HEAD').stdout.strip()
                if scenario != 'local-only destination':
                    git('push', '-q', 'origin', 'main')
                git('checkout', '-q', 'feature')
                if scenario == 'independent remote advance':
                    git('branch', '-f', 'main', reviewed_base)
            elif scenario == 'rebasing worktree':
                git('checkout', '-qb', 'rebase-target', base)
                source.write_text('conflicting rebase target\n')
                git('commit', '-qam', 'rebase target')
                git('checkout', '-q', 'feature')

            # An earlier, independent fetch keeps its own record when Finish
            # Branch obtains the latest default-branch tip.
            git('fetch', '--no-tags', '.', f'refs/heads/{feature_branch}')
            fetch_head = project / '.git/FETCH_HEAD'
            fetch_head_before = fetch_head.read_bytes()
            before = git('rev-parse', 'HEAD').stdout.strip()
            base_before = git('rev-parse', '--verify', f'refs/heads/{base_branch}', check=False).stdout.strip()
            test_status = 17 if scenario == 'tests failed' else 0
            during_tests = f'git update-ref refs/heads/feature {newer} || return 1; ' if scenario == 'changed during tests' else ''
            if scenario == 'other worktree':
                during_tests = 'git worktree add --quiet ../other feature || return 1; '
            elif scenario == 'rebasing worktree':
                during_tests = ('git worktree add --quiet "../other worktree" feature || return 1; '
                                'if git -C "../other worktree" rebase --merge rebase-target; then return 1; fi; '
                                'test "$(git -C "../other worktree" ls-files -u | wc -l)" -gt 0 || return 1; '
                                'printf "detached-operation-started\\n"; ')
            elif scenario == 'bisecting worktree':
                during_tests = ('git worktree add --quiet ../other feature || return 1; '
                                f'git -C ../other bisect start feature {base} || return 1; '
                                'test -z "$(git -C ../other branch --show-current)" || return 1; '
                                'printf "detached-operation-started\\n"; ')
            elif scenario == 'unrelated detached worktree':
                during_tests = f'git worktree add --quiet --detach ../other {base} || return 1; '
            elif scenario == 'default changed during tests':
                during_tests = ('git push --quiet origin feature && '
                                'git --git-dir=../remote.git symbolic-ref HEAD refs/heads/feature || return 1; ')
            stub = f'npm() {{ printf "ran-tests\\n"; {during_tests}return {test_status}; }}'
            if scenario == 'fetch failed':
                stub += '\ngit() { if [[ $1 == fetch ]]; then return 19; fi; command git "$@"; }'
            if scenario == 'changed during fetch':
                stub += ('\ngit() { command git "$@" || return $?; '
                         f'if [[ $1 == fetch ]]; then command git update-ref refs/heads/feature {newer}; fi; }}')
            if scenario == 'destination moved during cleanup':
                stub += ('\ngit() { if [[ "$1 ${2:-}" == "update-ref --stdin" ]]; then '
                         f'command git update-ref refs/heads/main {base} || return 1; '
                         'fi; command git "$@"; }')
            if scenario == 'changed during cleanup':
                stub += ('\ngit() { if [[ "$1 ${2:-}" == "update-ref --stdin" ]]; then '
                         f'command git update-ref refs/heads/feature {newer} && '
                         f'command git update-ref refs/remotes/origin/feature {newer} || return 1; '
                         'fi; command git "$@"; }')
            result = subprocess.run(['bash', '-c', stub + '\n' + recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=recipe_env, text=True, capture_output=True, timeout=15)
            current = git('rev-parse', 'HEAD').stdout.strip()
            current_branch = git('branch', '--show-current').stdout.strip()
            saved_feature = git('rev-parse', '--verify', f'refs/heads/{feature_branch}', check=False).stdout.strip()
            ran_tests = 'ran-tests' in result.stdout
            completed = 'completed' in result.stdout

            detached_operation = scenario in ('rebasing worktree', 'bisecting worktree')
            worktree_holds_feature = detached_operation or scenario == 'other worktree'
            if scenario == 'independent remote advance':
                valid = (result.returncode == 0 and ran_tests and completed and not saved_feature
                         and current_branch == base_branch
                         and git('rev-parse', 'HEAD^1').stdout.strip() == base
                         and git('rev-parse', 'HEAD^2').stdout.strip() == feature)
            elif scenario in ('different merge base', 'local-only destination'):
                expected = ('outside the reviewed range' if scenario == 'different merge base'
                            else 'local-only commits')
                valid = (result.returncode != 0 and not ran_tests and not completed
                         and saved_feature == feature and expected in result.stderr
                         and current_branch == feature_branch
                         and git('rev-parse', f'refs/heads/{base_branch}').stdout.strip() == base_before)
            elif scenario == 'destination moved during cleanup':
                valid = (result.returncode != 0 and ran_tests and not completed
                         and current == base and saved_feature == feature)
            elif scenario in ('success', 'selected base', 'tracking branch', 'unrelated detached worktree',
                              'missing local base', 'remapped local base'):
                valid = result.returncode == 0 and ran_tests and completed and not saved_feature
                valid = valid and current_branch == base_branch and current == feature
                if scenario in ('missing local base', 'remapped local base'):
                    upstream = git('rev-parse', '--symbolic-full-name', '@{upstream}', check=False)
                    expected_upstream = 'review-base' if scenario == 'remapped local base' else base_branch
                    valid = valid and upstream.stdout.strip() == f'refs/remotes/origin/{expected_upstream}'
                    if scenario == 'remapped local base':
                        valid = valid and git('config', '--get', f'branch.{base_branch}.rebase').stdout.strip() == 'true'
                if scenario == 'tracking branch':
                    valid = valid and git('config', '--get', 'branch.feature.remote', check=False).returncode == 1
                    valid = valid and git('config', '--get', 'branch.feature.merge', check=False).returncode == 1
                    valid = valid and git('config', '--get', 'branch.feature.child.remote').stdout.strip() == 'origin'
            elif scenario in ('offline default', 'stale cached default', 'default changed during tests'):
                merged = scenario == 'default changed during tests'
                valid = (result.returncode != 0 and not completed and ran_tests == merged
                         and current_branch == (base_branch if merged else feature_branch)
                         and current == feature and saved_feature == feature
                         and ('could not be verified' if merged else 'could not verify') in result.stderr)
                if scenario == 'stale cached default':
                    valid = valid and git('rev-parse', 'develop').stdout.strip() == base
            elif changed or worktree_holds_feature or scenario in ('missing base', 'missing review'):
                expected_branch = 'feature' if scenario in ('missing base', 'missing review', 'changed before merge',
                                                        'changed during fetch') else 'main'
                cleanup = worktree_holds_feature or scenario in ('changed during tests', 'changed during cleanup')
                expected_head = (before if expected_branch == 'feature'
                                 else feature if cleanup else base)
                if scenario == 'changed during fetch':
                    # The fixture moves the ref while it is still checked out.
                    expected_head = newer
                valid = (result.returncode != 0 and not completed and current_branch == expected_branch
                         and current == expected_head and saved_feature == (newer if changed else feature)
                         and ran_tests == cleanup)
                if scenario == 'changed during fetch':
                    valid = valid and git('rev-parse', f'refs/heads/{base_branch}').stdout.strip() == base_before
                if scenario == 'changed during cleanup':
                    valid = valid and git('config', '--get', 'branch.feature.remote').stdout.strip() == 'origin'
                if scenario == 'other worktree':
                    checked_out = git('-C', '../other', 'symbolic-ref', 'HEAD', check=False)
                    valid = (valid and checked_out.returncode == 0
                             and checked_out.stdout.strip() == 'refs/heads/feature'
                             and 'because it is checked out in a worktree' in result.stderr)
                if detached_operation:
                    valid = valid and 'detached-operation-started' in result.stdout
            else:
                valid = result.returncode != 0 and not completed and saved_feature == feature
                if scenario == 'rewound base':
                    valid = valid and 'outside the reviewed range' in result.stderr
                valid = valid and ran_tests == (scenario == 'tests failed')
                if scenario in ('detached', 'already on base', 'checkout failed', 'fetch failed', 'rewound base'):
                    expected = {'detached': '', 'already on base': 'main', 'checkout failed': 'feature',
                                'fetch failed': 'feature', 'rewound base': 'feature'}
                    valid = valid and current == before and current_branch == expected[scenario]
                    if scenario == 'checkout failed':
                        valid = valid and source.read_text() == 'unsaved feature edit\n'
                else:
                    valid = valid and current_branch == 'main'
                    valid = valid and current == (feature if scenario == 'tests failed' else base)
                    if scenario == 'merge conflict':
                        valid = valid and git('rev-parse', '--verify', 'MERGE_HEAD').stdout.strip() == feature
            if fetch_head.read_bytes() != fetch_head_before:
                failures.append(f'{tree}: {scenario}: Finish Branch rewrote FETCH_HEAD')
            if git('for-each-ref', '--format=%(refname)', 'refs/octopus/finish-branch').stdout:
                failures.append(f'{tree}: {scenario}: Finish Branch left a temporary ref')
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, '
                                f'branch={current_branch!r}, tested={ran_tests}, continued={completed}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print(f'{controls} production local merge controls passed')
PY_MERGE
then
    test_pass
else
    test_fail "local merge continued after a failed step"
fi

test_case "discard preserves the remote branch when local checkout fails or remote deletion is unconfirmed"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCARD'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    section = text.split('#### Option 4: Discard', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('checkout blocked', 'branch changed', 'local only', 'remote confirmed',
                     'remote failed', 'offline default'):
        with tempfile.TemporaryDirectory(prefix='branch-discard-', dir=sys.argv[2]) as tmp:
            directory = Path(tmp)
            project = directory / 'project'
            remote = directory / 'remote.git'
            project.mkdir()

            def git(*args, cwd=project, check=True):
                return subprocess.run(['git', *args], cwd=cwd, env=env, check=check,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '--bare', '-b', 'main', str(remote))
            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            source = project / 'source.txt'
            source.write_text('base\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'base')
            git('switch', '-qc', 'feature')
            source.write_text('feature\n')
            git('commit', '-qam', 'reviewed feature')
            feature = git('rev-parse', 'HEAD').stdout.strip()
            git('remote', 'add', 'origin', str(remote))
            git('push', '-q', 'origin', 'main', 'feature')
            if scenario == 'checkout blocked':
                source.write_text('keep this uncommitted edit\n')
            if scenario == 'branch changed':
                git('switch', '-qc', 'other')
            if scenario == 'remote failed':
                git('config', 'receive.denyDeletes', 'true', cwd=remote)
            if scenario == 'offline default':
                git('branch', 'trunk', 'main')
                git('switch', 'main')
                git('remote', 'set-url', 'origin', str(directory / 'missing.git'))

            recipe_env = dict(env, BASE_BRANCH='main', FEATURE_BRANCH='feature',
                              CLAUDE_PLUGIN_ROOT=str(root),
                              DISCARD_REMOTE='false' if scenario == 'local only' else 'true')
            if scenario == 'offline default':
                recipe_env.update(BASE_BRANCH='trunk', FEATURE_BRANCH='main', DISCARD_REMOTE='false')
            result = subprocess.run(['bash', '-c', recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=recipe_env, text=True, capture_output=True, timeout=15)
            local = git('rev-parse', '--verify', 'refs/heads/feature', check=False).stdout.strip()
            remote_head = git('rev-parse', '--verify', 'refs/heads/feature',
                              cwd=remote, check=False).stdout.strip()
            if scenario == 'offline default':
                assert git('branch', '--show-current').stdout.strip() == 'main', result.stderr
                assert result.returncode and 'could not verify' in result.stderr, result
            elif scenario in ('checkout blocked', 'branch changed'):
                assert local == feature and remote_head == feature, (
                    tree, scenario, local, remote_head, result.stderr)
                assert result.returncode and 'completed' not in result.stdout, (tree, scenario, result)
                if scenario == 'checkout blocked':
                    assert source.read_text() == 'keep this uncommitted edit\n'
            else:
                assert not local and git('branch', '--show-current').stdout.strip() == 'main'
                assert remote_head == ('' if scenario == 'remote confirmed' else feature)
                assert (result.returncode == 0) == (scenario != 'remote failed'), (tree, scenario, result)
                if scenario == 'remote failed':
                    assert 'deleted locally' in result.stderr and 'remote deletion failed' in result.stderr
print('18 production discard controls passed')
PY_DISCARD
then
    test_pass
else
    test_fail "discard changed a branch beyond the confirmed successful operations"
fi

test_case "cleanup removes only the current clean linked worktree and reports Git failures"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CLEANUP'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    cleanup = text.split('### Step 7: Cleanup', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', cleanup, re.S)[1]
    for scenario in ('primary', 'clean linked', 'nested linked', 'dirty linked', 'locked linked',
                     'ignored files', 'assume unchanged', 'skip worktree'):
        with tempfile.TemporaryDirectory(prefix='branch-cleanup-', dir=sys.argv[2]) as tmp:
            directory = Path(tmp)
            primary = directory / 'primary checkout'
            linked = directory / 'linked checkout'
            sibling = directory / 'sibling checkout'
            primary.mkdir()

            def git(*args):
                return subprocess.run(['git', '-C', str(primary), *args], env=env, check=True,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            (primary / 'src').mkdir()
            (primary / 'src/source.txt').write_text('base\n')
            (primary / '.gitignore').write_text('*.local\n')
            git('add', '.gitignore', 'src/source.txt')
            git('commit', '-qm', 'base')
            git('worktree', 'add', '-qb', 'feature', str(linked))
            git('worktree', 'add', '-qb', 'sibling', str(sibling))
            if scenario == 'dirty linked':
                (linked / 'src/source.txt').write_text('keep this edit\n')
            if scenario == 'locked linked':
                git('worktree', 'lock', str(linked))
            local_file = linked / 'src/source.txt'
            if scenario == 'ignored files':
                local_file = linked / 'src/settings.local'
            if scenario in ('assume unchanged', 'skip worktree'):
                flag = '--assume-unchanged' if scenario == 'assume unchanged' else '--skip-worktree'
                git('-C', str(linked), 'update-index', flag, 'src/source.txt')
            protected = scenario in ('ignored files', 'assume unchanged', 'skip worktree')
            if protected:
                local_file.write_text('preserve this unsaved work\n')

            cwd = primary if scenario == 'primary' else linked
            if scenario == 'nested linked' or protected:
                cwd = linked / 'src'
            followup = '\ngit status --short || exit 23\npwd -P || exit 24\nprintf "completed\\n"'
            result = subprocess.run(['bash', '-c', recipe + followup],
                                    cwd=cwd, env=env, text=True, capture_output=True, timeout=15)
            removed = scenario in ('clean linked', 'nested linked')
            refused = scenario in ('dirty linked', 'locked linked') or protected
            registered = str(linked.resolve()) in git('worktree', 'list', '--porcelain').stdout
            valid = (primary.exists() and sibling.exists() and linked.exists() != removed
                     and registered != removed and ('Worktree cleaned up' in result.stdout) == removed
                     and (result.returncode != 0) == refused and ('completed' not in result.stdout) == refused)
            if removed:
                valid = valid and str(primary.resolve()) in result.stdout.splitlines()
            if scenario == 'dirty linked':
                valid = valid and (linked / 'src/source.txt').read_text() == 'keep this edit\n'
            if protected:
                valid = valid and local_file.read_text() == 'preserve this unsaved work\n'
                diagnostic = 'ignored files' if scenario == 'ignored files' else 'index flags'
                valid = valid and diagnostic in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, registered={registered}, '
                                f'stdout={result.stdout!r}, stderr={result.stderr!r}')
if failures:
    raise SystemExit('\n'.join(failures))
print('24 production worktree cleanup controls passed')
PY_CLEANUP
then
    test_pass
else
    test_fail "cleanup targeted the wrong checkout or continued after Git refused removal"
fi

test_summary
)
group_status=$?
set -e
record_group finish-branch-pr-publication "$group_status"

(( group_failures == 0 ))
