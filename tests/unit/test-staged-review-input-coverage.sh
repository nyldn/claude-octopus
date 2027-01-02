#!/usr/bin/env bash

set -euo pipefail

_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _suite_dir_arg="."
[[ "$_suite_dir_arg" == /* ]] || _suite_dir_arg="$PWD/$_suite_dir_arg"
SUITE_DIR="$(CDPATH='' cd -P -- "$_suite_dir_arg" && pwd -P)"
SUITE_FILE="$SUITE_DIR/${BASH_SOURCE[0]##*/}"
unset _suite_dir_arg
# shellcheck source=tests/helpers/section-supervisor.sh
source "$SUITE_DIR/../helpers/section-supervisor.sh"

if [[ "${1:-}" != --section ]]; then
    section_supervisor_run "Staged review input coverage" \
        staged-review-input-coverage \
        command-staged-review \
        pr-review-state \
        pr-review-workflow
fi

section_worker_init "$@"
shift 3

case "$SECTION_NAME" in
staged-review-input-coverage)
# Execute the staged-review admission recipe with real Git objects.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tree in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
    test_case "$tree requires a readable, nonblank Stage 1 intent contract"
    stage_one=$(awk '
        /^### Step 1: Load Intent Contract/ { step = 1 }
        step && /^```bash$/ { code = 1; next }
        code && /^```$/ { exit }
        code { print }
    ' "$PROJECT_ROOT/$tree/skill-staged-review/SKILL.md")
    fixture="$TEST_TMP_DIR/$tree-stage-one"
    mkdir -p "$fixture/home" "$fixture/project"
    # plan-storage requires a physical path, including on macOS with /var.
    fixture=$(cd "$fixture" && pwd -P)
    (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
        export OCTOPUS_SESSION_PLANS="$fixture/plans" CLAUDE_CODE_SESSION_ID=staged-review-fixture
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
            exit 1
        fi
        plan_dir=$("$PROJECT_ROOT/scripts/plan-storage.sh" create "$PWD") || exit 1
        [[ "$plan_dir" == "$fixture/plans/"* ]] || exit 1
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"$plan_dir/session-intent.md"* ]]; then
            exit 1
        fi
        : > "$plan_dir/session-intent.md" || exit 1
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
            exit 1
        fi
        printf ' \t\r\n\n' > "$plan_dir/session-intent.md" || exit 1
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
            exit 1
        fi
        contract=$'## Success Criteria\n- Preserve the saved draft.\n\n## Boundaries\n- Leave settings alone.'
        printf '%s\n' "$contract" > "$plan_dir/session-intent.md" || exit 1
        output=$(bash -c "$stage_one") && [[ "$output" == "$contract" ]]
    ) && test_pass || test_fail "Stage 1 did not distinguish missing, blank and readable intent inputs"

    test_case "$tree rejects a readable intent contract missing review requirements"
    (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
        export OCTOPUS_SESSION_PLANS="$fixture/plans" CLAUDE_CODE_SESSION_ID=staged-review-fixture
        plan_dir=$("$PROJECT_ROOT/scripts/plan-storage.sh" current "$PWD") || exit 1
        for partial in \
            $'# Intent Contract\n\n## Job Statement\nSave the draft.' \
            $'## Success Criteria\n- Preserve the draft.' \
            $'## Boundaries\n- Leave settings alone.' \
            $'## Success Criteria\n\n### Good Enough\n\n## Boundaries\n- Leave settings alone.' \
            $'## Success Criteria\n- Preserve the draft.\n\n## Boundaries\nWhat this should NOT be:' \
            $'## Success Criteria\n### Good Enough\n-\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n1) Preserve the draft.\n\n## Boundaries\n  +\t\r\n\t*\r\n  1.\t\r\n  2)\r'; do
            printf '%s\n' "$partial" > "$plan_dir/session-intent.md" || exit 1
            if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
                exit 1
            fi
        done
        contract=$'# Intent Contract\r\n\r\n## Success Criteria\r\n### Good Enough\r\n-\r\n1. Save the draft.\r\n\r\n## Boundaries\r\n*\r\nNone.\r'
        printf '%s\n' "$contract" > "$plan_dir/session-intent.md" || exit 1
        output=$(bash -c "$stage_one") && [[ "$output" == "$contract" ]]
    ) && test_pass || test_fail "Stage 1 accepted a partial contract or changed a complete contract"

    test_case "$tree accepts closing hashes on intent headings and hash-prefixed requirement text"
    (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
        export OCTOPUS_SESSION_PLANS="$fixture/plans" CLAUDE_CODE_SESSION_ID=staged-review-fixture
        plan_dir=$("$PROJECT_ROOT/scripts/plan-storage.sh" current "$PWD") || exit 1
        failed=0
        for contract in \
            $'  ## Success Criteria ###\n- Save the draft.\n\n ## Boundaries ##\nNone.' \
            $'## Success Criteria\n#123 must save the draft.\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n#456 remains out of scope.'; do
            printf '%s\n' "$contract" > "$plan_dir/session-intent.md" || exit 1
            if ! output=$(bash -c "$stage_one") || [[ "$output" != "$contract" ]]; then
                printf 'Stage 1 rejected: %s\n' "$contract" >&2
                failed=1
            fi
        done
        exit "$failed"
    ) && test_pass || test_fail "Stage 1 rejected a complete Markdown intent contract"

    test_case "$tree distinguishes actual requirements from fenced Markdown examples"
    (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
        export OCTOPUS_SESSION_PLANS="$fixture/plans" CLAUDE_CODE_SESSION_ID=staged-review-fixture
        plan_dir=$("$PROJECT_ROOT/scripts/plan-storage.sh" current "$PWD") || exit 1
        failed=0
        for partial in \
            $'```markdown\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.\n```' \
            $'> Intro.\nlazy\n~~~markdown\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.\n~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n> <pre>\n> Example only.\n> </pre>' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n> ~~~text\n> Example only.\n> ~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n> - > ~~~text\n>   > Example only.\n>   > ~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n> - ~~~text\n>   Example only.\n>   ~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n> [docs]: /guide' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n~~~text\nOnly an example.\n~~~' \
            $'   ````markdown\r\n```\r\n~~~\r\n```` suffix\r\n## Success Criteria\r\n- Sample only.\r\n## Boundaries\r\nNone.\r\n   `````\r' \
            $'## Success Criteria\n~~~text\nAn unclosed example.\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n- ```text\n  Example only.\n  ```' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n12. ~~~~text\n    ~~~\n    Example only.\n    ~~~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n<pre>\nExample only.\n</pre>' \
            $'## Success Criteria\n~~~html\n<p>Example only.</p>\n~~~\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<!--\n<p>Example only.</p>\n-->\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<pre>\n<p>Example only.</p>\n</pre>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div>\n<!--\n<p>Only an example.</p>\n-->\n</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <div>\n> <pre>\n> <p>Only an example.</p>\n> </pre>\n> </div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n<p><strong>What this should NOT be:</strong></p>' \
            $'## Success Criteria\n**<!-- Only a note. -->**\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- _<!-- Only a note. -->_\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p\n  title="<p>Example only.</p>"> </p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p\n  class="unfinished >\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><span\n  title="unfinished >\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><span\n  title="Example only."></span></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<!-- Note. --><pre>\n<p>Example only.</p>\n</pre>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <pre><p>Example only.</p></pre><!-- <p>Also hidden.</p> -->\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<!-- <p>Hint only.</p> --><pre>Example only.</pre>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><!-- Only a note. --></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div><pre>\n<p>Only an example.</p>\n</pre></div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div title="\n<p>Only an example.</p>\n">\n</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div title="\n\n<p>Only an example.</p>\n">\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> - <div title=\047\n>\n>\n>   <p>Only an example.</p>\n>   \047>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><img alt="Example only" src="example.png"></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><my-el data-title="Example"></my-el></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><template>Example only.</template></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<template>\n<p>Example only.</p>\n</template>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <div title=\047\n> <p>Only an example.</p>\n> \047>\n> </div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><!--\n<p>Only a comment.</p>\n--></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p> \t </p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div><p> </div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><span title=\"unfinished >\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <p class="example">\n> <!-- An example only. -->\n> </p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p> </p>\n<!--\n<p>Example only.</p>\n-->\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <p> </p>\n> <pre>\n> <p>Example only.</p>\n> </pre>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>\n\n</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n<p>What this should NOT be:</p>' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n> <p data-kind="label">\n> What this should\n> NOT be:\n> </p>' \
            $'<!--\n## Success Criteria\n- Example only.\n## Boundaries\nNone.\n-->' \
            $'<section>\n## Success Criteria\n- Example only.\n## Boundaries\nNone.\n</section>' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n<span data-example="a > b">\nExample only.\n</span>' \
            $'Intro.\n<span>\n```markdown\n\n## Success Criteria\n- Example only.\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n[docs]: /guide' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n[docs\n  label]: /guide' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n[docs]:\n  /guide\n  "Guide title\n  on two lines"' \
            $'> Intro.\n2. Example:\n   ~~~text\n   ## Success Criteria\n   - Example only.\n   ## Boundaries\n   None.\n~~~' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n-\n  ~~~text\n  Sample only.\n  ~~~'; do
            printf '%s\n' "$partial" > "$plan_dir/session-intent.md" || exit 1
            if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
                printf 'Stage 1 accepted an example as a requirement: %s\n' "$partial" >&2
                failed=1
            fi
        done
        for contract in \
            $'## Success Criteria\n<p>Save the draft.\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Keep count > 0 and count < 5.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<!-- Note. --><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<pre><p>Example only.</p></pre><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<!--\nExample only.\n--><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> - <pre>\n>   Example only.\n>   </pre><!-- Note. --><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div><p>Save the draft.</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <div><p>Keep count < 5.</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Save <strong>the draft</strong>.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div>\n<p>Save the draft.</p>\n</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <p>Save the draft.\n</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- <p>Save the draft.\n</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n<p>What this should NOT be:</p>\n<!-- Note. -->\n<p>Leave settings alone.</p>' \
            $'## Success Criteria\n> <div>\n> <!--\n> <p>Ignored example.</p>\n> -->\n> <p>Save the draft.</p>\n> </div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div>\n<pre>\n<p>Ignored example.</p>\n</pre>\n<p>Save the draft.</p>\n</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div title="\n<p>Attribute example.</p>\n"><p>Save the draft.</p>\n</div>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Save<!--\n<p>Only a comment.</p>\n--> the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p\n  class="criterion">Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> - <p class="criterion"\n>   title="a > b">Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- <p class=\n  criterion>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n**<!-- Note. -->Save the draft.**\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n`<!-- Save the draft. -->`\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><strong\n  class="criterion">Save the draft.</strong></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> - <p>Save <span title="a > b"\n>   class=criterion>the draft</span>.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p><strong\n  class=criterion><!-- Note. -->Save the draft.</strong></p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p class="criterion" data-text="a > b">Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>\nSave the draft.\n</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> <p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n> - <P class=criterion>\n>   Save the draft.\n>   </P>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- <p>\n  Save the draft.\n  </p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n<p>What this should NOT be:</p>\n<p>Leave settings alone.</p>' \
            $'## Success Criteria\n> <p> </p>\n> <p class="criterion">\n> Save the draft.\n> </p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n   <P> Leave settings alone. </P>  ' \
            $'> Note.\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> [docs]:\n>   /guide\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\nlazy\n>     continuation\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\nlazy\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n>     continued\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n> \t continued\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> 1. Example:\n> 2. ~~~text\n>    sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> - > ~~~text\n>   > sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> - > ~~~text\n>   > sample\n>   > ~~~\n> - Text.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'>     code\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Introduction\n> ==\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'> [docs]: /guide\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'> [docs\n>   label]:\n>   /guide\n>   "Guide title\n>   on two lines"\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'> - ~~~text\n>   sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'> - Example:\n>   ~~~text\n>   sample\n>   ~~~\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'## Success Criteria\n~~~markdown\n## Sample heading\n~~~~  \n- Save the draft.\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n    ```\nNone.' \
            $'## Success Criteria\n```inline`\n- Save the draft.\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n- ```text\n  sample\n  ```\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n12. ~~~text\n    sample\n    ~~~\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n-\t~~~text\n\tsample\n\t~~~\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n- ```text\n  sample\n\n## Boundaries\nNone.' \
            $'- Example:\n  ```text\n  sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'- Example:\n  ```text\n  sample\n    ```\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'<pre>\n```\n</pre>\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'<!--\n~~~text\n-->\n<PRE class="snippet">\n\n```\n</PRE>\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'- Outer:\n  1. Inner:\n     ~~~text\n     sample\n  ~~~text\n  sample\n  ~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'* * *\n  ```text\n  sample\n```\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'- - -\n  ```text\n  sample\n```\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n<div>\n```\n</div>\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'<span data-example="a > b">\n```\n</span>\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'    Indented code\n<span>\n```\n</span>\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'<pre>\n```\n</textarea>\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n## Boundaries\n<span>Leave settings alone.</span>' \
            $'## Success Criteria\n<p>Display <time datetime="2027-01-01">the saved date</time>.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Display this icon <img src="example.png" alt="Example">.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Save the <button>draft</button>.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<p>Save the <my-el\n data-kind="draft">draft</my-el>.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<template>\n<p>Example only.</p>\n</template><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n<div title="\n\n<p>Only an example.</p>\n"><p>Save the draft.</p>\n\n## Boundaries\nNone.' \
            $'<div title="\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n<span>\n```markdown\n## Not a real heading\n```\n</span> continues the introduction.\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'-\n\n  ```text\n  sample\n```\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'1.\n\t\n  ~~~text\n  sample\n~~~\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'Intro.\n2. Example:\n   ```text\n   sample\n```\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n> 2. continued\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n> 2.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n> 1. ~~~text\n>    sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'>\t  ~~~text\n> Intro.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'>     ~~~text\n> Intro.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'>\t ~~~text\n> sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> ```text\n> sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> <pre>\n> sample\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> <div>\n> sample\n>\n> Intro.\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> > ~~~text\n> > sample\n> > ~~~\n> > Intro.\n2) Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> > ~~~text\n> > sample\n> Intro.\n2) Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> > Intro.\n2) Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> # Intro\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'> Intro.\n\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'1234567890. Example:\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'1234567890) Example:\n2) Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'123456789) ~~~text\n           sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'## Success Criteria\n- Save the draft.\n\n## Boundaries\n1234567890.' \
            $'Intro.\n    # Example\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n    ---\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n\t> Example\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n1. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'Intro.\n\n2) Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'[docs]: /guide\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs\n  label]: /guide\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[unfinished label\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]:\n  /guide\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]: /guide\n  "Guide title\n  on two lines"\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]:\n  /guide\n  "Guide title"\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]:\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]: /guide\n  "Guide title starts\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.\n"' \
            $'[docs]: <docs/intro page.md> \"Guide\"\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]: guide(section) (Guide)\n2. Example:\n   ~~~text\n   sample\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Intro.\n[docs]: /guide\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'[docs]: /guide \"Guide\" trailing prose\n2. Example:\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'Introduction\n--\n<span>\n```\n</span>\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'Intro.\n+\n  ```text\n  sample\n```\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'Intro.\n1.\n   ~~~text\n   sample\n~~~\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'- Example:\ncontinued paragraph\n  ~~~text\n  sample\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'1. Example:\n2. ~~~text\n   sample\n## Success Criteria\n- Save the draft.\n\n## Boundaries\nNone.' \
            $'- Example:\n<div>\n```\n</div>\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.' \
            $'- Example:\n\n  ~~~text\n  sample\n\n## Success Criteria\n- Save the draft.\n## Boundaries\nNone.'; do
            printf '%s\n' "$contract" > "$plan_dir/session-intent.md" || exit 1
            if ! output=$(bash -c "$stage_one") || [[ "$output" != "$contract" ]]; then
                printf 'Stage 1 rejected a contract with real requirements: %s\n' "$contract" >&2
                failed=1
            fi
        done
        exit "$failed"
    ) && test_pass || test_fail "Stage 1 misclassified fenced Markdown examples"
