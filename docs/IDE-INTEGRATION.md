# IDE Integration Guide

Claude Octopus can be used from any IDE that supports the Model Context Protocol (MCP). The existing MCP server exposes all Octopus workflows as tools — no extension code required.

## Quick Start

```bash
# Auto-detect your IDE and configure MCP
./scripts/ide-attach.sh

# Or specify an IDE explicitly
./scripts/ide-attach.sh --ide vscode
./scripts/ide-attach.sh --ide cursor
./scripts/ide-attach.sh --ide zed
```

Restart your IDE after running the script.

## Supported IDEs

| IDE | Support Level | Setup |
|-----|--------------|-------|
| **Cursor** | Native plugin (`.cursor-plugin/`) + MCP | Cursor Marketplace or `ide-attach.sh --ide cursor` |
| **VS Code** | Native MCP (Copilot Agent Mode) | `ide-attach.sh --ide vscode` |
| **Zed** | Native MCP | `ide-attach.sh --ide zed` |
| **Windsurf** | Native MCP | `ide-attach.sh --ide windsurf` |
| **Neovim** | Via `mcp.nvim` community plugin | See [Neovim Setup](#neovim-setup) |
| **JetBrains** | Planned (Phase 3) | Not yet available |
| **Visual Studio (Windows)** | Limited — see [below](#visual-studio-windows) | Manual WSL2 setup |

## Architecture

```
IDE (VS Code / Cursor / Zed / Neovim)
    |
    | MCP Protocol (stdio)
    v
Octopus MCP Server (TypeScript)
    |
    | execFile() (no shell)
    v
orchestrate.sh (bash core — unchanged)
    |
    v
Codex CLI / Antigravity CLI / Claude subagents
```

The IDE communicates with the MCP server over stdio. The MCP server delegates to `orchestrate.sh` via `execFile` (safe, no shell injection). The same bash engine that runs in the terminal — no behavior changes.

## Available MCP Tools

After setup, these tools appear in your IDE's AI chat:

In v11, workflow calls and `octopus_status` require an absolute `project_root`.
Refresh cached tool schemas after upgrading. Editor context is not execution
authority; see [migration examples](MIGRATING-V11.md).

| Tool | Description |
|------|-------------|
| `octopus_discover` | Multi-provider research across available providers |
| `octopus_define` | Consensus building on requirements |
| `octopus_develop` | Implementation with quality gates |
| `octopus_deliver` | Final validation and review |
| `octopus_embrace` | Full 4-phase Double Diamond workflow |
| `octopus_debate` | Three-way AI debate |
| `octopus_review` | Multi-provider code review |
| `octopus_security` | Security audit with OWASP checks |
| `octopus_set_editor_context` | Inject IDE state into workflows |
| `octopus_list_skills` | Browse available skills |
| `octopus_status` | Check provider availability |

## Editor Context Injection

The `octopus_set_editor_context` tool lets your IDE pass state into Octopus workflows:

```json
{
  "filename": "/path/to/active/file.ts",
  "selection": "function handleAuth() { ... }",
  "cursor_line": 42,
  "language_id": "typescript",
  "workspace_root": "/path/to/project"
}
```

This context is injected as environment variables (`OCTOPUS_IDE_*`) into `orchestrate.sh`. Currently these variables are passed through for future consumption — orchestrate.sh does not yet act on them, but they establish the contract for IDE-aware workflows in a future release. Input validation enforces path safety and a 50KB selection size limit.

## Manual Configuration

Build the MCP server once (`cd /path/to/claude-octopus/mcp-server && npm install && npm run build`) so `mcp-server/dist/index.js` exists, then configure your IDE to run `node /path/to/claude-octopus/mcp-server/dist/index.js`.

### VS Code

Create `.vscode/mcp.json` in your project:

```json
{
  "servers": {
    "claude-octopus": {
      "command": "node",
      "args": ["/path/to/claude-octopus/mcp-server/dist/index.js"],
      "env": {
        "OPENAI_API_KEY": "${env:OPENAI_API_KEY}",
        "ANTIGRAVITY_API_KEY": "${env:ANTIGRAVITY_API_KEY}"
      }
    }
  }
}
```

### Cursor

Cursor ships a **native hook-free plugin adapter** (`.cursor-plugin/plugin.json`) that loads `portable-skills/`, `agents/`, and `/octo-*` commands (`.cursor-plugin/commands/`). Install from the Cursor Marketplace or load the repository directly as a local Cursor plugin.

You can also attach the **standalone MCP server** (optional) to expose Octopus workflows as MCP tools (`octopus_discover`, `octopus_review`, etc.) in Cursor's AI chat.

**What works in Cursor:**
- Native Cursor plugin skills (`portable-skills/`) and `/octo-*` commands (`.cursor-plugin/commands/`)
- Optional MCP tools (research, review, debate, security audit, etc.)
- Multi-provider dispatch (Claude plus available providers such as Codex and Antigravity)
- Editor context injection via `octopus_set_editor_context` (MCP mode)

**What requires Claude Code:**
- Lifecycle hooks (`hooks/claude-hooks.json`), statusline HUD, and discipline auto-invoke gates (Cursor's adapter is intentionally hook-free)

**Option 1: Auto-setup MCP transport (recommended)**

```bash
git clone --depth 1 https://github.com/nyldn/claude-octopus.git ~/.cursor/claude-octopus
cd ~/.cursor/claude-octopus && scripts/ide-attach.sh --ide cursor
```

**Option 2: Manual MCP config**

Build `mcp-server/dist/index.js` (`cd ~/.cursor/claude-octopus/mcp-server && npm install && npm run build`), then create `.cursor/mcp.json` in your project (per-project) or `~/.cursor/mcp.json` (global):

```json
{
  "mcpServers": {
    "claude-octopus": {
      "command": "node",
      "args": ["${userHome}/.cursor/claude-octopus/mcp-server/dist/index.js"],
      "env": {
        "OPENAI_API_KEY": "${env:OPENAI_API_KEY}",
        "ANTIGRAVITY_API_KEY": "${env:ANTIGRAVITY_API_KEY}"
      }
    }
  }
}
```

Restart Cursor after setup. Tools appear in Settings → Tools & MCP.

**Using Octopus in Cursor:** Ask naturally in Cursor's AI chat — e.g. "use octopus_discover to research OAuth patterns" or "run octopus_review on this PR". Cursor's agent will invoke the MCP tools automatically.

**Cursor Rules (optional):** To customize Octopus behavior, you can add a `.cursor/rules/octopus.md` file with project-specific instructions. This is similar to how `CLAUDE.md` works in Claude Code — it gives the AI context about your project conventions. See [Cursor Rules docs](https://cursor.com/docs/context/rules) for details.

### Zed

Add to `.zed/settings.json` in your project:

```json
{
  "context_servers": {
    "claude-octopus": {
      "command": {
        "path": "node",
        "args": ["/path/to/claude-octopus/mcp-server/dist/index.js"],
        "env": {
          "OPENAI_API_KEY": "${env:OPENAI_API_KEY}",
          "ANTIGRAVITY_API_KEY": "${env:ANTIGRAVITY_API_KEY}"
        }
      }
    }
  }
}
```

### Neovim Setup

Install the `mcp.nvim` community plugin, then add to your config:

```lua
require('mcp').setup({
  servers = {
    ['claude-octopus'] = {
      command = 'node',
      args = { '/path/to/claude-octopus/mcp-server/dist/index.js' },
    },
  },
})
```

## Visual Studio (Windows)

Visual Studio 2026 supports `.mcp.json` natively via its AI integration, but Claude Octopus has significant constraints on Windows:

**Native Windows prerequisite:** Node 20+ must be on `PATH` before installing the plugin because the `PreToolUse` safety guard runs via Node.

**The challenge:** `orchestrate.sh` is an 18K-line bash script using Linux-specific features (PIDs, signals, named pipes, GNU tools). It cannot run natively on Windows.

**Options:**

1. **WSL2 (Recommended if you must):** Install Claude Octopus inside WSL2. Visual Studio can invoke the MCP server through `wsl.exe`:
   ```json
   {
     "servers": {
       "claude-octopus": {
         "command": "wsl",
         "args": ["node", "/home/user/claude-octopus/mcp-server/dist/index.js"]
       }
     }
   }
   ```

2. **GitHub Copilot Chat:** Claude is available as a model within GitHub Copilot Chat in Visual Studio. This doesn't provide Octopus workflows but gives access to Claude directly.

3. **Dev Container:** Use a `.devcontainer/devcontainer.json` to run the full Linux environment inside VS.

**Our recommendation:** If you're a Visual Studio user, use Claude Code in the integrated terminal for Octopus workflows, or use VS Code alongside Visual Studio for AI-assisted work. A native Visual Studio extension is not planned due to the effort-to-impact tradeoff.

## Troubleshooting

### MCP server not starting

```bash
# Verify dependencies are installed and built
cd /path/to/claude-octopus/mcp-server && npm install && npm run build

# Test the server directly
node /path/to/claude-octopus/mcp-server/dist/index.js
# Should hang waiting for stdio input (Ctrl+C to exit)
```

### Tools not appearing in IDE

- Restart the IDE after adding MCP config
- Check that API keys are set in your environment
- Verify the path to `dist/index.js` is absolute and correct
- Check IDE logs for MCP connection errors

### Provider not available

If Codex or Antigravity workflows fail, check:
```bash
command -v codex  # Codex CLI installed?
command -v agy    # Antigravity CLI installed?
```

Run `octopus_status` tool to see provider availability.

## Roadmap

- **Phase 1 (Current):** MCP bridge — zero-UI integration for VS Code, Cursor, Zed
- **Phase 2:** Thin VS Code extension — sidebar with live state, skill gallery, Marketplace distribution
- **Phase 3:** JetBrains plugin, cross-IDE gateway server
