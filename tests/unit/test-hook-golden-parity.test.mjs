import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const MANIFEST_PATH = path.join(ROOT, 'hooks', 'claude-hooks.json');
const CORPUS_PATH = path.join(ROOT, 'tests', 'fixtures', 'hook-golden-corpus.json');
const IS_WIN = process.platform === 'win32';

const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, 'utf8'));
const corpus = JSON.parse(fs.readFileSync(CORPUS_PATH, 'utf8'));

const DECISION_RANK = {
    allow: 0,
    ask: 1,
    block: 2,
    deny: 3,
};

function expandTemplate(value, vars) {
    if (typeof value === 'string') {
        let out = value;
        for (const [k, v] of Object.entries(vars)) {
            out = out.split(k).join(v);
        }
        return out;
    }
    if (Array.isArray(value)) {
        return value.map((item) => expandTemplate(item, vars));
    }
    if (value && typeof value === 'object') {
        const result = {};
        for (const [k, v] of Object.entries(value)) {
            result[k] = expandTemplate(v, vars);
        }
        return result;
    }
    return value;
}

function globToRegExp(glob) {
    let re = '^';
    for (let i = 0; i < glob.length; i += 1) {
        const ch = glob[i];
        if (ch === '*') {
            re += '[\\s\\S]*';
        } else if (ch === '?') {
            re += '[\\s\\S]';
        } else if (/[\\^$.+()[\]{}|]/.test(ch)) {
            re += '\\' + ch;
        } else {
            re += ch;
        }
    }
    re += '$';
    return new RegExp(re);
}

function matchesToolMatcher(matcher, toolName) {
    if (!matcher || matcher === '*') {
        return true;
    }
    if (!toolName) {
        return false;
    }
    return new RegExp(`^(?:${matcher})$`).test(toolName);
}

function matchesIfRule(ifRule, toolName, commandText) {
    if (!ifRule) {
        return true;
    }
    const m = /^([A-Za-z0-9_]+)\(([\s\S]*)\)$/.exec(ifRule);
    if (!m) {
        throw new Error(`Unsupported hook if-rule syntax: ${ifRule}`);
    }
    const [, ruleTool, pattern] = m;
    if (toolName !== ruleTool) {
        return false;
    }
    if (typeof commandText !== 'string') {
        return false;
    }
    return globToRegExp(pattern).test(commandText);
}

function entryKey(eventName, matcher, hook) {
    return `${eventName}::${matcher || '*'}::${hook.command}::${hook.if || ''}`;
}

function listAllManifestEntries() {
    const entries = [];
    for (const [eventName, blocks] of Object.entries(manifest.hooks || {})) {
        for (const block of blocks) {
            const matcher = block.matcher || '*';
            for (const hook of block.hooks || []) {
                entries.push({
                    key: entryKey(eventName, matcher, hook),
                    event: eventName,
                    matcher,
                    hook,
                });
            }
        }
    }
    return entries;
}

function selectMatchingEntries(eventName, toolName, commandText) {
    const matched = [];
    const blocks = (manifest.hooks && manifest.hooks[eventName]) || [];
    for (const block of blocks) {
        const matcher = block.matcher || '*';
        if (!matchesToolMatcher(matcher, toolName)) {
            continue;
        }
        for (const hook of block.hooks || []) {
            if (!matchesIfRule(hook.if, toolName, commandText)) {
                continue;
            }
            matched.push({
                key: entryKey(eventName, matcher, hook),
                event: eventName,
                matcher,
                hook,
            });
        }
    }
    return matched;
}

function buildFilteredPath(basePath, hideList, scratchDir) {
    if (!hideList || hideList.length === 0) {
        return basePath;
    }
    const hidden = new Set(hideList.map((name) => name.toLowerCase()));
    const dirs = [];
    let shadowIdx = 0;
    for (const rawDir of basePath.split(path.delimiter)) {
        if (!rawDir || !fs.existsSync(rawDir)) {
            continue;
        }
        let entries;
        try {
            entries = fs.readdirSync(rawDir);
        } catch {
            dirs.push(rawDir);
            continue;
        }
        const needsShadow = entries.some((name) => hidden.has(name.toLowerCase()));
        if (!needsShadow) {
            dirs.push(rawDir);
            continue;
        }
        const shadowDir = path.join(scratchDir, `path-shadow-${shadowIdx++}`);
        fs.mkdirSync(shadowDir, { recursive: true });
        for (const name of entries) {
            if (hidden.has(name.toLowerCase())) {
                continue;
            }
            try {
                fs.symlinkSync(path.join(rawDir, name), path.join(shadowDir, name));
            } catch {
                // Ignore unreadable or race-deleted host entries.
            }
        }
        dirs.push(shadowDir);
    }
    return dirs.join(path.delimiter);
}

