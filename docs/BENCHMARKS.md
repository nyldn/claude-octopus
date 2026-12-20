# OctoBench: Public 24-Task Evaluation Harness

![OctoBench 24-Task Live Multi-Model Benchmark](../assets/octobench-hero.svg)

> **Provenance disclosure:** The SVG chart above is rendered directly from [`benchmarks/octobench/results-live-v12.json`](../benchmarks/octobench/results-live-v12.json) via `node benchmarks/octobench/runner.mjs --rescore benchmarks/octobench/results-live-v12.json --render-svg assets/octobench-hero.svg` (`summary_drift_detected: false`). It reflects a **2026-12-19 blind 24-task live run** across three independent model families (`claude-sonnet-5-5`, `gpt-6.2-sol`, `gemini-4-neon`), synthesized blindly by `claude-opus-5-5` and graded blindly via randomized per-task A/B rubric scoring averaged across two judges (`gpt-6.3-astra` and `claude-opus-5-5`; note the direct self-judging overlap disclosed below). Because the offline `--rescore` verifier cannot cryptographically attest remote API execution after the fact, the chart intentionally retains the `SELF-REPORTED LIVE RUN (UNVERIFIED)` badge (`verified_live: false`). An offline `--stub` harness baseline is also included for zero-network CI verification.

## 2026-12-19 Blind Live Run Results (`v12.0.0` Corpus)

- **Overall weighted score:** **88.1%** multi-model consensus (`18/24` tasks passing `>= 80%`) vs **81.1%** single-model baseline (`14/24` passing) — **`+7.0` percentage points** (`+0.0705`) across all 6 categories.
- **Single-model baseline:** `claude-sonnet-5-5` (blind: received only task `id`, `title`, `category`, `difficulty`, and `summary` — no rubric criteria or expected failure modes).
- **Multi-model panel:** `claude-sonnet-5-5` + `gpt-6.2-sol` + `gemini-4-neon`, synthesized blindly by `claude-opus-5-5` (`24/24` tasks reached 3/3 core root-cause agreement; mean consensus score `0.92`).
- **Blind dual-judge scoring:** Per-task randomized A/B order (`ab-key` withheld from judges); each criterion scored in `{0.0, 0.25, 0.5, 0.75, 1.0}` independently by `gpt-6.3-astra` and `claude-opus-5-5` and averaged.
- **Bias, confound & limitation note:**
  - **Synthesizer capability confound:** `claude-opus-5-5` synthesized the 3-family panel responses while the single-model baseline was `claude-sonnet-5-5`. Part of the `+7.0` pt gain may therefore reflect Opus synthesis capacity rather than multi-family diversity alone.
  - **Direct self-judging & model-family overlap:** `claude-opus-5-5` served as **both** the consensus synthesizer **and** one of the two blind rubric judges (`gpt-6.3-astra` was the other), creating direct self-judging overlap (in addition to sharing the Claude model family with the `claude-sonnet-5-5` panelist and single-model baseline). Although A/B order was randomized and labels were withheld, self-preference bias from `claude-opus-5-5` scoring its own synthesized output cannot be ruled out.
  - **Offline audit scope (`reproducible: false`, `verified_live: false`):** [`benchmarks/octobench/results-live-v12.json`](../benchmarks/octobench/results-live-v12.json) preserves the stored per-criterion scores so anyone can deterministically recompute weighted task, category, and overall aggregates offline via `--rescore`. Raw model transcripts and individual judge logs are not checked into git, so `--rescore` enforces `reproducible: false` and `verified_live: false`.

