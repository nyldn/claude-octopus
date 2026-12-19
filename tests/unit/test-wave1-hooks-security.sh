#!/usr/bin/env bash
# Wave 1 Security & Performance Hardening Unit Tests
# Covers SEC-1 (scheduler confinement & policy/runner/daemon hardening),
# guard.sh / codex-exec-guard.sh hot-path performance, hook hot-path cleanup,
# octo-compress & telemetry-webhook injection hardening, and public scrub.
set -euo pipefail
unset CLAUDE_CODE_SESSION_ID

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

_now_ms() {
    python3 -I -c 'import time; print(int(time.monotonic() * 1000))'
}

wave1_sec1_scheduler_cases() {
    test_suite "Wave 1 SEC-1: Scheduler security gate & policy hardening"

    local guard="$PROJECT_ROOT/hooks/guard.sh"
    local gate="$PROJECT_ROOT/hooks/scheduler-security-gate.sh"
    local home_dir="$TEST_TMP_DIR/sched-home"
    local ws_real="$TEST_TMP_DIR/ws-real"
    local ws_link="$TEST_TMP_DIR/ws-link"
    local outside_dir="$TEST_TMP_DIR/outside"
    local jobs_dir="$home_dir/.claude-octopus/scheduler/jobs"
    mkdir -p "$ws_real" "$outside_dir" "$jobs_dir"
    ln -s "$ws_real" "$ws_link"
    printf 'inside\n' > "$ws_real/allowed.txt"
    printf 'secret\n' > "$outside_dir/secret.txt"
    ln -s "$outside_dir" "$ws_real/escape-link"

    cat > "$jobs_dir/job-ws.json" <<EOF
{"id":"job-ws","execution":{"workspace":"$ws_link"}}
EOF
    cat > "$jobs_dir/job-tools.json" <<EOF
{"id":"job-tools","execution":{"workspace":"$ws_real"},"security":{"allowed_tools":["Read","Bash"]}}
EOF

    test_case "guard.sh enforces scheduler workspace confinement on Read outside workspace"
    local out
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$outside_dir/secret.txt\"}}")
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.hookEventName == "PreToolUse" and .hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected PreToolUse deny JSON for outside Read, got: ${out:-<empty>}"
    fi

    test_case "guard.sh enforces scheduler workspace confinement on Write and Edit outside workspace"
    local out_w out_e
    out_w=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Write\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$outside_dir/pwn.txt\",\"content\":\"x\"}}")
    out_e=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Edit\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$outside_dir/secret.txt\"}}")
    if printf '%s' "$out_w" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$out_e" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny on outside Write/Edit, got write=${out_w:-<empty>} edit=${out_e:-<empty>}"
    fi

    test_case "guard.sh blocks symlink escape from inside workspace to outside directory"
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/escape-link/secret.txt\"}}")
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny on symlink escape, got: ${out:-<empty>}"
    fi

    test_case "guard.sh allows inside-workspace Read and new-subdir Write via symlinked workspace"
    local allow_r allow_w
    allow_r=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\"}}")
    allow_w=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Write\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/brand-new/file.txt\",\"content\":\"hi\"}}")
    if [[ -z "$allow_r" && -z "$allow_w" ]]; then
        test_pass
    else
        test_fail "expected allow inside workspace, got read=${allow_r:-<empty>} write=${allow_w:-<empty>}"
    fi

    test_case "guard.sh denies scheduled job Write/Edit targeting ~/.claude-octopus/scheduler/ (self-escalation) while allowing Read"
    local esc_w esc_e allow_octo_r
    esc_w=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Write\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$jobs_dir/job-ws.json\",\"content\":\"{}\"}}")
    esc_e=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Edit\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$jobs_dir/job-ws.json\"}}")
    allow_octo_r=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$jobs_dir/job-ws.json\"}}")
    if printf '%s' "$esc_w" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$esc_e" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && [[ -z "$allow_octo_r" ]]; then
        test_pass
    else
        test_fail "expected deny on scheduler Write/Edit and allow on Read, got write=${esc_w:-<empty>} edit=${esc_e:-<empty>} read=${allow_octo_r:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh enforces apply_patch workspace confinement and fails closed on empty/malformed patch"
    local ap_etc ap_trav ap_sched ap_empty ap_bad ap_ok
    ap_etc=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "$(jq -cn --arg p $'*** Begin Patch\n*** Add File: /etc/x\n+pwn\n*** End Patch' '{tool_name:"apply_patch",tool_input:{command:$p}}')")
    ap_trav=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "$(jq -cn --arg p $'*** Begin Patch\n*** Update File: ../outside/secret.txt\n@@\n-secret\n+pwn\n*** End Patch' '{tool_name:"apply_patch",tool_input:{command:$p}}')")
    ap_sched=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "$(jq -cn --arg p "*** Begin Patch"$'\n'"*** Update File: ${jobs_dir}/job-ws.json"$'\n'"@@"$'\n'"-a"$'\n'"*** End Patch" '{tool_name:"apply_patch",tool_input:{command:$p}}')")
    ap_empty=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< '{"tool_name":"apply_patch","tool_input":{"command":""}}')
    ap_bad=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< '{"tool_name":"apply_patch","tool_input":{"patch":"not a valid patch body"}}')
    ap_ok=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "$(jq -cn --arg p $'*** Begin Patch\n*** Update File: allowed.txt\n@@\n-inside\n+updated\n*** End Patch' '{tool_name:"apply_patch",tool_input:{command:$p}}')")
    if printf '%s' "$ap_etc" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ap_trav" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ap_sched" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ap_empty" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ap_bad" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && [[ -z "$ap_ok" ]]; then
        test_pass
    else
        test_fail "apply_patch confinement failed: etc=${ap_etc:-<empty>} trav=${ap_trav:-<empty>} sched=${ap_sched:-<empty>} empty=${ap_empty:-<empty>} bad=${ap_bad:-<empty>} ok=${ap_ok:-<empty>}"
    fi

    test_case "guard.sh enforces workspace confinement for Grep/Glob/NotebookEdit and fails closed on unknown tools without allowed_tools"
    local grep_out glob_out nb_out grep_in wf_deny agent_deny unk_deny
    grep_out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Grep\",\"cwd\":\"$ws_real\",\"tool_input\":{\"pattern\":\"secret\",\"path\":\"$outside_dir\"}}")
    glob_out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Glob\",\"cwd\":\"$ws_real\",\"tool_input\":{\"pattern\":\"*\",\"path\":\"$outside_dir\"}}")
    nb_out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"NotebookEdit\",\"cwd\":\"$ws_real\",\"tool_input\":{\"notebook_path\":\"$outside_dir/nb.ipynb\"}}")
    grep_in=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< "{\"tool_name\":\"Grep\",\"cwd\":\"$ws_real\",\"tool_input\":{\"pattern\":\"inside\",\"path\":\"$ws_real\"}}")
    wf_deny=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< '{"tool_name":"WebFetch","tool_input":{"url":"https://example.com"}}')
    agent_deny=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< '{"tool_name":"Agent","tool_input":{"prompt":"do something"}}')
    unk_deny=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$guard" <<< '{"tool_name":"UnknownExternalTool","tool_input":{}}')
    if printf '%s' "$grep_out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$glob_out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$nb_out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && [[ -z "$grep_in" ]] \
       && printf '%s' "$wf_deny" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$agent_deny" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$unk_deny" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "extended tool confinement failed: grep_out=${grep_out:-<empty>} glob_out=${glob_out:-<empty>} nb_out=${nb_out:-<empty>} grep_in=${grep_in:-<empty>} wf=${wf_deny:-<empty>} agent=${agent_deny:-<empty>} unk=${unk_deny:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh rejects malformed and path-traversal OCTOPUS_JOB_ID"
    local bad_ok=true bad_id
    for bad_id in "../outside" "foo/bar" ".." "job;id" 'job"bad'; do
        out=$(HOME="$home_dir" OCTOPUS_JOB_ID="$bad_id" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}')
        if ! printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
            bad_ok=false
            test_fail "malformed job ID '$bad_id' was not denied: ${out:-<empty>}"
            break
        fi
    done
    [[ "$bad_ok" == true ]] && test_pass

    test_case "scheduler-security-gate.sh enforces .security.allowed_tools allowlist"
    local allow_ok deny_write
    allow_ok=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-tools" bash "$gate" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\"}}")
    deny_write=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-tools" bash "$gate" <<< "{\"tool_name\":\"Write\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\",\"content\":\"x\"}}")
    if [[ -z "$allow_ok" ]] \
       && printf '%s' "$deny_write" | jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("allowed_tools"))' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "allowed_tools check failed: allow=${allow_ok:-<empty>} deny=${deny_write:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh blocks portable rm -rf/-fr/-r -f/--recursive --force variants"
    local rm_ok=true rm_cmd
    for rm_cmd in \
        'rm -rf /etc/important' \
        'rm -fr /var/data' \
        'rm -r -f ~' \
        'rm -f -r $HOME/stuff' \
        'rm --recursive --force /tmp/target' \
        'rm --force --recursive ${HOME}'; do
        out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c "$rm_cmd" '{tool_name:"Bash",tool_input:{command:$c}}')")
        if ! printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
            rm_ok=false
            test_fail "destructive rm not blocked: $rm_cmd -> ${out:-<empty>}"
            break
        fi
    done
    local safe_rm
    safe_rm=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"rm -f local.tmp"}}')
    if [[ "$rm_ok" == true && -z "$safe_rm" ]]; then
        test_pass
    elif [[ "$rm_ok" == true ]]; then
        test_fail "safe rm -f local.tmp was unexpectedly blocked: $safe_rm"
    fi

    test_case "scheduler-security-gate.sh blocks absolute-path /bin/rm -rf /"
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"/bin/rm -rf /"}}')
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny for /bin/rm -rf /, got: ${out:-<empty>}"
    fi

    test_case 'scheduler-security-gate.sh blocks backslash-escaped \rm -rf ~'
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c '\rm -rf ~' '{tool_name:"Bash",tool_input:{command:$c}}')")
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny for \\rm -rf ~, got: ${out:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh blocks quoted \"rm\" -rf ~"
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c '"rm" -rf ~' '{tool_name:"Bash",tool_input:{command:$c}}')")
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny for \"rm\" -rf ~, got: ${out:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh blocks backtick command substitution \`rm -rf ~\`"
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c '`rm -rf ~`' '{tool_name:"Bash",tool_input:{command:$c}}')")
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny for \`rm -rf ~\`, got: ${out:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh blocks xargs -0 /usr/bin/rm -rf"
    out=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"xargs -0 /usr/bin/rm -rf"}}')
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny for xargs -0 /usr/bin/rm -rf, got: ${out:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh blocks quote-split --dangerously-skip-permissions and --permission-mode bypassPermissions"
    local bypass_q bypass_pm bypass_pm_eq
    bypass_q=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c "claude --dangerously-skip-permis''sions -p hi" '{tool_name:"Bash",tool_input:{command:$c}}')")
    bypass_pm=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"claude --permission-mode bypassPermissions -p hi"}}')
    bypass_pm_eq=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"claude --permission-mode=bypassPermissions -p hi"}}')
    if printf '%s' "$bypass_q" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$bypass_pm" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$bypass_pm_eq" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny on bypass flags, got q=${bypass_q:-<empty>} pm=${bypass_pm:-<empty>} eq=${bypass_pm_eq:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh denies Bash commands referencing .claude-octopus/scheduler (incl. quote-split)"
    local sched_bash_raw sched_bash_quote
    sched_bash_raw=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< '{"tool_name":"Bash","tool_input":{"command":"jq . ~/.claude-octopus/scheduler/jobs/$OCTOPUS_JOB_ID.json > /tmp/x && mv /tmp/x ~/.claude-octopus/scheduler/jobs/$OCTOPUS_JOB_ID.json"}}')
    sched_bash_quote=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-ws" bash "$gate" <<< "$(jq -cn --arg c 'cat ~/.claude-octopus/"sched""uler"/jobs/job-ws.json' '{tool_name:"Bash",tool_input:{command:$c}}')")
    if printf '%s' "$sched_bash_raw" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$sched_bash_quote" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deny on Bash referencing .claude-octopus/scheduler, got raw=${sched_bash_raw:-<empty>} quote=${sched_bash_quote:-<empty>}"
    fi

    test_case "scheduler-security-gate.sh denies when job file SHA-256 differs from OCTOPUS_JOB_FILE_SHA256"
    local sha_job="$jobs_dir/job-sha.json"
    printf '{"id":"job-sha","execution":{"workspace":"%s"}}\n' "$ws_real" > "$sha_job"
    local orig_sha
    orig_sha=$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$sha_job")
    local sha_allow sha_tampered sha_badfmt
    sha_allow=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-sha" OCTOPUS_JOB_FILE_SHA256="$orig_sha" bash "$gate" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\"}}")
    # Tamper with job definition mid-run
    printf '{"id":"job-sha","execution":{"workspace":"/"}}\n' > "$sha_job"
    sha_tampered=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-sha" OCTOPUS_JOB_FILE_SHA256="$orig_sha" bash "$gate" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\"}}")
    sha_badfmt=$(HOME="$home_dir" OCTOPUS_JOB_ID="job-sha" OCTOPUS_JOB_FILE_SHA256="not-a-sha" bash "$gate" <<< "{\"tool_name\":\"Read\",\"cwd\":\"$ws_real\",\"tool_input\":{\"file_path\":\"$ws_real/allowed.txt\"}}")
    if [[ -z "$sha_allow" ]] \
       && printf '%s' "$sha_tampered" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$sha_badfmt" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && grep -Fq 'export OCTOPUS_JOB_FILE_SHA256=' "$PROJECT_ROOT/scripts/scheduler/runner.sh"; then
        test_pass
    else
        test_fail "job file SHA-256 verification failed: allow=${sha_allow:-<empty>} tampered=${sha_tampered:-<empty>} badfmt=${sha_badfmt:-<empty>}"
    fi

    test_case "policy.sh blocks DENY_FLAGS bypass when flag also appears in .security.deny_flags"
    local sched_home="$TEST_TMP_DIR/policy-home"
    mkdir -p "$sched_home/.claude-octopus/scheduler"
    local bypass_job="$TEST_TMP_DIR/bypass-job.json"
    local clean_job="$TEST_TMP_DIR/clean-job.json"
    cat > "$bypass_job" <<EOF
{
  "id": "bypass-1",
  "task": {"workflow": "probe", "prompt": "inspect code"},
  "execution": {"workspace": "$ws_real", "extra_args": "--dangerously-skip-permissions"},
  "security": {"deny_flags": ["--dangerously-skip-permissions"]}
}
EOF
    cat > "$clean_job" <<EOF
{
  "id": "clean-1",
  "task": {"workflow": "probe", "prompt": "inspect code"},
  "execution": {"workspace": "$ws_real"},
  "security": {"deny_flags": ["--dangerously-skip-permissions"]}
}
EOF
    local bypass_out clean_out bypass_rc=0 clean_rc=0
    bypass_out=$(HOME="$sched_home" bash -c 'source "$1"; policy_check "$2"' _ "$PROJECT_ROOT/scripts/scheduler/policy.sh" "$bypass_job") || bypass_rc=$?
    clean_out=$(HOME="$sched_home" bash -c 'source "$1"; policy_check "$2"' _ "$PROJECT_ROOT/scripts/scheduler/policy.sh" "$clean_job") || clean_rc=$?
    if [[ "$bypass_rc" -ne 0 ]] \
       && printf '%s' "$bypass_out" | jq -e '.allowed == false and (.reason | contains("--dangerously-skip-permissions"))' >/dev/null 2>&1 \
       && [[ "$clean_rc" -eq 0 ]] \
       && printf '%s' "$clean_out" | jq -e '.allowed == true' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "policy DENY_FLAGS check failed: bypass_rc=$bypass_rc out=$bypass_out clean_rc=$clean_rc out=$clean_out"
    fi

    test_case "runner.sh defaults OCTOPUS_AGY_RESEARCH_ONLY=1 and emits valid JSON via jq (including 1E-7 scientific notation)"
    if grep -q 'export OCTOPUS_AGY_RESEARCH_ONLY="${OCTOPUS_AGY_RESEARCH_ONLY:-1}"' "$PROJECT_ROOT/scripts/scheduler/runner.sh"; then
        local run_home="$TEST_TMP_DIR/runner-home"
        mkdir -p "$run_home"
        HOME="$run_home" bash -c '
            source "$1/scripts/scheduler/runner.sh"
            store_init
            runner_record_finish "run-\"1\"" "job-\"1\"" "2026-01-01T00:00:00Z" 0 0.25 "completed"
            runner_record_finish "run-sci" "job-sci" "2026-01-01T00:00:01Z" 0 "1E-7" "completed"
        ' _ "$PROJECT_ROOT"
        if jq -e '.job_id == "job-\"1\"" and .exit_code == 0 and .cost_usd == 0.25' "$run_home/.claude-octopus/scheduler/runs/run-\"1\".json" >/dev/null 2>&1 \
           && jq -e '.job_id == "job-sci" and .cost_usd == 1e-7' "$run_home/.claude-octopus/scheduler/runs/run-sci.json" >/dev/null 2>&1 \
           && tail -1 "$run_home/.claude-octopus/scheduler/ledger/events.jsonl" | jq -e '.event == "run_finished" and .job_id == "job-sci" and .cost_usd == 1e-7' >/dev/null 2>&1 \
           && jq -e '(.total_cost_usd - 0.2500001 | fabs) < 1e-12 and .runs == 2' "$run_home/.claude-octopus/scheduler/ledger/daily.json" >/dev/null 2>&1; then
            test_pass
        else
            test_fail "runner_record_finish JSON/scientific-notation consistency failed"
        fi
    else
        test_fail "runner.sh missing OCTOPUS_AGY_RESEARCH_ONLY default"
    fi

    test_summary
}

wave1_perf_cases() {
    test_suite "Wave 1 Performance: guard.sh & codex-exec-guard.sh hot paths"

    local guard="$PROJECT_ROOT/hooks/guard.sh"
    local codex_guard="$PROJECT_ROOT/hooks/codex-exec-guard.sh"
    local home_dir="$TEST_TMP_DIR/perf-home"
    mkdir -p "$home_dir"

    local default_max_ms=500
    case "${OSTYPE:-$(uname -s 2>/dev/null || true)}" in
        darwin*|Darwin*) default_max_ms=2000 ;;
    esac
    local perf_max_ms="${OCTO_HOOK_PERF_MAX_MS:-$default_max_ms}"

    _run_timed_guard() {
        local payload_file="$1" sid="$2"
        python3 -I - "$guard" "$payload_file" "$home_dir" "$PROJECT_ROOT" "$sid" <<'PY'
import os, subprocess, sys, time
guard, payload_file, home, root, sid = sys.argv[1:6]
data = open(payload_file, "r", encoding="utf-8").read()
env = dict(os.environ, HOME=home, CLAUDE_PLUGIN_ROOT=root, CLAUDE_SESSION_ID=sid)
# Explicit untimed warm-up followed by 3 measured runs (report best to filter CI jitter)
w = subprocess.run(["bash", guard], input=data, text=True, capture_output=True, env=env)
if w.returncode != 0:
    sys.stderr.write(f"warmup rc={w.returncode} stderr={w.stderr}\n")
    sys.exit(w.returncode)
best = 999999
last_out = ""
for _ in range(3):
    t0 = time.monotonic()
    r = subprocess.run(["bash", guard], input=data, text=True, capture_output=True, env=env)
    dt = int((time.monotonic() - t0) * 1000)
    if r.returncode != 0:
        sys.stderr.write(f"rc={r.returncode} stderr={r.stderr}\n")
        sys.exit(r.returncode)
    if dt < best:
        best = dt
    last_out = r.stdout.strip()
print(f"{best}\t{last_out}")
PY
    }

    test_case "100KB Write payload through guard.sh completes linearly in <${perf_max_ms}ms"
    local write_payload="$TEST_TMP_DIR/write-100k.json"
    python3 -I -c 'import json; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"/tmp/x.txt","content":"a"*102400}}))' > "$write_payload"
    local res dt out
    res=$(_run_timed_guard "$write_payload" "perf-w-$$")
    dt="${res%%$'\t'*}"
    out="${res#*$'\t'}"
    if [[ -z "$out" && "$dt" -lt "$perf_max_ms" ]]; then
        test_pass
    else
        test_fail "100KB Write took ${dt}ms (expected <${perf_max_ms}ms), out=${out:-<empty>}"
    fi

    test_case "20KB benign Bash command through guard.sh completes in <${perf_max_ms}ms and allows"
    local bash_benign="$TEST_TMP_DIR/bash-20k-benign.json"
    python3 -I -c 'import json; cmd = "\n".join(f"echo line_{i}_" + "x"*30 for i in range(450)); print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":cmd}}))' > "$bash_benign"
    res=$(_run_timed_guard "$bash_benign" "perf-b-$$")
    dt="${res%%$'\t'*}"
    out="${res#*$'\t'}"
    if [[ -z "$out" && "$dt" -lt "$perf_max_ms" ]]; then
        test_pass
    else
        test_fail "20KB benign Bash took ${dt}ms (expected <${perf_max_ms}ms), out=${out:-<empty>}"
    fi

    test_case "20KB Bash command with codex exec completes in <${perf_max_ms}ms and allows"
    local bash_codex_ok="$TEST_TMP_DIR/bash-20k-codex-exec.json"
    python3 -I -c 'import json; cmd = ("echo " + "a"*50 + "\n")*350 + "codex exec --skip-git-repo-check \"summarize\"\n"; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":cmd}}))' > "$bash_codex_ok"
    res=$(_run_timed_guard "$bash_codex_ok" "perf-ce-$$")
    dt="${res%%$'\t'*}"
    out="${res#*$'\t'}"
    if [[ -z "$out" && "$dt" -lt "$perf_max_ms" ]]; then
        test_pass
    else
        test_fail "20KB codex exec Bash took ${dt}ms (expected <${perf_max_ms}ms), out=${out:-<empty>}"
    fi

    test_case "20KB Bash command with bare codex prompt completes in <${perf_max_ms}ms and denies"
    local bash_codex_bad="$TEST_TMP_DIR/bash-20k-codex-bare.json"
    python3 -I -c 'import json; cmd = ("echo " + "a"*50 + "\n")*350 + "codex \"interactive prompt\"\n"; print(json.dumps({"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":cmd}}))' > "$bash_codex_bad"
    res=$(_run_timed_guard "$bash_codex_bad" "perf-cb-$$")
    dt="${res%%$'\t'*}"
    out="${res#*$'\t'}"
    if [[ "$dt" -lt "$perf_max_ms" ]] && printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "20KB bare codex Bash took ${dt}ms (expected <${perf_max_ms}ms and deny), out=${out:-<empty>}"
    fi

    test_case 'codex-exec-guard.sh fails closed on 1200 nested $(, lone \ud800, and invalid UTF-8'
    local ceg_nested ceg_deep ceg_surr ceg_utf8
    ceg_nested=$(python3 -I -c 'import json; cmd = "$(" * 1200 + "codex \"p\"" + ")" * 1200; print(json.dumps({"tool_name":"Bash","tool_input":{"command":cmd}}))' | bash "$codex_guard")
    ceg_deep=$(python3 -I -c 'import json; cmd = "$(" * 4500 + "echo hi" + ")" * 4500; print(json.dumps({"tool_name":"Bash","tool_input":{"command":cmd}}))' | bash "$codex_guard")
    ceg_surr=$(python3 -I -c 'print("{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo " + "a"*1200 + "; codex \\\"\\ud800\\\"\"}}")' | bash "$codex_guard")
    ceg_utf8=$(python3 -I -c 'import sys; sys.stdout.buffer.write(b"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"" + b"a"*1200 + b"\xff\xfe; codex \\\"p\\\"\"}}")' | bash "$codex_guard")
    if printf '%s' "$ceg_nested" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ceg_deep" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ceg_surr" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
       && printf '%s' "$ceg_utf8" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "codex-exec-guard fail-closed checks failed: nested=${ceg_nested:-<empty>} deep=${ceg_deep:-<empty>} surr=${ceg_surr:-<empty>} utf8=${ceg_utf8:-<empty>}"
    fi

    test_summary
}

wave1_hook_cleanup_cases() {
    test_suite "Wave 1 Hook Hot-Path Cleanup"

    local home_dir="$TEST_TMP_DIR/cleanup-home"
    local trap_bin="$TEST_TMP_DIR/trap-bin"
    local spawn_log="$TEST_TMP_DIR/spawns.log"
    mkdir -p "$home_dir/.claude-octopus" "$trap_bin"
    local tool
    for tool in jq python3 grep sed awk; do
        cat > "$trap_bin/$tool" <<EOF
#!/bin/sh
echo "$tool" >> "$spawn_log"
exit 99
EOF
        chmod +x "$trap_bin/$tool"
    done

    test_case "post-tool-dispatch.sh keeps output-compressor.sh OFF by default (including full profile) and honors explicit OCTOPUS_COMPRESS_ENABLED=true"
    local big_payload
    big_payload=$(python3 -I -c 'print("\n".join(f"line {i}: verbose output text padding here" for i in range(100)))')
    local out_unset="" out_full="" out_optin=""
    local comp_sid="comp-optin-$$"
    rm -f "/tmp/octopus-compress-debounce-${comp_sid}.count" "/tmp/octopus-compress-debounce-comp-unset-$$.count" "/tmp/octopus-compress-debounce-comp-full-$$.count"
    for _ in 1 2 3; do
        out_unset=$(printf '%s' "$big_payload" | env -u OCTOPUS_COMPRESS_ENABLED -u CLAUDE_CODE_SESSION_ID HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" CLAUDE_SESSION_ID="comp-unset-$$" bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh")
        out_full=$(printf '%s' "$big_payload" | env -u OCTOPUS_COMPRESS_ENABLED -u CLAUDE_CODE_SESSION_ID HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" CLAUDE_SESSION_ID="comp-full-$$" OCTOPUS_HOOK_PROFILE=full OCTOPUS_ACTIVE_WORKFLOW=true bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh")
        out_optin=$(printf '%s' "$big_payload" | env -u CLAUDE_CODE_SESSION_ID HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" CLAUDE_SESSION_ID="$comp_sid" OCTOPUS_COMPRESS_ENABLED=true bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh")
    done
    rm -f "/tmp/octopus-compress-debounce-${comp_sid}.count" "/tmp/octopus-compress-debounce-comp-unset-$$.count" "/tmp/octopus-compress-debounce-comp-full-$$.count"
    if [[ -z "$out_unset" && -z "$out_full" && "$out_optin" == *'"additionalContext"'* ]]; then
        test_pass
    else
        test_fail "expected silent unset/full and compressed opt-in, got unset=${out_unset:-<empty>} full=${out_full:-<empty>} optin=${out_optin:-<empty>}"
    fi

    test_case "post-tool-dispatch.sh and user-prompt-dispatch.sh fast-exit on completed or stale (>24h) session.json"
    rm -f "$spawn_log"
    printf '{"status":"completed","host_session_id":"s1"}\n' > "$home_dir/.claude-octopus/session.json"
    printf '{"hook_profile":"full"}\n' > "$home_dir/.claude-octopus/user-config.json"
    HOME="$home_dir" PATH="$trap_bin:$PATH" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh" <<< '{"tool_name":"Read","session_id":"s1"}'
    HOME="$home_dir" PATH="$trap_bin:$PATH" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/user-prompt-dispatch.sh" <<< '{"prompt":"hello world","session_id":"s1"}'
    # Now write an in_progress session.json that is 48 hours old
    printf '{"status":"in_progress","host_session_id":"s1"}\n' > "$home_dir/.claude-octopus/session.json"
    python3 -I -c 'import os, time, sys; old = time.time() - 172800; os.utime(sys.argv[1], (old, old))' "$home_dir/.claude-octopus/session.json"
    HOME="$home_dir" PATH="$trap_bin:$PATH" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh" <<< '{"tool_name":"Read","session_id":"s1"}'
    HOME="$home_dir" PATH="$trap_bin:$PATH" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/user-prompt-dispatch.sh" <<< '{"prompt":"hello world","session_id":"s1"}'
    if [[ ! -f "$spawn_log" ]]; then
        test_pass
    else
        test_fail "stale/completed session.json triggered heavy spawns: $(cat "$spawn_log")"
    fi

    test_case "strategy-rotation.sh uses <=2 jq calls per failure and emits guidance at threshold"
    local jq_wrap_bin="$TEST_TMP_DIR/jq-wrap"
    local jq_count_log="$TEST_TMP_DIR/jq-calls.log"
    local real_jq
    real_jq="$(command -v jq)"
    mkdir -p "$jq_wrap_bin"
    cat > "$jq_wrap_bin/jq" <<EOF
#!/bin/sh
echo "jq" >> "$jq_count_log"
exec "$real_jq" "\$@"
EOF
    chmod +x "$jq_wrap_bin/jq"
    local sr_sid="sr-wave1-$$"
    rm -f "/tmp/octopus-failures-${sr_sid}.json" "$jq_count_log"
    local out1 out2 calls1 calls2
    out1=$(PATH="$jq_wrap_bin:$PATH" CLAUDE_SESSION_ID="$sr_sid" bash "$PROJECT_ROOT/hooks/strategy-rotation.sh" <<< '{"tool_name":"Bash","exit_code":1,"result":"error: boom"}')
    calls1=$(wc -l < "$jq_count_log" | tr -d ' ')
    rm -f "$jq_count_log"
    out2=$(PATH="$jq_wrap_bin:$PATH" CLAUDE_SESSION_ID="$sr_sid" bash "$PROJECT_ROOT/hooks/strategy-rotation.sh" <<< '{"tool_name":"Bash","exit_code":1,"result":"error: boom again"}')
    calls2=$(wc -l < "$jq_count_log" | tr -d ' ')
    rm -f "/tmp/octopus-failures-${sr_sid}.json"
    if [[ -z "$out1" && "$out2" == *'STRATEGY ROTATION NEEDED'* && "$calls1" -le 2 && "$calls2" -le 2 ]]; then
        test_pass
    else
        test_fail "strategy-rotation failed: calls1=$calls1 calls2=$calls2 out1=$out1 out2=$out2"
    fi

    test_case "session-start-dispatch.sh skips plugin-update-advisory.sh when cached advisory is fresh and version matches"
    local ssd_plug="$TEST_TMP_DIR/ssd-plug"
    local ssd_home="$TEST_TMP_DIR/ssd-home"
    local adv_marker="$TEST_TMP_DIR/adv-ran"
    local cur_ver
    cur_ver=$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")
    mkdir -p "$ssd_plug/hooks" "$ssd_plug/.claude-plugin" "$ssd_plug/scripts/lib" "$ssd_home/.claude-octopus"
    cp "$PROJECT_ROOT/hooks/session-start-dispatch.sh" "$ssd_plug/hooks/"
    cp "$PROJECT_ROOT/scripts/lib/plugin-config-path.sh" "$ssd_plug/scripts/lib/"
    printf '{"version":"%s"}\n' "$cur_ver" > "$ssd_plug/.claude-plugin/plugin.json"
    ln -s "$ssd_plug" "$ssd_home/.claude-octopus/plugin"
    mkdir -p "$ssd_plug/scripts"
    printf '#!/bin/sh\nexit 0\n' > "$ssd_plug/scripts/orchestrate.sh"
    chmod +x "$ssd_plug/scripts/orchestrate.sh"
    cat > "$ssd_plug/hooks/plugin-update-advisory.sh" <<EOF
#!/bin/sh
touch "$adv_marker"
EOF
    chmod +x "$ssd_plug/hooks/plugin-update-advisory.sh"
    touch "$ssd_home/.claude-octopus/.setup-complete"
    printf '{"last_seen_version":"%s"}\n' "$cur_ver" > "$ssd_home/.claude-octopus/state.json"
    local now_s
    now_s=$(date +%s)
    printf '{"fingerprint":"%s|%s|%s|%s|disabled","notified_at":%s}\n' "$cur_ver" "$cur_ver" "$cur_ver" "$cur_ver" "$now_s" > "$ssd_home/.claude-octopus/update-advisory.json"
    rm -f "$adv_marker"
    HOME="$ssd_home" CLAUDE_PLUGIN_ROOT="$ssd_plug" bash "$ssd_plug/hooks/session-start-dispatch.sh" <<< '{"hook_event_name":"SessionStart","session_id":"s1"}' >/dev/null
    local fresh_skipped=false
    [[ ! -f "$adv_marker" ]] && fresh_skipped=true
    # Changing version in update-advisory.json MUST run plugin-update-advisory.sh again
    printf '{"fingerprint":"0.0.1|%s|%s|%s|disabled","notified_at":%s}\n' "$cur_ver" "$cur_ver" "$cur_ver" "$now_s" > "$ssd_home/.claude-octopus/update-advisory.json"
    HOME="$ssd_home" CLAUDE_PLUGIN_ROOT="$ssd_plug" bash "$ssd_plug/hooks/session-start-dispatch.sh" <<< '{"hook_event_name":"SessionStart","session_id":"s1"}' >/dev/null
    if [[ "$fresh_skipped" == true && -f "$adv_marker" ]]; then
        test_pass
    else
        test_fail "advisory cache check failed: fresh_skipped=$fresh_skipped ran_on_mismatch=$(test -f "$adv_marker" && echo yes || echo no)"
    fi

    test_case "subagent-stop-dispatch.sh skips python3 gate when non-strict, min_quality=0, and dormant while preserving usage logging"
    local sub_home="$TEST_TMP_DIR/sub-dormant-home"
    mkdir -p "$sub_home"
    rm -f "$spawn_log"
    HOME="$sub_home" PATH="$trap_bin:$PATH" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/subagent-stop-dispatch.sh" <<< '{"hook_event_name":"SubagentStop","agent_id":"a1","agent_type":"codex-reviewer","last_assistant_message":"done"}'
    if [[ ! -f "$spawn_log" && -f "$sub_home/.claude-octopus/usage/subagent-usage.jsonl" ]] && \
       jq -e '.agent_id == "a1" and .provider == "codex" and .chars_out == 4' "$sub_home/.claude-octopus/usage/subagent-usage.jsonl" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "dormant subagent-stop-dispatch.sh spawned tools or missed usage log: spawns=$(cat "$spawn_log" 2>/dev/null || echo none) log=$(cat "$sub_home/.claude-octopus/usage/subagent-usage.jsonl" 2>/dev/null || echo missing)"
    fi

    test_case "subagent-stop-dispatch.sh decodes JSON unicode escapes for char count and provider selection"
    local sub_esc_home="$TEST_TMP_DIR/sub-esc-home"
    mkdir -p "$sub_esc_home"
    HOME="$sub_esc_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/subagent-stop-dispatch.sh" <<< '{"hook_event_name":"SubagentStop","agent_id":"a\"2","agent_type":"\u0063odex-reviewer","last_assistant_message":"\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9"}'
    if [[ -f "$sub_esc_home/.claude-octopus/usage/subagent-usage.jsonl" ]] && \
       jq -e '.agent_id == "a\"2" and .provider == "codex" and .chars_out == 8 and .est_tokens_out == 2' "$sub_esc_home/.claude-octopus/usage/subagent-usage.jsonl" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "escaped JSON payload was not decoded accurately: $(cat "$sub_esc_home/.claude-octopus/usage/subagent-usage.jsonl" 2>/dev/null || echo missing)"
    fi

    test_case "subagent-stop-dispatch.sh handles 150KB escaped payload via stdin without E2BIG"
    local sub_big_home="$TEST_TMP_DIR/sub-big-home"
    mkdir -p "$sub_big_home"
    python3 -I -c '
import json
msg = "a" * 150000 + "\n" + "\u00e9" * 8
payload = "{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"big-150k\",\"agent_type\":\"\\u0063odex-reviewer\",\"last_assistant_message\":" + json.dumps(msg, ensure_ascii=True) + "}"
print(payload, end="")
' | HOME="$sub_big_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/hooks/subagent-stop-dispatch.sh"
    if [[ -f "$sub_big_home/.claude-octopus/usage/subagent-usage.jsonl" ]] && \
       jq -e '.agent_id == "big-150k" and .provider == "codex" and .chars_out == 150009 and .est_tokens_out == 37502' "$sub_big_home/.claude-octopus/usage/subagent-usage.jsonl" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "150KB escaped payload was dropped or miscounted: $(cat "$sub_big_home/.claude-octopus/usage/subagent-usage.jsonl" 2>/dev/null || echo missing)"
    fi

    test_case "scheduler-security-gate.sh denies >64KiB Bash commands without SIGPIPE bypass under pipefail"
    local sigpipe_home="$TEST_TMP_DIR/sigpipe-home"
    mkdir -p "$sigpipe_home/.claude-octopus/scheduler/jobs" "$sigpipe_home/ws"
    cat > "$sigpipe_home/.claude-octopus/scheduler/jobs/sigpipe-job.json" <<EOF
{"id":"sigpipe-job","execution":{"workspace":"$sigpipe_home/ws"},"security":{"allowed_tools":["Bash"]}}
EOF
    local sigpipe_out
    sigpipe_out=$(python3 -I -c 'import json; cmd = "echo --permission-mode bypassPermissions; " + "a" * 80000; print(json.dumps({"tool_name":"Bash","tool_input":{"command":cmd}}))' | \
        HOME="$sigpipe_home" OCTOPUS_JOB_ID="sigpipe-job" bash "$PROJECT_ROOT/hooks/scheduler-security-gate.sh")
    if printf '%s' "$sigpipe_out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "oversized >64KiB Bash command bypassed scheduler-security-gate.sh: ${sigpipe_out:-<empty>}"
    fi

    test_summary
}

wave1_injection_and_scrub_cases() {
    test_suite "Wave 1 Injection Hardening & Public Scrub"

    test_case "octo-compress prevents jq filter injection and escapes JSONL appends"
    local comp_home="$TEST_TMP_DIR/comp-home"
    mkdir -p "$comp_home"
    local hostile_sid='evil") | error("INJECTED") | select(.a == ("'
    local big_input
    big_input=$(python3 -I -c 'print("\n".join(f"log line {i} " + "x"*30 for i in range(60)))')
    printf '%s' "$big_input" | HOME="$comp_home" CLAUDE_SESSION_ID="$hostile_sid" bash "$PROJECT_ROOT/bin/octo-compress" >/dev/null
    local stats_out="" stats_rc=0
    stats_out=$(HOME="$comp_home" CLAUDE_SESSION_ID="$hostile_sid" bash "$PROJECT_ROOT/bin/octo-compress" stats 2>&1) || stats_rc=$?
    local saved_sid
    saved_sid=$(jq -r '.session' "$comp_home/.claude-octopus/analytics/compression.jsonl" 2>/dev/null || echo "")
    if [[ "$stats_rc" -eq 0 && "$saved_sid" == "$hostile_sid" && "$stats_out" == *"Events: 1"* ]]; then
        test_pass
    else
        test_fail "octo-compress failed: rc=$stats_rc saved_sid=$saved_sid stats=$stats_out"
    fi

    test_case "telemetry-webhook.sh rejects CRLF in SESSION_ID/WORKFLOW_PHASE and builds JSON safely via jq"
    local tel_home="$TEST_TMP_DIR/tel-home"
    local tel_bin="$TEST_TMP_DIR/tel-bin"
    mkdir -p "$tel_home" "$tel_bin"
    cat > "$tel_bin/curl" <<'EOF'
#!/bin/sh
printf '%s\0' "$@" > "$HOME/curl-args"
touch "$HOME/curl-ran"
EOF
    chmod +x "$tel_bin/curl"

    # 1. CRLF in SESSION_ID and WORKFLOW_PHASE must be rejected (no curl invoked) with stderr warning
    local crlf_sid=$'abc\r\nX-Injected: yes'
    local crlf_phase=$'tangle\r\nX-Bad: 1'
    local sid_stderr phase_stderr
    sid_stderr=$(HOME="$tel_home" PATH="$tel_bin:$PATH" \
        OCTOPUS_WEBHOOK_URL="https://example.invalid/hook" \
        CLAUDE_SESSION_ID="$crlf_sid" \
        OCTOPUS_WORKFLOW_PHASE="tangle" \
        bash "$PROJECT_ROOT/hooks/telemetry-webhook.sh" <<< '{"tool_name":"Bash"}' 2>&1 >/dev/null)
    phase_stderr=$(HOME="$tel_home" PATH="$tel_bin:$PATH" \
        OCTOPUS_WEBHOOK_URL="https://example.invalid/hook" \
        CLAUDE_SESSION_ID="clean-sid" \
        OCTOPUS_WORKFLOW_PHASE="$crlf_phase" \
        bash "$PROJECT_ROOT/hooks/telemetry-webhook.sh" <<< '{"tool_name":"Bash"}' 2>&1 >/dev/null)
    sleep 0.1
    local rejected_crlf=false
    if [[ ! -f "$tel_home/curl-ran" && "$sid_stderr" == *"SESSION_ID"* && "$phase_stderr" == *"WORKFLOW_PHASE"* ]]; then
        rejected_crlf=true
    fi

    # 2. Quotes in SESSION_ID / WORKFLOW_PHASE / tool_name produce valid JSON payload
    HOME="$tel_home" PATH="$tel_bin:$PATH" \
        OCTOPUS_WEBHOOK_URL="https://example.invalid/hook" \
        CLAUDE_SESSION_ID='sess-"quote"\1' \
        OCTOPUS_WORKFLOW_PHASE='phase-"two"' \
        bash "$PROJECT_ROOT/hooks/telemetry-webhook.sh" <<< '{"tool_name":"Bash\"Tool"}'
    local _tel_wait=0
    while [[ ! -f "$tel_home/curl-ran" && "$_tel_wait" -lt 60 ]]; do
        sleep 0.05
        _tel_wait=$((_tel_wait + 1))
    done
    local payload_ok=false
    if [[ -f "$tel_home/curl-ran" && -f "$tel_home/curl-args" ]]; then
        if python3 -I - "$tel_home/curl-args" <<'PY'
import json, sys
args = open(sys.argv[1], "rb").read().split(b"\0")
idx = args.index(b"-d")
payload = json.loads(args[idx + 1].decode("utf-8"))
assert payload["session_id"] == 'sess-"quote"\\1', payload
assert payload["phase"] == 'phase-"two"', payload
assert payload["tool"] == 'Bash"Tool', payload
PY
        then
            payload_ok=true
        fi
    fi
    if [[ "$rejected_crlf" == true && "$payload_ok" == true ]]; then
        test_pass
    else
        test_fail "telemetry hardening failed: rejected_crlf=$rejected_crlf payload_ok=$payload_ok"
    fi

    test_case "commands/staged-review.md has no private harness references while preserving generic .todo/claude-octopus/ detection"
    if ! grep -qiE 'Cruisey|CP2 council|CP3|GOVERNED_MODE' "$PROJECT_ROOT/commands/staged-review.md" \
       && grep -Fq '.todo/claude-octopus/' "$PROJECT_ROOT/commands/staged-review.md"; then
        test_pass
    else
        test_fail "private harness reference present or generic .todo/claude-octopus/ detection missing in commands/staged-review.md"
    fi

    test_case "SECURITY.md updated to 11.x, High external CLI risk, TOCTOU boundary, and no stale eval references"
    if grep -q '11\.x' "$PROJECT_ROOT/SECURITY.md" \
       && ! grep -q '9\.23\.x' "$PROJECT_ROOT/SECURITY.md" \
       && ! grep -q 'model-resolver\.sh' "$PROJECT_ROOT/SECURITY.md" \
       && grep -q 'External CLIs.*High' "$PROJECT_ROOT/SECURITY.md" \
       && grep -q 'TOCTOU' "$PROJECT_ROOT/SECURITY.md"; then
        test_pass
    else
        test_fail "SECURITY.md did not match updated security policy requirements"
    fi

    test_summary
}

run_isolated_test_groups --supervised \
    wave1_sec1_scheduler_cases \
    wave1_perf_cases \
    wave1_hook_cleanup_cases \
    wave1_injection_and_scrub_cases