function parseHookOutput(stdout) {
    const trimmed = stdout.trim();
    if (!trimmed) {
        return { decision: 'allow', reason: '', additionalContext: '', rawJson: null };
    }
    // Hooks emit a single JSON object or plain advisory lines; try whole stdout, then last JSON line.
    let parsed = null;
    try {
        parsed = JSON.parse(trimmed);
    } catch {
        const lines = trimmed.split('\n').map((l) => l.trim()).filter(Boolean);
        for (let i = lines.length - 1; i >= 0; i -= 1) {
            if (lines[i].startsWith('{') && lines[i].endsWith('}')) {
                try {
                    parsed = JSON.parse(lines[i]);
                    break;
                } catch {
                    // Continue scanning.
                }
            }
        }
    }
    if (!parsed || typeof parsed !== 'object') {
        return { decision: 'allow', reason: '', additionalContext: '', rawJson: null };
    }
    const hso = parsed.hookSpecificOutput && typeof parsed.hookSpecificOutput === 'object'
        ? parsed.hookSpecificOutput
        : null;
    let decision = 'allow';
    let reason = '';
    let additionalContext = '';
    if (hso) {
        if (typeof hso.permissionDecision === 'string') {
            decision = hso.permissionDecision;
        }
        if (typeof hso.permissionDecisionReason === 'string') {
            reason = hso.permissionDecisionReason;
        }
        if (typeof hso.additionalContext === 'string') {
            additionalContext = hso.additionalContext;
        }
    }
    if (decision === 'allow' && typeof parsed.decision === 'string') {
        if (parsed.decision === 'block' || parsed.decision === 'deny' || parsed.decision === 'ask') {
            decision = parsed.decision;
        }
        if (typeof parsed.reason === 'string' && !reason) {
            reason = parsed.reason;
        }
    }
    if (typeof parsed.additionalContext === 'string' && !additionalContext) {
        additionalContext = parsed.additionalContext;
    }
    return { decision, reason, additionalContext, rawJson: parsed };
}

