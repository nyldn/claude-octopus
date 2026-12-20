# Extension Points Specification

Octopus supports third-party extensions through a declarative manifest and safe local discovery layer. External plugins can contribute custom review perspectives and custom provider adapters without modifying core Octopus files.

When no extensions are installed, Octopus degrades gracefully with zero errors and zero stderr noise.

---

## 1. Manifest Format (`octopus-extension.json`)

Every extension lives in its own directory and declares a root `octopus-extension.json` file conforming to [`schemas/extension-manifest.schema.json`](../schemas/extension-manifest.schema.json) (JSON Schema Draft 2020-12, `additionalProperties: false`).

### Top-Level Fields

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `schema_version` | string | Yes | Must equal `"1.0"` |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$` |
| `name` | string | Yes | 1–100 characters |
| `version` | string | Yes | Valid SemVer 2.0.0 string (e.g. `1.0.0`, `1.2.0-beta.1`) |
| `description` | string | Yes | 1–300 characters |
| `perspectives` | array | No | List of custom review perspective definitions |
| `providers` | array | No | List of custom provider adapter definitions |

Unknown top-level or nested properties are rejected.

### Perspective Object (`perspectives[]`)

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$`; unique within the manifest |
| `name` | string | Yes | Display name (1–100 characters) |
| `focus` | string | Yes | Domain review criteria and focus summary (1–300 characters) |
| `role` | string | Yes | Reviewer persona or role title (1–120 characters) |
| `prompt_file` | string | No | Relative path within the extension root (1–256 chars, no leading `/`, no `\`, no `..` traversal) |
| `provider_hint` | string | No | One of `claude`, `codex`, `gemini`, `perplexity`, or `any` (defaults to `any` when omitted) |

### Provider Adapter Object (`providers[]`)

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `id` | string | Yes | Kebab-case identifier matching `^[a-z0-9][a-z0-9-]{1,62}$`; unique within the manifest |
| `name` | string | Yes | Display name (1–100 characters) |
| `capabilities` | array | Yes | Non-empty unique array of `review`, `research`, `implement`, or `debate` |
| `command_hint` | string | Yes | Invocation hint for the adapter entry point (1–256 characters) |

---

## 2. Discovery Locations and Precedence

Octopus discovers extensions from two standard roots:

1. **User-global extensions** (default: `~/.claude-octopus/extensions/<id>/octopus-extension.json`)
   - Overridable via `OCTOPUS_EXTENSIONS_DIR`.
2. **Project-local extensions** (default: `.claude-octopus/extensions/<id>/octopus-extension.json`)
   - Overridable via `PROJECT_EXTENSIONS_DIR`.

### Resolution Rules

- **Deduplication by `id`**: When both user-global and project-local directories provide a valid extension with the same `id`, the **project-local** extension deterministically overrides the user-global extension.
- **Deterministic ordering**: Discovered extensions are sorted ascending by `id`. Discovered perspectives are sorted ascending by perspective `id`, then `extension_id`.
- **Isolated failures**: Invalid manifests are skipped and counted rather than halting discovery of valid extensions.

---

## 3. Example: Terraform Infrastructure Review Extension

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

## 4. Security Boundaries

Extension loading in `scripts/lib/extensions.sh` enforces strict containment and fail-closed validation:

- **Path containment**: Every `octopus-extension.json` and every declared `prompt_file` is canonicalized and verified to reside strictly inside its extension's canonical root directory.
- **Symlink rejection**:
  - Any `octopus-extension.json` symlink whose resolved target escapes the extension root directory is rejected.
  - Any `prompt_file` (or parent directory along its path) whose symlink resolves outside the extension root is rejected.
  - Broken symlinks and symlink loops (>40 hops) are rejected.
- **Lexical path checks**: `prompt_file` values containing leading `/`, backslashes (`\`), ASCII control characters, or `..` path traversal segments (`..`, `../`, `/../`, `/..`) are rejected before any file read.
- **Bounded prompt loading**: `octo_extensions_get_perspective` caps prompt output at **16 KB (16,384 bytes)** and re-verifies canonical root containment before reading.
- **Strict schema checks**: Malformed JSON, unsupported `schema_version`, non-kebab-case IDs, unknown fields, and invalid `provider_hint` or `capabilities` values are rejected.
- **Graceful degradation**: When extension directories do not exist or contain no extensions, discovery and perspective listing return exit code `0`, empty JSON `[]` (under `--json`), and zero stderr output.

---

## 5. Validating and Inspecting Extensions

`scripts/lib/extensions.sh` is Bash 3.2 compatible and can be sourced in shell workflows or executed directly as a CLI.

### Sourced Library Usage

```bash
source scripts/lib/extensions.sh

# Validate a single manifest (exit 0 if valid; exit 1 with reason on stderr)
octo_extensions_validate_manifest ~/.claude-octopus/extensions/terraform-ops/octopus-extension.json

# Discover all valid extensions (human-readable or JSON array)
octo_extensions_discover
octo_extensions_discover --json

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