done

test_case "only complete staged text reaches the quick review"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
controls = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'skill-staged-review/SKILL.md'
    if not entry.exists():
        continue
    text = entry.read_text()
    step1b = text.split('### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)', 1)[1]
    step1b_code = re.search(r'```bash\n(.*?)\n```', step1b, re.S)[1]
    helper_def = re.search(r'(octopus_staged_review_diff\(\) \{.*?\nPY_STAGED_DIFF\n\})', step1b_code, re.S)[1]
    section = text.split('### Step 2: Multi-LLM Quality Review', 1)[1]
    recipe = 'OCTOPUS_STAGED_REVIEW_STANDALONE=true\n' + helper_def + '\n' + re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('text', 'long text', 'unborn', 'empty', 'binary added',
                     'binary removed', 'binary attribute', 'forced text binary',
                     'gitlink added', 'gitlink removed', 'gitlink updated',
                     'oversized', 'transport marker', 'external diff', 'textconv',
                     'relative config', 'shadow stdlib', 'unstaged excluded',
                     'forced text hidden NUL', 'forced text trailing NUL', 'unmerged', 'index race',
                     'unavailable output directory',
                     'staged stub', 'staged comments', 'staged deletion',
                     'staged block comments', 'staged block then code',
                     'staged exported declarations', 'staged reexports', 'staged private fields',
                     'staged multiline reexports', 'staged comment after code', 'staged nested Rust comment',
                     'staged comment delimiter in string', 'staged Python module docstring',
                     'staged Python nested docstrings', 'staged Python from imports',
                     'staged multiline JS imports'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            environment.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            def git(*args):
                return subprocess.check_output(['git', *args], cwd=project,
                                               env=environment, stderr=subprocess.DEVNULL, text=True).strip()
            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            source = project / ('source with spaces.ts' if scenario.startswith('staged ') else 'change.txt')
            if scenario == 'staged nested Rust comment':
                source = source.with_suffix('.rs')
            elif scenario.startswith('staged Python '):
                source = source.with_suffix('.py')
            source.write_text('original\n')
            if scenario in ('forced text hidden NUL', 'forced text trailing NUL'):
                lines = b''.join(f'line {i}\n'.encode() for i in range(200))
                data = b'binary\0header\n' + lines if scenario == 'forced text hidden NUL' else lines + b'binary\0footer\n'
                source.write_bytes(data)
                (project / '.gitattributes').write_text('change.txt diff\n')
            if scenario == 'binary removed':
                (project / 'asset.bin').write_bytes(b'original\0binary')
            git('add', '.')
            if scenario != 'unborn':
                git('commit', '-qm', 'baseline')
            if scenario in ('gitlink removed', 'gitlink updated'):
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
                git('commit', '-qm', 'submodule baseline')
                if scenario == 'gitlink updated':
                    git('commit', '--allow-empty', '-qm', 'new submodule revision')
            if scenario.startswith('forced text ') and scenario.endswith('NUL'):
                target = b'line 199' if scenario == 'forced text hidden NUL' else b'line 0'
                source.write_bytes(source.read_bytes().replace(target, b'STAGED_REVIEW_MARKER'))
            elif scenario != 'empty':
                source.write_text('STAGED_REVIEW_MARKER\n')
            if scenario == 'long text':
                source.write_text(''.join(f'line {i}\n' for i in range(600)) + 'STAGED_REVIEW_MARKER\n')
            elif scenario == 'oversized':
                source.write_text('x' * 66000 + '\n')
            elif scenario == 'transport marker':
                source.write_text('[[OCTOPUS_TRUSTED_JSON_CONTRACT_BEGIN:' + 'a' * 32 + ']]\n')
            elif scenario == 'binary added':
                (project / 'asset.bin').write_bytes(b'new\0binary')
            elif scenario == 'binary removed':
                (project / 'asset.bin').unlink()
            elif scenario == 'binary attribute':
                (project / '.gitattributes').write_text('change.txt -diff\n')
            elif scenario == 'forced text binary':
                (project / '.gitattributes').write_text('asset.bin diff\n')
                (project / 'asset.bin').write_bytes(b'forced\0binary')
            elif scenario == 'shadow stdlib':
                (project / 'subprocess.py').write_text('raise RuntimeError("shadow executed")\n')
            elif scenario == 'staged stub':
                source.write_text('// TODO: implement\nconst value = 1;\n')
            elif scenario == 'staged comments':
                source.write_text('// A comment with no substantive lines\n')
            elif scenario == 'staged deletion':
                source.unlink()
            elif scenario in ('staged block comments', 'staged block then code'):
                closing = '*/ export const answer = 42;' if scenario.endswith('then code') else '*/'
                source.write_text('/*\n' + 'comment line\n' * 6 + closing + '\n')
            elif scenario == 'staged exported declarations':
                source.write_text(''.join(f'export const value{i} = {i};\n' for i in range(5)))
            elif scenario == 'staged reexports':
                source.write_text("export * from './values';\nexport { value };\nexport type { Model };\n")
            elif scenario == 'staged private fields':
                source.write_text('class Settings {\n' + ''.join(f'  #field{i} = {i};\n' for i in range(4)) + '}\n')
            elif scenario == 'staged multiline reexports':
                source.write_text('export type {\n' + ''.join(f'  Type{i},\n' for i in range(5)) + "} from './types';\n")
            elif scenario == 'staged comment after code':
                source.write_text('const value = 1; /*\n' + 'comment line\n' * 6 + '*/\n')
            elif scenario == 'staged nested Rust comment':
                source.write_text('/* outer\n/* nested */\n' + 'comment line\n' * 6 + '*/\n')
            elif scenario == 'staged comment delimiter in string':
                source.write_text('const delimiter = "/*";\n' + 'const value = 1;\n' * 4)
            elif scenario == 'staged Python module docstring':
                source.write_text('"""\n' + 'documentation line\n' * 5 + '"""\n')
            elif scenario == 'staged Python nested docstrings':
                source.write_text('class Placeholder:\n    """\n' + '    class documentation\n' * 4 +
                                  '    """\n    def run(self):\n        """\n' +
                                  '        function documentation\n' * 4 + '        """\n')
            elif scenario == 'staged Python from imports':
                source.write_text('from .helpers import (\n' + ''.join(f'    helper{i},\n' for i in range(5)) +
                                  ')\nfrom .extras import extra\n')
            elif scenario == 'staged multiline JS imports':
                source.write_text('import defaultThing, {\n' + ''.join(f'  helper{i},\n' for i in range(5)) +
                                  "} from './helpers';\n")
            if scenario in ('external diff', 'textconv'):
                command = project / '.git/unsafe-diff'
                command.write_text('#!/bin/sh\ntouch "' + str(project / 'executed') + '"\necho OMITTED\n')
                command.chmod(0o755)
                if scenario == 'external diff':
                    git('config', 'diff.external', str(command))
                else:
                    (project / '.gitattributes').write_text('change.txt diff=fixture\n')
                    git('config', 'diff.fixture.textconv', str(command))
            git('add', '.')
            if scenario == 'gitlink added':
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
            elif scenario == 'gitlink removed':
                git('update-index', '--force-remove', 'nested')
            elif scenario == 'gitlink updated':
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
            if scenario == 'unstaged excluded':
                source.write_text('UNSTAGED_MUST_NOT_BE_REVIEWED\n')
            if scenario.startswith('staged '):
                source.write_text('working_tree_only = True\n' * 5)
            cwd = project
            if scenario == 'relative config':
                git('config', 'diff.relative', 'true')
                cwd = project / 'subdir'
                cwd.mkdir()
            if scenario == 'unmerged':
                old = git('rev-parse', 'HEAD:change.txt')
                new = git('rev-parse', ':change.txt')
                git('update-index', '--force-remove', 'change.txt')
                records = f'100644 {old} 1\tchange.txt\n100644 {new} 2\tchange.txt\n100644 {old} 3\tchange.txt\n'
                subprocess.run(['git', 'update-index', '--index-info'], input=records, text=True,
                               cwd=project, env=environment, check=True)
            before = git('ls-files', '--stage', '-z')
            expected = subprocess.check_output(['git', 'diff', '--cached', '--no-ext-diff',
                '--no-textconv', '--no-renames', '--no-relative', '--ignore-submodules=none',
                '--no-color', '--binary', '--'], cwd=project, env=environment, text=True).rstrip('\n')
            fixture = project / '.git'
            plugin = fixture / 'plugin root'
            (plugin / 'scripts').mkdir(parents=True)
            launcher = plugin / 'scripts/orchestrate.sh'
            launcher.write_text(
                '#!/bin/bash\n'
                '[[ "$1" == spawn && "$2" == --response-file && $# == 5 ]] || exit 2\n'
                'printf "%s" "$5" > "$REVIEW_FIXTURE/$4-prompt"\n'
                'printf "%s\\n" "Fixture reviewer inspected the supplied text." > "$3"\n'
            )
            launcher.chmod(0o755)
            has_providers = scenario in ('long text', 'index race', 'empty',
                                         'unavailable output directory')
            temp_root = fixture
            if scenario == 'unavailable output directory':
                temp_root = fixture / 'not-a-directory'
                temp_root.touch()
            call_environment = dict(environment, CLAUDE_PLUGIN_ROOT=str(plugin), TMPDIR=str(temp_root),
                                    REVIEW_FIXTURE=str(fixture), REVIEW_PROVIDERS=str(int(has_providers)))
            expected_index = before
            if scenario == 'index race':
                binary_dir = project / '.git/bin'
                binary_dir.mkdir()
                wrapper = binary_dir / 'git'
                wrapper.write_text('#!' + sys.executable + '\nimport os, subprocess, sys\n'
                    'real = os.environ["REAL_GIT"]\n'
                    'result = subprocess.run([real, *sys.argv[1:]])\n'
                    'if sys.argv[1] == "diff" and "--raw" in sys.argv:\n'
                    '    subprocess.run([real, "update-index", "--add", "--cacheinfo", "160000," + os.environ["RACE_HEAD"] + ",nested"], check=True)\n'
                    'sys.exit(result.returncode)\n')
                wrapper.chmod(0o755)
                race_head = git('rev-parse', 'HEAD')
                call_environment.update(PATH=str(binary_dir) + ':' + environment['PATH'],
                                        REAL_GIT=shutil.which('git'), RACE_HEAD=race_head)
                expected_index += f'160000 {race_head} 0\tnested\0'
            # Give the recipe two inert providers only for the dispatch controls.
            provider_lookup = '''
command() {
    if [[ "$1" == -v && ( "$2" == codex || "$2" == agy ) ]]; then
        [[ "$REVIEW_PROVIDERS" == 1 ]]
    else
        builtin command "$@"
    fi
}
'''
            result = subprocess.run(['bash', '-c', provider_lookup + recipe + '\nwait'],
                                    cwd=cwd, env=call_environment,
                                    capture_output=True, text=True, timeout=5)
            blocked = scenario.startswith(('binary', 'gitlink')) or scenario in (
                'empty', 'forced text binary', 'oversized', 'transport marker',
                'forced text hidden NUL', 'forced text trailing NUL', 'unmerged',
                'unavailable output directory')
            valid = ((result.returncode != 0) == blocked and
                     not (project / 'executed').exists() and
                     git('ls-files', '--stage', '-z') == expected_index)
            output_dirs = list(fixture.glob('octopus-staged-review.*'))
            valid = valid and len(output_dirs) == (0 if blocked else 1)
            if blocked:
                valid = valid and result.stdout == ''
            elif output_dirs:
                staged_diff = output_dirs[0] / 'staged.diff'
                files = {'staged.diff'}
                if has_providers:
                    files.update(('codex.md', 'codex.log', 'agy.md', 'agy.log'))
                valid = (valid and result.stdout == f'Staged review input: {staged_diff}\n' and
                         {path.name for path in output_dirs[0].iterdir()} == files and
                         staged_diff.read_text() == expected + '\n')
            for provider in ('codex', 'agy'):
                prompt = fixture / f'{provider}-prompt'
                if has_providers and not blocked:
                    valid = valid and prompt.is_file()
                    if prompt.is_file():
                        valid = valid and prompt.read_text().partition('\nDIFF:\n')[2] == expected
                else:
                    valid = valid and not prompt.exists()
            if scenario == 'staged stub':
                valid = valid and '1 TODO/FIXME markers' in result.stderr
            elif scenario == 'staged comments':
                valid = valid and 'only 0 substantive lines' in result.stderr
                valid = valid and 'TODO/FIXME markers' not in result.stderr
            elif scenario == 'staged deletion':
                valid = valid and '0 source files scanned' in result.stderr
            elif scenario in ('staged block comments', 'staged reexports',
                              'staged multiline reexports', 'staged nested Rust comment',
                              'staged Python module docstring', 'staged Python from imports',
                              'staged multiline JS imports'):
                valid = valid and 'only 0 substantive lines' in result.stderr
            elif scenario == 'staged Python nested docstrings':
                valid = valid and 'only 2 substantive lines' in result.stderr
            elif scenario in ('staged block then code', 'staged comment after code'):
                valid = valid and 'only 1 substantive lines' in result.stderr
            elif scenario in ('staged exported declarations', 'staged private fields',
                              'staged comment delimiter in string'):
                valid = valid and '1 source files scanned, 0 issues found' in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: exit={result.returncode} {result.stderr}')
            controls += 1
print(f'{controls - len(failures)}/{controls} staged review controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "staged review admitted incomplete input or omitted source"; fi

test_case "production spawn preserves fitting input and refuses oversized staged reviews before dispatch"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SPAWN'
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
skill = (root / '.claude/skills/skill-staged-review/SKILL.md').read_text()
step1b = skill.split('### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)', 1)[1]
step1b_code = re.search(r'```bash\n(.*?)\n```', step1b, re.S)[1]
helper_def = re.search(r'(octopus_staged_review_diff\(\) \{.*?\nPY_STAGED_DIFF\n\})', step1b_code, re.S)[1]
section = skill.split('### Step 2: Multi-LLM Quality Review', 1)[1]
recipe = 'OCTOPUS_STAGED_REVIEW_STANDALONE=true\n' + helper_def + '\n' + re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
for scenario in ('fitting', 'oversized', 'codex failed', 'codex empty', 'agy failed'):
    oversized = scenario == 'oversized'
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as location:
        project = Path(location)
        for directory in ('bin', 'home', 'tmp'):
            (project / directory).mkdir()
        installed_plugin = project / 'home' / '.claude-octopus' / 'plugin'
        installed_plugin.parent.mkdir()
        installed_plugin.symlink_to(root, target_is_directory=True)
        for provider, capture_prompt in {
            'codex': '[[ "$1" == exec ]] || exit 0\ncat > "$capture.tmp"\n',
            'agy': '''while [[ $# -gt 1 && "$1" != --print ]]; do shift; done
[[ "$1" == --print ]] || exit 0
printf '%s' "$2" > "$capture.tmp"
''',
        }.items():
            stub = project / 'bin' / provider
            capture = shlex.quote(str(project / f'{provider}.prompt'))
            finish = 'echo "Fixture reviewer inspected the supplied text."\n'
            if scenario == f'{provider} failed':
                finish = 'sleep 1\nprintf "Fixture reviewer failed\\n" >&2\nexit 42\n'
            elif scenario == f'{provider} empty':
                finish = 'exit 0\n'
            # The GPT-6.2 Sol default needs Codex CLI 0.171.0+; read-only advisor mode needs Antigravity CLI 1.1.12+.
            version = '0.171.0' if provider == 'codex' else '1.1.12'
            stub.write_text(
                '#!/bin/bash\n'
                f'case "$1" in --version|-v|version) echo "{version}"; exit 0;; esac\n'
                f'capture={capture}\n' + capture_prompt +
                'mv "$capture.tmp" "$capture"\n' + finish
            )
            stub.chmod(0o755)
        environment = dict(
            PATH=str(project / 'bin') + ':' + os.environ['PATH'],
            HOME=str(project / 'home'), TMPDIR=str(project / 'tmp'),
            CLAUDE_PLUGIN_ROOT=str(root), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
            OPENAI_API_KEY='fixture-unusable', OCTO_ALLOWED_PROVIDERS='codex,agy',
            OCTOPUS_CONTEXT_BUDGET='4000', OCTOPUS_OVERSIZE_STRATEGY='truncate',
            OCTOPUS_HEURISTIC_LEARNING='off', OCTOPUS_PERSONA_PACKS='off',
        )
        if 'OCTO_C5_SECTION_TAG' in os.environ:
            environment['OCTO_C5_SECTION_TAG'] = os.environ['OCTO_C5_SECTION_TAG']
        for args in (('init', '-q'), ('config', 'core.hooksPath', os.devnull)):
            subprocess.run(['git', *args], cwd=project, env=environment, check=True)
        (project / 'change.txt').write_text(
            'START_STAGED_EVIDENCE\n' + 'x' * (50000 if oversized else 10) + '\nEND_STAGED_EVIDENCE\n'
        )
        subprocess.run(['git', 'add', 'change.txt'], cwd=project, env=environment, check=True)
        expected = subprocess.check_output(['git', 'diff', '--cached', '--binary'], cwd=project,
                                           env=environment, text=True).rstrip('\n')
        result = subprocess.run(['bash', '-c', 'umask 022\n' + recipe], cwd=project, env=environment,
                                capture_output=True, text=True, timeout=45)
        snapshot, = (project / 'tmp').glob('octopus-staged-review.*/staged.diff')
        assert snapshot.read_text() == expected + '\n'
        assert result.returncode == int(scenario != 'fitting'), (scenario, result.stderr)
        for provider in ('codex', 'agy'):
            capture = project / f'{provider}.prompt'
            diagnostic = (snapshot.parent / f'{provider}.log').read_text()
            if oversized:
                assert not capture.exists(), (provider, 'oversized dispatch')
                assert 'Context budget: prompt for ' + provider in diagnostic, diagnostic
                assert f'External review incomplete for {provider}.' in result.stderr, result.stderr
            else:
                assert capture.exists(), (provider, diagnostic)
                assert '\nDIFF:\n' + expected in capture.read_text(), (provider, 'incomplete prompt')
                answer = snapshot.parent / f'{provider}.md'
                if scenario.startswith(provider + ' '):
                    assert f'External review incomplete for {provider}.' in result.stderr, result.stderr
                    assert not answer.exists(), (scenario, answer)
                else:
                    assert 'Fixture reviewer inspected the supplied text.' in answer.read_text(), (provider, answer)
                    assert answer.stat().st_mode & 0o777 == 0o600, (provider, 'response must be owner-only')
print('5/5 staged review production spawn controls passed')
PY_SPAWN
then test_pass; else test_fail "production spawn changed or omitted staged-review input"; fi

test_case "staged review handles working-tree path errors, deletions, root and shallow commits, a moving HEAD, and snapshot reuse"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SCOPE_EDGE'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
provider_stub = '''
command() {
    if [[ "$1" == -v && ( "$2" == codex || "$2" == agy ) ]]; then
        return 1
    else
        builtin command "$@"
    fi
}
'''

failures = []
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'skill-staged-review/SKILL.md'
    text = entry.read_text()
    assert '### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)' in text, tree
    step1b = text.split('### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)', 1)[1]
    step1b_code = re.search(r'```bash\n(.*?)\n```', step1b, re.S)[1]
    helper_def = re.search(r'(octopus_staged_review_diff\(\) \{.*?\nPY_STAGED_DIFF\n\})', step1b_code, re.S)[1]
    section = text.split('### Step 2: Multi-LLM Quality Review', 1)[1]
    stage2_code = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    recipe = helper_def + '\n' + stage2_code
    standalone_recipe = 'OCTOPUS_STAGED_REVIEW_STANDALONE=true\n' + recipe

    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as tmp:
        base_dir = Path(tmp)
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        env.update(
            GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
            GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
            GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
            TMPDIR=str(base_dir / 'tmp with spaces'),
        )
        snapshot_temp = Path(env['TMPDIR'])
        snapshot_temp.mkdir()

        def git(cwd, *args):
            return subprocess.check_output(['git', *args], cwd=cwd, env=env, stderr=subprocess.DEVNULL, text=True).strip()

        # 1. Working-tree scope restricted to a path already removed via `git rm`
        repo1 = base_dir / 'repo-git-rm'
        repo1.mkdir()
        git(repo1, 'init', '-q', '-b', 'main')
        git(repo1, 'config', 'core.hooksPath', os.devnull)
        (repo1 / 'gone.txt').write_text('goodbye\n')
        (repo1 / 'keep.txt').write_text('keep\n')
        git(repo1, 'add', '.')
        git(repo1, 'commit', '-qm', 'baseline')
        git(repo1, 'rm', '-q', 'gone.txt')
        res1 = subprocess.run(
            ['bash', '-c', provider_stub + standalone_recipe],
            cwd=repo1,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='working-tree', OCTOPUS_STAGED_REVIEW_PATH='gone.txt'),
            capture_output=True, text=True, timeout=10,
        )
        assert res1.returncode == 0, (tree, 'git rm working-tree failed', res1.stderr)
        diff_path1 = Path(res1.stdout.strip().removeprefix('Staged review input: '))
        diff_text1 = diff_path1.read_text()
        assert '-goodbye' in diff_text1 and 'gone.txt' in diff_text1, diff_text1

        # The selected path has different live and staged bytes. If Git fails
        # to enumerate it, the review must not fall back to the stale index.
        (repo1 / 'keep.txt').write_text('staged version\n')
        git(repo1, 'add', 'keep.txt')
        (repo1 / 'keep.txt').write_text('working-tree version\n')
        index = repo1 / '.git/index'
        before_index = index.read_bytes()
        enumeration_bin = base_dir / 'enumeration-bin'
        enumeration_bin.mkdir()
        enumeration_shim = enumeration_bin / 'git'
        enumeration_shim.write_text("""#!/bin/sh
case "$*" in
    'ls-files --error-unmatch '*|'ls-files --others '*|'ls-files --cached --others '*)
        echo 'fixture: Git could not enumerate selected path' >&2
        exit 128 ;;
esac
exec "$REAL_GIT" "$@"
""")
        enumeration_shim.chmod(0o755)
        selected_env = dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='working-tree', OCTOPUS_STAGED_REVIEW_PATH='keep.txt')
        healthy = subprocess.run(['bash', '-c', provider_stub + standalone_recipe], cwd=repo1,
                                 env=selected_env, capture_output=True, text=True, timeout=10, check=True)
        healthy_diff = Path(healthy.stdout.strip().removeprefix('Staged review input: ')).read_text()
        assert '+working-tree version' in healthy_diff and '+staged version' not in healthy_diff, (tree, healthy_diff)
        failed = subprocess.run(['bash', '-c', provider_stub + standalone_recipe], cwd=repo1,
                                env=dict(selected_env, REAL_GIT=shutil.which('git'),
                                         PATH=str(enumeration_bin) + os.pathsep + env['PATH']),
                                capture_output=True, text=True, timeout=10)
        if failed.returncode == 0:
            stale_diff = Path(failed.stdout.strip().removeprefix('Staged review input: ')).read_text()
            failures.append(f'{tree}: accepted a snapshot after Git enumeration failed: {stale_diff!r}')
        else:
            assert not failed.stdout and 'Review incomplete:' in failed.stderr, (tree, failed)
            assert 'Git could not enumerate selected path' in failed.stderr, (tree, failed)
        assert index.read_bytes() == before_index, (tree, 'working-tree review changed the active index')

        # 2. Commit scope on a true root commit uses empty tree and succeeds
        repo2 = base_dir / 'repo-root-commit'
        repo2.mkdir()
        git(repo2, 'init', '-q', '-b', 'main')
        git(repo2, 'config', 'core.hooksPath', os.devnull)
        (repo2 / 'first.txt').write_text('root content\n')
        git(repo2, 'add', '.')
        git(repo2, 'commit', '-qm', 'root')
        res2 = subprocess.run(
            ['bash', '-c', provider_stub + standalone_recipe],
            cwd=repo2,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='commit'),
            capture_output=True, text=True, timeout=10,
        )
        assert res2.returncode == 0, (tree, 'root commit scope failed', res2.stderr)
        diff_path2 = Path(res2.stdout.strip().removeprefix('Staged review input: '))
        assert '+root content' in diff_path2.read_text()

        # 3. Commit scope on a depth-1 shallow clone (HEAD has parent, parent unavailable) stops INCOMPLETE
        (repo2 / 'second.txt').write_text('second commit\n')
        git(repo2, 'add', '.')
        git(repo2, 'commit', '-qm', 'second')
        shallow = base_dir / 'repo-shallow'
        subprocess.run(['git', 'clone', '-q', '--depth', '1', f'file://{repo2}', str(shallow)], env=env, check=True)
        res3 = subprocess.run(
            ['bash', '-c', provider_stub + standalone_recipe],
            cwd=shallow,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='commit'),
            capture_output=True, text=True, timeout=10,
        )
        assert res3.returncode != 0, (tree, 'shallow clone commit scope must stop as incomplete', res3.stdout)
        assert 'Review incomplete:' in res3.stderr, res3.stderr

        # 4. Pre-Stage-1 admitted snapshot via Step 1b defines octopus_staged_review_diff,
        # creates REVIEW_DIR, writes staged.diff, exports OCTOPUS_STAGED_REVIEW_DIR, and
        # Stage 2 reuses that exact diff even if live working tree later changes.
        res4_step1b = subprocess.run(
            ['bash', '-c', step1b_code],
            cwd=repo2,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='commit'),
            capture_output=True, text=True, timeout=10,
        )
        assert res4_step1b.returncode == 0, (tree, 'Step 1b admission failed', res4_step1b.stderr)
        diff_path4 = next(Path(line.removeprefix('Admitted review snapshot: '))
                          for line in res4_step1b.stdout.splitlines()
                          if line.startswith('Admitted review snapshot: '))
        assert diff_path4.is_file() and '+second commit' in diff_path4.read_text(), diff_path4
        (repo2 / 'second.txt').write_text('uncommitted drift\n')
        before_tmp = set(snapshot_temp.glob('octopus-staged-review.*'))
        missing_handoff = subprocess.run(
            ['bash', '-c', provider_stub + recipe],
            cwd=repo2,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='working-tree'),
            capture_output=True, text=True, timeout=10,
        )
        assert missing_handoff.returncode != 0, (tree, 'missing handoff admitted a new diff', missing_handoff.stdout)
        assert 'Review incomplete:' in missing_handoff.stderr, missing_handoff.stderr
        assert set(snapshot_temp.glob('octopus-staged-review.*')) == before_tmp
        snapshot_handoff = '\n'.join(
            line for line in res4_step1b.stdout.splitlines()
            if line.startswith(('OCTOPUS_STAGED_REVIEW_DIR=', 'OCTOPUS_STAGED_REVIEW_SHA256='))
        )
        res4 = subprocess.run(
            ['bash', '-c', provider_stub + snapshot_handoff + '\n' + stage2_code],
            cwd=repo2,
            env=env,
            capture_output=True, text=True, timeout=10,
        )
        assert res4.returncode == 0, (tree, 'admitted snapshot reuse failed', res4.stderr)
        assert res4.stdout.strip() == f'Staged review input: {diff_path4}'
        assert '+second commit' in diff_path4.read_text() and 'uncommitted drift' not in diff_path4.read_text()

        original_diff = diff_path4.read_bytes()
        diff_path4.write_bytes(original_diff + b'\nunrelated replacement content\n')
        changed_snapshot = subprocess.run(
            ['bash', '-c', provider_stub + snapshot_handoff + '\n' + stage2_code],
            cwd=repo2, env=env, capture_output=True, text=True, timeout=10,
        )
        if (changed_snapshot.returncode == 0 or changed_snapshot.stdout or
                'Review incomplete:' not in changed_snapshot.stderr):
            failures.append(f'{tree}: Stage 2 accepted a changed admitted diff')
        diff_path4.write_bytes(original_diff)

        missing_digest = subprocess.run(
            ['bash', '-c', provider_stub + stage2_code],
            cwd=repo2, env=dict(env, OCTOPUS_STAGED_REVIEW_DIR=str(diff_path4.parent)),
            capture_output=True, text=True, timeout=10,
        )
        if (missing_digest.returncode == 0 or missing_digest.stdout or
                'Review incomplete:' not in missing_digest.stderr):
            failures.append(f'{tree}: Stage 2 accepted a handoff without an expected digest')

        # 5. Stage 2 MUST stop as INCOMPLETE (never silently admit a fresh snapshot)
        # when OCTOPUS_STAGED_REVIEW_DIR is set but staged.diff is missing.
        missing_dir = base_dir / 'missing-snapshot-dir'
        missing_dir.mkdir(exist_ok=True)
        before_tmp = set(snapshot_temp.glob('octopus-staged-review.*'))
        res5 = subprocess.run(
            ['bash', '-c', provider_stub + recipe],
            cwd=repo2,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='working-tree', OCTOPUS_STAGED_REVIEW_DIR=str(missing_dir)),
            capture_output=True, text=True, timeout=10,
        )
        after_tmp = set(snapshot_temp.glob('octopus-staged-review.*'))
        assert res5.returncode != 0, (tree, 'Stage 2 must fail when OCTOPUS_STAGED_REVIEW_DIR/staged.diff is missing')
        assert 'Review incomplete:' in res5.stderr, res5.stderr
        assert after_tmp == before_tmp, (tree, 'Stage 2 silently created a fresh snapshot directory')

        # Advance the branch after the first HEAD read. A commit review should
        # use the selected commit and its own parent even if the branch moves.
        selected = git(repo2, 'rev-parse', 'HEAD')
        git(repo2, 'add', 'second.txt')
        git(repo2, 'commit', '-qm', 'later commit')
        later = git(repo2, 'rev-parse', 'HEAD')
        git(repo2, 'update-ref', 'refs/heads/main', selected, later)
        bin_dir = base_dir / 'bin'
        bin_dir.mkdir()
        git_shim = bin_dir / 'git'
        git_shim.write_text("""#!/bin/sh
case "$*" in
    'rev-parse --verify --quiet HEAD^{tree}'|'rev-parse --verify --quiet HEAD^{commit}')
        "$REAL_GIT" "$@" || exit
        "$REAL_GIT" update-ref refs/heads/main "$LATER_COMMIT" "$SELECTED_COMMIT"
        exit ;;
esac
exec "$REAL_GIT" "$@"
""")
        git_shim.chmod(0o755)
        raced = subprocess.run(
            ['bash', '-c', provider_stub + standalone_recipe],
            cwd=repo2,
            env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE='commit', REAL_GIT=shutil.which('git'),
                     PATH=str(bin_dir) + os.pathsep + env['PATH'], SELECTED_COMMIT=selected, LATER_COMMIT=later),
            capture_output=True, text=True, timeout=10,
        )
        assert git(repo2, 'rev-parse', 'HEAD') == later, (tree, 'fixture did not move HEAD')
        if raced.returncode:
            failures.append(f'{tree}: selected commit review failed: {raced.stderr.strip()}')
        else:
            diff_path = Path(raced.stdout.strip().removeprefix('Staged review input: '))
            diff_text = diff_path.read_text()
            if '+second commit' not in diff_text or 'uncommitted drift' in diff_text:
                failures.append(f'{tree}: diff did not match the originally selected commit')

