# Claude Octopus (portable host instructions)

Octopus orchestrates multiple local AI coding CLIs (Codex, Gemini, Qwen, OpenCode, Claude, and compatible providers) for cross-model review, debate, research, and structured delivery.

## Activation rule

Stay dormant until the user explicitly asks for an Octopus workflow or multi-model check. Handle routine edits, questions, and single-model tasks directly in your current host without spawning external providers.

## Checking setup

Run the local CLI from the installed Octopus root (replace `<OCTOPUS_ROOT>` with your install directory or use `octopus` if on `PATH`):

```bash
octopus doctor
```

Or invoke the orchestrator script directly:

```bash
bash "<OCTOPUS_ROOT>/scripts/orchestrate.sh" status
```

## Core workflows

Run Double Diamond phases with `bash "<OCTOPUS_ROOT>/scripts/orchestrate.sh" <phase> "<prompt>"`:

- **Discover (`probe`)**: Multi-provider research and option gathering before committing to a design.
- **Define (`grasp`)**: Turn findings into a concrete spec, acceptance criteria, and non-goals.
- **Develop (`tangle`)**: Implement changes with test verification and reference checks.
- **Deliver (`ink`)**: Final cross-model review, security pass, and readiness check.
- **Full loop (`embrace`)**: Run Discover, Define, Develop, and Deliver in sequence.

Standalone `scripts/orchestrate.sh` checks use their dedicated CLI subcommands:

- `code-review '{"target":"staged","publish":"ask"}'`: Multi-provider diff and PR review (accepts a JSON profile; `review` manages stored reviews, not diff review).
- `council "<task>"`: Multi-provider consensus and architectural review (supports `--goal`, `--style`, `--depth`).
- `security-audit [--json]`: Offline static checks on installed plugin files (shell syntax, manifests, and risky shell patterns).

## Safety boundaries

- Never print or echo provider API keys, webhook tokens, or secret environment variable values into prompts or logs.
- Ask the user before running destructive commands (`rm -rf`, `git reset --hard`, `git push --force`) or pushing/commenting on remote repositories.
- Non-Claude hosts run without bundled Octopus hooks; safety checks happen in the CLI and explicit user review.
- Keep local session state, credentials, and temporary scratch files out of git commits.

## References

- Host compatibility and package contracts: `docs/PLUGIN-COMPATIBILITY.md`
- Provider configuration and auth checks: `docs/PROVIDERS.md`
