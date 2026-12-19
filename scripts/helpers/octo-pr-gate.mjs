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
export const DEFAULT_MIN_PROVIDERS = 2;
export const DEFAULT_SINGLE_PROVIDER_MODE = 'advisory';

const VALID_SINGLE_PROVIDER_MODES = new Set(['advisory', 'block']);

class InputValidationError extends Error {
    /** @param {string} message */
    constructor(message) {
        super(message);
        this.name = 'InputValidationError';
        this.exitCode = 2;
    }
}

const SEVERITY_RANK = Object.freeze({
    info: 1,
    low: 1,
    medium: 2,
    high: 3,
    critical: 4,
});

const SEVERITY_CANONICAL = Object.freeze({
    info: 'low',
    low: 'low',
    medium: 'medium',
    high: 'high',
    critical: 'critical',
});

const VALID_FAIL_SEVERITIES = new Set(['none', 'low', 'medium', 'high', 'critical']);

const USAGE = `Usage: node scripts/helpers/octo-pr-gate.mjs [options]

Evaluate multi-provider PR review findings using formal consensus scoring.

Options:
  --input <path>                   Provider findings JSON file or directory (repeatable or CSV)
  --demo                           Run built-in multi-provider demonstration fixture
  --fail-on-severity <lvl>         Fail exit code when blocking findings >= level:
                                   critical | high | medium | low | none (default: ${DEFAULT_FAIL_ON_SEVERITY})
  --threshold <pct>                Consensus agreement threshold percentage (default: ${DEFAULT_THRESHOLD_PCT})
  --min-providers <n>              Minimum distinct providers required (default: ${DEFAULT_MIN_PROVIDERS})
  --single-provider-mode <mode>    Single-provider behavior when min-providers=1:
                                   advisory | block (default: ${DEFAULT_SINGLE_PROVIDER_MODE})
  --max-blocking <n>               Maximum allowed blocking findings (default: 0)
  --markdown-out <file>            Write Markdown scorecard to <file>
  --json-out <file>                Write JSON summary to <file>
  --json                           Print JSON summary to stdout (default: Markdown scorecard)
  -h, --help                       Show this help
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
 * Strictly validate and normalize severity label into canonical low|medium|high|critical.
 * Supports critical, high, medium, low, info (case-insensitive); throws InputValidationError otherwise.
 * @param {unknown} raw
 * @returns {'low' | 'medium' | 'high' | 'critical'}
 */
export function normalizeSeverity(raw) {
    if (typeof raw !== 'string' || raw.trim().length === 0) {
        throw new InputValidationError(
            `Invalid finding severity: expected one of critical, high, medium, low, info (got: ${JSON.stringify(raw)})`,
        );
    }
    const key = raw.trim().toLowerCase();
    if (!Object.hasOwn(SEVERITY_CANONICAL, key)) {
        throw new InputValidationError(
            `Unsupported finding severity '${raw}': expected one of critical, high, medium, low, info`,
        );
    }
    return /** @type {'low' | 'medium' | 'high' | 'critical'} */ (
        SEVERITY_CANONICAL[/** @type {keyof typeof SEVERITY_CANONICAL} */ (key)]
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
    // Use unrounded agreeing/total before final 4-decimal rounding to match scripts/lib/consensus.sh identically.
    const score = safeTotal > 0 ? round4((safeAgreeing / safeTotal) * safeConf) : 0;
    const gatePassed = safeTotal > 0 && (safeAgreeing * 100 >= safeTotal * thresholdPct);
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
    { regex: /\b(Bearer|Basic)\s+(?!\[REDACTED_[A-Z_]+\])[A-Za-z0-9._~+/=-]{8,}/gi, replace: '$1 [REDACTED_TOKEN]' },
    { regex: /\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g, replace: '[REDACTED_JWT]' },
    { regex: /\bsk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_-]{12,}\b/g, replace: '[REDACTED_API_KEY]' },
    { regex: /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b/g, replace: '[REDACTED_GH_TOKEN]' },
    { regex: /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g, replace: '[REDACTED_GH_TOKEN]' },
    { regex: /\bglpat-[A-Za-z0-9_-]+\b/g, replace: '[REDACTED_GITLAB_TOKEN]' },
    { regex: /\bnpm_[A-Za-z0-9]+\b/g, replace: '[REDACTED_NPM_TOKEN]' },
    { regex: /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g, replace: '[REDACTED_AWS_KEY]' },
    { regex: /\bAIza[0-9A-Za-z_-]{20,}\b/g, replace: '[REDACTED_API_KEY]' },
    { regex: /\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g, replace: '[REDACTED_SLACK_TOKEN]' },
    { regex: /(\\"(?:password|passwd|api[_-]?key|token|secret|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\\"\s*:\s*\\")(?!\[REDACTED_[A-Z_]+\])(?:[^"\\]|\\(?!"))+(\\")/gi, replace: '$1[REDACTED_SECRET]$2' },
    { regex: /("(?:password|passwd|api[_-]?key|token|secret|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)"\s*:\s*")(?!\[REDACTED_[A-Z_]+\])(?:[^"\\]|\\.)+(")/gi, replace: '$1[REDACTED_SECRET]$2' },
    { regex: /(\b(?:password|passwd|token|secret|api[_-]?key|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[:=]\s*\\")(?!\[REDACTED_[A-Z_]+\])(?:[^"\\]|\\(?!"))+(\\")/gi, replace: '$1[REDACTED_SECRET]$2' },
    { regex: /(\b(?:password|passwd|token|secret|api[_-]?key|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[:=]\s*")(?!\[REDACTED_[A-Z_]+\])(?:[^"\\]|\\.)+(")/gi, replace: '$1[REDACTED_SECRET]$2' },
    { regex: /(\b(?:password|passwd|token|secret|api[_-]?key|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[:=]\s*')(?!\[REDACTED_[A-Z_]+\])(?:[^'\\]|\\.)+(')/gi, replace: '$1[REDACTED_SECRET]$2' },
    { regex: /(\b(?:password|passwd|token|secret|api[_-]?key|secret[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret)\b\s*[:=]\s*(?:\\?["'])?)(?!\[REDACTED_[A-Z_]+\])([^\s"',;}{\\]+)(\\?["']?)/gi, replace: '$1[REDACTED_SECRET]$3' },
];

const REDACTION_MARKER_SPLIT = /(\[REDACTED_(?:PRIVATE_KEY|PRIVATE_KEY_HEADER|TOKEN|API_KEY|GH_TOKEN|GITLAB_TOKEN|NPM_TOKEN|JWT|AWS_KEY|SLACK_TOKEN|SECRET)\])(?!\()/g;

/**
 * Sanitize untrusted text before embedding in Markdown or GITHUB_STEP_SUMMARY:
 * collapses control characters/newlines to spaces, caps length, HTML-escapes
 * &, <, >, and escapes backslash plus Markdown metacharacters (\ ` * _ [ ] # | ! ~ ( )).
 * @param {unknown} str
 * @param {number} [maxLen]
 * @returns {string}
 */