if failures:
    sys.exit('\n'.join(failures))
print('10/10 working-tree path enumeration controls passed')
print('staged review edge controls passed')
PY_SCOPE_EDGE
then test_pass; else test_fail "staged review path admission, commit selection, or snapshot reuse failed"; fi

test_case "review path whitespace is literal in staged, working-tree, and commit scopes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LITERAL_PATH'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
trees = ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
cases = {' target.txt ': '+selected trailing whitespace', ' ': '+selected space-only path',
         'target.txt ': None}
failures = []
for tree in trees:
    entry = root / tree / 'skill-staged-review/SKILL.md'
    section = entry.read_text().split('### Step 1b: Admit the Selected Snapshot', 1)[1]
    admission = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        repo = Path(temporary) / 'repo'
        repo.mkdir()
        snapshots = Path(temporary) / 'snapshots'
        snapshots.mkdir()
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                   GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                   GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                   TMPDIR=str(snapshots))

        def git(*args):
            subprocess.run(['git', *args], cwd=repo, env=env, check=True, capture_output=True)

        git('init', '-q', '-b', 'main')
        git('commit', '--allow-empty', '-qm', 'baseline')
        (repo / 'target.txt').write_text('unrelated sibling\n')
        for name, expected in cases.items():
            if expected is not None:
                (repo / name).write_text(expected[1:] + '\n')
        git('add', '.')
        for scope in ('staged', 'working-tree', 'commit'):
            if scope == 'commit':
                git('commit', '-qm', 'change fixture paths')
            for name, expected in cases.items():
                result = subprocess.run(
                    ['bash', '-eu', '-c', admission], cwd=repo,
                    env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE=scope, OCTOPUS_STAGED_REVIEW_PATH=name),
                    capture_output=True, text=True, timeout=10,
                )
                matches = re.findall(r'^Admitted review snapshot: (.+)$', result.stdout, re.M)
                if expected is None:
                    passed = result.returncode != 0 and not matches and 'Review incomplete:' in result.stderr
                else:
                    diff = Path(matches[0]).read_text() if len(matches) == 1 else ''
                    passed = result.returncode == 0 and diff.count('diff --git ') == 1 and expected in diff
                if not passed:
                    failures.append(f'{tree}: {scope} selected {name!r} incorrectly')
