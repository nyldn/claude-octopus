#!/usr/bin/env node
// @ts-check
/**
 * Turnkey Multi-Model PR Consensus Gate Evaluator (zero-dependency Node 20+ ESM).
 *
 * Aggregates multi-provider review findings, applies the formal Claude Octopus
 * consensus scoring model (agreement_ratio, consensus_level, consensus_score =
 * agreement_ratio * max_confidence), separates Confirmed Findings, Needs
 * Verification, and Minority Dissent, redacts secret/credential patterns before
 * emitting Markdown or JSON output, and evaluates the CI exit gate.
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const DEFAULT_THRESHOLD_PCT = 75;
export const DEFAULT_FAIL_ON_SEVERITY = 'high';

const SEVERITY_RANK = Object.freeze({
    low: 1,
    nit: 1,
    'pre-existing': 1,
    info: 1,
    medium: 2,
    normal: 2,
    warning: 2,
    high: 3,
    error: 3,
    critical: 4,
    blocker: 4,
});

const SEVERITY_CANONICAL = Object.freeze({
    low: 'low',
    nit: 'low',
    'pre-existing': 'low',
    info: 'low',
    medium: 'medium',
    normal: 'medium',
    warning: 'medium',
    high: 'high',
    error: 'high',
    critical: 'critical',
    blocker: 'critical',
});

const VALID_FAIL_SEVERITIES = new Set(['none', 'low', 'medium', 'high', 'critical']);

const USAGE = `Usage: node scripts/helpers/octo-pr-gate.mjs [options]

Evaluate multi-provider PR review findings using formal consensus scoring.

Options:
  --input <path>            Provider findings JSON file or directory (repeatable or CSV)
  --demo                    Run built-in multi-provider demonstration fixture
  --fail-on-severity <lvl>  Fail exit code when confirmed findings >= level:
                            critical | high | medium | low | none (default: ${DEFAULT_FAIL_ON_SEVERITY})
  --threshold <pct>         Consensus agreement threshold percentage (default: ${DEFAULT_THRESHOLD_PCT})
  --max-blocking <n>        Maximum allowed blocking confirmed findings (default: 0)
  --markdown-out <file>     Write Markdown scorecard to <file>
  --json-out <file>         Write JSON summary to <file>
  --json                    Print JSON summary to stdout (default: Markdown scorecard)
  -h, --help                Show this help
`;

/** @param {number} n */
function round4(n) {
    if (!Number.isFinite(n)) return 0;
    return Math.round(n * 10000) / 10000;
}

/**
 * @param {number} n
 * @param {number} min
 * @param {number} max
 */
function clamp(n, min, max) {
    if (!Number.isFinite(n)) return min;
    return Math.min(max, Math.max(min, n));
}

/**
 * Normalize severity label into canonical low|medium|high|critical.
 * @param {unknown} raw
 * @returns {'low' | 'medium' | 'high' | 'critical'}
 */
export function normalizeSeverity(raw) {
    const key = String(raw ?? 'medium').trim().toLowerCase();
    return /** @type {'low' | 'medium' | 'high' | 'critical'} */ (
        Object.hasOwn(SEVERITY_CANONICAL, key)
            ? SEVERITY_CANONICAL[/** @type {keyof typeof SEVERITY_CANONICAL} */ (key)]
            : 'medium'
    );
}

/**
 * Formal consensus scoring matching scripts/lib/consensus.sh.
 * @param {number} agreeing
 * @param {number} total
 * @param {number} maxConfidence
 * @param {number} [thresholdPct]
 */
