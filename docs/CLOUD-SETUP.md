# Cloud Environment Setup (`claude.ai/code`)

Claude Code cloud environments ship with Node.js, Python, Go, and Rust, but do not pre-install external provider CLIs such as Codex CLI (`codex`). Without at least one canonical non-Claude execution provider (`codex` + `OPENAI_API_KEY` or `agy`), remote `/octo:embrace`, `/octo:review`, and `/octo:council` runs fall back to Claude-only execution.

Use [`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) to provision the pinned Codex CLI, check canonical provider readiness (`codex` and `agy`), and verify API key presence without exposing secret values.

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
# Installs pinned Codex CLI inside a strict env -i environment with lifecycle scripts disabled.
env -i PATH="$PATH" HOME="$HOME" ${TMPDIR:+TMPDIR="$TMPDIR"} \
    npm install -g --ignore-scripts "${OCTOPUS_CODEX_NPM_SPEC:-@openai/codex@0}" >/dev/null 2>&1 || true

# Optional: if scripts/cloud-setup.sh is present in the workspace, run its check
if [[ -f scripts/cloud-setup.sh ]]; then
    bash scripts/cloud-setup.sh --check
fi
```

> **Supply-chain safety:**
> - All package installer subprocesses (`npm`, `brew`) run inside a strict minimal `env -i` allowlist (preserving only `PATH`, `HOME`, and non-secret locale/proxy/certificate/package-manager variables) so provider, cloud, and auth tokens can never reach installers.
> - Codex installation passes `--ignore-scripts` to `npm install -g`.
> - Installing the optional RTK token optimizer is **off by default**. Pass `--with-rtk` (`bash scripts/cloud-setup.sh --with-rtk`) only when you explicitly want to opt in; it attempts **only** `brew install rtk` and prints the manual `brew install rtk` command if Homebrew is unavailable or fails. It never downloads or pipes remote scripts to a shell.

---

## Canonical Providers & Authentication

Claude Octopus uses the canonical provider registry in `scripts/lib/provider-registry.sh`:

| Provider | Canonical CLI | Auth Mode | Cloud Setup Notes |
|----------|---------------|-----------|-------------------|
| **Codex** (`codex`) | `codex` | `OPENAI_API_KEY` (or CLI session) | Installed automatically via pinned `${OCTOPUS_CODEX_NPM_SPEC:-@openai/codex@0}`. Primary non-Claude execution provider for headless `claude.ai/code` containers. |
| **Antigravity / Gemini** (`agy`) | `agy` | `cli-session` | `gemini` canonicalizes to `agy`. Gemini runs through canonical `agy` CLI session authentication, **not** the retired `@google/gemini-cli` npm package or raw `GEMINI_API_KEY`. Checked automatically if pre-provisioned in the container. |
| **Perplexity** (`perplexity`) | API-backed | `PERPLEXITY_API_KEY` | Optional research-only provider for live web and CVE research. Does not by itself satisfy `multi_llm_ready`. |
| **OpenRouter** (`openrouter`) | API-backed | `OPENROUTER_API_KEY` | Optional multi-model gateway fallback. Does not by itself satisfy `multi_llm_ready`. |

---

## Step-by-Step Configuration in `claude.ai/code`

1. Open **`claude.ai/code`** and go to **Environment Settings** for your cloud workspace.
2. **Paste the setup script** into the **Setup Script** field (either `bash scripts/cloud-setup.sh` or the self-contained snippet above).
3. **Add environment variables** for the external providers you want enabled:

   | Variable | Requirement | Purpose |
   |----------|-------------|---------|
   | `OPENAI_API_KEY` | Recommended | Authenticates Codex CLI (`@openai/codex`) for multi-LLM execution |
   | `PERPLEXITY_API_KEY` | Optional | Live web and CVE research seat (research-only) |
   | `OPENROUTER_API_KEY` | Optional | Multi-model gateway fallback |
   | `OCTOPUS_CODEX_NPM_SPEC` | Optional | Overrides the pinned Codex npm package spec (default: `@openai/codex@0`) |
   | `OCTOPUS_REMOTE_SESSION` | Optional (`true`) | Explicitly enables Octopus workflows in remote sessions (dormant by default) |

   > **Note on Gemini:** Do not install the retired `@google/gemini-cli` package or rely on raw `GEMINI_API_KEY`. Gemini models in Octopus run through the canonical `agy` CLI with `cli-session` authentication.

4. **Set network access to `Full internet`**.
   - **Full internet** access is required so the setup script can fetch `${OCTOPUS_CODEX_NPM_SPEC:-@openai/codex@0}` from npm and so Octopus can reach external provider APIs during multi-model consensus runs.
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

`multi_llm_ready` evaluates to `true` **only** when at least one canonical non-Claude execution provider is ready: either (`codex` CLI present AND `OPENAI_API_KEY` set) OR (`agy` CLI present). Legacy `gemini` binaries, `PERPLEXITY_API_KEY` alone, and `OPENROUTER_API_KEY` alone report `multi_llm_ready: false`.

### Script Flags

| Flag | Behavior |
|------|----------|
| `-h`, `--help` | Show usage, flags, canonical provider notes, and environment variables |
| `--check` | Read-only inspection of `codex`, `agy`, `rtk`, `node`, `npm` and configured env vars (`set` / `unset` only) |
| `--dry-run` | Read-only inspection plus planned install actions; makes zero changes |
| `--with-rtk` | Opt-in installation of the RTK token optimizer via `brew install rtk` only (off by default) |
| `--json` | Emit machine-readable JSON output without requiring `jq` |

---

## Scheduled Cloud Audits

Once your cloud environment has multi-LLM access configured, you can pair it with recurring read-only audit workflows (see [docs/SCHEDULER.md](SCHEDULER.md) and [docs/COMMAND-REFERENCE.md](COMMAND-REFERENCE.md)):

- **Daily triage with `/octo:sentinel`:** Run `/octo:sentinel` on a daily schedule to monitor open issues, pull requests, and CI failures, recording triage findings to `.octo/sentinel/triage-log.md`.
- **Weekly read-only audit with `/octo:security`:** Run `/octo:security` on a weekly read-only schedule for multi-model OWASP vulnerability scanning and prioritized remediation guidance without modifying repository files.

---

## Troubleshooting & Safety Notes

- **Secret handling:** Store API keys only in `claude.ai/code` environment settings — never commit keys to source files or setup scripts. `scripts/cloud-setup.sh` never prints secret values to stdout or stderr, runs `npm` and `brew` inside a strict minimal `env -i` allowlist so provider, cloud, and auth credentials (`OPENAI_API_KEY`, `AGY_AUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `AWS_SECRET_ACCESS_KEY`, `NPM_TOKEN`, `GITHUB_TOKEN`, etc.) can never reach installers, and passes `--ignore-scripts` to `npm install -g`.
- **Optional RTK installation:** `--with-rtk` tries only `brew install rtk`. If Homebrew is unavailable or fails, the script prints the manual `brew install rtk` command and exits cleanly without executing remote scripts.
- **Offline or missing `npm`:** Setup commands use graceful fallback (`|| true`) so a missing `npm` binary or transient network error never aborts cloud container startup.
- **Related documentation:** [README.md](../README.md) · [Providers](PROVIDERS.md) · [Scheduled Workflows](SCHEDULER.md) · [Troubleshooting](TROUBLESHOOTING.md)
