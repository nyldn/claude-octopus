# Open Ecosystem & Marketplace Submissions Guide

[← Back to README](../README.md) · [Plugin Compatibility Matrix](PLUGIN-COMPATIBILITY.md) · [Plugin Assembly Standard](PLUGIN-ASSEMBLY-STANDARD.md)

Claude Octopus (`@nyldn/octopus`) is packaged to meet open multi-host plugin standards while preserving strict explicit-only invocation (`disable-model-invocation` / `allow_implicit_invocation: false`) and hook-free portability across security-sensitive environments.

This guide documents manifest compliance, submission prerequisites, and verification checklists for:

1. **Agent Plugins v1.0.0** open `plugin.json` standard
2. **Cursor Marketplace**
3. **`claude-plugins-official`** (Anthropic official Claude Code plugin directory via `https://claude.ai/directory/manage`)
4. **`openai/plugins`** (Codex plugin directory)
5. **`skills.sh`** (open portable skills registry)

---

## 1. Agent Plugins v1.0.0 Open `plugin.json` Alignment

Claude Octopus maintains a single canonical runtime (`runtime/`, `bin/octopus`, `scripts/`) paired with thin host manifests and a zero-hook open starter manifest:

| Surface | Path | Hooks | Invocation |
|---------|------|-------|------------|
| Lean Hook-Free Starter | `config/starter-hook-free-manifest.json` | `{}` (zero hooks) | Explicit-only (10 core commands) |
| Claude Code Native | `.claude-plugin/plugin.json` | `hooks/claude-hooks.json`, `hooks/claude-band.json` | `/octo:*` (explicit-only) |
| Codex CLI Native | `.codex-plugin/plugin.json` | None (omitted) | `$<skill>` (explicit-only) |
| Cursor Native | `.cursor-plugin/plugin.json` | None (omitted) | `/octo-*` + `portable-skills/` |
| Factory AI Droid | `adapters/factory/.factory-plugin/plugin.json` | None (omitted) | `/octo-*` + `droids/` |
| GitHub Copilot CLI | `.github/plugin/plugin.json` | None (omitted) | `portable-skills/` |
| OpenCode / Kilo | `opencode.json` | None (omitted) | `portable/OCTOPUS.md` + `portable-skills/` |
| Pi / omp | `package.json` (`pi.skills`) | None | `./portable-skills` |

### Open Standard Invariants
- **Strict path containment:** every `commands`, `skills`, `agents`, and `hooks` entry uses a plugin-relative path (`./...`) with no parent traversal (`..`), no symlinks escaping root, and no hardcoded host paths.
- **No root `hooks/hooks.json`:** prevents unintended auto-discovery by Codex or generic Agent Plugins loaders.
- **Lean zero-hook profile:** teams with strict shell-hook policies or hook-free hosts can deploy `config/starter-hook-free-manifest.json` (10 core workflows, `"hooks": {}`) or install the CLI with `npm install -g "github:nyldn/claude-octopus#semver:*"` and run `octopus install --hook-free --apply`.
- **Attribution & Licensing:** MIT license (`LICENSE`) and full third-party attribution (`THIRD_PARTY_NOTICES.md`, `licenses/`).

---

## 2. Cursor Marketplace Submission

### Package Artifacts
- Manifest: `.cursor-plugin/plugin.json`
- Skills directory: `"skills": "./portable-skills/"` (must remain a string path)
- Commands directory: `.cursor-plugin/commands/` (`/octo-*` prefix)
- Hooks: **none** (`hooks` key omitted to stay hook-free)

### Pre-Submission Checklist
- [ ] `.cursor-plugin/plugin.json` version matches `package.json` and `.claude-plugin/plugin.json`.
- [ ] `skills` field equals `"./portable-skills/"` and resolves to valid `SKILL.md` directories.
- [ ] Zero `hooks` declarations and zero `$CLAUDE_PLUGIN_ROOT`-only assumptions in `.cursor-plugin/commands/`.
- [ ] Local smoke load verified in Cursor with `/octo-setup`, `/octo-review`, and `/octo-council`.
- [ ] Listing assets prepared: icon (`assets/octopus-icon.svg`), benchmark hero (`assets/octobench-hero.svg`), concise description, MIT license, and repository URL (`https://github.com/nyldn/claude-octopus`).

---

## 3. `claude-plugins-official` (Anthropic Plugin Directory) Submission

> **Submission policy:** Anthropic's `anthropics/claude-plugins-official` repository no longer accepts third-party pull requests. Third-party plugins are submitted and managed through the Claude Directory portal at **`https://claude.ai/directory/manage`**.

### Package Artifacts
- Plugin manifest: `.claude-plugin/plugin.json` (`"name": "octo"` — **locked** per `.claude-plugin/PLUGIN_NAME_LOCK.md`)
- Marketplace catalog: `.claude-plugin/marketplace.json` (`plugins[].name === "octo"`)
- Browse metadata: `.claude-plugin/plugin-manifest.json`
- Hooks: `./hooks/claude-hooks.json` and `./hooks/claude-band.json` (explicitly scoped; no `hooks/hooks.json`)
- Native `userConfig`: 8 non-sensitive options + keychain-backed `webhook_token` (`sensitive: true`)