export function computeConsensusScore(agreeing, total, maxConfidence, thresholdPct = DEFAULT_THRESHOLD_PCT) {
    const safeTotal = Number.isInteger(total) && total > 0 ? total : 0;
    const safeAgreeing = safeTotal > 0 ? clamp(Math.floor(agreeing), 0, safeTotal) : 0;
    const safeConf = round4(clamp(Number(maxConfidence), 0, 1));
    const ratio = safeTotal > 0 ? round4(safeAgreeing / safeTotal) : 0;
    let level = 'unverified';
    if (safeTotal >= 2) {
        level = safeAgreeing * 2 >= safeTotal ? 'confirmed' : 'needs-verification';
    }
    const score = round4(ratio * safeConf);
    const gatePassed = safeTotal > 0 && (safeAgreeing * 100 + 1e-9 >= safeTotal * thresholdPct);
    return {
        agreeing: safeAgreeing,
        total: safeTotal,
        agreement_ratio: ratio,
        consensus_level: level,
        max_confidence: safeConf,
        consensus_score: score,
        threshold_pct: thresholdPct,
        gate_passed: gatePassed,
    };
}

const SECRET_PATTERNS = [
    { regex: /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----/g, replace: '[REDACTED_PRIVATE_KEY]' },
    { regex: /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/g, replace: '[REDACTED_PRIVATE_KEY_HEADER]' },
    { regex: /\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/gi, replace: '$1 [REDACTED_TOKEN]' },
    { regex: /\bsk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_-]{12,}\b/g, replace: '[REDACTED_API_KEY]' },
    { regex: /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b/g, replace: '[REDACTED_GH_TOKEN]' },
    { regex: /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g, replace: '[REDACTED_GH_TOKEN]' },
    { regex: /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g, replace: '[REDACTED_AWS_KEY]' },
    { regex: /\bAIza[0-9A-Za-z_-]{20,}\b/g, replace: '[REDACTED_API_KEY]' },
    { regex: /\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g, replace: '[REDACTED_SLACK_TOKEN]' },
    { regex: /(\b(?:api[_-]?key|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[:=]\s*["']?)([^\s"',;}{]{12,})(["']?)/gi, replace: '$1[REDACTED_SECRET]$3' },
];

/**
 * Redact credential and secret patterns from arbitrary text before output.
 * @param {unknown} input
 * @returns {{ text: string, redactions: number }}
 */
export function redactSecrets(input) {
    let text = String(input ?? '');
    let redactions = 0;
    for (const rule of SECRET_PATTERNS) {
        text = text.replace(rule.regex, (...args) => {
            redactions += 1;
            const full = args[0];
            return full.replace(new RegExp(rule.regex.source, rule.regex.flags.replace('g', '')), rule.replace);
        });
    }
    return { text, redactions };
}

/**
 * Built-in multi-provider demo fixture illustrating Confirmed Findings,
 * Needs Verification, and Minority Dissent.
 */
export function getDemoProviderReports() {
    return [
        {
            provider: 'claude',
            findings: [
                {
                    file: 'src/auth/token.ts',
                    line: 42,
                    severity: 'high',
                    category: 'security',
                    title: 'Unvalidated redirect target in OAuth callback',
                    detail: 'Callback redirects directly to req.query.next without verifying same-origin allowlist.',
                    confidence: 0.92,
                },
                {
                    file: 'src/api/rate-limit.ts',
                    line: 88,
                    severity: 'medium',
                    category: 'reliability',
                    title: 'In-memory bucket map grows without eviction',
                    detail: 'Per-IP map entries are never pruned when clients disconnect, risking unbounded RSS growth.',
                    confidence: 0.81,
                },
            ],
        },
        {
            provider: 'codex',
            findings: [
                {
                    file: 'src/auth/token.ts',
                    line: 44,
                    severity: 'high',
                    category: 'security',
                    title: 'Open redirect via unvalidated callback query parameter',
                    detail: 'Passing user-supplied next URL into res.redirect enables phishing redirects.',
                    confidence: 0.95,
                },
                {
                    file: 'src/db/pool.ts',
                    line: 19,
                    severity: 'medium',
                    category: 'performance',
                    title: 'Missing statement timeout on pooled queries',
                    detail: 'Long-running queries can exhaust pool slots without statement_timeout configured.',
                    confidence: 0.78,
                },
            ],
        },
        {
            provider: 'gemini',
            findings: [
                {
                    file: 'src/auth/token.ts',
                    line: 42,
                    severity: 'critical',
                    category: 'security',
                    title: 'Open redirect vulnerability in OAuth callback handler',
                    detail: 'Validate redirect path against a strict relative-path allowlist before redirecting.',
                    confidence: 0.90,
                },
            ],
        },
    ];
}