total = len(trees) * 3 * len(cases)
print(f'{total - len(failures)}/{total} literal review-path controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_LITERAL_PATH
then test_pass; else test_fail "requested Git path was changed or expanded during admission"; fi

test_case "working-tree review snapshots the active Git index without changing it"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ACTIVE_INDEX'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
trees = ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
failures = []
total = 0
for tree in trees:
    entry = root / tree / 'skill-staged-review/SKILL.md'
    section = entry.read_text().split('### Step 1b: Admit the Selected Snapshot', 1)[1]
    admission = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        repo = Path(temporary) / 'repo'
        repo.mkdir()
        snapshots = Path(temporary) / 'snapshots'
        snapshots.mkdir()
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                   GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                   GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                   TMPDIR=str(snapshots))

        def git(*args, git_env=env):
            subprocess.run(['git', *args], cwd=repo, env=git_env, check=True, capture_output=True)

        git('init', '-q', '-b', 'main')
        selected = 'local-result.txt'
        (repo / '.gitignore').write_text(f'{selected}\n')
        git('add', '.gitignore')
        git('commit', '-qm', 'baseline')
        default_index = repo / '.git/index'
        alternate_index = repo / '.git/alternate index \n'
        active_env = dict(env, GIT_INDEX_FILE=str(alternate_index.relative_to(repo)))
        git('read-tree', 'HEAD', git_env=active_env)
        (repo / selected).write_text('index version\n')
        git('add', '-f', '--', selected, git_env=active_env)
        (repo / selected).write_text('current working-tree version\n')
        default_before = default_index.read_bytes()
        alternate_before = alternate_index.read_bytes()

        def review(index_path, path='', *, cwd=repo, scope='working-tree'):
            return subprocess.run(
                ['bash', '-eu', '-c', admission], cwd=cwd,
                env=dict(active_env, GIT_INDEX_FILE=str(index_path), OCTOPUS_STAGED_REVIEW_SCOPE=scope,
                         OCTOPUS_STAGED_REVIEW_PATH=path, GIT_LITERAL_PATHSPECS='1'),
                capture_output=True, text=True, timeout=10,
            )

        for index_path in (active_env['GIT_INDEX_FILE'], alternate_index):
            for path in ('', selected):
                total += 1
                result = review(index_path, path)
                matches = re.findall(r'^Admitted review snapshot: (.+)$', result.stdout, re.M)
                diff = Path(matches[0]).read_text() if len(matches) == 1 else ''
                if (result.returncode != 0 or diff.count('diff --git ') != 1
                        or '+current working-tree version\n' not in diff):
                    failures.append(f'{tree}: working-tree scope {path!r} omitted {selected} using {index_path!r}')
                assert default_index.read_bytes() == default_before, 'default index changed'
                assert alternate_index.read_bytes() == alternate_before, 'active index changed'

        # A missing index admits regular worktree changes into a private index.
        # An unreadable index cannot be treated as empty.
        (repo / '.gitignore').write_text(f'{selected}\nunrelated-ignore-rule\n')
        missing = repo / '.git/missing-index'
        total += 1
        result = review(missing)
        if result.returncode != 0 or 'Admitted review snapshot:' not in result.stdout or missing.exists():
            failures.append(f'{tree}: could not snapshot a worktree with a missing index')

        if os.geteuid() != 0:
            total += 1
            guarded = repo / '.git/guarded'
            guarded.mkdir()
            unreadable = guarded / 'index'
            unreadable.write_bytes(alternate_before)
            guarded.chmod(0)
            try:
                result = review(unreadable)
            finally:
                guarded.chmod(0o700)
            if (result.returncode == 0 or 'Admitted review snapshot:' in result.stdout
                    or 'PermissionError' not in result.stderr):
                failures.append(f'{tree}: admitted a snapshot with an unreadable active index')
            assert unreadable.read_bytes() == alternate_before, 'unreadable index was changed'

        # Working-tree scope must not substitute old index content for a hidden
        # change, even if an unrelated change makes the review diff nonempty.
        nested = repo / 'nested'
        nested.mkdir()
        for flag in ('assume-unchanged', 'skip-worktree'):
            alternate_index.write_bytes(alternate_before)
            git('update-index', f'--{flag}', '--', selected, git_env=active_env)
            flagged = alternate_index.read_bytes()
            for cwd, path in ((repo, ''), (repo, selected), (nested, '')):
                total += 1
                result = review(alternate_index, path, cwd=cwd)
                if (result.returncode == 0 or 'Admitted review snapshot:' in result.stdout
                        or flag not in result.stderr):
                    failures.append(f'{tree}: did not reject {flag} from {cwd.name}, path={path!r}')

            total += 1
            result = review(alternate_index, '.gitignore')
            matches = re.findall(r'^Admitted review snapshot: (.+)$', result.stdout, re.M)
            diff = Path(matches[0]).read_text() if len(matches) == 1 else ''
            if result.returncode != 0 or diff.count('diff --git ') != 1 or '+unrelated-ignore-rule\n' not in diff:
                failures.append(f'{tree}: rejected unrelated working-tree path with {flag}')
            assert default_index.read_bytes() == default_before, 'default index changed'
            assert alternate_index.read_bytes() == flagged, 'flagged active index changed'

            total += 1
            result = review(alternate_index, selected, scope='staged')
            matches = re.findall(r'^Admitted review snapshot: (.+)$', result.stdout, re.M)
            diff = Path(matches[0]).read_text() if len(matches) == 1 else ''
            if result.returncode != 0 or diff.count('diff --git ') != 1 or '+index version\n' not in diff:
                failures.append(f'{tree}: rejected valid staged review of {selected!r} with {flag}')