| Category | Tasks | Single-Model (`claude-sonnet-5-5`) | Multi-Model Consensus (Opus-synthesized, 3 families) | Delta | Pass (`>= 80%`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Security Review | 4 | 86.4% | **92.9%** | +6.6 pts | 3/4 vs 3/4 |
| Multi-File Refactor | 4 | 79.7% | **90.0%** | +10.3 pts | 3/4 vs 2/4 |
| Bug Diagnosis | 4 | 89.0% | **94.0%** | +5.1 pts | 4/4 vs 4/4 |
| API Contract Review | 4 | 83.4% | **95.1%** | +11.7 pts | 4/4 vs 3/4 |
| Architecture | 4 | 68.9% | **73.3%** | +4.4 pts | 2/4 vs 0/4 |
| Shell/Node Portability | 4 | 78.8% | **83.0%** | +4.2 pts | 2/4 vs 2/4 |
| **Overall (weighted)** | **24** | **81.1%** | **88.1%** | **+7.0 pts** | **18/24 vs 14/24** |

## Purpose

OctoBench is a zero-dependency Node.js 20+ evaluation harness designed to measure where multi-model consensus orchestration outperforms single-model execution across realistic software engineering tasks — and where disagreement needs human verification.

Key design goals:

1. **Deterministic scoring:** Every task uses explicit weighted criteria summing to `1.0`. Aggregates are recomputed directly from raw per-criterion scores so third parties can audit any published results file with `--rescore`.
2. **Honest provenance:** Every output artifact records `provenance.mode`, `provenance.live_api_calls`, and the LF-normalized `corpus_sha256` SHA-256 digest of `benchmarks/octobench/corpus.json` (with legacy raw-byte hash fallback in `--rescore` for CRLF checkouts).
3. **Formal consensus accounting:** Multi-model tasks are scored with the same consensus model used across `/octo:review`, `/octo:council`, and the GitHub PR Consensus Gate.

## Task Taxonomy (24 Tasks)

`benchmarks/octobench/corpus.json` defines 24 tasks evenly distributed across 6 categories (4 tasks per category):

| Category | Tasks | Focus |
| --- | --- | --- |
| `security-review` | `OB-01` – `OB-04` | GitHub Actions expression injection, symlink traversal escape, prompt-injection delimiter breakout, credential leakage redaction |
| `multi-file-refactor` | `OB-05` – `OB-08` | Shared helper extraction, backward-compatible schema migration, CLI modularization, token-budgeted context packing |
| `bug-diagnosis` | `OB-09` – `OB-12` | Incremental checkpoint invalidation, consensus boundary math, orphaned worker cleanup, prototype pollution prevention |
| `api-contract-review` | `OB-13` – `OB-16` | Closed JSON Schema evolution, distinct-provider finding deduplication, MCP retry error contracts, benchmark provenance |
| `architecture` | `OB-17` – `OB-20` | Cross-lab model-family diversity quorum, zero-network statusline caching, repo-map ranking, fail-closed PR consensus gates |
| `shell-node-portability` | `OB-21` – `OB-24` | Bash 3.2 compatibility, POSIX/Windows Node ESM paths, XML/SVG injection escaping, octal-safe shell arithmetic |

Hard tasks carry weight `1.25`; medium tasks carry weight `1.0`. A task counts as passing when its weighted criterion score is `>= 0.80`.

## Formal Consensus Scoring Model

OctoBench uses the same formal scoring equations implemented in `scripts/lib/consensus.sh` and `scripts/helpers/octo-pr-gate.mjs`:

- **`agreement_ratio`** = `agreeing / total` (clamped to `[0, 1]`, or `0` when `total == 0`)
- **`consensus_score`** = `agreement_ratio * max_confidence`
- **`consensus_level`**:
  - `confirmed`: `total >= 2` and `agreeing * 2 >= total`
  - `needs-verification`: `total >= 2` and `agreeing * 2 < total`
  - `unverified`: `total <= 1`
- **Default gate threshold:** `75%` (`agreeing * 100 >= total * 75`)

## Reproducibility Commands

All commands run offline with Node 20+ and zero external packages:

```bash
# 1. Validate all 24 tasks, rubric weights, scorer invariants, and SVG escaping
node benchmarks/octobench/runner.mjs --selftest

# 2. Run the deterministic offline stub baseline and save JSON output
node benchmarks/octobench/runner.mjs --stub --out /tmp/octobench-stub.json

# 3. Recompute weighted scores and regenerate the checked-in live hero SVG from stored per-criterion records
node benchmarks/octobench/runner.mjs --rescore benchmarks/octobench/results-live-v12.json --render-svg assets/octobench-hero.svg --json

# 4. Render a separate stub baseline SVG without overwriting the checked-in live hero SVG
node benchmarks/octobench/runner.mjs --stub --render-svg /tmp/octobench-stub.svg
```

## Stub Runs vs Rescored Live Captures

| Property | Offline Stub Baseline (`--stub`) | Rescored External Live Capture (`--rescore`) |
| --- | --- | --- |
| `provenance.mode` | `"deterministic-stub"` | `"self-reported-live"` |
| `provenance.live_api_calls` | `false` | `false` (`claimed_live_api_calls: true`, `verified_live: false`) |
| `provenance.reproducible` | `true` | `false` (enforced by `--rescore`; raw model transcripts and judge logs are external) |
| Network / API keys required | None | Provider credentials during external capture; offline during `--rescore` |
| SVG provenance badge | Amber `DETERMINISTIC HARNESS BASELINE (STUB)` | Amber `SELF-REPORTED LIVE RUN (UNVERIFIED)` |
| Purpose | CI verification, scorer regression testing, chart generation | Deterministic independent audit of externally captured model runs |

When publishing live OctoBench numbers:

1. Preserve the exact `schema_version` (`"octobench/results-v1"`) and LF-normalized `corpus_sha256` digest of `benchmarks/octobench/corpus.json` (`--rescore` also accepts legacy raw-byte SHA-256 digests from CRLF checkouts, while rejecting missing, duplicate, or unknown task IDs and mismatched hashes).
2. Record complete finite `[0.0, 1.0]` per-criterion scores, valid consensus counts (`0 <= agreeing <= total`), and confidence for all 24 corpus tasks (`OB-01` through `OB-24`).
3. Run `node benchmarks/octobench/runner.mjs --rescore <capture.json>` and confirm `provenance.summary_drift_detected === false` across `confirmed_count`, `multi_model_score`, `single_model_score`, and `delta`.
4. Never strip or alter the provenance badge when regenerating `assets/octobench-hero.svg`; `--rescore` intentionally marks externally captured live claims as `mode: "self-reported-live"` (`verified_live: false`) because the offline rescorer cannot cryptographically attest live API execution.
