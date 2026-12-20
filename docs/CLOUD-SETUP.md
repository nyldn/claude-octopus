# Cloud Environment Setup (`claude.ai/code`)

Claude Code cloud environments ship with Node.js, Python, Go, and Rust, but do not pre-install external provider CLIs such as Codex CLI or Gemini CLI. Without them, remote `/octo:embrace`, `/octo:review`, and `/octo:council` runs fall back to Claude-only execution.

Use [`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) to provision Codex CLI and Gemini CLI in your cloud environment and verify multi-LLM readiness without exposing API key values.

---

## Quick Setup (Ready-to-Paste Script)

If your cloud repository already includes Claude Octopus, paste this into the cloud environment **Setup Script** field:

```bash
#!/usr/bin/env bash
bash scripts/cloud-setup.sh
```

Or paste the self-contained snippet directly into the **Setup Script** field in `claude.ai/code`:

```bash
#!/usr/bin/env bash
# Claude Octopus — Cloud Environment Setup
# Installs Codex CLI and Gemini CLI gracefully without aborting container startup.
npm install -g @openai/codex >/dev/null 2>&1 || true
npm install -g @google/gemini-cli >/dev/null 2>&1 || true

# Optional: if scripts/cloud-setup.sh is present in the workspace, run its check
if [[ -f scripts/cloud-setup.sh ]]; then
    bash scripts/cloud-setup.sh --check
fi
```

> **Supply-chain safety:** Installing the optional RTK token optimizer is **off by default**. Pass `--with-rtk` (`bash scripts/cloud-setup.sh --with-rtk`) only when you explicitly want to opt in to RTK installation.

---

## Step-by-Step Configuration in `claude.ai/code`

1. Open **`claude.ai/code`** and go to **Environment Settings** for your cloud workspace.
2. **Paste the setup script** into the **Setup Script** field (either `bash scripts/cloud-setup.sh` or the self-contained snippet above).
3. **Add environment variables** for the external providers you want enabled:

   | Variable | Requirement | Purpose |
   |----------|-------------|---------|
   | `OPENAI_API_KEY` | Recommended | Authenticates Codex CLI (`@openai/codex`) |
   | `GEMINI_API_KEY` | Recommended | Authenticates Gemini CLI (`@google/gemini-cli`) |
   | `PERPLEXITY_API_KEY` | Optional | Live web and CVE research seat |
   | `OPENROUTER_API_KEY` | Optional | Multi-model gateway fallback |
   | `OCTOPUS_REMOTE_SESSION` | Optional (`true`) | Explicitly enables Octopus workflows in remote sessions (dormant by default) |

4. **Set network access to `Full internet`**.
   - **Full internet** access is required so the setup script can fetch npm packages (`@openai/codex`, `@google/gemini-cli`) and so Octopus can reach external provider APIs during multi-model consensus runs.
5. Save the environment and start a new cloud session.

---

## Verification

Run the read-only check script inside your cloud session to verify CLI installation and environment variable readiness:

```bash
# Read-only human summary (never prints secret values — only "set" or "unset")
bash scripts/cloud-setup.sh --check

# Preview planned setup actions without modifying anything
bash scripts/cloud-setup.sh --dry-run

# Machine-readable JSON output (pure printf; no jq required)
bash scripts/cloud-setup.sh --check --json
```

### Script Flags

| Flag | Behavior |
|------|----------|
| `-h`, `--help` | Show usage, flags, and required environment variables |
| `--check` | Read-only inspection of `codex`, `gemini`, `rtk`, `node`, `npm` and configured env vars (`set` / `unset` only) |
| `--dry-run` | Read-only inspection plus planned install actions; makes zero changes |
| `--with-rtk` | Opt-in installation of the RTK token optimizer (off by default) |
| `--json` | Emit machine-readable JSON output without requiring `jq` |

---

## Scheduled Cloud Audits

Once your cloud environment has multi-LLM access configured, you can pair it with recurring read-only audit workflows (see [docs/SCHEDULER.md](SCHEDULER.md) and [docs/COMMAND-REFERENCE.md](COMMAND-REFERENCE.md)):

- **Daily triage with `/octo:sentinel`:** Run `/octo:sentinel` on a daily schedule to monitor open issues, pull requests, and CI failures, recording triage findings to `.octo/sentinel/triage-log.md`.
- **Weekly read-only audit with `/octo:security`:** Run `/octo:security` on a weekly read-only schedule for multi-model OWASP vulnerability scanning and prioritized remediation guidance without modifying repository files.

---

## Troubleshooting & Safety Notes

- **Secret handling:** Store API keys only in `claude.ai/code` environment settings — never commit keys to source files or setup scripts. `scripts/cloud-setup.sh` never prints secret values to stdout or stderr.
- **Offline or missing `npm`:** Setup commands use graceful fallback (`|| true`) so a missing `npm` binary or transient network error never aborts cloud container startup.
- **Related documentation:** [README.md](../README.md) · [Providers](PROVIDERS.md) · [Scheduled Workflows](SCHEDULER.md) · [Troubleshooting](TROUBLESHOOTING.md)
