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
   - Default gate threshold: `75%` — findings with `total >= 2` are blocking-eligible when `agreement_pct >= threshold-pct` (`threshold_met: true`) and severity meets `fail-on-severity`.
   - Fail-closed provider coverage: requires at least `min-providers` (default `2`) valid `{ provider, findings }` JSON reports; missing/invalid reports exit `2`, and insufficient provider coverage fails closed (`status: "fail"`, `reason: "insufficient_provider_coverage"`, exit `1`).
2. **Three-Tier Scorecard:** Separates findings into:
   - **Confirmed Findings** — multi-model agreement eligible to block merges when `threshold_met` is satisfied
   - **Needs Verification** — partial or single-provider findings requiring human review
   - **Minority Dissent** — single-provider warnings preserved transparently rather than silently discarded
3. **Secret-Safe & Injection-Hardened Output:** Redacts Bearer/Basic tokens, JWTs, API keys, GitHub/GitLab/npm/AWS/Slack credentials, `password`/`passwd`/`token`/`secret` assignments, and PEM private key headers/blocks identically across JSON and Markdown outputs, and HTML/Markdown-sanitizes all untrusted finding fields before writing `GITHUB_STEP_SUMMARY`.
4. **Least-Privilege Composite Action:** Runs directly on Node.js 20+ with no third-party runtime dependencies, clears stale output files prior to evaluation, and passes all inputs through quoted `env:` bindings (never interpolating `${{ inputs.* }}` directly into shell commands).

## Turnkey Workflow Setup

Add `.github/workflows/octo-pr-gate.yml` to your repository (pin the action reference to a full 40-character commit SHA in production for supply-chain integrity):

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

      # Step 1: Run your review providers and emit one validated JSON report per
      # provider into ./pr-findings/ matching `{ "provider": "<name>", "findings": [...] }`.
      # This placeholder fails closed on purpose until wired to real provider CLIs.
      - name: Collect multi-provider review findings
        run: |
          mkdir -p ./pr-findings
          # Example provider CLI commands (uncomment and supply API credentials in CI secrets):
          # claude -p "Review git diff origin/${GITHUB_BASE_REF}...HEAD and emit octo-pr-gate JSON" > ./pr-findings/claude.json
          # codex exec "Review git diff origin/${GITHUB_BASE_REF}...HEAD and emit octo-pr-gate JSON" > ./pr-findings/codex.json
          # gemini -p "Review git diff origin/${GITHUB_BASE_REF}...HEAD and emit octo-pr-gate JSON" > ./pr-findings/gemini.json
          echo "Replace with provider CLI review step" >&2
          exit 1

      # Step 2: Evaluate formal consensus and enforce the merge gate.
      # For supply-chain security, pin to a full commit SHA instead of a mutable tag.
      - name: Run Octopus PR Consensus Gate
        id: pr-gate
        uses: nyldn/claude-octopus/.github/actions/octo-pr-gate@v12.0.0
        with:
          findings-path: "./pr-findings"
          fail-on-severity: "high"
          threshold-pct: "75"
          min-providers: "2"
          single-provider-mode: "advisory"
          max-blocking: "0"
          markdown-out: "octo-pr-gate-scorecard.md"
          json-out: "octo-pr-gate-summary.json"
          write-step-summary: "true"
```

> **Tip — least-privilege permissions:** Keep `permissions: { contents: read, pull-requests: read }` when publishing only to `GITHUB_STEP_SUMMARY` and check status. Only grant `pull-requests: write` in a separate trusted job if you explicitly post PR comments. To smoke-test the action without generating provider files, set `demo: "true"` and omit `findings-path`.

## Provider Findings JSON Format

Place one `.json` file per provider in a directory (or pass comma-separated file paths). Every file must validate as `{ "provider": "<non-empty>", "findings": [...] }` (arbitrary JSON objects such as `package.json` are rejected with exit code `2`):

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

Supported severity labels (case-insensitive; unknown severities exit `2`):

- `critical` -> `critical`
- `high` -> `high`
- `medium` -> `medium`
- `low` / `info` -> `low`

Every finding object must include a non-empty string `title` (or `message`) and a supported `severity`; optional `line` must be an integer `>= 1` and optional `confidence` must be a finite number in `[0, 1]`. In directory mode, each `.json` file must contain a single `{ provider, findings }` object with a unique case-insensitive provider name.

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
  --min-providers 2 \
  --single-provider-mode advisory \
  --markdown-out scorecard.md \
  --json-out summary.json
```

Exit codes:

- `0`: Gate passed
- `1`: Gate blocked (findings met `--threshold` and `--fail-on-severity`, or `insufficient_provider_coverage`)
- `2`: Invalid CLI options, missing/empty `--input`, or invalid provider report JSON schema

## Action Inputs & Outputs

| Input | Default | Description |
| --- | --- | --- |
| `findings-path` | `""` | Comma-separated JSON files or directories of provider findings |
| `demo` | `"false"` | Set `"true"` to evaluate the built-in multi-provider demo fixture |
| `fail-on-severity` | `"high"` | Minimum severity that blocks the gate (`critical`, `high`, `medium`, `low`, `none`) |
| `threshold-pct` | `"75"` | Formal consensus agreement threshold percentage (`0`–`100`) required for multi-provider blocking |
| `min-providers` | `"2"` | Minimum distinct providers required; fewer providers fail closed with `insufficient_provider_coverage` |
| `single-provider-mode` | `"advisory"` | Behavior when `min-providers: "1"` and a single provider reports (`advisory` or `block`) |
| `max-blocking` | `"0"` | Maximum allowed blocking findings before non-zero exit |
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