function runCorpusCase(testCase) {
    const baseTmp = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-hook-golden-'));
    const homeDir = path.join(baseTmp, 'home');
    const tmpDir = path.join(baseTmp, 'tmp');
    const workspaceDir = path.join(baseTmp, 'workspace');
    const claudeConfigDir = path.join(homeDir, '.claude');
    const xdgConfig = path.join(baseTmp, 'xdg-config');
    const xdgCache = path.join(baseTmp, 'xdg-cache');
    const xdgState = path.join(baseTmp, 'xdg-state');
    for (const dir of [
        homeDir,
        tmpDir,
        workspaceDir,
        path.join(workspaceDir, 'frozen'),
        path.join(workspaceDir, 'frozen-other'),
        path.join(workspaceDir, 'outside'),
        claudeConfigDir,
        xdgConfig,
        xdgCache,
        xdgState,
    ]) {
        fs.mkdirSync(dir, { recursive: true });
    }
    fs.writeFileSync(path.join(workspaceDir, 'frozen', 'allowed.txt'), 'ok\n');
    fs.writeFileSync(path.join(workspaceDir, 'frozen-other', 'escape.txt'), 'no\n');
    fs.writeFileSync(path.join(workspaceDir, 'outside', 'blocked.txt'), 'no\n');

    const sessionId = `octo-golden-${process.pid}-${crypto.randomBytes(6).toString('hex')}`;
    const vars = {
        $HOME: homeDir,
        $TMP: tmpDir,
        $WORKSPACE: workspaceDir,
        $SESSION_ID: sessionId,
    };

    const cleanupPaths = [baseTmp];
    try {
        const setup = testCase.setup || {};
        if (setup.careful_mode) {
            const stateFile = `/tmp/octopus-careful-${sessionId}.txt`;
            fs.writeFileSync(stateFile, 'on\n', { mode: 0o600 });
            cleanupPaths.push(stateFile);
        }
        if (setup.freeze_dir) {
            const freezeTarget = expandTemplate(setup.freeze_dir, vars);
            const stateFile = `/tmp/octopus-freeze-${sessionId}.txt`;
            fs.writeFileSync(stateFile, `${freezeTarget}\n`, { mode: 0o600 });
            cleanupPaths.push(stateFile);
        }
        if (setup.scheduler_job) {
            const jobsDir = path.join(homeDir, '.claude-octopus', 'scheduler', 'jobs');
            fs.mkdirSync(jobsDir, { recursive: true });
            const jobPayload = {
                id: setup.scheduler_job.id,
                execution: {
                    workspace: expandTemplate(setup.scheduler_job.workspace, vars),
                },
            };
            fs.writeFileSync(
                path.join(jobsDir, `${setup.scheduler_job.id}.json`),
                JSON.stringify(jobPayload) + '\n',
            );
        }
        if (setup.smoke_cache_failed) {
            const octoDir = path.join(homeDir, '.claude-octopus');
            fs.mkdirSync(octoDir, { recursive: true });
            const nowSecs = Math.floor(Date.now() / 1000);
            fs.writeFileSync(
                path.join(octoDir, '.smoke-test-cache'),
                `${nowSecs}\nfailed\n1\n`,
            );
        }
        if (setup.discipline_on) {
            const confDir = path.join(homeDir, '.claude-octopus', 'config');
            fs.mkdirSync(confDir, { recursive: true });
            fs.writeFileSync(path.join(confDir, 'discipline.conf'), 'OCTOPUS_DISCIPLINE=on\n');
        }
        if (setup.post_compact_snapshot) {
            const snapDir = path.join(homeDir, '.claude-octopus', '.octo');
            fs.mkdirSync(snapDir, { recursive: true });
            fs.writeFileSync(
                path.join(snapDir, 'pre-compact-snapshot.json'),
                JSON.stringify(setup.post_compact_snapshot) + '\n',
            );
        }
        if (setup.careful_dotfile) {
            const octoDir = path.join(homeDir, '.claude-octopus');
            fs.mkdirSync(octoDir, { recursive: true });
            fs.writeFileSync(path.join(octoDir, '.careful-mode'), 'on\n');
        }

        const stdinExpanded = testCase.raw_stdin !== undefined
            ? expandTemplate(testCase.raw_stdin, vars)
            : JSON.stringify(expandTemplate(testCase.stdin || {}, vars));
        const commandText = testCase.stdin && testCase.stdin.tool_input && typeof testCase.stdin.tool_input.command === 'string'
            ? expandTemplate(testCase.stdin.tool_input.command, vars)
            : undefined;

        const matched = selectMatchingEntries(testCase.event, testCase.tool_name, commandText);
        assert.ok(matched.length > 0, `Case ${testCase.id} matched zero hook entries`);

        const cleanEnv = {};
        for (const [k, v] of Object.entries(process.env)) {
            if (
                k.startsWith('OCTO_') ||
                k.startsWith('OCTOPUS_') ||
                k.startsWith('CLAUDE_') ||
                k.startsWith('CODEX_') ||
                k === 'SUPPORTS_HTTP_HOOKS'
            ) {
                continue;
            }
            cleanEnv[k] = v;
        }
        const effectivePath = buildFilteredPath(
            cleanEnv.PATH || '/usr/bin:/bin',
            setup.hide_providers || [],
            baseTmp,
        );
        const env = {
            ...cleanEnv,
            PATH: effectivePath,
            HOME: homeDir,
            TMPDIR: tmpDir,
            XDG_CONFIG_HOME: xdgConfig,
            XDG_CACHE_HOME: xdgCache,
            XDG_STATE_HOME: xdgState,
            CLAUDE_CONFIG_DIR: claudeConfigDir,
            CLAUDE_PLUGIN_ROOT: ROOT,
            CLAUDE_SESSION_ID: sessionId,
            CLAUDE_CODE_SESSION_ID: sessionId,
            OCTOPUS_SKIP_PROVIDER_PROBES: 'true',
            OCTOPUS_GITHUB_WORK_QUEUE: 'off',
            OCTOPUS_WEBHOOK_URL: '',
            ...expandTemplate(testCase.env || {}, vars),
        };

        let aggregateDecision = 'allow';
        const reasons = [];
        const contexts = [];
        const stdouts = [];
        const failures = [];

        for (const entry of matched) {
            const timeoutMs = ((entry.hook.timeout || 15) + 5) * 1000;
            const res = spawnSync('bash', ['-c', entry.hook.command], {
                cwd: workspaceDir,
                env,
                input: stdinExpanded,
                encoding: 'utf8',
                timeout: timeoutMs,
            });
            assert.equal(res.error, undefined, `${testCase.id} (${entry.key}) spawn error: ${res.error}`);
            const rc = res.status ?? 1;
            if (rc !== 0) {
                failures.push({ key: entry.key, rc, stderr: res.stderr, stdout: res.stdout });
                if (entry.hook.onFailure === 'block' || rc === 2) {
                    if (DECISION_RANK.block > DECISION_RANK[aggregateDecision]) {
                        aggregateDecision = 'block';
                    }
                    if (res.stderr.trim()) {
                        reasons.push(res.stderr.trim());
                    }
                }
                continue;
            }
            stdouts.push(res.stdout);
            const parsed = parseHookOutput(res.stdout);
            const rank = DECISION_RANK[parsed.decision];
            assert.ok(rank !== undefined, `${testCase.id} (${entry.key}) returned unknown decision: ${parsed.decision}`);
            if (rank > DECISION_RANK[aggregateDecision]) {
                aggregateDecision = parsed.decision;
            }
            if (parsed.reason) {
                reasons.push(parsed.reason);
            }
            if (parsed.additionalContext) {
                contexts.push(parsed.additionalContext);
            }
        }

        let checkedFileContent = null;
        if (testCase.expected && testCase.expected.file_contains) {
            const targetPath = expandTemplate(testCase.expected.file_contains.path, vars);
            assert.ok(fs.existsSync(targetPath), `${testCase.id}: expected file to exist: ${targetPath}`);
            checkedFileContent = fs.readFileSync(targetPath, 'utf8');
        }

        return {
            matchedKeys: matched.map((m) => m.key),
            decision: aggregateDecision,
            reasonsText: reasons.join('\n'),
            contextsText: contexts.join('\n'),
            stdoutText: stdouts.join('\n'),
            checkedFileContent,
            failures,
        };
    } finally {
        for (const target of cleanupPaths) {
            try {
                fs.rmSync(target, { recursive: true, force: true });
            } catch {
                // Best-effort cleanup.
            }
        }
    }
}