/**
 * Load provider reports from files or directories.
 * @param {string[]} inputPaths
 */
export function loadProviderReports(inputPaths) {
    /** @type {string[]} */
    const files = [];
    for (const raw of inputPaths) {
        for (const piece of String(raw).split(',')) {
            const trimmed = piece.trim();
            if (!trimmed) continue;
            const resolved = path.resolve(trimmed);
            const stat = fs.statSync(resolved);
            if (stat.isDirectory()) {
                const entries = fs.readdirSync(resolved)
                    .filter((f) => f.endsWith('.json'))
                    .sort();
                for (const name of entries) {
                    files.push(path.join(resolved, name));
                }
            } else {
                files.push(resolved);
            }
        }
    }

    /** @type {{ provider: string, findings: any[] }[]} */
    const reports = [];
    for (const file of files) {
        const parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
        const defaultProvider = path.basename(file, path.extname(file));
        if (Array.isArray(parsed)) {
            /** @type {Map<string, any[]>} */
            const grouped = new Map();
            for (const item of parsed) {
                const p = String(item?.provider || defaultProvider);
                if (!grouped.has(p)) grouped.set(p, []);
                grouped.get(p)?.push(item);
            }
            if (grouped.size === 0) {
                reports.push({ provider: defaultProvider, findings: [] });
            } else {
                for (const [provider, findings] of grouped) {
                    reports.push({ provider, findings });
                }
            }
        } else if (parsed && Array.isArray(parsed.providers)) {
            for (const entry of parsed.providers) {
                reports.push({
                    provider: String(entry?.provider || defaultProvider),
                    findings: Array.isArray(entry?.findings) ? entry.findings : [],
                });
            }
        } else if (parsed && typeof parsed === 'object') {
            reports.push({
                provider: String(parsed.provider || defaultProvider),
                findings: Array.isArray(parsed.findings) ? parsed.findings : [],
            });
        }
    }
    return reports;
}

/**
 * Evaluate multi-provider findings using the formal consensus model.
 * @param {{ provider: string, findings: any[] }[]} reports
 * @param {{ failOnSeverity?: string, thresholdPct?: number, maxBlocking?: number }} [options]
 */