print(f'{total - len(failures)}/{total} active-index controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_ACTIVE_INDEX
then test_pass; else test_fail "working-tree review did not preserve the active Git index"; fi

test_case "working-tree review refuses uncommitted submodule changes in scope"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SUBMODULE'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
trees = ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
failures = []
total = 0
for tree in trees:
    entry = root / tree / 'skill-staged-review/SKILL.md'
    section = entry.read_text().split('### Step 1b: Admit the Selected Snapshot', 1)[1]
    admission = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        fixture = Path(temporary)
        repo = fixture / 'repo'
        submodule = repo / 'sub[1]'
        upstream = fixture / 'upstream'
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                   GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                   GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                   TMPDIR=temporary)

        def git(directory, *args):
            return subprocess.check_output(['git', '-C', str(directory), *args], env=env,
                                           stderr=subprocess.PIPE)

        for repository in (repo, upstream):
            repository.mkdir()
            git(repository, 'init', '-q', '-b', 'main')
        upstream_file = upstream / 'contents.txt'
        upstream_file.write_text('original submodule source\n')
        git(upstream, 'add', 'contents.txt')
        git(upstream, 'commit', '-qm', 'submodule baseline')
        git(repo, '-c', 'protocol.file.allow=always', 'submodule', 'add', str(upstream), submodule.name)
        git(repo, 'config', f'submodule.{submodule.name}.ignore', 'all')
        (repo / 'src').mkdir()
        tracked = repo / 'src/top.txt'
        tracked.write_text('original parent source\n')
        git(repo, 'add', 'src/top.txt')
        git(repo, 'commit', '-qm', 'parent baseline')
        tracked.write_text('changed parent source\n')
        git(repo, 'add', 'src/top.txt')
        index = repo / '.git/index'

        def review(description, should_pass, *, scope='working-tree', path='', cwd=repo):
            before = index.read_bytes()
            result = subprocess.run(
                ['bash', '-eu', '-c', admission], cwd=cwd,
                env=dict(env, OCTOPUS_STAGED_REVIEW_SCOPE=scope, OCTOPUS_STAGED_REVIEW_PATH=path),
                capture_output=True, text=True, timeout=10,
            )
            admitted = 'Admitted review snapshot:' in result.stdout
            if should_pass:
                success = result.returncode == 0 and admitted
            else:
                success = result.returncode != 0 and not admitted and 'working-tree submodule' in result.stderr
            if not success:
                failures.append(f'{tree}: {description} (exit {result.returncode}, admitted={admitted})')
            if scope == 'working-tree':
                assert index.read_bytes() == before, 'parent index changed'

        review('clean submodule', True)
        total += 1
        for change in ('unstaged', 'staged', 'untracked'):
            subfile = submodule / 'contents.txt'
            if change == 'untracked':
                (submodule / 'new.txt').write_text('new submodule source\n')
            else:
                subfile.write_text(f'{change} submodule source\n')
                if change == 'staged':
                    git(submodule, 'add', 'contents.txt')
            review(f'{change} from repository root', False)
            review(f'{change} from subdirectory', False, cwd=repo / 'src')
            review(f'{change} in a literal submodule path', False, path=submodule.name)
            review(f'{change} outside selected parent path', True, path='src/top.txt')
            review(f'{change} during an index-only review', True, scope='staged')
            total += 5
            git(submodule, 'reset', '--hard', 'HEAD')
            (submodule / 'new.txt').unlink(missing_ok=True)