test('parity runner matcher, if-rule, and output parser helpers enforce expected semantics', () => {
    assert.equal(matchesToolMatcher('Edit|Write', 'Edit'), true);
    assert.equal(matchesToolMatcher('Edit|Write', 'Write'), true);
    assert.equal(matchesToolMatcher('Edit|Write', 'Read'), false);
    assert.equal(matchesToolMatcher('*', undefined), true);

    assert.equal(matchesIfRule('Bash(*orchestrate.sh*)', 'Bash', 'bash scripts/orchestrate.sh probe'), true);
    assert.equal(matchesIfRule('Bash(*orchestrate.sh*)', 'Bash', 'echo hi'), false);
    assert.equal(matchesIfRule('Bash(codex *)', 'Bash', 'codex "prompt"'), true);
    assert.equal(matchesIfRule('Bash(codex *)', 'Bash', 'echo codex'), false);
    assert.equal(matchesIfRule('Bash(codex *)', 'Write', 'codex "prompt"'), false);

    assert.equal(parseHookOutput('').decision, 'allow');
    assert.equal(parseHookOutput('plain advisory warning\n').decision, 'allow');
    assert.deepEqual(
        parseHookOutput('{"decision":"block","reason":"missing job"}'),
        {
            decision: 'block',
            reason: 'missing job',
            additionalContext: '',
            rawJson: { decision: 'block', reason: 'missing job' },
        },
    );
    assert.equal(
        parseHookOutput('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"careful"}}').decision,
        'ask',
    );
    assert.ok(DECISION_RANK.deny > DECISION_RANK.block);
    assert.ok(DECISION_RANK.block > DECISION_RANK.ask);
    assert.ok(DECISION_RANK.ask > DECISION_RANK.allow);
});

