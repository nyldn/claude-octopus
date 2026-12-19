#!/usr/bin/env node
// @ts-check
/**
 * OctoBench Public 24-Task Benchmark Harness (zero-dependency Node 20+ ESM).
 *
 * Supports:
 *   --selftest           Validate corpus schema, all 24 tasks, scorer invariants, and SVG escaping
 *   --stub               Run deterministic offline harness baseline (no live API calls)
 *   --rescore <file>     Recompute all task, category, and overall scores deterministically
 *   --render-svg <out>   Render crisp dark-mode SVG summary chart to <out>
 *   --corpus <file>      Override corpus JSON path (default: ./corpus.json)
 *   --out <file>         Write JSON results to <file>
 *   --json               Print JSON report to stdout
 *   -h, --help           Show usage
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const RUNNER_VERSION = '1.0.0';
export const EXPECTED_TASK_COUNT = 24;
export const ALLOWED_PROVENANCE_MODES = Object.freeze(['deterministic-stub', 'self-reported-live']);
const STUB_INPUT_MODES = new Set(['deterministic-stub', 'deterministic-stub-baseline']);
const DEFAULT_CORPUS_PATH = path.join(path.dirname(fileURLToPath(import.meta.url)), 'corpus.json');

const CATEGORY_LABELS = Object.freeze({
    'security-review': 'Security Review',
    'multi-file-refactor': 'Multi-File Refactor',
    'bug-diagnosis': 'Bug Diagnosis',
    'api-contract-review': 'API Contract Review',
    'architecture': 'Architecture',
    'shell-node-portability': 'Shell/Node Portability',
});

const USAGE = `Usage: node benchmarks/octobench/runner.mjs [options]

OctoBench 24-task engineering benchmark harness (zero-dependency ESM).

Options:
  --selftest           Validate corpus schema, 24 tasks, scorer invariants, and SVG safety
  --stub               Run deterministic offline baseline simulation (no live model calls)
  --rescore <file>     Deterministically rescore a saved results JSON file from raw criteria
  --render-svg <out>   Render dark-mode summary SVG chart to <out>
  --corpus <file>      Path to corpus JSON (default: benchmarks/octobench/corpus.json)
  --out <file>         Write structured JSON output to <file>
  --json               Emit JSON report to stdout
  -h, --help           Show this help
`;

/**
 * Round a finite number to 4 decimal places.
 * @param {number} n
 * @returns {number}
 */
function round4(n) {
    if (!Number.isFinite(n)) return 0;
    return Math.round(n * 10000) / 10000;
}

/**
 * Clamp a number into [min, max].
 * @param {number} n
 * @param {number} min
 * @param {number} max
 * @returns {number}
 */
function clamp(n, min, max) {
    if (!Number.isFinite(n)) return min;
    return Math.min(max, Math.max(min, n));
}

/**
 * Escape XML/SVG text and attribute values to prevent SVG/XML injection.
 * @param {unknown} raw
 * @returns {string}
 */