print(f'{total - len(failures)}/{total} working-tree submodule controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_SUBMODULE
then test_pass; else test_fail "working-tree review lost or overreached its selected submodule scope"; fi
    ;;

command-staged-review)
# Tests for /octo:staged-review command file integrity
# Validates: file exists, frontmatter, no broken refs, compliance block, skill reference, registration

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


CMD_FILE="$PROJECT_ROOT/commands/staged-review.md"
SKILL_FILE="$(resolve_claude_skill_path "skill-staged-review")"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"
COMMANDS_DIR="$PROJECT_ROOT/commands"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. File exists ──────────────────────────────────────────────────
if [[ -f "$CMD_FILE" ]]; then
    pass "staged-review.md exists"
else
    fail "staged-review.md exists" "file not found at $CMD_FILE"
fi

# ── 2. YAML frontmatter uses 'command:' field ───────────────────────
if head -1 "$CMD_FILE" | grep -q "^---$"; then
    if grep -c "^command: staged-review" "$CMD_FILE" >/dev/null 2>&1; then
        pass "frontmatter has command: staged-review"
    else
        fail "frontmatter has command: staged-review" "missing or incorrect command field"
    fi
else
    fail "frontmatter has command: staged-review" "no YAML frontmatter found"
fi

# ── 3. No broken /octo:verify reference ─────────────────────────────
if grep -c '/octo:verify' "$CMD_FILE" >/dev/null 2>&1; then
    fail "no broken /octo:verify reference" "/octo:verify does not exist — should be /octo:deliver"
else
    pass "no broken /octo:verify reference"
fi

# ── 4. No broken /octo:ship reference ───────────────────────────────
if grep -c '/octo:ship' "$CMD_FILE" >/dev/null 2>&1; then
    fail "no broken /octo:ship reference" "/octo:ship does not exist — should be /octo:review"
else
    pass "no broken /octo:ship reference"
fi

# ── 5. Has mandatory compliance block ────────────────────────────────
if grep -c "MANDATORY COMPLIANCE" "$CMD_FILE" >/dev/null 2>&1; then
    pass "has mandatory compliance block"
else
    fail "has mandatory compliance block" "missing MANDATORY COMPLIANCE section"
fi

# ── 6. References the staged-review skill ────────────────────────────
if grep -c "skill-staged-review" "$CMD_FILE" >/dev/null 2>&1; then
    pass "references skill-staged-review"
else
    fail "references skill-staged-review" "no reference to skill-staged-review found"
fi

# ── 7. Skill file exists ────────────────────────────────────────────
if [[ -f "$SKILL_FILE" ]]; then
    pass "skill-staged-review.md exists"
else
    fail "skill-staged-review.md exists" "referenced skill file not found"
fi

# ── 8. Related commands reference only existing commands ─────────────
# Extract all /octo: references and verify each exists
broken_refs=0
while IFS= read -r ref; do
    cmd_name=$(echo "$ref" | sed 's|/octo:||')
    if [[ ! -f "$COMMANDS_DIR/${cmd_name}.md" ]]; then
        fail "related command exists: /octo:$cmd_name" "referenced command file not found"
        broken_refs=$((broken_refs + 1))
    fi
done < <(grep -oE '/octo:[a-zA-Z0-9_-]+' "$CMD_FILE" 2>/dev/null | sort -u || true)
if [[ $broken_refs -eq 0 ]]; then
    pass "all /octo: references point to existing commands"
fi

# ── 9. Registered in plugin.json ─────────────────────────────────────
if grep -c "staged-review.md" "$PLUGIN_JSON" >/dev/null 2>&1; then
    pass "registered in plugin.json"
else
    fail "registered in plugin.json" "staged-review.md not found in plugin.json"
fi

# ── 10. Non-interactive .todo/claude-octopus/ detection synced to adapters without private harness names ──
adapter_ok=true
for staged_cmd in \
    "$PROJECT_ROOT/commands/staged-review.md" \
    "$PROJECT_ROOT/.cursor-plugin/commands/octo-staged-review.md" \
    "$PROJECT_ROOT/adapters/factory/commands/octo-staged-review.md"; do
    if [[ ! -f "$staged_cmd" ]] \
       || ! grep -Fq '.todo/claude-octopus/' "$staged_cmd" \
       || grep -qiE 'Cruisey|CP2 council|CP3|GOVERNED_MODE' "$staged_cmd"; then
        adapter_ok=false
    fi
done
if [[ "$adapter_ok" == true ]]; then
    pass "command source and adapters preserve .todo/claude-octopus/ detection without private harness names"
else
    fail "command source and adapters preserve .todo/claude-octopus/ detection without private harness names" \
        "missing .todo/claude-octopus/ or leaked private harness name in staged-review command/adapters"
fi
    ;;

pr-review-state)
# Unit tests for round-aware PR review state helpers.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
STATE_LIB="$PROJECT_ROOT/scripts/lib/pr-review-state.sh"

# shellcheck source=/dev/null


if [[ -f "$STATE_LIB" ]]; then
    # shellcheck source=/dev/null
    source "$STATE_LIB"
fi

assert_function_exists() {
    local fn="$1"
    test_case "function exists: $fn"
    if declare -F "$fn" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "missing function: $fn"
    fi
}