### Pre-Submission Checklist
- [ ] `claude plugin validate .claude-plugin/plugin.json` passes with zero errors.
- [ ] `claude plugin validate .claude-plugin/marketplace.json` passes with zero errors.
- [ ] All commands and skills enforce explicit manual invocation (`disable-model-invocation: true` on non-user-invoked skills; dormant by default).
- [ ] Sensitive credentials (`webhook_token`, provider API keys) never leak into SessionStart snapshots, `CLAUDE_ENV_FILE`, or command `argv`.
- [ ] Uninstall guidance clearly separates `claude plugin uninstall octo` from retained user data under `~/.claude-octopus/` and `.octo/`.
- [ ] Submission at `https://claude.ai/directory/manage` references the pinned release tag (`v12.0.0+`), repository URL (`https://github.com/nyldn/claude-octopus`), security policy (`SECURITY.md`), and privacy disclosure (`docs/PRIVACY.md`).

---

## 4. `openai/plugins` (Codex Plugin Directory) Submission

### Package Artifacts
- Plugin manifest: `.codex-plugin/plugin.json` (`"name": "claude-octopus"` — **stable marketplace selector**)
- Skill tree: `codex-skills/` (generated via `scripts/build-codex-skills.sh`, each with `allow_implicit_invocation: false`)
- Hooks: **none** (omitted so Codex updates never trigger hook review/reapproval prompts)

### Catalog Entry Format (`.agents/plugins/marketplace.json` & `.agents/plugins/api_marketplace.json`)

Upstream `openai/plugins` indexes third-party plugins in `.agents/plugins/marketplace.json` and `.agents/plugins/api_marketplace.json`. Use a `"source": "url"` entry for root-hosted plugin repositories (or `"source": "git-subdir"` with a `"path"` field when referencing a subdirectory inside a monorepo), `"category": "Developer Tools"`, `"interface": { "displayName": "Claude Octopus" }`, and explicit install-time policy:

```json
{
  "name": "claude-octopus",
  "source": {
    "source": "url",
    "url": "https://github.com/nyldn/claude-octopus.git",
    "ref": "v12.0.0",
    "sha": "<40-char-reviewed-release-commit-sha>"
  },
  "policy": {
    "installation": "AVAILABLE",
    "authentication": "ON_INSTALL"
  },
  "category": "Developer Tools",
  "interface": {
    "displayName": "Claude Octopus"
  }
}
```

Pin a reviewed 40-character commit `"sha"` (or set `"ref"` directly to that full commit SHA where the catalog schema accepts only `"ref"`) whenever an immutable release pin is required. A Git release tag such as `"ref": "v12.0.0"` tracks the named tag and can be retargeted, so it should not be treated as equivalent to an immutable commit pin. When targeting a subdirectory layout, switch `"source": "url"` to `"source": "git-subdir"` and include `"path": "<relative-plugin-dir>"`.

### Pre-Submission Checklist
- [ ] `.codex-plugin/plugin.json` preserves `"name": "claude-octopus"` and omits `"hooks"`.
- [ ] `bash scripts/build-codex-skills.sh --check` passes with zero drift.
- [ ] `bash scripts/test-codex-compat.sh` passes cleanly.
- [ ] Root `hooks/hooks.json` is absent from both git and the npm archive.
- [ ] Codex local install smoke verified:
  ```bash
  codex plugin marketplace add https://github.com/nyldn/plugins.git
  codex plugin add claude-octopus@nyldn-plugins
  ```
- [ ] Submission PR to `openai/plugins` updates `.agents/plugins/marketplace.json` (and `.agents/plugins/api_marketplace.json` when applicable) with the reviewed 40-character commit SHA pin (not only a movable tag), `"category": "Developer Tools"`, `"policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" }`, MIT license, and zero-hook security attestation.

---

## 5. `skills.sh` Portable Skills Submission

### Package Artifacts
- Portable skill tree: `portable-skills/` (host-neutral `SKILL.md` files + `portable-skills/INDEX.md`)
- Portable instruction block: `portable/OCTOPUS.md` (strictly `<= 60` lines)
- npm package metadata: `package.json` (`"name": "@nyldn/octopus"`, `"pi": { "skills": ["./portable-skills"] }`, `"files"` includes `"portable-skills/"` and `"portable/"`)

### Pre-Submission Checklist
- [ ] Every skill under `portable-skills/*/SKILL.md` has valid YAML frontmatter (`name`, `description`) and no host-locked `$CLAUDE_PLUGIN_ROOT` hard failures.
- [ ] `portable/OCTOPUS.md` stays within the 60-line portability budget (`tests/unit/test-portable-budget.test.mjs`).
- [ ] `npx skills add nyldn/claude-octopus` discovers `portable-skills/` cleanly without pulling private/internal files.
- [ ] `@nyldn/octopus` npm tarball includes `portable-skills/`, `portable/`, `benchmarks/`, `i18n/`, and `bin/octopus`.

---

## 6. Automated Pre-Submission Verification Suite

Run these offline gates before opening or updating any marketplace submission PR:

```bash
# 1. Derived docs, manifests, and compatibility tables
make sync-check

# 2. Plugin assembly, containment, and host manifest contracts
make validate-plugin-assembly
node --test tests/unit/test-adapter-manifests.test.mjs
node --test tests/unit/test-wave3-brand-install-docs.test.mjs

# 3. Release metadata, version parity, and packaging archive contract
bash scripts/validate-release.sh
bash tests/smoke/test-packaging-integrity.sh
npm pack --dry-run

# 4. Zero-dep installer dry-run across all hosts and hook-free mode
node runtime/install.mjs --host all --dry-run --json
node runtime/install.mjs --host claude --hook-free --dry-run --json
```
