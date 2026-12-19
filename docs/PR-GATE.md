# Multi-Model GitHub PR Consensus Gate (`octo-pr-gate`)

The **Claude Octopus PR Consensus Gate** is a turnkey, zero-dependency composite GitHub Action and Node.js 20+ evaluator that turns multi-provider code review findings into a formal, secret-safe merge gate.

## What It Does

1. **Formal Consensus Scoring:** Combines independent provider findings by normalized file, line bucket, and category (or explicit `fingerprint`) and computes:
   - `agreement_ratio = agreeing / total`
   - `consensus_score = agreement_ratio * max_confidence`
   - `consensus_level`:
     - `confirmed`: `total >= 2` and `agreeing * 2 >= total`
     - `needs-verification`: `total >= 2` and `agreeing * 2 < total`
     - `unverified`: `total <= 1`
   - Default gate threshold: `75%`
2. **Three-Tier Scorecard:** Separates findings into:
   - **Confirmed Findings** — multi-model agreement eligible to block merges
   - **Needs Verification** — partial or single-provider findings requiring human review
   - **Minority Dissent** — single-provider warnings preserved transparently rather than silently discarded
3. **Secret-Safe Output:** Redacts Bearer/Basic tokens, API keys, GitHub/AWS/Slack credentials, and PEM private key headers/blocks **before** writing Markdown scorecards, JSON summaries, or `GITHUB_STEP_SUMMARY`.
4. **Least-Privilege Composite Action:** Runs directly on Node.js 20+ with no third-party runtime dependencies and passes all inputs through quoted `env:` bindings (never interpolating `${{ inputs.* }}` directly into shell commands).

## Turnkey Workflow Setup

Add `.github/workflows/octo-pr-gate.yml` to your repository:

```yaml
name: Multi-Model PR Consensus Gate

on:
  pull_request:
    types: [opened, synchronize, reopened]

permissions:
  contents: read
  pull-requests: read

jobs:
  consensus-gate:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Setup Node.js 20
        uses: actions/setup-node@v4
        with:
          node-version: "20"

      # Produce one JSON findings file per provider into ./pr-findings/
      # (for example: claude.json, codex.json, gemini.json).
      # To test the pipeline immediately without API keys, set demo: "true".
      - name: Run Octopus PR Consensus Gate
        id: pr-gate
        uses: ./.github/actions/octo-pr-gate
        with:
          findings-path: "./pr-findings"
          fail-on-severity: "high"
          threshold-pct: "75"
          max-blocking: "0"
          markdown-out: "octo-pr-gate-scorecard.md"
          json-out: "octo-pr-gate-summary.json"
          write-step-summary: "true"
```

> **Tip — least-privilege permissions:** Keep `permissions: { contents: read, pull-requests: read }` when publishing only to `GITHUB_STEP_SUMMARY` and check status. Only grant `pull-requests: write` in a separate trusted job if you explicitly post PR comments.

## Provider Findings JSON Format

Place one `.json` file per provider in a directory (or pass comma-separated file paths):

```json
{
  "provider": "codex",
  "findings": [
    {
      "file": "src/auth/token.ts",
      "line": 42,
      "severity": "high",
      "category": "security",
      "title": "Unvalidated redirect target in OAuth callback",
      "detail": "Validate redirect targets against a strict same-origin allowlist.",
      "confidence": 0.94
    }
  ]
}
```

Supported severity labels normalize cleanly:

- `critical` / `blocker` -> `critical`
- `high` / `error` -> `high`
- `medium` / `normal` / `warning` -> `medium`
- `low` / `nit` / `pre-existing` / `info` -> `low`

## Local CLI Usage

You can run the evaluator locally or in any CI system without GitHub Actions:

```bash
# Try the built-in multi-provider demo fixture (exits 1 because demo has a confirmed critical finding)
node scripts/helpers/octo-pr-gate.mjs --demo

# Evaluate demo without failing exit code (advisory mode)
node scripts/helpers/octo-pr-gate.mjs --demo --fail-on-severity none

# Evaluate a directory of provider reports and emit both Markdown and JSON artifacts
node scripts/helpers/octo-pr-gate.mjs \
  --input ./pr-findings \
  --fail-on-severity high \
  --threshold 75 \
  --markdown-out scorecard.md \
  --json-out summary.json
```

## Action Inputs & Outputs

| Input | Default | Description |
| --- | --- | --- |
| `findings-path` | `""` | Comma-separated JSON files or directories of provider findings |
| `demo` | `"false"` | Set `"true"` to evaluate the built-in multi-provider demo fixture |
| `fail-on-severity` | `"high"` | Minimum confirmed severity that blocks the gate (`critical`, `high`, `medium`, `low`, `none`) |
| `threshold-pct` | `"75"` | Formal consensus agreement threshold percentage (`0`–`100`) |
| `max-blocking` | `"0"` | Maximum allowed blocking confirmed findings before non-zero exit |
| `markdown-out` | `"octo-pr-gate-scorecard.md"` | Output path for redacted Markdown scorecard |
| `json-out` | `"octo-pr-gate-summary.json"` | Output path for redacted JSON summary |
| `write-step-summary` | `"true"` | Append redacted Markdown scorecard to `GITHUB_STEP_SUMMARY` |

| Output | Description |
| --- | --- |
| `gate-status` | `pass` or `fail` |
| `blocking-count` | Count of confirmed findings meeting `fail-on-severity` |
| `confirmed-count` | Total count of confirmed multi-model findings |
| `consensus-level` | Overall `confirmed`, `needs-verification`, or `unverified` |
| `agreement-ratio` | Overall agreement ratio (`0.0000`–`1.0000`) |
| `markdown-path` | Path to written Markdown scorecard |
| `json-path` | Path to written JSON summary |