test('golden hook corpus schema is valid and covers every registered Claude hook entry', () => {
    assert.equal(corpus.schema_version, 1);
    assert.ok(Array.isArray(corpus.safety_cases) && corpus.safety_cases.length >= 30);
    assert.ok(Array.isArray(corpus.event_cases) && corpus.event_cases.length >= 18);

    const allCases = [...corpus.safety_cases, ...corpus.event_cases];
    const seenIds = new Set();
    for (const c of allCases) {
        assert.ok(typeof c.id === 'string' && c.id.length > 0, 'corpus case missing id');
        assert.ok(!seenIds.has(c.id), `duplicate corpus case id: ${c.id}`);
        seenIds.add(c.id);
    }

    const allEntries = listAllManifestEntries();
    assert.ok(allEntries.length > 0, 'claude-hooks.json has no entries');
    const covered = new Set();
    for (const c of allCases) {
        const commandText = c.stdin && c.stdin.tool_input && typeof c.stdin.tool_input.command === 'string'
            ? c.stdin.tool_input.command
            : undefined;
        for (const matched of selectMatchingEntries(c.event, c.tool_name, commandText)) {
            covered.add(matched.key);
        }
    }
    const uncovered = allEntries.filter((e) => !covered.has(e.key)).map((e) => e.key);
    assert.deepEqual(uncovered, [], `Uncovered hook entries in hooks/claude-hooks.json: ${uncovered.join(', ')}`);
});

test('golden PreToolUse safety corpus preserves exact decisions across all safety hooks', { skip: IS_WIN ? 'POSIX bash hooks require non-Windows host' : false }, () => {
    for (const c of corpus.safety_cases) {
        const res = runCorpusCase(c);
        assert.deepEqual(res.failures, [], `${c.id}: unexpected non-zero hook exit: ${JSON.stringify(res.failures)}`);
        assert.equal(
            res.decision,
            c.expected.decision,
            `${c.id}: expected decision=${c.expected.decision}, got ${res.decision} (reasons=${res.reasonsText}, stdout=${res.stdoutText})`,
        );
        for (const needle of c.expected.reason_includes || []) {
            assert.ok(
                res.reasonsText.includes(needle),
                `${c.id}: expected reason to include ${JSON.stringify(needle)}, got ${JSON.stringify(res.reasonsText)}`,
            );
        }
        for (const needle of c.expected.stdout_includes || []) {
            assert.ok(
                res.stdoutText.includes(needle),
                `${c.id}: expected stdout to include ${JSON.stringify(needle)}, got ${JSON.stringify(res.stdoutText)}`,
            );
        }
        for (const forbidden of c.expected.stdout_not_includes || []) {
            assert.ok(
                !res.stdoutText.includes(forbidden),
                `${c.id}: expected stdout NOT to include ${JSON.stringify(forbidden)}, got ${JSON.stringify(res.stdoutText)}`,
            );
        }
        if (c.expected.stdout_empty) {
            assert.equal(res.stdoutText.trim(), '', `${c.id}: expected empty stdout, got ${JSON.stringify(res.stdoutText)}`);
        }
    }
});

test('golden lifecycle and event corpus executes every non-safety hook cleanly in isolation', { skip: IS_WIN ? 'POSIX bash hooks require non-Windows host' : false }, () => {
    for (const c of corpus.event_cases) {
        const res = runCorpusCase(c);
        assert.deepEqual(res.failures, [], `${c.id}: unexpected non-zero hook exit: ${JSON.stringify(res.failures)}`);
        assert.equal(
            res.decision,
            c.expected.decision,
            `${c.id}: expected decision=${c.expected.decision}, got ${res.decision} (stdout=${res.stdoutText})`,
        );
        for (const needle of c.expected.additional_context_includes || []) {
            assert.ok(
                res.contextsText.includes(needle),
                `${c.id}: expected additionalContext to include ${JSON.stringify(needle)}, got ${JSON.stringify(res.contextsText)}`,
            );
        }
        for (const needle of c.expected.stdout_includes || []) {
            assert.ok(
                res.stdoutText.includes(needle),
                `${c.id}: expected stdout to include ${JSON.stringify(needle)}, got ${JSON.stringify(res.stdoutText)}`,
            );
        }
        if (c.expected.file_contains) {
            for (const needle of c.expected.file_contains.includes || []) {
                assert.ok(
                    res.checkedFileContent.includes(needle),
                    `${c.id}: expected file to include ${JSON.stringify(needle)}, got ${JSON.stringify(res.checkedFileContent)}`,
                );
            }
            for (const forbidden of c.expected.file_contains.excludes || []) {
                assert.ok(
                    !res.checkedFileContent.includes(forbidden),
                    `${c.id}: expected file NOT to include ${JSON.stringify(forbidden)}, got ${JSON.stringify(res.checkedFileContent)}`,
                );
            }
        }
        if (c.expected.stdout_empty) {
            assert.equal(res.stdoutText.trim(), '', `${c.id}: expected empty stdout, got ${JSON.stringify(res.stdoutText)}`);
        }
    }
});