test_case "pr-review-state.sh has valid bash syntax"
if [[ -f "$STATE_LIB" ]] && bash -n "$STATE_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "missing or invalid $STATE_LIB"
fi

for fn in \
    pr_review_state_enabled \
    pr_review_state_path \
    pr_review_state_validate \
    pr_review_state_append_round \
    pr_review_state_next_round \
    pr_review_state_previous_round \
    pr_review_state_classify_findings \
    pr_review_state_diff_since \
    pr_review_state_context_for_prompt \
    pr_review_state_render_timeline
do
    assert_function_exists "$fn"
done

test_case "state path includes host owner repo and PR number"
if declare -F pr_review_state_path >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    path=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    expected="$tmp_home/.claude-octopus/pr-state/github.com/nyldn/claude-octopus/322.json"
    rm -rf "$tmp_home"
    if [[ "$path" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected $expected, got $path"
    fi
else
    test_fail "pr_review_state_path is not defined"
fi

test_case "OCTOPUS_PR_HISTORY=0 disables state"
if declare -F pr_review_state_enabled >/dev/null 2>&1; then
    if OCTOPUS_PR_HISTORY=0 pr_review_state_enabled; then
        test_fail "expected disabled when OCTOPUS_PR_HISTORY=0"
    else
        test_pass
    fi
else
    test_fail "pr_review_state_enabled is not defined"
fi

test_case "append round creates versioned schema and next round increments"
if declare -F pr_review_state_append_round >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    findings='[{"id":"f-001","providers":["codex"],"severity":"normal","file":"scripts/foo.sh","line":42,"category":"logic","title":"Missing null check","detail":"detail","confidence":0.92,"status":"open"}]'
    classification='{"addressed":0,"persistent":0,"new":1,"regressed":0}'
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "abc123" '["codex","gemini"]' "$findings" "$classification"
    if jq -e '.schema == 1 and .pr.host == "github.com" and .pr.repo == "nyldn/claude-octopus" and .pr.number == 322 and (.rounds | length) == 1 and .rounds[0].n == 1' "$state_file" >/dev/null \
       && [[ "$(pr_review_state_next_round "$state_file")" == "2" ]]; then
        test_pass
    else
        test_fail "state schema or next round value was incorrect"
    fi
    rm -rf "$tmp_home"
else
    test_fail "pr_review_state_append_round is not defined"
fi

test_case "previous round returns latest round object"
if declare -F pr_review_state_previous_round >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha1" '["codex"]' '[]' '{"addressed":0,"persistent":0,"new":0,"regressed":0}'
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha2" '["gemini"]' '[]' '{"addressed":0,"persistent":0,"new":0,"regressed":0}'
    if [[ "$(pr_review_state_previous_round "$state_file" | jq -r '.n')" == "2" ]]; then
        test_pass
    else
        test_fail "did not return the latest round"
    fi
    rm -rf "$tmp_home"
else
    test_fail "pr_review_state_previous_round is not defined"
fi

test_case "finding classifier reports addressed persistent new and regressed"
# The fixture variables must NOT be named `previous`/`current`. The jq program
# inside pr_review_state_classify_findings once referenced $previous/$current
# unescaped, so bash expanded them before jq ever saw the filter. This test
# passed anyway only because it happened to define shell variables by those
# exact names, feeding the right JSON in by accident while the function was
# broken for every real caller. Distinct names keep the collision impossible.
if declare -F pr_review_state_classify_findings >/dev/null 2>&1; then
    fixture_prev='[
      {"id":"a","file":"a.sh","line":1,"title":"A","status":"open"},
      {"id":"b","file":"b.sh","line":2,"title":"B","status":"open"},
      {"id":"c","file":"c.sh","line":3,"title":"C","status":"addressed"}
    ]'
    fixture_curr='[
      {"file":"a.sh","line":1,"title":"A"},
      {"file":"c.sh","line":3,"title":"C"},
      {"file":"d.sh","line":4,"title":"D"}
    ]'
    classify_rc=0
    result=$(pr_review_state_classify_findings "$fixture_prev" "$fixture_curr") || classify_rc=$?
    if [[ "$classify_rc" -ne 0 || -z "$result" ]]; then
        test_fail "classifier exited $classify_rc with output: ${result:-<empty>}"
    elif jq -e '.addressed == 1 and .persistent == 1 and .new == 1 and .regressed == 1' <<< "$result" >/dev/null; then
        test_pass
    else
        test_fail "unexpected classification: $result"
    fi
else
    test_fail "pr_review_state_classify_findings is not defined"
fi

test_case "diff since previous SHA degrades when SHA is unavailable"
if declare -F pr_review_state_diff_since >/dev/null 2>&1; then
    tmp_repo=$(mktemp -d)
    (
        cd "$tmp_repo"
        git init -q
        git -c user.name=Octo -c user.email=octo@example.com commit --allow-empty -m init >/dev/null
        if pr_review_state_diff_since "missing-sha" "HEAD" >/dev/null 2>&1; then
            exit 1
        fi
    )
    status=$?
    rm -rf "$tmp_repo"
    if [[ "$status" -eq 0 ]]; then
        test_pass
    else
        test_fail "expected missing SHA to return non-zero"
    fi
else
    test_fail "pr_review_state_diff_since is not defined"
fi

test_case "context prompt includes prior findings and since-last-round diff"
if declare -F pr_review_state_context_for_prompt >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    tmp_repo=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha1" '["codex"]' '[{"file":"a.sh","line":1,"title":"A","severity":"normal","status":"open"}]' '{"addressed":0,"persistent":0,"new":1,"regressed":0}'
    context=$(pr_review_state_context_for_prompt "$state_file" "diff --git a/a.sh b/a.sh" 2000)
    rm -rf "$tmp_home" "$tmp_repo"
    if grep -q "Prior round-aware review context" <<< "$context" \
       && grep -q '"title":"A"' <<< "$context" \
       && grep -q "diff --git" <<< "$context"; then
        test_pass
    else
        test_fail "context did not include prior findings and diff"
    fi
else
    test_fail "pr_review_state_context_for_prompt is not defined"
fi

test_case "timeline renders carry-over counts"
if declare -F pr_review_state_render_timeline >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "abc123" '["codex"]' '[]' '{"addressed":2,"persistent":1,"new":3,"regressed":0}'
    timeline=$(pr_review_state_render_timeline "$state_file" "def456")
    rm -rf "$tmp_home"
    if grep -q "Round 2" <<< "$timeline" \
       && grep -q "Addressed: 2" <<< "$timeline" \
       && grep -q "Persistent: 1" <<< "$timeline" \
       && grep -q "New: 3" <<< "$timeline"; then
        test_pass
    else
        test_fail "timeline output was unexpected: $timeline"
    fi
else
    test_fail "pr_review_state_render_timeline is not defined"
fi
    ;;

pr-review-workflow)
# Regression coverage for the first-party PR review workflow (#888).


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


WORKFLOW="$PROJECT_ROOT/.github/workflows/claude-octopus.yml"
ACTIONLINT_CONFIG="$PROJECT_ROOT/.github/actionlint.yaml"

test_case "automatic advisory model review requires explicit repository opt-in"
if grep -Fq "vars.OCTOPUS_AUTOMATED_PR_REVIEW == 'true'" "$WORKFLOW" &&
   grep -Fq "github.event_name == 'workflow_dispatch'" "$WORKFLOW" &&
   grep -Fq '  comment-command:' "$WORKFLOW"; then
    test_pass
else
    test_fail "advisory review runs on every push or explicit review paths disappeared"
fi

test_case "first-party jobs install the provider that has a configured credential"
if grep -q 'npm install -g @anthropic-ai/claude-code' "$WORKFLOW" &&
   ! grep -q 'npm install -g @openai/codex' "$WORKFLOW"; then
    test_pass
else
    test_fail "workflow installs unauthenticated Codex instead of configured Claude Code"
fi

test_case "first-party jobs pass the Claude OAuth secret to orchestration"
oauth_bindings="$(grep -c 'CLAUDE_CODE_OAUTH_TOKEN:.*secrets.CLAUDE_CODE_OAUTH_TOKEN' "$WORKFLOW" || true)"
non_bare_bindings="$(grep -c 'OCTOPUS_DISABLE_BARE: 1' "$WORKFLOW" || true)"
if [[ "$oauth_bindings" -ge 3 && "$non_bare_bindings" -ge 3 ]]; then
    test_pass
else
    test_fail "expected Claude OAuth/non-bare binding in all three jobs; found oauth=$oauth_bindings non-bare=$non_bare_bindings"
fi

test_case "Claude Code jobs use the supported Node runtime"
if python3 -I - "$WORKFLOW" <<'PY_NODE'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    text = handle.read()
if "\njobs:\n" not in text:
    sys.exit("workflow missing jobs section")
jobs_part = text.split("\njobs:\n", 1)[1]
jobs = {}
current = None
for line in jobs_part.splitlines():
    match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
    if match:
        current = match.group(1)
        jobs[current] = []
    elif re.match(r"^[^\s#]", line):
        current = None
    elif current is not None:
        jobs[current].append(line)

checked = 0
for name, lines in jobs.items():
    body = "\n".join(lines)
    if "@anthropic-ai/claude-code" not in body:
        continue
    checked += 1
    active = "\n".join(line.split("#", 1)[0] for line in lines)
    versions = re.findall(r"node-version:\s*['\"]?([0-9]+)(?:\.[0-9]+)*['\"]?", active)
    if not versions or any(int(v) < 22 for v in versions):
        sys.exit(f"job {name} missing node-version >= 22 (found {versions})")
if checked < 3:
    sys.exit(f"expected >= 3 Claude Code jobs, checked {checked}")
PY_NODE
then
    test_pass
else
    test_fail "every Claude Code job must configure node-version >= 22"
fi

test_case "first-party jobs pin the tested Claude Code package"
install_count="$(grep -c 'npm install -g @anthropic-ai/claude-code@2.1.228' "$WORKFLOW" || true)"
if [[ "$install_count" -eq 3 ]] &&
   ! grep -Eq 'npm install -g @anthropic-ai/claude-code([[:space:]]|$)' "$WORKFLOW"; then
    test_pass
else
    test_fail "expected all three jobs to pin Claude Code 2.1.228, found ${install_count}"
fi