export function sanitizeMarkdownText(str, maxLen = 300) {
    let text = String(str ?? '')
        .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();
    if (text.length > maxLen) {
        text = `${text.slice(0, Math.max(1, maxLen - 3))}...`;
    }
    const parts = text.split(REDACTION_MARKER_SPLIT);
    return parts.map((part, idx) => {
        if (idx % 2 === 1) return part;
        return part
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/([\\`*_[\]#|!~()])/g, '\\$1');
    }).join('');
}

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
 * Strictly validate an individual finding object.
 * @param {any} f
 * @param {string} label
 */
function validateFinding(f, label) {
    if (!f || typeof f !== 'object' || Array.isArray(f)) {
        throw new InputValidationError(`Invalid finding at ${label}: expected object`);
    }
    if (f.title !== undefined && typeof f.title !== 'string') {
        throw new InputValidationError(`Invalid finding at ${label}: 'title' must be a string`);
    }
    if (f.message !== undefined && typeof f.message !== 'string') {
        throw new InputValidationError(`Invalid finding at ${label}: 'message' must be a string`);
    }
    const hasTitle = typeof f.title === 'string' && f.title.trim().length > 0;
    const hasMessage = typeof f.message === 'string' && f.message.trim().length > 0;
    if (!hasTitle && !hasMessage) {
        throw new InputValidationError(`Invalid finding at ${label}: must provide a non-empty string 'title' or 'message'`);
    }
    normalizeSeverity(f.severity);
    if (f.line !== undefined) {
        if (typeof f.line !== 'number' || !Number.isSafeInteger(f.line) || f.line < 1) {
            throw new InputValidationError(
                `Invalid finding at ${label}: 'line' must be an integer >= 1 (got: ${JSON.stringify(f.line)})`,
            );
        }
    }
    if (f.confidence !== undefined) {
        if (typeof f.confidence !== 'number' || !Number.isFinite(f.confidence) || f.confidence < 0 || f.confidence > 1) {
            throw new InputValidationError(
                `Invalid finding at ${label}: 'confidence' must be a finite number in [0, 1] (got: ${JSON.stringify(f.confidence)})`,
            );
        }
    }
}

/**
 * Validate a single provider report object has `{ provider: non-empty string, findings: array }`.
 * Normalizes provider names via `.trim().toLowerCase()`.
 * @param {any} entry
 * @param {string} label
 * @returns {{ provider: string, findings: any[] }}
 */
function validateProviderReport(entry, label) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
        throw new InputValidationError(`Invalid report in ${label}: expected JSON object with { provider, findings }`);
    }
    if (typeof entry.provider !== 'string' || entry.provider.trim().length === 0) {
        throw new InputValidationError(`Invalid report in ${label}: 'provider' must be a non-empty string`);
    }
    if (!Array.isArray(entry.findings)) {
        throw new InputValidationError(`Invalid report in ${label}: 'findings' must be an array`);
    }
    for (let i = 0; i < entry.findings.length; i += 1) {
        validateFinding(entry.findings[i], `${label}.findings[${i}]`);
    }
    return {
        provider: entry.provider.trim().toLowerCase(),
        findings: entry.findings,
    };
}

/**
 * Load and strictly validate provider reports from files or directories.
 * Rejects missing paths, empty directories, invalid JSON, arbitrary JSON objects,
 * duplicate providers in directory mode, and multi-provider bundles smuggled in a
 * single directory file with InputValidationError (exit code 2).
 * @param {string[]} inputPaths
 */
export function loadProviderReports(inputPaths) {
    /** @type {{ file: string, fromDir: boolean }[]} */
    const fileEntries = [];
    for (const raw of inputPaths) {
        for (const piece of String(raw).split(',')) {
            const trimmed = piece.trim();
            if (!trimmed) continue;
            const resolved = path.resolve(trimmed);
            let stat;
            try {
                stat = fs.statSync(resolved);
            } catch {
                throw new InputValidationError(`Input path does not exist or is unreadable: ${trimmed}`);
            }
            if (stat.isDirectory()) {
                const entries = fs.readdirSync(resolved)
                    .filter((f) => f.endsWith('.json'))
                    .sort();
                for (const name of entries) {
                    fileEntries.push({ file: path.join(resolved, name), fromDir: true });
                }
            } else if (stat.isFile()) {
                fileEntries.push({ file: resolved, fromDir: false });
            } else {
                throw new InputValidationError(`Input path is not a regular file or directory: ${trimmed}`);
            }
        }
    }

    if (fileEntries.length === 0) {
        throw new InputValidationError('No provider report JSON files found for --input');
    }

    /** @type {{ provider: string, findings: any[] }[]} */
    const reports = [];
    /** @type {Set<string>} */
    const seenDirProviders = new Set();
    for (const { file, fromDir } of fileEntries) {
        let parsed;
        try {
            parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
        } catch (err) {
            throw new InputValidationError(`Failed to parse JSON report ${file}: ${err instanceof Error ? err.message : String(err)}`);
        }
        if (fromDir) {
            if (Array.isArray(parsed) || (parsed && typeof parsed === 'object' && Array.isArray(parsed.providers))) {
                throw new InputValidationError(
                    `Invalid report in ${file}: directory mode requires a single { provider, findings } object per file`,
                );
            }
            const validated = validateProviderReport(parsed, file);
            if (seenDirProviders.has(validated.provider)) {
                throw new InputValidationError(
                    `Duplicate provider '${validated.provider}' in directory mode (${file})`,
                );
            }
            seenDirProviders.add(validated.provider);
            reports.push(validated);
            continue;
        }
        if (Array.isArray(parsed)) {
            if (parsed.length === 0) {
                throw new InputValidationError(`Invalid report in ${file}: array must contain at least one { provider, findings } report`);
            }
            for (let i = 0; i < parsed.length; i += 1) {
                reports.push(validateProviderReport(parsed[i], `${file}[${i}]`));
            }
        } else if (parsed && typeof parsed === 'object' && Array.isArray(parsed.providers)) {
            if (parsed.providers.length === 0) {
                throw new InputValidationError(`Invalid report in ${file}: 'providers' array must be non-empty`);
            }
            for (let i = 0; i < parsed.providers.length; i += 1) {
                reports.push(validateProviderReport(parsed.providers[i], `${file}.providers[${i}]`));
            }
        } else {
            reports.push(validateProviderReport(parsed, file));
        }
    }
    return reports;
}

/**
 * Evaluate multi-provider findings using the formal consensus model.
 * @param {{ provider: string, findings: any[] }[]} reports
 * @param {{
 *   failOnSeverity?: string,
 *   thresholdPct?: number,
 *   maxBlocking?: number,
 *   minProviders?: number,
 *   singleProviderMode?: 'advisory' | 'block' | string,
 * }} [options]
 */
export function evaluatePrConsensus(reports, options = {}) {
    const failOnSeverity = String(options.failOnSeverity ?? DEFAULT_FAIL_ON_SEVERITY).toLowerCase();
    const thresholdPct = Number.isFinite(options.thresholdPct)
        ? clamp(Number(options.thresholdPct), 0, 100)
        : DEFAULT_THRESHOLD_PCT;
    const maxBlocking = Number.isInteger(options.maxBlocking) && Number(options.maxBlocking) >= 0
        ? Number(options.maxBlocking)
        : 0;
    const minProviders = Number.isInteger(options.minProviders) && Number(options.minProviders) >= 1
        ? Number(options.minProviders)
        : DEFAULT_MIN_PROVIDERS;
    const rawSingleMode = String(options.singleProviderMode ?? DEFAULT_SINGLE_PROVIDER_MODE).toLowerCase();
    const singleProviderMode = VALID_SINGLE_PROVIDER_MODES.has(rawSingleMode)
        ? rawSingleMode
        : DEFAULT_SINGLE_PROVIDER_MODE;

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

    for (let rIdx = 0; rIdx < (reports ?? []).length; rIdx += 1) {
        const report = reports[rIdx];
        if (!report || typeof report !== 'object' || typeof report.provider !== 'string' || !report.provider.trim()) {
            continue;
        }
        const provider = clean(report.provider).trim().toLowerCase();
        if (!provider) continue;
        providerSet.add(provider);
        const findingsList = Array.isArray(report.findings) ? report.findings : [];
        for (let fIdx = 0; fIdx < findingsList.length; fIdx += 1) {
            const f = findingsList[fIdx];
            validateFinding(f, `reports[${rIdx}].findings[${fIdx}]`);
            const file = clean(f.file || 'unknown').replace(/\\/g, '/').replace(/^\.\//, '');
            const line = f.line !== undefined ? f.line : 1;
            const category = clean(f.category || 'general').trim().toLowerCase() || 'general';
            const severity = normalizeSeverity(f.severity);
            const confidence = round4(clamp(Number(f.confidence ?? 0.5), 0, 1));
            const rawTitle = (typeof f.title === 'string' && f.title.trim()) ? f.title : f.message;
            const title = clean(rawTitle).trim();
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
            threshold_met: consensus.gate_passed,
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

    const insufficientCoverage = totalProviders === 0 || totalProviders < minProviders;

    const failRank = failOnSeverity === 'none'
        ? Infinity
        : SEVERITY_RANK[/** @type {keyof typeof SEVERITY_RANK} */ (failOnSeverity)] ?? SEVERITY_RANK.high;

    let blockingFindings;
    if (insufficientCoverage || failOnSeverity === 'none') {
        blockingFindings = [];
    } else if (totalProviders >= 2) {
        blockingFindings = scoredFindings.filter(
            (f) => f.threshold_met && SEVERITY_RANK[f.severity] >= failRank,
        );
    } else if (totalProviders === 1 && minProviders === 1 && singleProviderMode === 'block') {
        blockingFindings = scoredFindings.filter((f) => SEVERITY_RANK[f.severity] >= failRank);
    } else {
        blockingFindings = [];
    }

    const gateBlocked = insufficientCoverage || blockingFindings.length > maxBlocking;

    // Overall run consensus metrics: direct unrounded floating-point average of per-finding agreeing/total ratios.
    let overallConsensus;
    if (scoredFindings.length === 0) {
        overallConsensus = computeConsensusScore(totalProviders, totalProviders, totalProviders > 0 ? 1.0 : 0.0, thresholdPct);
    } else {
        const avgRatio = totalProviders > 0
            ? scoredFindings.reduce((acc, f) => acc + (f.agreeing / f.total), 0) / scoredFindings.length
            : 0;
        const agreementRatio = round4(avgRatio);
        const maxConf = round4(Math.max(...scoredFindings.map((f) => f.max_confidence)));
        const consensusScore = round4(avgRatio * maxConf);
        const level = totalProviders < 2
            ? 'unverified'
            : (avgRatio >= 0.5 - 1e-12 ? 'confirmed' : 'needs-verification');
        const gatePassed = totalProviders > 0 && (avgRatio * 100 >= thresholdPct - 1e-12);
        const meanAgreeing = Math.round(
            scoredFindings.reduce((acc, f) => acc + f.agreeing, 0) / scoredFindings.length,
        );
        overallConsensus = {
            agreeing: meanAgreeing,
            total: totalProviders,
            agreement_ratio: agreementRatio,
            consensus_level: level,
            max_confidence: maxConf,
            consensus_score: consensusScore,
            threshold_pct: thresholdPct,
            gate_passed: gatePassed,
        };
    }

    const gateReason = insufficientCoverage
        ? 'insufficient_provider_coverage'
        : gateBlocked
            ? `${blockingFindings.length} finding(s) met threshold (${thresholdPct}%) at or above severity '${failOnSeverity}' (max allowed: ${maxBlocking}).`
            : `No findings met threshold (${thresholdPct}%) exceeding severity '${failOnSeverity}' (blocking: ${blockingFindings.length}/${maxBlocking}).`;
    const gateDetail = insufficientCoverage
        ? `Insufficient provider coverage: received ${totalProviders} provider(s), minimum required is ${minProviders}.`
        : gateReason;

    return {
        schema_version: 'octo-pr-gate/v1',
        providers,
        provider_count: totalProviders,
        min_providers: minProviders,
        single_provider_mode: singleProviderMode,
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
            reason: gateReason,
            detail: gateDetail,
        },
        confirmed,
        needs_verification: needsVerification,
        minority_dissent: minorityDissent,
    };
}

/**
 * Render a clean, secret-safe, injection-hardened Markdown PR consensus scorecard.
 * @param {ReturnType<typeof evaluatePrConsensus>} report
 * @returns {string}
 */
export function renderPrGateMarkdown(report) {
    const statusLabel = report.gate.blocked ? 'BLOCKED' : 'PASSED';
    const ratioPct = (report.consensus.agreement_ratio * 100).toFixed(0);
    const safeProviders = (report.providers ?? [])
        .map((p) => sanitizeMarkdownText(redactSecrets(p).text, 64))
        .filter(Boolean)
        .join(', ') || 'none';
    const safeReason = sanitizeMarkdownText(redactSecrets(report.gate.detail ?? report.gate.reason).text, 400);

    const lines = [
        `## Claude Octopus PR Consensus Gate — ${statusLabel}`,
        '',
        '| Metric | Value |',
        '| --- | --- |',
        `| Gate Status | **${statusLabel}** (\`fail-on-severity=${sanitizeMarkdownText(report.fail_on_severity, 32)}\`, \`threshold=${report.threshold_pct}%\`) |`,
        `| Participating Providers | ${report.provider_count} (${safeProviders}) |`,
        `| Consensus Level | \`${sanitizeMarkdownText(report.consensus.consensus_level, 32)}\` (agreement_ratio=${report.consensus.agreement_ratio.toFixed(4)} / ${ratioPct}%, consensus_score=${report.consensus.consensus_score.toFixed(4)}) |`,
        `| Confirmed Findings | ${report.counts.confirmed} (${report.counts.blocking} blocking) |`,
        `| Needs Verification | ${report.counts.needs_verification} |`,
        `| Minority Dissent | ${report.counts.minority_dissent} |`,
        '',
        `> ${safeReason}`,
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
            const safeFile = sanitizeMarkdownText(redactSecrets(item.file).text, 260);
            const safeCategory = sanitizeMarkdownText(redactSecrets(item.category).text, 64);
            const safeTitle = sanitizeMarkdownText(redactSecrets(item.title).text, 240);
            const itemProviders = (item.providers ?? [])
                .map((/** @type {string} */ p) => sanitizeMarkdownText(redactSecrets(p).text, 64))
                .join(', ');
            lines.push(
                `- **[${item.severity.toUpperCase()}]** (${safeCategory}) ${safeFile}:${item.line} — ${safeTitle} `
                + `(\`${sanitizeMarkdownText(item.consensus_level, 32)}\`, ${item.agreeing}/${item.total} providers [${itemProviders}], `
                + `agreement=${pct}%, score=${item.consensus_score.toFixed(2)})`,
            );
            const firstDetail = item.details.find((/** @type {any} */ d) => d.detail)?.detail;
            if (firstDetail) {
                const safeDetail = sanitizeMarkdownText(redactSecrets(firstDetail).text, 500);
                lines.push(`  - ${safeDetail}`);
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
        minProviders: DEFAULT_MIN_PROVIDERS,
        singleProviderMode: DEFAULT_SINGLE_PROVIDER_MODE,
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
            || name === '--threshold-pct'
            || name === '--min-providers'
            || name === '--single-provider-mode'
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
            } else if (name === '--threshold' || name === '--threshold-pct') {
                const n = Number(val);
                if (!Number.isFinite(n) || n < 0 || n > 100) {
                    return { ok: false, error: `${name} must be in 0..100 (got: ${val})` };
                }
                opts.thresholdPct = n;
            } else if (name === '--min-providers') {
                if (!/^[1-9][0-9]*$/.test(val)) {
                    return { ok: false, error: `--min-providers must be a positive integer >= 1 (got: ${val})` };
                }
                opts.minProviders = Number(val);
            } else if (name === '--single-provider-mode') {
                const norm = val.toLowerCase();
                if (!VALID_SINGLE_PROVIDER_MODES.has(norm)) {
                    return { ok: false, error: `invalid --single-provider-mode: ${val} (expected advisory|block)` };
                }
                opts.singleProviderMode = norm;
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
 * Exit codes: 0 = pass, 1 = gate blocked / insufficient coverage, 2 = invalid args or input reports.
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
            minProviders: opts.minProviders,
            singleProviderMode: opts.singleProviderMode,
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
        return error instanceof InputValidationError ? error.exitCode : 2;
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