export function evaluatePrConsensus(reports, options = {}) {
    const failOnSeverity = String(options.failOnSeverity ?? DEFAULT_FAIL_ON_SEVERITY).toLowerCase();
    const thresholdPct = Number.isFinite(options.thresholdPct)
        ? clamp(Number(options.thresholdPct), 0, 100)
        : DEFAULT_THRESHOLD_PCT;
    const maxBlocking = Number.isInteger(options.maxBlocking) && Number(options.maxBlocking) >= 0
        ? Number(options.maxBlocking)
        : 0;

    let totalRedactions = 0;
    /** @param {unknown} s */
    const clean = (s) => {
        const res = redactSecrets(s);
        totalRedactions += res.redactions;
        return res.text;
    };

    const providerSet = new Set();
    /** @type {Map<string, {
     *   key: string,
     *   file: string,
     *   line: number,
     *   category: string,
     *   severity: 'low' | 'medium' | 'high' | 'critical',
     *   title: string,
     *   details: { provider: string, detail: string, confidence: number, severity: string }[],
     *   providers: Set<string>,
     *   maxConfidence: number,
     * }>} */
    const groups = new Map();

    for (const report of reports) {
        const provider = clean(report.provider || 'unknown').trim() || 'unknown';
        providerSet.add(provider);
        for (const f of report.findings ?? []) {
            if (!f || typeof f !== 'object') continue;
            const file = clean(f.file || 'unknown').replace(/\\/g, '/').replace(/^\.\//, '');
            const line = Number.isInteger(f.line) && f.line > 0 ? f.line : 1;
            const category = clean(f.category || 'general').trim().toLowerCase() || 'general';
            const severity = normalizeSeverity(f.severity);
            const confidence = round4(clamp(Number(f.confidence ?? 0.5), 0, 1));
            const title = clean(f.title || 'Untitled finding').trim();
            const detail = clean(f.detail || f.message || '').trim();
            const fingerprint = f.fingerprint ? clean(f.fingerprint).trim() : null;
            const lineBucket = Math.floor(line / 5);
            const key = fingerprint || `${file}::${lineBucket}::${category}`;

            let group = groups.get(key);
            if (!group) {
                group = {
                    key,
                    file,
                    line,
                    category,
                    severity,
                    title,
                    details: [],
                    providers: new Set(),
                    maxConfidence: 0,
                };
                groups.set(key, group);
            }

            if (SEVERITY_RANK[severity] > SEVERITY_RANK[group.severity]) {
                group.severity = severity;
            }
            if (confidence > group.maxConfidence) {
                group.maxConfidence = confidence;
                if (title) group.title = title;
            }
            if (line < group.line) group.line = line;
            group.providers.add(provider);
            group.details.push({ provider, detail, confidence, severity });
        }
    }

    const providers = [...providerSet].sort();
    const totalProviders = providers.length;

    const scoredFindings = [...groups.values()].map((g) => {
        const agreeingProviders = [...g.providers].sort();
        const consensus = computeConsensusScore(
            agreeingProviders.length,
            totalProviders,
            g.maxConfidence,
            thresholdPct,
        );
        let tier = 'needs-verification';
        if (consensus.consensus_level === 'confirmed') {
            tier = 'confirmed';
        } else if (totalProviders >= 2 && agreeingProviders.length === 1) {
            tier = 'minority-dissent';
        }
        return {
            key: g.key,
            file: g.file,
            line: g.line,
            category: g.category,
            severity: g.severity,
            title: g.title,
            providers: agreeingProviders,
            tier,
            ...consensus,
            details: g.details,
        };
    });

    scoredFindings.sort((a, b) =>
        (SEVERITY_RANK[b.severity] - SEVERITY_RANK[a.severity])
        || (b.consensus_score - a.consensus_score)
        || (a.file < b.file ? -1 : a.file > b.file ? 1 : a.line - b.line));

    const confirmed = scoredFindings.filter((f) => f.tier === 'confirmed');
    const needsVerification = scoredFindings.filter((f) => f.tier === 'needs-verification');
    const minorityDissent = scoredFindings.filter((f) => f.tier === 'minority-dissent');

    const failRank = failOnSeverity === 'none'
        ? Infinity
        : SEVERITY_RANK[/** @type {keyof typeof SEVERITY_RANK} */ (failOnSeverity)] ?? SEVERITY_RANK.high;
    const blockingFindings = confirmed.filter((f) => SEVERITY_RANK[f.severity] >= failRank);
    const gateBlocked = blockingFindings.length > maxBlocking;

    // Overall run consensus metrics
    let overallConsensus;
    if (scoredFindings.length === 0) {
        overallConsensus = computeConsensusScore(totalProviders, totalProviders, totalProviders > 0 ? 1.0 : 0.0, thresholdPct);
    } else {
        const avgAgreeing = Math.round(
            scoredFindings.reduce((acc, f) => acc + f.agreeing, 0) / scoredFindings.length,
        );
        const maxConf = Math.max(...scoredFindings.map((f) => f.max_confidence));
        overallConsensus = computeConsensusScore(avgAgreeing, totalProviders, maxConf, thresholdPct);
    }

    return {
        schema_version: 'octo-pr-gate/v1',
        providers,
        provider_count: totalProviders,
        fail_on_severity: failOnSeverity,
        max_blocking: maxBlocking,
        threshold_pct: thresholdPct,
        redactions_applied: totalRedactions,
        consensus: overallConsensus,
        counts: {
            total: scoredFindings.length,
            confirmed: confirmed.length,
            needs_verification: needsVerification.length,
            minority_dissent: minorityDissent.length,
            blocking: blockingFindings.length,
        },
        gate: {
            status: gateBlocked ? 'fail' : 'pass',
            blocked: gateBlocked,
            reason: gateBlocked
                ? `${blockingFindings.length} confirmed finding(s) at or above severity '${failOnSeverity}' (max allowed: ${maxBlocking}).`
                : `No confirmed findings exceeding severity threshold '${failOnSeverity}' (blocking: ${blockingFindings.length}/${maxBlocking}).`,
        },
        confirmed,
        needs_verification: needsVerification,
        minority_dissent: minorityDissent,
    };
}

/**
 * Render a clean, secret-safe Markdown PR consensus scorecard.
 * @param {ReturnType<typeof evaluatePrConsensus>} report
 * @returns {string}
 */
export function renderPrGateMarkdown(report) {
    const statusLabel = report.gate.blocked ? 'BLOCKED' : 'PASSED';
    const ratioPct = (report.consensus.agreement_ratio * 100).toFixed(0);
    const lines = [
        `## Claude Octopus PR Consensus Gate — ${statusLabel}`,
        '',
        '| Metric | Value |',
        '| --- | --- |',
        `| Gate Status | **${statusLabel}** (\`fail-on-severity=${report.fail_on_severity}\`) |`,
        `| Participating Providers | ${report.provider_count} (${report.providers.join(', ') || 'none'}) |`,
        `| Consensus Level | \`${report.consensus.consensus_level}\` (agreement_ratio=${report.consensus.agreement_ratio.toFixed(4)} / ${ratioPct}%, consensus_score=${report.consensus.consensus_score.toFixed(4)}) |`,
        `| Confirmed Findings | ${report.counts.confirmed} (${report.counts.blocking} blocking) |`,
        `| Needs Verification | ${report.counts.needs_verification} |`,
        `| Minority Dissent | ${report.counts.minority_dissent} |`,
        '',
        `> ${report.gate.reason}`,
        '',
    ];

    /**
     * @param {string} heading
     * @param {any[]} items
     * @param {string} emptyMsg
     */
    const renderSection = (heading, items, emptyMsg) => {
        lines.push(`### ${heading}`);
        lines.push('');
        if (items.length === 0) {
            lines.push(`_${emptyMsg}_`);
            lines.push('');
            return;
        }
        for (const item of items) {
            const pct = Math.round(item.agreement_ratio * 100);
            lines.push(
                `- **[${item.severity.toUpperCase()}]** \`${item.file}:${item.line}\` — ${item.title} `
                + `(\`${item.consensus_level}\`, ${item.agreeing}/${item.total} providers [${item.providers.join(', ')}], `
                + `agreement=${pct}%, score=${item.consensus_score.toFixed(2)})`,
            );
            const firstDetail = item.details.find((/** @type {any} */ d) => d.detail)?.detail;
            if (firstDetail) {
                lines.push(`  - ${firstDetail}`);
            }
        }
        lines.push('');
    };

    renderSection('Confirmed Findings', report.confirmed, 'No confirmed multi-model findings.');
    renderSection('Needs Verification', report.needs_verification, 'No findings awaiting verification.');
    renderSection('Minority Dissent', report.minority_dissent, 'No minority dissent recorded.');

    if (report.redactions_applied > 0) {
        lines.push(`_Secret hygiene: ${report.redactions_applied} credential pattern(s) redacted before output._`);
        lines.push('');
    }

    return `${lines.join('\n').trimEnd()}\n`;
}

/**
 * Parse CLI arguments for octo-pr-gate.
 * @param {string[]} argv
 */
export function parsePrGateArgs(argv) {
    const opts = {
        inputs: /** @type {string[]} */ ([]),
        demo: false,
        failOnSeverity: DEFAULT_FAIL_ON_SEVERITY,
        thresholdPct: DEFAULT_THRESHOLD_PCT,
        maxBlocking: 0,
        markdownOut: /** @type {string | null} */ (null),
        jsonOut: /** @type {string | null} */ (null),
        json: false,
        help: false,
    };

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        const eq = arg.startsWith('--') ? arg.indexOf('=') : -1;
        const name = eq > 0 ? arg.slice(0, eq) : arg;

        if (arg === '-h' || arg === '--help') opts.help = true;
        else if (arg === '--demo') opts.demo = true;
        else if (arg === '--json') opts.json = true;
        else if (
            name === '--input'
            || name === '--fail-on-severity'
            || name === '--threshold'
            || name === '--max-blocking'
            || name === '--markdown-out'
            || name === '--json-out'
        ) {
            const inline = eq > 0;
            const val = inline ? arg.slice(eq + 1) : argv[i + 1];
            if (val === undefined || val === '' || (!inline && val.startsWith('-'))) {
                return { ok: false, error: `${name} requires a value` };
            }
            if (!inline) i += 1;
            if (name === '--input') opts.inputs.push(val);
            else if (name === '--fail-on-severity') {
                const norm = val.toLowerCase();
                if (!VALID_FAIL_SEVERITIES.has(norm)) {
                    return { ok: false, error: `invalid --fail-on-severity: ${val}` };
                }
                opts.failOnSeverity = norm;
            } else if (name === '--threshold') {
                const n = Number(val);
                if (!Number.isFinite(n) || n < 0 || n > 100) {
                    return { ok: false, error: `--threshold must be in 0..100 (got: ${val})` };
                }
                opts.thresholdPct = n;
            } else if (name === '--max-blocking') {
                if (!/^[0-9]+$/.test(val)) {
                    return { ok: false, error: `--max-blocking must be a non-negative integer (got: ${val})` };
                }
                opts.maxBlocking = Number(val);
            } else if (name === '--markdown-out') opts.markdownOut = val;
            else if (name === '--json-out') opts.jsonOut = val;
        } else {
            return { ok: false, error: `unknown option: ${arg}` };
        }
    }

    return { ok: true, options: opts };
}