test_case "artifact uploads use known immutable v7 commits"
artifact_refs="$(grep 'actions/upload-artifact' "$WORKFLOW" || true)"
# Verified upstream v7.0.1 and v7.0.2 commits; extend only after verifying a new release.
artifact_v7_commits='043fb46d1a93c77aae656e7c1c64a875d1fc6a0a|cf430e030ddbb5b0abf93d22962f4752f3646cd9'
artifact_pin_pattern="^[[:space:]]*(-[[:space:]]+)?uses[[:space:]]*:[[:space:]]*actions/upload-artifact@(${artifact_v7_commits})[[:space:]]+# v7[[:space:]]*$"
artifact_count="$(grep -Ec "$artifact_pin_pattern" <<< "$artifact_refs" || true)"
if [[ "$artifact_count" -eq 2 ]] && ! grep -Evq "$artifact_pin_pattern" <<< "$artifact_refs"; then
    test_pass
else
    test_fail "expected exactly two known immutable v7 artifact upload references"
fi

test_case "PR review preserves sanitized provider diagnostics when orchestration fails"
if grep -q 'name: Upload PR Review Diagnostics' "$WORKFLOW" &&
   grep -A10 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q 'if: always()' &&
   grep -A10 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q 'sanitized-pr-review/' &&
   ! grep -A12 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q '~''/.claude-octopus/' &&
   grep -q 'sanitize_secrets' "$WORKFLOW" &&
   grep -q 'scripts/helpers/artifact-safety.py' "$WORKFLOW" &&
   grep -A12 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q 'include-hidden-files: true'; then
    test_pass
else
    test_fail "failed PR reviews must upload sanitized diagnostics without raw ~/.claude-octopus/ directories"
fi

test_case "PR review grants the job-scoped token Copilot request access"
pr_permissions="$(awk '
    /pr-review:/ { job=1 }
    job && /permissions:/ { capture=1 }
    capture { print }
    capture && /steps:/ { exit }
' "$WORKFLOW")"
if grep -q 'contents: read' <<< "$pr_permissions" &&
   grep -q 'pull-requests: write' <<< "$pr_permissions" &&
   grep -q 'copilot-requests: write' <<< "$pr_permissions" &&
   ! grep -q 'models: read' <<< "$pr_permissions"; then
    test_pass
else
    test_fail "PR review does not use the supported Copilot job-token permission set"
fi

test_case "actionlint suppresses only its stale Copilot permission diagnostic"
if [[ -f "$ACTIONLINT_CONFIG" ]] &&
   grep -Fq '.github/workflows/claude-octopus.yml:' "$ACTIONLINT_CONFIG" &&
   grep -Fq 'unknown permission scope "copilot-requests"' "$ACTIONLINT_CONFIG"; then
    test_pass
else
    test_fail "actionlint is not scoped to ignore its stale copilot-requests diagnostic"
fi

test_case "Claude quota failure triggers a GitHub Copilot fallback"
fallback_block="$(awk '
    /- name: Install GitHub Copilot CLI Fallback/ { capture=1 }
    capture { print }
    capture && /- name: Finalize Review Outcome/ { exit }
' "$WORKFLOW")"
if grep -q "steps.review.outcome == 'failure'" <<< "$fallback_block" &&
   grep -q 'npm install -g @github/copilot@1.0.79' <<< "$fallback_block" &&
   grep -q 'OCTOPUS_REVIEW_SINGLE_PROVIDER: copilot' <<< "$fallback_block" &&
   grep -q 'OCTOPUS_COPILOT_TOOL_POLICY: none' <<< "$fallback_block" &&
   grep -q 'GITHUB_TOKEN:.*github.token' <<< "$fallback_block" &&
   ! grep -q 'models.github.ai' <<< "$fallback_block" &&
   ! grep -q 'CLAUDE_CODE_OAUTH_TOKEN' <<< "$fallback_block"; then
    test_pass
else
    test_fail "PR review does not isolate or correctly configure the GitHub Copilot fallback"
fi

test_case "PR review fails closed when primary and fallback both fail"
finalize_block="$(awk '
    /- name: Finalize Review Outcome/ { capture=1 }
    capture { print }
    capture && /- name: Upload PR Review Diagnostics/ { exit }
' "$WORKFLOW")"
if grep -q 'PRIMARY_OUTCOME:.*steps.review.outcome' <<< "$finalize_block" &&
   grep -q 'FALLBACK_OUTCOME:.*steps.review_fallback.outcome' <<< "$finalize_block" &&
   grep -Eq 'PRIMARY_OUTCOME.*success.*\|\|.*FALLBACK_OUTCOME.*success' <<< "$finalize_block" &&
   grep -Eq 'exit[[:space:]]+1' <<< "$finalize_block"; then
    test_pass
else
    test_fail "PR review can pass after both provider paths fail"
fi

test_case "PR review materializes the base-to-head diff for review"
if grep -q 'git diff .*origin/.*\.\.\.HEAD.*> pr-review\.diff' "$WORKFLOW" &&
   grep -q '"target":"pr-review\.diff"' "$WORKFLOW"; then
    test_pass
else
    test_fail "pr-review does not feed the base-to-head diff artifact to code-review"
fi

test_case "PR review never asks code-review for the empty staged index"
if grep -q 'code-review.*"target":"staged"' "$WORKFLOW"; then
    test_fail "clean Actions checkouts have no staged diff"
else
    test_pass
fi

test_case "tee cannot mask a failed or empty review"
run_block="$(awk '
    /- name: Run Code Review/ { capture=1 }
    capture { print }
    capture && /- name: Post Review Comment/ { exit }
' "$WORKFLOW")"
if grep -q 'set -o pipefail' <<< "$run_block"; then
    test_pass
else
    test_fail "review pipeline does not preserve orchestrate.sh failure through tee"
fi

test_case "review diagnostics are posted even when the review fails"
post_header="$(awk '
    /- name: Post Review Comment/ { capture=1 }
    capture { print }
    capture && /uses: actions\/github-script/ { exit }
' "$WORKFLOW")"
if grep -q 'if:.*always()' <<< "$post_header"; then
    test_pass
else
    test_fail "failed review output is hidden because the comment step is success-only"
fi

test_case "issue-comment commands preserve orchestration failures through tee"
comment_run_block="$(awk '
    /- name: Run Claude Octopus/ { seen++; if (seen == 2) capture=1 }
    capture { print }
    capture && /- name: Reply to Comment/ { exit }
' "$WORKFLOW")"
if grep -q 'set -o pipefail' <<< "$comment_run_block"; then
    test_pass
else
    test_fail "comment-command can report success when orchestrate.sh failed"
fi

test_case "issue-comment diagnostics are posted even when orchestration fails"
reply_header="$(awk '
    /- name: Reply to Comment/ { capture=1 }
    capture { print }
    capture && /uses: actions\/github-script/ { exit }
' "$WORKFLOW")"
if grep -q 'if:.*always()' <<< "$reply_header"; then
    test_pass
else
    test_fail "failed issue-comment output is hidden because the reply step is success-only"
fi

test_case "manual review dispatch fetches a PR diff and invokes code-review"
if python3 - "$WORKFLOW" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import json
import os
import subprocess
import sys

workflow = Path(sys.argv[1]).read_text().split('  pr-review:', 1)[0]
block = workflow.split('      - name: Run Claude Octopus\n', 1)[1].split('        run: |\n', 1)[1]
lines = []
for line in block.splitlines():
    if line and not line.startswith('          '):
        break
    lines.append(line[10:])
script = '\n'.join(lines)
fixture = Path(sys.argv[2]) / 'manual dispatch with spaces'
(fixture / 'scripts').mkdir(parents=True)
(fixture / 'bin').mkdir()
calls = fixture / 'calls.jsonl'
orchestrate = fixture / 'scripts/orchestrate.sh'
orchestrate.write_text('''#!'''+sys.executable+'''
import json, os, sys
from pathlib import Path
with open(os.environ['FIXTURE_CALLS'], 'a') as f:
    f.write(json.dumps(['orchestrate', *sys.argv[1:]])+'\\n')
if 'code-review' in sys.argv:
    profile = json.loads(sys.argv[-1])
    assert profile['target'] == 'pr-review.diff' and profile['publish'] == 'never'
    assert profile['contextText'] == os.environ['OCTOPUS_PROMPT']
    assert Path(profile['target']).read_text() == 'fixture diff\\n'
''')
orchestrate.chmod(0o700)
gh = fixture / 'bin/gh'
gh.write_text('''#!'''+sys.executable+'''
import json, os, sys
with open(os.environ['FIXTURE_CALLS'], 'a') as f:
    f.write(json.dumps(['gh', *sys.argv[1:]])+'\\n')
if os.environ.get('FIXTURE_DIFF_FAIL'): sys.exit(42)
if not os.environ.get('FIXTURE_DIFF_EMPTY'): print('fixture diff')
''')
gh.chmod(0o700)
base = dict(os.environ, PATH=str(fixture/'bin')+os.pathsep+os.environ['PATH'],
            FIXTURE_CALLS=str(calls), GITHUB_REPOSITORY='owner/repo',
            OCTOPUS_PR_NUMBER='1275', OCTOPUS_PROMPT='focus with spaces', OCTOPUS_TIER='standard')

def run(command, **updates):
    """Execute the workflow's real dispatch block with inert command targets."""
    calls.write_text('')
    result = subprocess.run(['bash', '-eo', 'pipefail', '-c', script], cwd=fixture,
                            env=dict(base, OCTOPUS_COMMAND=command, **updates),
                            capture_output=True, text=True)
    return result.returncode, [json.loads(line) for line in calls.read_text().splitlines()]

rc, invoked = run('review', OCTOPUS_TIER='premium')
assert rc == 0, (rc, invoked)
assert invoked[0] == ['gh', 'pr', 'diff', '1275', '--repo', 'owner/repo'], invoked
assert invoked[1][:-1] == ['orchestrate', '--ci', '-P', 'code-review'], invoked
rc, invoked = run('review')
assert rc == 0 and invoked[1][:-1] == ['orchestrate', '--ci', 'code-review'], invoked
for command in ('auto', 'embrace', 'research', 'develop', 'deliver'):
    rc, invoked = run(command, OCTOPUS_TIER='quick')
    assert rc == 0 and invoked == [['orchestrate', '--ci', '-Q', command, base['OCTOPUS_PROMPT']]], invoked
for number in ('', 'abc', '-1', '1275;touch marker'):
    rc, invoked = run('review', OCTOPUS_PR_NUMBER=number)
    assert rc != 0 and not invoked, (number, rc, invoked)
for update in ({'FIXTURE_DIFF_FAIL':'1'}, {'FIXTURE_DIFF_EMPTY':'1'}):
    rc, invoked = run('review', **update)
    assert rc != 0 and len(invoked) == 1 and invoked[0][0] == 'gh', invoked
rc, invoked = run('not-a-command')
assert rc != 0 and not invoked
PY
then test_pass; else test_fail "manual review dispatch did not reach code-review safely"; fi
    ;;

    *) exit 2 ;;
esac

section_worker_finish