export function escapeXml(raw) {
    return String(raw ?? '')
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

/**
 * Compute formal consensus metrics matching scripts/lib/consensus.sh.
 * @param {number} agreeing
 * @param {number} total
 * @param {number} maxConfidence
 * @param {number} [thresholdPct]
 */
export function computeConsensus(agreeing, total, maxConfidence, thresholdPct = 75) {
    const safeTotal = Number.isInteger(total) && total > 0 ? total : 0;
    const safeAgreeing = safeTotal > 0 ? clamp(Math.floor(agreeing), 0, safeTotal) : 0;
    const safeConf = round4(clamp(Number(maxConfidence), 0, 1));
    const ratio = safeTotal > 0 ? round4(safeAgreeing / safeTotal) : 0;
    let level = 'unverified';
    if (safeTotal >= 2) {
        level = safeAgreeing * 2 >= safeTotal ? 'confirmed' : 'needs-verification';
    }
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

/**
 * Load corpus JSON and compute both its canonical LF-normalized SHA-256 digest
 * and its raw file-bytes SHA-256 digest (for legacy CRLF checkout compatibility).
 * @param {string} [corpusPath]
 */
export function loadCorpus(corpusPath = DEFAULT_CORPUS_PATH) {
    const resolved = path.resolve(corpusPath);
    const rawBytes = fs.readFileSync(resolved);
    const normalized = rawBytes.toString('utf8').replace(/\r\n/g, '\n');
    const corpus = JSON.parse(normalized);
    const corpus_sha256 = crypto.createHash('sha256').update(normalized, 'utf8').digest('hex');
    const corpus_raw_sha256 = crypto.createHash('sha256').update(rawBytes).digest('hex');
    const corpus_crlf_sha256 = crypto.createHash('sha256').update(normalized.replace(/\n/g, '\r\n'), 'utf8').digest('hex');
    return {
        corpus,
        sha256: corpus_sha256,
        corpus_sha256,
        corpus_raw_sha256,
        corpus_crlf_sha256,
        path: resolved,
    };
}

/**
 * Validate corpus integrity and invariants.
 * @param {any} corpus
 * @returns {string[]} List of validation error messages (empty when valid).
 */
export function validateCorpus(corpus) {
    /** @type {string[]} */
    const errors = [];
    if (!corpus || typeof corpus !== 'object') {
        return ['corpus must be a JSON object'];
    }
    if (corpus.schema_version !== 'octobench/corpus-v1') {
        errors.push(`unexpected schema_version: ${String(corpus.schema_version)}`);
    }
    if (!Array.isArray(corpus.categories) || corpus.categories.length !== 6) {
        errors.push('corpus.categories must list 6 categories');
    }
    if (!Array.isArray(corpus.tasks)) {
        errors.push('corpus.tasks must be an array');
        return errors;
    }
    if (corpus.tasks.length !== EXPECTED_TASK_COUNT) {
        errors.push(`expected exactly ${EXPECTED_TASK_COUNT} tasks, got ${corpus.tasks.length}`);
    }

    const validCategories = new Set(Array.isArray(corpus.categories) ? corpus.categories : []);
    const seenIds = new Set();
    /** @type {Map<string, number>} */
    const categoryCounts = new Map();

    for (let i = 0; i < corpus.tasks.length; i += 1) {
        const task = corpus.tasks[i];
        const prefix = `tasks[${i}]`;
        if (!task || typeof task !== 'object') {
            errors.push(`${prefix}: must be an object`);
            continue;
        }
        if (typeof task.id !== 'string' || !/^OB-\d{2}$/.test(task.id)) {
            errors.push(`${prefix}: invalid id ${String(task.id)}`);
        } else if (seenIds.has(task.id)) {
            errors.push(`${prefix}: duplicate id ${task.id}`);
        } else {
            seenIds.add(task.id);
        }
        if (typeof task.title !== 'string' || task.title.trim().length < 8) {
            errors.push(`${prefix}: title too short`);
        }
        if (!validCategories.has(task.category)) {
            errors.push(`${prefix}: unknown category ${String(task.category)}`);
        } else {
            categoryCounts.set(task.category, (categoryCounts.get(task.category) ?? 0) + 1);
        }
        if (typeof task.weight !== 'number' || !Number.isFinite(task.weight) || task.weight <= 0) {
            errors.push(`${prefix}: weight must be a positive number`);
        }
        if (!Array.isArray(task.expected_failure_modes) || task.expected_failure_modes.length === 0) {
            errors.push(`${prefix}: expected_failure_modes must be a non-empty array`);
        }
        if (!Array.isArray(task.criteria) || task.criteria.length < 2) {
            errors.push(`${prefix}: criteria must have at least 2 entries`);
        } else {
            let weightSum = 0;
            const seenCrit = new Set();
            for (const c of task.criteria) {
                if (!c || typeof c.id !== 'string' || !c.id) {
                    errors.push(`${prefix}: criterion missing id`);
                    continue;
                }
                if (seenCrit.has(c.id)) errors.push(`${prefix}: duplicate criterion id ${c.id}`);
                seenCrit.add(c.id);
                if (typeof c.weight !== 'number' || !Number.isFinite(c.weight) || c.weight <= 0) {
                    errors.push(`${prefix}.${c.id}: weight must be positive`);
                } else {
                    weightSum += c.weight;
                }
                if (!Array.isArray(c.required_signals) || c.required_signals.length === 0) {
                    errors.push(`${prefix}.${c.id}: required_signals must be non-empty`);
                }
            }
            if (Math.abs(weightSum - 1.0) > 1e-6) {
                errors.push(`${prefix}: criterion weights must sum to 1.0 (got ${weightSum.toFixed(4)})`);
            }
        }
    }

    for (const cat of validCategories) {
        if ((categoryCounts.get(cat) ?? 0) === 0) {
            errors.push(`category ${cat} has 0 tasks`);
        }
    }

    return errors;
}

/**
 * Deterministically score a single task given per-criterion scores in [0, 1].
 * @param {{ criteria: { id: string, weight: number }[] }} task
 * @param {Record<string, number>} criterionScores
 * @returns {{ score: number, passed: boolean, criteria: Record<string, number> }}
 */
export function scoreTask(task, criterionScores) {
    let weightedSum = 0;
    let totalWeight = 0;
    /** @type {Record<string, number>} */
    const normalized = {};

    for (const c of task.criteria) {
        const raw = criterionScores && Object.hasOwn(criterionScores, c.id)
            ? Number(criterionScores[c.id])
            : 0;
        const val = round4(clamp(raw, 0, 1));
        normalized[c.id] = val;
        weightedSum += val * c.weight;
        totalWeight += c.weight;
    }

    const score = totalWeight > 0 ? round4(weightedSum / totalWeight) : 0;
    return {
        score,
        passed: score >= 0.8,
        criteria: normalized,
    };
}

/**
 * Aggregate per-task records into category and overall weighted metrics.
 * @param {any} corpus
 * @param {any[]} taskRecords
 */
function aggregateTaskRecords(corpus, taskRecords) {
    const taskById = new Map(corpus.tasks.map((/** @type {any} */ t) => [t.id, t]));
    /** @type {Map<string, { tasks: number, weightSum: number, singleWeighted: number, multiWeighted: number, singlePass: number, multiPass: number }>} */
    const byCat = new Map();
    for (const cat of corpus.categories) {
        byCat.set(cat, { tasks: 0, weightSum: 0, singleWeighted: 0, multiWeighted: 0, singlePass: 0, multiPass: 0 });
    }

    let totalWeight = 0;
    let singleWeighted = 0;
    let multiWeighted = 0;
    let singlePassCount = 0;
    let multiPassCount = 0;
    let confirmedCount = 0;
    let agreementRatioSum = 0;
    let consensusScoreSum = 0;

    for (const rec of taskRecords) {
        const task = taskById.get(rec.id);
        if (!task) continue;
        const w = task.weight;
        totalWeight += w;
        singleWeighted += rec.single_model.score * w;
        multiWeighted += rec.multi_model_consensus.score * w;
        if (rec.single_model.passed) singlePassCount += 1;
        if (rec.multi_model_consensus.passed) multiPassCount += 1;
        if (rec.consensus.consensus_level === 'confirmed') confirmedCount += 1;
        agreementRatioSum += rec.consensus.agreement_ratio;
        consensusScoreSum += rec.consensus.consensus_score;

        const bucket = byCat.get(task.category);
        if (bucket) {
            bucket.tasks += 1;
            bucket.weightSum += w;
            bucket.singleWeighted += rec.single_model.score * w;
            bucket.multiWeighted += rec.multi_model_consensus.score * w;
            if (rec.single_model.passed) bucket.singlePass += 1;
            if (rec.multi_model_consensus.passed) bucket.multiPass += 1;
        }
    }

    const singleOverall = totalWeight > 0 ? round4(singleWeighted / totalWeight) : 0;
    const multiOverall = totalWeight > 0 ? round4(multiWeighted / totalWeight) : 0;
    const count = taskRecords.length;

    const categories = corpus.categories.map((/** @type {string} */ cat) => {
        const b = /** @type {any} */ (byCat.get(cat));
        const s = b.weightSum > 0 ? round4(b.singleWeighted / b.weightSum) : 0;
        const m = b.weightSum > 0 ? round4(b.multiWeighted / b.weightSum) : 0;
        return {
            id: cat,
            label: CATEGORY_LABELS[/** @type {keyof typeof CATEGORY_LABELS} */ (cat)] ?? cat,
            tasks: b.tasks,
            single_model_score: s,
            multi_model_score: m,
            delta: round4(m - s),
            single_pass_count: b.singlePass,
            multi_pass_count: b.multiPass,
        };
    });

    return {
        task_count: count,
        single_model_score: singleOverall,
        multi_model_score: multiOverall,
        delta: round4(multiOverall - singleOverall),
        single_pass_count: singlePassCount,
        multi_pass_count: multiPassCount,
        confirmed_count: confirmedCount,
        confirmed_rate: count > 0 ? round4(confirmedCount / count) : 0,
        mean_agreement_ratio: count > 0 ? round4(agreementRatioSum / count) : 0,
        mean_consensus_score: count > 0 ? round4(consensusScoreSum / count) : 0,
        categories,
    };
}

/**
 * Build deterministic offline stub task records for a validated corpus.
 * @param {any} corpus
 */
function buildStubTaskRecords(corpus) {
    return corpus.tasks.map((/** @type {any} */ task) => {
        const stubSingle = task.stub_signals?.single_model ?? {};
        const stubMulti = task.stub_signals?.multi_model_consensus ?? {};
        const single = scoreTask(task, stubSingle);
        const multi = scoreTask(task, stubMulti);
        const consensus = computeConsensus(
            stubMulti.agreeing ?? 3,
            stubMulti.total ?? 3,
            stubMulti.confidence ?? multi.score,
            75,
        );
        return {
            id: task.id,
            title: task.title,
            category: task.category,
            difficulty: task.difficulty,
            weight: task.weight,
            single_model: {
                ...single,
                confidence: round4(clamp(Number(stubSingle.confidence ?? single.score), 0, 1)),
            },
            multi_model_consensus: {
                ...multi,
                confidence: round4(clamp(Number(stubMulti.confidence ?? multi.score), 0, 1)),
            },
            consensus,
        };
    });
}

/**
 * Verify that supplied and rescored task records match the deterministic stub
 * output for the corpus (criterion scores, pass/score/confidence, and consensus).
 * @param {any} corpus
 * @param {any[]} inputTasks
 * @param {any[]} rescoredTasks
 * @returns {boolean}
 */
function matchesDeterministicStub(corpus, inputTasks, rescoredTasks) {
    const expectedTasks = buildStubTaskRecords(corpus);
    if (rescoredTasks.length !== expectedTasks.length || inputTasks.length !== expectedTasks.length) {
        return false;
    }
    const expectedById = new Map(expectedTasks.map((/** @type {any} */ t) => [t.id, t]));
    const inputById = new Map(inputTasks.map((/** @type {any} */ t) => [t.id, t]));
    const floatDiff = (/** @type {unknown} */ a, /** @type {number} */ b) =>
        typeof a !== 'number' || !Number.isFinite(a) || Math.abs(a - b) > 1e-6;

    for (const rec of rescoredTasks) {
        const exp = expectedById.get(rec.id);
        const raw = inputById.get(rec.id);
        if (!exp || !raw) return false;

        for (const sectionKey of /** @type {const} */ (['single_model', 'multi_model_consensus'])) {
            const rSec = rec[sectionKey];
            const eSec = exp[sectionKey];
            const rawSec = raw[sectionKey];
            if (floatDiff(rSec.score, eSec.score) || rSec.passed !== eSec.passed || floatDiff(rSec.confidence, eSec.confidence)) {
                return false;
            }
            if (rawSec?.score !== undefined && floatDiff(rawSec.score, eSec.score)) return false;
            if (rawSec?.passed !== undefined && rawSec.passed !== eSec.passed) return false;
            const expCritKeys = Object.keys(eSec.criteria);
            const recCritKeys = Object.keys(rSec.criteria);
            if (expCritKeys.length !== recCritKeys.length) return false;
            for (const cid of expCritKeys) {
                if (floatDiff(rSec.criteria[cid], eSec.criteria[cid])) return false;
            }
        }

        const rCon = rec.consensus;
        const eCon = exp.consensus;
        const rawCon = raw.consensus;
        if (
            rCon.agreeing !== eCon.agreeing
            || rCon.total !== eCon.total
            || rCon.consensus_level !== eCon.consensus_level
            || rCon.gate_passed !== eCon.gate_passed
            || rCon.threshold_pct !== eCon.threshold_pct
            || floatDiff(rCon.agreement_ratio, eCon.agreement_ratio)
            || floatDiff(rCon.max_confidence, eCon.max_confidence)
            || floatDiff(rCon.consensus_score, eCon.consensus_score)
        ) {
            return false;
        }
        if (rawCon?.consensus_score !== undefined && floatDiff(rawCon.consensus_score, eCon.consensus_score)) return false;
        if (rawCon?.agreement_ratio !== undefined && floatDiff(rawCon.agreement_ratio, eCon.agreement_ratio)) return false;
        if (rawCon?.consensus_level !== undefined && rawCon.consensus_level !== eCon.consensus_level) return false;
        if (rawCon?.gate_passed !== undefined && rawCon.gate_passed !== eCon.gate_passed) return false;
    }

    return true;
}

/**
 * Execute the deterministic offline stub baseline across all 24 corpus tasks.
 * @param {string} [corpusPath]
 */
export function runStubBenchmark(corpusPath = DEFAULT_CORPUS_PATH) {
    const { corpus, corpus_sha256 } = loadCorpus(corpusPath);
    const errors = validateCorpus(corpus);
    if (errors.length > 0) {
        throw new Error(`Invalid corpus: ${errors.join('; ')}`);
    }

    const tasks = buildStubTaskRecords(corpus);
    const summary = aggregateTaskRecords(corpus, tasks);

    return {
        schema_version: 'octobench/results-v1',
        runner_version: RUNNER_VERSION,
        provenance: {
            mode: 'deterministic-stub',
            live_api_calls: false,
            reproducible: true,
            corpus_sha256,
            disclaimer: 'Deterministic offline harness baseline using corpus rubric fixtures. Not a live LLM leaderboard; attach live model captures and run --rescore for live benchmark measurements.',
        },
        summary,
        tasks,
    };
}

/**
 * Validate a task's criterion score map has complete, finite [0, 1] scores
 * for every criterion defined in the corpus task.
 * @param {any} task
 * @param {any} section
 * @param {string} label
 */
function validateCriterionScores(task, section, label) {
    if (!section || typeof section !== 'object' || Array.isArray(section)) {
        throw new Error(`${label} must be an object`);
    }
    if (!section.criteria || typeof section.criteria !== 'object' || Array.isArray(section.criteria)) {
        throw new Error(`${label}.criteria must be an object`);
    }
    for (const c of task.criteria) {
        if (!Object.hasOwn(section.criteria, c.id)) {
            throw new Error(`${label}.criteria missing required criterion '${c.id}'`);
        }
        const v = section.criteria[c.id];
        if (typeof v !== 'number' || !Number.isFinite(v) || v < 0 || v > 1) {
            throw new Error(`${label}.criteria.${c.id} must be a finite number in [0, 1] (got ${String(v)})`);
        }
    }
    if (section.confidence !== undefined) {
        if (typeof section.confidence !== 'number' || !Number.isFinite(section.confidence) || section.confidence < 0 || section.confidence > 1) {
            throw new Error(`${label}.confidence must be a finite number in [0, 1] (got ${String(section.confidence)})`);
        }
    }
}

/**
 * Recompute all per-task scores, consensus metrics, and rollups deterministically
 * from a saved results file's raw per-criterion scores with strict validation.
 * @param {any} inputResults
 * @param {string} [corpusPath]
 */
export function rescoreResults(inputResults, corpusPath = DEFAULT_CORPUS_PATH) {
    const { corpus, corpus_sha256, corpus_raw_sha256, corpus_crlf_sha256 } = loadCorpus(corpusPath);
    const errors = validateCorpus(corpus);
    if (errors.length > 0) {
        throw new Error(`Invalid corpus: ${errors.join('; ')}`);
    }
    if (!inputResults || typeof inputResults !== 'object' || Array.isArray(inputResults)) {
        throw new Error('Results file must be a JSON object');
    }
    if (inputResults.schema_version !== 'octobench/results-v1') {
        throw new Error(`Invalid results schema_version: expected 'octobench/results-v1', got ${String(inputResults.schema_version)}`);
    }
    if (!inputResults.provenance || typeof inputResults.provenance !== 'object' || Array.isArray(inputResults.provenance)) {
        throw new Error('Results file missing provenance object');
    }
    const recordedCorpusSha = inputResults.provenance.corpus_sha256;
    const acceptedCorpusHashes = new Set([corpus_sha256, corpus_raw_sha256, corpus_crlf_sha256]);
    if (typeof recordedCorpusSha !== 'string' || !acceptedCorpusHashes.has(recordedCorpusSha)) {
        throw new Error(`Results corpus_sha256 mismatch: expected ${corpus_sha256}, got ${String(recordedCorpusSha)}`);
    }
    if (!Array.isArray(inputResults.tasks)) {
        throw new Error('Results file must contain a tasks array');
    }
    if (inputResults.tasks.length !== corpus.tasks.length) {
        throw new Error(`Results must contain exactly ${corpus.tasks.length} tasks (got ${inputResults.tasks.length})`);
    }

    const taskById = new Map(corpus.tasks.map((/** @type {any} */ t) => [t.id, t]));
    const seenTaskIds = new Set();
    const rescoredTasks = inputResults.tasks.map((/** @type {any} */ rec, /** @type {number} */ idx) => {
        if (!rec || typeof rec !== 'object' || Array.isArray(rec)) {
            throw new Error(`tasks[${idx}] must be an object`);
        }
        if (typeof rec.id !== 'string' || !taskById.has(rec.id)) {
            throw new Error(`Unknown task id in results: ${String(rec.id)}`);
        }
        if (seenTaskIds.has(rec.id)) {
            throw new Error(`Duplicate task id in results: ${rec.id}`);
        }
        seenTaskIds.add(rec.id);

        const task = taskById.get(rec.id);
        validateCriterionScores(task, rec.single_model, `${rec.id}.single_model`);
        validateCriterionScores(task, rec.multi_model_consensus, `${rec.id}.multi_model_consensus`);

        const origConsensus = rec.consensus;
        if (!origConsensus || typeof origConsensus !== 'object' || Array.isArray(origConsensus)) {
            throw new Error(`${rec.id}.consensus must be an object`);
        }
        if (typeof origConsensus.total !== 'number' || !Number.isSafeInteger(origConsensus.total) || origConsensus.total < 0) {
            throw new Error(`${rec.id}.consensus.total must be a non-negative integer`);
        }
        if (typeof origConsensus.agreeing !== 'number' || !Number.isSafeInteger(origConsensus.agreeing) || origConsensus.agreeing < 0 || origConsensus.agreeing > origConsensus.total) {
            throw new Error(`${rec.id}.consensus.agreeing must be an integer in 0..total`);
        }
        if (origConsensus.max_confidence !== undefined && (typeof origConsensus.max_confidence !== 'number' || !Number.isFinite(origConsensus.max_confidence) || origConsensus.max_confidence < 0 || origConsensus.max_confidence > 1)) {
            throw new Error(`${rec.id}.consensus.max_confidence must be a finite number in [0, 1]`);
        }
        if (origConsensus.threshold_pct !== undefined && (typeof origConsensus.threshold_pct !== 'number' || !Number.isFinite(origConsensus.threshold_pct) || origConsensus.threshold_pct < 0 || origConsensus.threshold_pct > 100)) {
            throw new Error(`${rec.id}.consensus.threshold_pct must be a finite number in [0, 100]`);
        }

        const single = scoreTask(task, rec.single_model.criteria);
        const multi = scoreTask(task, rec.multi_model_consensus.criteria);
        const consensus = computeConsensus(
            origConsensus.agreeing,
            origConsensus.total,
            origConsensus.max_confidence ?? rec.multi_model_consensus.confidence ?? multi.score,
            origConsensus.threshold_pct ?? 75,
        );
        return {
            id: task.id,
            title: task.title,
            category: task.category,
            difficulty: task.difficulty,
            weight: task.weight,
            single_model: {
                ...single,
                confidence: round4(clamp(Number(rec.single_model.confidence ?? single.score), 0, 1)),
            },
            multi_model_consensus: {
                ...multi,
                confidence: round4(clamp(Number(rec.multi_model_consensus.confidence ?? multi.score), 0, 1)),
            },
            consensus,
        };
    });

    if (seenTaskIds.size !== corpus.tasks.length) {
        const missing = corpus.tasks.map((/** @type {any} */ t) => t.id).filter((/** @type {string} */ id) => !seenTaskIds.has(id));
        throw new Error(`Results missing required corpus task(s): ${missing.join(', ')}`);
    }

    const summary = aggregateTaskRecords(corpus, rescoredTasks);
    const origSummary = inputResults.summary;
    let summaryDrift = false;
    if (!origSummary || typeof origSummary !== 'object' || Array.isArray(origSummary)) {
        summaryDrift = true;
    } else {
        const floatDiff = (/** @type {unknown} */ a, /** @type {number} */ b) =>
            typeof a !== 'number' || !Number.isFinite(a) || Math.abs(a - b) > 1e-6;
        const intDiff = (/** @type {unknown} */ a, /** @type {number} */ b) =>
            a !== b;
        summaryDrift =
            floatDiff(origSummary.single_model_score, summary.single_model_score)
            || floatDiff(origSummary.multi_model_score, summary.multi_model_score)
            || floatDiff(origSummary.delta, summary.delta)
            || intDiff(origSummary.confirmed_count, summary.confirmed_count)
            || (origSummary.task_count !== undefined && intDiff(origSummary.task_count, summary.task_count))
            || (origSummary.single_pass_count !== undefined && intDiff(origSummary.single_pass_count, summary.single_pass_count))
            || (origSummary.multi_pass_count !== undefined && intDiff(origSummary.multi_pass_count, summary.multi_pass_count))
            || (origSummary.confirmed_rate !== undefined && floatDiff(origSummary.confirmed_rate, summary.confirmed_rate))
            || (origSummary.mean_agreement_ratio !== undefined && floatDiff(origSummary.mean_agreement_ratio, summary.mean_agreement_ratio))
            || (origSummary.mean_consensus_score !== undefined && floatDiff(origSummary.mean_consensus_score, summary.mean_consensus_score));
        if (!summaryDrift) {
            if (!Array.isArray(origSummary.categories) || origSummary.categories.length !== summary.categories.length) {
                summaryDrift = true;
            } else {
                const origCatById = new Map();
                for (const c of origSummary.categories) {
                    if (!c || typeof c !== 'object' || typeof c.id !== 'string' || origCatById.has(c.id)) {
                        summaryDrift = true;
                        break;
                    }
                    origCatById.set(c.id, c);
                }
                if (!summaryDrift) {
                    for (const cat of summary.categories) {
                        const oc = origCatById.get(cat.id);
                        if (!oc
                            || intDiff(oc.tasks, cat.tasks)
                            || intDiff(oc.single_pass_count, cat.single_pass_count)
                            || intDiff(oc.multi_pass_count, cat.multi_pass_count)
                            || floatDiff(oc.single_model_score, cat.single_model_score)
                            || floatDiff(oc.multi_model_score, cat.multi_model_score)
                            || floatDiff(oc.delta, cat.delta)) {
                            summaryDrift = true;
                            break;
                        }
                    }
                }
            }
        }
    }

    // Restrict provenance.mode strictly to allowlisted values ('deterministic-stub' | 'self-reported-live').
    // Never forward arbitrary mode strings (e.g. 'live') or live_api_calls=true on --rescore.
    const rawMode = typeof inputResults.provenance.mode === 'string'
        ? inputResults.provenance.mode.trim()
        : '';
    const isStubMode = rawMode === '' || STUB_INPUT_MODES.has(rawMode);
    const claimedLive = inputResults.provenance.live_api_calls === true
        || inputResults.provenance.claimed_live_api_calls === true
        || !isStubMode;

    const stubMatches = !claimedLive && matchesDeterministicStub(corpus, inputResults.tasks, rescoredTasks);
    const stubReproducible = stubMatches && inputResults.provenance.reproducible !== false;

    const provenance = claimedLive
        ? {
            ...inputResults.provenance,
            mode: 'self-reported-live',
            live_api_calls: false,
            claimed_live_api_calls: true,
            verified_live: false,
            reproducible: false,
            rescored: true,
            corpus_sha256,
            summary_drift_detected: summaryDrift,
        }
        : {
            ...inputResults.provenance,
            mode: 'deterministic-stub',
            live_api_calls: false,
            verified_live: false,
            reproducible: stubReproducible,
            rescored: true,
            corpus_sha256,
            summary_drift_detected: summaryDrift,
        };

    return {
        schema_version: 'octobench/results-v1',
        runner_version: RUNNER_VERSION,
        provenance,
        summary,
        tasks: rescoredTasks,
    };
}

/**
 * Render a clean, dark-mode, XML-escaped SVG summarizing OctoBench results.
 * Clearly labels deterministic stub and self-reported live provenance so charts are never misrepresented.
 * @param {any} results
 * @returns {string}
 */
export function renderHeroSvg(results) {
    const summary = results.summary;
    const rawMode = typeof results?.provenance?.mode === 'string' ? results.provenance.mode.trim() : '';
    const isVerifiedLive = results?.provenance?.live_api_calls === true && results?.provenance?.verified_live === true;
    const isSelfReportedLive = !isVerifiedLive && (
        results?.provenance?.claimed_live_api_calls === true
        || results?.provenance?.live_api_calls === true
        || (rawMode !== '' && !STUB_INPUT_MODES.has(rawMode))
    );
    const modeBadge = isVerifiedLive
        ? 'LIVE MULTI-MODEL RUN'
        : isSelfReportedLive
            ? 'SELF-REPORTED LIVE RUN (UNVERIFIED)'
            : 'DETERMINISTIC HARNESS BASELINE (STUB)';
    const badgeColor = isVerifiedLive ? '#10b981' : '#f59e0b';
    const badgeBg = isVerifiedLive ? '#064e3b' : '#451a03';

    const multiPct = (clamp(summary.multi_model_score, 0, 1) * 100).toFixed(1);
    const singlePct = (clamp(summary.single_model_score, 0, 1) * 100).toFixed(1);
    const deltaPts = (summary.delta * 100).toFixed(1);
    const deltaPrefix = summary.delta >= 0 ? '+' : '';
    const confirmedRatePct = (clamp(summary.confirmed_rate, 0, 1) * 100).toFixed(0);
    const meanConsensus = clamp(summary.mean_consensus_score, 0, 1).toFixed(2);
    const corpusShortHash = String(results?.provenance?.corpus_sha256 ?? 'unknown').slice(0, 12);

    const width = 920;
    const height = 500;
    const chartLeft = 215;
    const barMaxWidth = 540;
    const rowStartY = 212;
    const rowStep = 40;

    const categoryRows = (summary.categories ?? []).map((/** @type {any} */ cat, /** @type {number} */ idx) => {
        const y = rowStartY + idx * rowStep;
        const mRatio = clamp(cat.multi_model_score, 0, 1);
        const sRatio = clamp(cat.single_model_score, 0, 1);
        const mWidth = Math.max(2, Math.round(mRatio * barMaxWidth));
        const sWidth = Math.max(2, Math.round(sRatio * barMaxWidth));
        const mPct = (mRatio * 100).toFixed(1);
        const sPct = (sRatio * 100).toFixed(1);
        const dPct = ((mRatio - sRatio) * 100).toFixed(1);
        const dLabel = `${mRatio >= sRatio ? '+' : ''}${dPct} pts`;
        return [
            `  <g transform="translate(0, ${y})">`,
            `    <text x="200" y="13" text-anchor="end" fill="#e2e8f0" font-size="13" font-weight="600">${escapeXml(cat.label)}</text>`,
            `    <text x="200" y="28" text-anchor="end" fill="#94a3b8" font-size="11">${escapeXml(`${cat.tasks} tasks`)}</text>`,
            `    <rect x="${chartLeft}" y="2" width="${barMaxWidth}" height="12" rx="4" fill="#1e293b"/>`,
            `    <rect x="${chartLeft}" y="2" width="${mWidth}" height="12" rx="4" fill="url(#barMulti)"/>`,
            `    <text x="${chartLeft + mWidth + 8}" y="12" fill="#e0e7ff" font-size="11" font-weight="600">${escapeXml(`${mPct}%`)}</text>`,
            `    <rect x="${chartLeft}" y="18" width="${barMaxWidth}" height="10" rx="4" fill="#1e293b"/>`,
            `    <rect x="${chartLeft}" y="18" width="${sWidth}" height="10" rx="4" fill="#64748b"/>`,
            `    <text x="${chartLeft + sWidth + 8}" y="27" fill="#94a3b8" font-size="10">${escapeXml(`${sPct}%`)}</text>`,
            `    <text x="${width - 32}" y="18" text-anchor="end" fill="#22d3ee" font-size="12" font-weight="600">${escapeXml(dLabel)}</text>`,
            `  </g>`,
        ].join('\n');
    }).join('\n');

    const titleText = 'OctoBench — 24-Task Multi-Model Evaluation Harness';
    const subtitleText = 'Weighted rubric score across 6 engineering categories (deterministic rescoring + formal consensus metrics)';
    const footerLine = isVerifiedLive
        ? `Corpus SHA-256: ${corpusShortHash} | 24 tasks across 6 categories | consensus_score = agreement_ratio * max_confidence`
        : isSelfReportedLive
            ? `Self-reported live run (unverified by runner, verified_live=false) | Corpus SHA-256: ${corpusShortHash}`
            : `Deterministic offline harness baseline (stub fixtures, live_api_calls=false) | Corpus SHA-256: ${corpusShortHash} | Reproduce: node benchmarks/octobench/runner.mjs --stub`;

    return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}" role="img" aria-labelledby="octobench-title octobench-desc">
  <title id="octobench-title">${escapeXml(titleText)}</title>
  <desc id="octobench-desc">${escapeXml(`${subtitleText}. Mode: ${modeBadge}.`)}</desc>
  <defs>
    <linearGradient id="bgGrad" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#0b1120"/>
      <stop offset="100%" stop-color="#111827"/>
    </linearGradient>
    <linearGradient id="barMulti" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#6366f1"/>
      <stop offset="100%" stop-color="#22d3ee"/>
    </linearGradient>
  </defs>

  <style>
    text { font-family: ui-sans-serif, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }
  </style>

  <rect width="${width}" height="${height}" rx="16" fill="url(#bgGrad)" stroke="#1e293b" stroke-width="1.5"/>

  <!-- Header -->
  <text x="32" y="42" fill="#f8fafc" font-size="20" font-weight="700">${escapeXml(titleText)}</text>
  <text x="32" y="64" fill="#94a3b8" font-size="12.5">${escapeXml(subtitleText)}</text>

  <!-- Provenance Badge -->
  <rect x="${width - 338}" y="22" width="306" height="28" rx="14" fill="${badgeBg}" stroke="${badgeColor}" stroke-width="1"/>
  <text x="${width - 185}" y="40" text-anchor="middle" fill="${badgeColor}" font-size="10.5" font-weight="700" letter-spacing="0.4">${escapeXml(modeBadge)}</text>

  <!-- KPI Cards -->
  <g transform="translate(32, 86)">
    <rect x="0" y="0" width="204" height="72" rx="10" fill="#131c31" stroke="#312e81" stroke-width="1"/>
    <text x="16" y="24" fill="#a5b4fc" font-size="11" font-weight="600">MULTI-MODEL CONSENSUS</text>
    <text x="16" y="54" fill="#f8fafc" font-size="26" font-weight="700">${escapeXml(`${multiPct}%`)}</text>
    <text x="116" y="54" fill="#22d3ee" font-size="12" font-weight="600">${escapeXml(`${summary.multi_pass_count}/${summary.task_count} pass`)}</text>

    <rect x="218" y="0" width="204" height="72" rx="10" fill="#131c31" stroke="#1e293b" stroke-width="1"/>
    <text x="234" y="24" fill="#94a3b8" font-size="11" font-weight="600">SINGLE-MODEL BASELINE</text>
    <text x="234" y="54" fill="#cbd5e1" font-size="26" font-weight="700">${escapeXml(`${singlePct}%`)}</text>
    <text x="334" y="54" fill="#94a3b8" font-size="12" font-weight="600">${escapeXml(`${summary.single_pass_count}/${summary.task_count} pass`)}</text>

    <rect x="436" y="0" width="204" height="72" rx="10" fill="#131c31" stroke="#155e75" stroke-width="1"/>
    <text x="452" y="24" fill="#67e8f9" font-size="11" font-weight="600">CONSENSUS LIFT</text>
    <text x="452" y="54" fill="#22d3ee" font-size="26" font-weight="700">${escapeXml(`${deltaPrefix}${deltaPts} pts`)}</text>

    <rect x="654" y="0" width="202" height="72" rx="10" fill="#131c31" stroke="#1e293b" stroke-width="1"/>
    <text x="670" y="24" fill="#94a3b8" font-size="11" font-weight="600">CONFIRMED / MEAN SCORE</text>
    <text x="670" y="54" fill="#f8fafc" font-size="22" font-weight="700">${escapeXml(`${confirmedRatePct}%`)}</text>
    <text x="738" y="54" fill="#a5b4fc" font-size="13" font-weight="600">${escapeXml(`score ${meanConsensus}`)}</text>
  </g>

  <!-- Legend -->
  <g transform="translate(215, 184)">
    <rect x="0" y="-10" width="14" height="10" rx="3" fill="url(#barMulti)"/>
    <text x="20" y="-1" fill="#e2e8f0" font-size="11.5" font-weight="600">Multi-Model Consensus</text>
    <rect x="185" y="-10" width="14" height="10" rx="3" fill="#64748b"/>
    <text x="205" y="-1" fill="#94a3b8" font-size="11.5">Single-Model Baseline</text>
    <text x="673" y="-1" text-anchor="end" fill="#64748b" font-size="11">Delta</text>
  </g>

  <!-- Category Bars -->
${categoryRows}

  <!-- Footer -->
  <line x1="32" y1="${height - 42}" x2="${width - 32}" y2="${height - 42}" stroke="#1e293b" stroke-width="1"/>
  <text x="32" y="${height - 18}" fill="#64748b" font-size="11">${escapeXml(footerLine)}</text>
</svg>
`;
}

/**
 * Run harness self-tests covering corpus schema, scorer invariants, rescore idempotence, and SVG escaping.
 * @param {string} [corpusPath]
 */
export function runSelfTest(corpusPath = DEFAULT_CORPUS_PATH) {
    /** @type {string[]} */
    const failures = [];
    const { corpus, sha256 } = loadCorpus(corpusPath);
    for (const err of validateCorpus(corpus)) {
        failures.push(`corpus: ${err}`);
    }

    // Scorer boundary & monotonicity checks
    const sampleTask = corpus.tasks[0];
    if (sampleTask) {
        const zeroMap = Object.fromEntries(sampleTask.criteria.map((/** @type {any} */ c) => [c.id, 0]));
        const oneMap = Object.fromEntries(sampleTask.criteria.map((/** @type {any} */ c) => [c.id, 1]));
        const midMap = Object.fromEntries(sampleTask.criteria.map((/** @type {any} */ c, /** @type {number} */ i) => [c.id, i === 0 ? 0.5 : 0]));
        const z = scoreTask(sampleTask, zeroMap).score;
        const m = scoreTask(sampleTask, midMap).score;
        const o = scoreTask(sampleTask, oneMap).score;
        if (z !== 0) failures.push(`scorer zero invariant failed: got ${z}`);
        if (o !== 1) failures.push(`scorer unit invariant failed: got ${o}`);
        if (!(z <= m && m <= o)) failures.push(`scorer monotonicity failed: ${z} <= ${m} <= ${o}`);
    }

    // Consensus scoring checks
    const cConf = computeConsensus(3, 4, 0.8, 75);
    if (cConf.consensus_level !== 'confirmed' || cConf.agreement_ratio !== 0.75 || cConf.consensus_score !== 0.6 || !cConf.gate_passed) {
        failures.push(`consensus confirmed invariant failed: ${JSON.stringify(cConf)}`);
    }
    const cNeeds = computeConsensus(1, 3, 0.9, 75);
    if (cNeeds.consensus_level !== 'needs-verification' || cNeeds.gate_passed) {
        failures.push(`consensus needs-verification invariant failed: ${JSON.stringify(cNeeds)}`);
    }
    const cUnv = computeConsensus(1, 1, 0.95, 75);
    if (cUnv.consensus_level !== 'unverified') {
        failures.push(`consensus unverified invariant failed: ${JSON.stringify(cUnv)}`);
    }

    // Stub + rescore idempotence + drift detection
    if (failures.length === 0) {
        const stubRes = runStubBenchmark(corpusPath);
        const rescoredClean = rescoreResults(stubRes, corpusPath);
        if (rescoredClean.provenance.summary_drift_detected !== false) {
            failures.push('rescore reported unexpected drift on untouched stub results');
        }
        const tampered = structuredClone(stubRes);
        tampered.summary.multi_model_score = 0.1234;
        const rescoredTampered = rescoreResults(tampered, corpusPath);
        if (rescoredTampered.provenance.summary_drift_detected !== true) {
            failures.push('rescore failed to detect tampered aggregate summary');
        }
        if (rescoredTampered.summary.multi_model_score !== stubRes.summary.multi_model_score) {
            failures.push('rescore did not restore exact canonical score');
        }

        // SVG escaping check
        const hostile = structuredClone(stubRes);
        hostile.summary.categories[0].label = '<script>alert("x&y\'z")</script>';
        const svg = renderHeroSvg(hostile);
        if (svg.includes('<script>')) {
            failures.push('renderHeroSvg failed to escape <script> tag');
        }
        if (!svg.includes('&lt;script&gt;alert(&quot;x&amp;y&#39;z&quot;)&lt;/script&gt;')) {
            failures.push('renderHeroSvg XML escaping incomplete');
        }
        if (!svg.includes('DETERMINISTIC HARNESS BASELINE (STUB)')) {
            failures.push('renderHeroSvg missing explicit stub baseline provenance badge');
        }
    }

    return {
        ok: failures.length === 0,
        tasks_validated: Array.isArray(corpus.tasks) ? corpus.tasks.length : 0,
        corpus_sha256: sha256,
        failures,
    };
}

/**
 * Parse CLI arguments for OctoBench runner.
 * @param {string[]} argv
 */
export function parseOctoBenchArgs(argv) {
    const opts = {
        selftest: false,
        stub: false,
        rescore: /** @type {string | null} */ (null),
        renderSvg: /** @type {string | null} */ (null),
        corpus: DEFAULT_CORPUS_PATH,
        out: /** @type {string | null} */ (null),
        json: false,
        help: false,
    };

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        const eq = arg.startsWith('--') ? arg.indexOf('=') : -1;
        const name = eq > 0 ? arg.slice(0, eq) : arg;

        if (arg === '-h' || arg === '--help') opts.help = true;
        else if (arg === '--selftest') opts.selftest = true;
        else if (arg === '--stub') opts.stub = true;
        else if (arg === '--json') opts.json = true;
        else if (name === '--rescore' || name === '--render-svg' || name === '--corpus' || name === '--out') {
            const inline = eq > 0;
            const val = inline ? arg.slice(eq + 1) : argv[i + 1];
            if (!val || (!inline && val.startsWith('-'))) {
                return { ok: false, error: `${name} requires a path` };
            }
            if (!inline) i += 1;
            if (name === '--rescore') opts.rescore = val;
            else if (name === '--render-svg') opts.renderSvg = val;
            else if (name === '--corpus') opts.corpus = val;
            else if (name === '--out') opts.out = val;
        } else {
            return { ok: false, error: `unknown option: ${arg}` };
        }
    }

    return { ok: true, options: opts };
}

/**
 * CLI entrypoint for OctoBench runner.
 * @param {string[]} argv
 * @param {{ stdout?: (s: string) => void, stderr?: (s: string) => void }} [io]
 * @returns {number}
 */
export function runOctoBenchCli(argv, io = {}) {
    const out = io.stdout ?? ((s) => { process.stdout.write(s); });
    const err = io.stderr ?? ((s) => { process.stderr.write(s); });

    const parsed = parseOctoBenchArgs(argv);
    if (!parsed.ok) {
        err(`octobench: ${parsed.error}\n${USAGE}`);
        return 2;
    }
    const opts = parsed.options;
    if (opts.help || (!opts.selftest && !opts.stub && !opts.rescore && !opts.renderSvg)) {
        out(USAGE);
        return 0;
    }

    try {
        /** @type {ReturnType<typeof runSelfTest> | null} */
        let selfReport = null;
        if (opts.selftest) {
            selfReport = runSelfTest(opts.corpus);
            if (!selfReport.ok) {
                if (opts.json) {
                    out(`${JSON.stringify(selfReport, null, 2)}\n`);
                } else {
                    err(`OctoBench selftest FAILED:\n- ${selfReport.failures.join('\n- ')}\n`);
                }
                return 1;
            }
            if (!opts.stub && !opts.rescore && !opts.renderSvg) {
                if (opts.json) {
                    out(`${JSON.stringify(selfReport, null, 2)}\n`);
                } else {
                    out(`OctoBench selftest PASSED (${selfReport.tasks_validated} tasks, corpus sha256=${selfReport.corpus_sha256.slice(0, 12)})\n`);
                }
                return 0;
            }
        }

        /** @type {any} */
        let results = null;
        if (opts.rescore) {
            const raw = JSON.parse(fs.readFileSync(path.resolve(opts.rescore), 'utf8'));
            results = rescoreResults(raw, opts.corpus);
        } else if (opts.stub || opts.renderSvg) {
            results = runStubBenchmark(opts.corpus);
        }

        if (results && opts.out) {
            const outPath = path.resolve(opts.out);
            fs.mkdirSync(path.dirname(outPath), { recursive: true });
            fs.writeFileSync(outPath, `${JSON.stringify(results, null, 2)}\n`, 'utf8');
        }

        if (results && opts.renderSvg) {
            const svgPath = path.resolve(opts.renderSvg);
            fs.mkdirSync(path.dirname(svgPath), { recursive: true });
            fs.writeFileSync(svgPath, renderHeroSvg(results), 'utf8');
        }

        if (results) {
            if (opts.json) {
                const payload = selfReport ? { selftest: selfReport, run: results } : results;
                out(`${JSON.stringify(payload, null, 2)}\n`);
            } else {
                if (selfReport) {
                    out(`OctoBench selftest PASSED (${selfReport.tasks_validated} tasks, corpus sha256=${selfReport.corpus_sha256.slice(0, 12)})\n`);
                }
                const s = results.summary;
                const normalizedDelta = Math.abs(s.delta) < 1e-12 ? 0 : s.delta;
                const deltaPrefix = normalizedDelta >= 0 ? '+' : '';
                out(
                    `OctoBench (${results.provenance.mode}): `
                    + `multi-model=${(s.multi_model_score * 100).toFixed(1)}% `
                    + `vs single-model=${(s.single_model_score * 100).toFixed(1)}% `
                    + `(delta=${deltaPrefix}${(normalizedDelta * 100).toFixed(1)} pts, confirmed=${s.confirmed_count}/${s.task_count})\n`,
                );
            }
        }

        return 0;
    } catch (error) {
        err(`octobench: ${error instanceof Error ? error.message : String(error)}\n`);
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
    process.exitCode = runOctoBenchCli(process.argv.slice(2));
}