/**
 * CLI runner for octo-pr-gate.
 * @param {string[]} argv
 * @param {{ stdout?: (s: string) => void, stderr?: (s: string) => void }} [io]
 * @returns {number}
 */
export function runPrGateCli(argv, io = {}) {
    const out = io.stdout ?? ((s) => { process.stdout.write(s); });
    const err = io.stderr ?? ((s) => { process.stderr.write(s); });

    const parsed = parsePrGateArgs(argv);
    if (!parsed.ok) {
        err(`octo-pr-gate: ${parsed.error}\n${USAGE}`);
        return 2;
    }
    const opts = parsed.options;
    if (opts.help) {
        out(USAGE);
        return 0;
    }
    if (!opts.demo && opts.inputs.length === 0) {
        err(`octo-pr-gate: provide at least one --input <path> or --demo\n${USAGE}`);
        return 2;
    }

    try {
        const reports = opts.demo ? getDemoProviderReports() : loadProviderReports(opts.inputs);
        const evaluation = evaluatePrConsensus(reports, {
            failOnSeverity: opts.failOnSeverity,
            thresholdPct: opts.thresholdPct,
            maxBlocking: opts.maxBlocking,
        });
        const markdown = renderPrGateMarkdown(evaluation);

        if (opts.markdownOut) {
            const p = path.resolve(opts.markdownOut);
            fs.mkdirSync(path.dirname(p), { recursive: true });
            fs.writeFileSync(p, markdown, 'utf8');
        }
        if (opts.jsonOut) {
            const p = path.resolve(opts.jsonOut);
            fs.mkdirSync(path.dirname(p), { recursive: true });
            fs.writeFileSync(p, `${JSON.stringify(evaluation, null, 2)}\n`, 'utf8');
        }

        if (opts.json) {
            out(`${JSON.stringify(evaluation, null, 2)}\n`);
        } else {
            out(markdown);
        }

        return evaluation.gate.blocked ? 1 : 0;
    } catch (error) {
        err(`octo-pr-gate: ${error instanceof Error ? error.message : String(error)}\n`);
        return 1;
    }
}

function isDirectEntrypoint() {
    if (!process.argv[1]) return false;
    try {
        return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url));
    } catch {
        return path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
    }
}

if (isDirectEntrypoint()) {
    process.exitCode = runPrGateCli(process.argv.slice(2));
}
