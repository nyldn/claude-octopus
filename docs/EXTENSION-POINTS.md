# Extension Points Specification

> **Implementation status:** This specification documents the **discovery & validation library (`scripts/lib/extensions.sh`)** and manifest schema (`schemas/extension-manifest.schema.json`). Extensions discovered by this library are **not yet auto-loaded into `/octo:review` or other Octopus workflow runtimes without explicit integration**.

Octopus defines a declarative manifest format and local discovery & validation library so external plugins can describe custom review perspectives and provider adapter hints without modifying core Octopus files.

When no extensions are installed, `scripts/lib/extensions.sh` degrades gracefully with exit code `0`, empty JSON `[]` (under `--json`), and zero stderr noise.

---

## 1. Manifest Format (`octopus-extension.json`)

Every extension lives in its own directory and declares a root `octopus-extension.json` file conforming to [`schemas/extension-manifest.schema.json`](../schemas/extension-manifest.schema.json) (JSON Schema Draft 2020-12, `additionalProperties: false`).

### Top-Level Fields

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `schema_version` | string | Yes | Must equal `"1.0"` |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$` (no newlines or C0/C1 control characters) |
| `name` | string | Yes | 1–100 characters; no C0/C1 control characters (`\u0000-\u001f`, `\u007f-\u009f`) |
| `version` | string | Yes | Strict SemVer 2.0.0 string (e.g. `1.0.0`, `1.2.0-alpha.1`; numeric prerelease identifiers must not have leading zeroes such as `1.0.0-01`, no newlines) |
| `description` | string | Yes | 1–300 characters; no C0/C1 control characters (`\u0000-\u001f`, `\u007f-\u009f`) |
| `perspectives` | array | No | List of custom review perspective definitions |
| `providers` | array | No | List of custom provider adapter definitions |

Unknown top-level or nested properties are rejected. Both the JSON Schema and runtime validator reject C0 and C1 control characters (`[\u0000-\u001f\u007f-\u009f]`, including `U+009B` CSI), preventing ANSI/C1 escape sequences or embedded newlines from reaching terminal output.

### Perspective Object (`perspectives[]`)

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$`; unique within the manifest |
| `name` | string | Yes | Display name (1–100 characters; no C0/C1 control characters) |
| `focus` | string | Yes | Domain review criteria and focus summary (1–300 characters; no C0/C1 control characters) |
| `role` | string | Yes | Reviewer persona or role title (1–120 characters; no C0/C1 control characters) |
| `prompt_file` | string | No | Relative path within the extension root (1–256 chars, no leading `/`, no trailing `/`, no `//`, no `\`, no `..` traversal, no C0/C1 control characters) |
| `provider_hint` | string | No | One of `claude`, `codex`, `agy`, `perplexity`, or `any` (defaults to `any` when omitted; aligned with `scripts/lib/provider-registry.sh`) |

### Provider Adapter Object (`providers[]`)

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$`; unique within the manifest |
| `name` | string | Yes | Display name (1–100 characters; no C0/C1 control characters) |
| `capabilities` | array | Yes | Non-empty unique array of `review`, `research`, `implement`, or `debate` |
| `command_hint` | string | Yes | Invocation hint for the adapter entry point (1–256 characters; no C0/C1 control characters) |

---

## 2. Discovery Locations and Precedence

`scripts/lib/extensions.sh` discovers extensions from two standard roots:

1. **User-global extensions** (default: `~/.claude-octopus/extensions/<id>/octopus-extension.json`)
   - Overridable via `OCTOPUS_EXTENSIONS_DIR`.
2. **Project-local extensions** (default: `.claude-octopus/extensions/<id>/octopus-extension.json`)
   - Overridable via `PROJECT_EXTENSIONS_DIR`.
   - Opt out via `OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true` or `PROJECT_EXTENSIONS_DIR=""`.

### Resolution Rules

- **Deduplication by `id`**: When both user-global and project-local directories provide a valid extension with the same `id`, the **project-local** extension deterministically overrides the user-global extension.
- **Deterministic ordering**: Discovered extensions are sorted ascending by `id`. Discovered perspectives are sorted ascending by perspective `id`, then `extension_id`.
- **Isolated failures**: Invalid manifests and rejected symlinked directories are skipped and counted rather than halting discovery of valid extensions.

---

## 3. Trust Boundary

> **Warning:** Project-local extensions under `.claude-octopus/extensions/` **override user-global extensions with the same `id`** and **supply arbitrary prompt text** via `prompt_file` (as well as `focus`, `role`, and `command_hint` metadata).

When working on an untrusted repository, a committed `.claude-octopus/extensions/` directory could replace a trusted user-global review perspective or inject adversarial review instructions if an integrator feeds discovered prompts into a model.

- **Only enable project-local extension discovery on trusted repositories.**
- **Opt out of project-local discovery** whenever scanning untrusted repositories by setting either environment variable:
  ```bash
  export OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true
  # or
  export PROJECT_EXTENSIONS_DIR=""
  ```
- Review extension manifests and prompt files before integrating `scripts/lib/extensions.sh` output into automated workflows or `/octo:review` hooks.

---

## 4. Security Boundaries

Extension loading in `scripts/lib/extensions.sh` enforces strict filesystem containment and fail-closed validation:

- **Extension directory containment**: During discovery, every discovery root is anchored via `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` (and relative project roots are walked segment-by-segment from `$PWD` with `O_NOFOLLOW`), entries are enumerated directly from the open root descriptor, and every extension directory (`<disc_root>/<entry>`) must open as a real directory inside `<disc_root>`. Symlinked extension directories, symlinked project discovery roots, and any target escaping `<disc_root>` or `$PWD` are rejected.
- **Descriptor-capable `python3` requirement (fail-closed) & single-anchor snapshot**: Reading untrusted extensions requires a descriptor-capable `python3` supporting `O_DIRECTORY`, `O_NOFOLLOW`, and `dir_fd` operations. When a descriptor-capable `python3` is unavailable, `scripts/lib/extensions.sh` **fails closed** (returns nonzero with a clear diagnostic on stderr and loads 0 untrusted extensions rather than falling back to a check-then-open reader). During discovery and validation, the discovery root and extension directory file descriptors stay anchored throughout: both `octopus-extension.json` (max 64 KB) and every declared perspective's bounded `prompt_file` snapshot (capped at 16 KB / 16,384 bytes) are verified with `fstat(fd)` (`S_ISREG`) and read once inside the same anchored pass, and `octo_extensions_get_perspective` consumes that captured snapshot without a second pathname reopen.
- **Symlink rejection**: Symlinked extension directories, symlinked `octopus-extension.json` manifests, symlinked subdirectories along `prompt_file`, symlinked `prompt_file` targets, broken symlinks, and non-regular files (FIFOs, directories, devices) are all rejected.
- **Lexical path checks**: `prompt_file` values containing leading `/`, trailing `/`, `//`, backslashes (`\`), C0/C1 control characters (`\u0000-\u001f`, `\u007f-\u009f`), trailing `.`, or `..` path traversal segments (`..`, `../`, `/../`, `/..`) are rejected before any file read.
- **Strict schema & runtime parity**: Malformed JSON, concatenated JSON streams, unsupported `schema_version`, missing `description`, non-kebab-case or newline-terminated IDs, invalid SemVer 2.0.0 versions (such as `1.0.0-01`), C0 and C1 control characters (`\u0000-\u001f`, `\u007f-\u009f`, including `U+009B` CSI), unknown fields, and invalid `provider_hint` or `capabilities` values are rejected identically by the schema and runtime validator.
- **Terminal-safe diagnostics & plain-text output**: Validation error messages escape C0/C1 control bytes in untrusted unknown keys and file paths before printing to stderr, and plain-text `octo_extensions_get_perspective` (non-`--json`) strips ANSI CSI/OSC/DCS/ESC sequences and C0/C1 control characters (preserving `\n` and `\t`) before printing prompt text to stdout.
- **Graceful degradation**: When extension directories do not exist or contain no valid extensions (with descriptor-capable `python3` available), discovery and perspective listing return exit code `0`, empty JSON `[]` (under `--json`), and zero stderr output.

---

## 5. Example: Terraform Infrastructure Review Extension

Directory layout:

```text
~/.claude-octopus/extensions/terraform-ops/
├── octopus-extension.json
└── prompts/
    └── terraform-infra.md
```

### `octopus-extension.json`

```json
{
  "schema_version": "1.0",
  "id": "terraform-ops",
  "name": "Terraform Infrastructure Operations",
  "version": "1.0.0",
  "description": "Adds infrastructure-as-code review perspectives and plan inspection hints for Terraform repositories.",
  "perspectives": [
    {
      "id": "terraform-infra",
      "name": "Terraform Infrastructure Review",
      "focus": "State safety, IAM least privilege, module version pinning, blast radius, and destructive replacements",
      "role": "Principal Infrastructure Reviewer",
      "prompt_file": "prompts/terraform-infra.md",
      "provider_hint": "claude"
    }
  ],
  "providers": [
    {
      "id": "terraform-plan-adapter",
      "name": "Terraform Plan Analyzer",
      "capabilities": ["review"],
      "command_hint": "terraform-plan-adapter --format json"
    }
  ]
}
```

### `prompts/terraform-infra.md`

```markdown
Review the proposed Terraform changes with focus on production safety:

1. Flag destructive resource replacements (`force_new` / lifecycle drift) without explicit migration notes.
2. Verify IAM policies follow least privilege (no wildcard `*` actions on `*` resources without justification).
3. Confirm external modules and provider versions are pinned.
4. Highlight missing encryption, public network exposure, or unguarded state backend changes.
```

---

## 6. Validating and Inspecting Extensions

`scripts/lib/extensions.sh` is Bash 3.2 compatible and can be sourced in shell workflows or executed directly as a CLI.

### Sourced Library Usage

```bash
source scripts/lib/extensions.sh

# Validate a single manifest (exit 0 if valid; exit 1 with reason on stderr)
octo_extensions_validate_manifest ~/.claude-octopus/extensions/terraform-ops/octopus-extension.json

# Discover all valid extensions (human-readable or JSON array)
octo_extensions_discover
octo_extensions_discover --json

# Disable project-local extension discovery on untrusted repositories
OCTOPUS_EXTENSIONS_DISABLE_PROJECT=true octo_extensions_discover --json

# Check how many invalid manifests were skipped in the last discovery call
octo_extensions_skipped_count

# List all custom review perspectives across valid extensions
octo_extensions_list_perspectives
octo_extensions_list_perspectives --json

# Load metadata and bounded prompt text (max 16KB) for a registered perspective
octo_extensions_get_perspective terraform-infra
octo_extensions_get_perspective --json terraform-infra
```

### Direct CLI Usage

```bash
bash scripts/lib/extensions.sh validate path/to/octopus-extension.json
bash scripts/lib/extensions.sh discover --json
bash scripts/lib/extensions.sh list-perspectives --json
bash scripts/lib/extensions.sh get-perspective terraform-infra
```
