# OctoBench: Public 24-Task Evaluation Harness

![OctoBench 24-Task Harness Baseline](../assets/octobench-hero.svg)

> **Provenance disclosure:** The SVG chart above is generated from the **deterministic offline harness baseline** (`--stub`, `live_api_calls: false`) included in `benchmarks/octobench/corpus.json`. It verifies the scoring math, rubric aggregation, and visual reporting pipeline reproducibly without external API calls. It is **not** a live model leaderboard claim. Live benchmark reports must set `provenance.live_api_calls: true`, capture raw per-criterion scores from real provider runs, and pass `--rescore` verification.

## Purpose

OctoBench is a zero-dependency Node.js 20+ evaluation harness designed to measure where multi-model consensus orchestration outperforms single-model execution across realistic software engineering tasks — and where disagreement needs human verification.

Key design goals:

1. **Deterministic scoring:** Every task uses explicit weighted criteria summing to `1.0`. Aggregates are recomputed directly from raw per-criterion scores so third parties can audit any published results file with `--rescore`.
2. **Honest provenance:** Every output artifact records `provenance.mode`, `provenance.live_api_calls`, and the exact `corpus_sha256` digest of `benchmarks/octobench/corpus.json`.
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

# 3. Independently recompute all scores from raw per-criterion records
node benchmarks/octobench/runner.mjs --rescore /tmp/octobench-stub.json --json

# 4. Regenerate the hero SVG directly from the runner
node benchmarks/octobench/runner.mjs --stub --render-svg assets/octobench-hero.svg
```

## Stub Runs vs Rescored Live Captures

| Property | Offline Stub Baseline (`--stub`) | Rescored External Live Capture (`--rescore`) |
| --- | --- | --- |
| `provenance.mode` | `"deterministic-stub-baseline"` | `"self-reported-live"` |
| `provenance.live_api_calls` | `false` | `false` (`claimed_live_api_calls: true`, `verified_live: false`) |
| Network / API keys required | None | Provider credentials during external capture; offline during `--rescore` |
| SVG provenance badge | Amber `DETERMINISTIC HARNESS BASELINE (STUB)` | Amber `SELF-REPORTED LIVE RUN (UNVERIFIED)` |
| Purpose | CI verification, scorer regression testing, chart generation | Deterministic independent audit of externally captured model runs |

When publishing live OctoBench numbers:

1. Preserve the exact `schema_version` (`"octobench/results-v1"`) and `corpus_sha256` from `benchmarks/octobench/corpus.json` (`--rescore` rejects missing, duplicate, or unknown task IDs and mismatched hashes).
2. Record complete finite `[0.0, 1.0]` per-criterion scores, valid consensus counts (`0 <= agreeing <= total`), and confidence for all 24 corpus tasks (`OB-01` through `OB-24`).
3. Run `node benchmarks/octobench/runner.mjs --rescore <capture.json>` and confirm `provenance.summary_drift_detected === false` across `confirmed_count`, `multi_model_score`, `single_model_score`, and `delta`.
4. Never strip or alter the provenance badge when regenerating `assets/octobench-hero.svg`; `--rescore` intentionally marks externally captured live claims as `mode: "self-reported-live"` (`verified_live: false`) because the offline rescorer cannot cryptographically attest live API execution.
