# Plugin Update Safety

Claude Octopus separates update detection from update execution. This avoids a
startup hook blocking a session, triggering authentication, or modifying the
same cached plugin tree that the host is currently executing.

## What happens automatically

`hooks/plugin-update-advisory.sh` runs at Claude Code `SessionStart` and reads
only local files:

- the plugin manifest loaded by the current session;
- Claude Code's installed-plugin registry;
- the locally refreshed `nyldn-plugins` catalog;
- cached Octopus version directories; and
- the marketplace auto-update preference.

It never invokes `claude`, `codex`, `git`, a Node package manager, or a network
client. It writes only a cooldown record under `~/.claude-octopus` so unchanged
advice is shown at most once every 30 days. A changed version or preference
fingerprint can be reported immediately.

`orchestrate.sh doctor updates` exposes the same local state on demand.

## What requires explicit consent

`orchestrate.sh update-plugin` delegates mutation to the active host:

- Claude Code refreshes `nyldn-plugins`, then updates
  `octo@nyldn-plugins`.
- Codex upgrades `nyldn-plugins`, then refreshes
  `claude-octopus@nyldn-plugins`, but only when the command is run outside an
  active Codex session.
- Factory and standalone installs receive host-specific/manual guidance instead
  of an assumed command.

The updater never enables auto-update by editing host state. In Claude Code,
the user opts in through `/plugin` → **Marketplaces** → **nyldn-plugins** →
**Enable auto-update**.

## Why reload is still required

Claude Code may download an update in the background, but the current process
continues using the plugin version it loaded at session start. Run
`/reload-plugins` or restart Claude Code after an update; restart Codex after a
Codex plugin update.

Do not replace the installed plugin from a terminal owned by the Codex session
that is using it. Codex can remove the old versioned cache directory while the
session still has hooks and skills bound to that path. `update-plugin` detects
this condition and exits before either Codex update command runs. Exit Codex,
run the printed commands from a separate terminal, and then start Codex again.

If the updater cannot inspect process ancestry from that separate terminal, it
fails closed without changing the cache. After confirming the terminal is not
owned by a running Codex session, set
`OCTOPUS_CODEX_ACTIVE_SESSION=false` for that update command only. Definitive
Codex runtime markers still block the update even when this override is set.

In Claude Code, the next `SessionStart` hook compares the stable
`~/.claude-octopus/plugin` entrypoint with the version supplied by the host and
repairs it when they differ. The check uses physical paths, so an older cache
that still exists cannot keep commands pinned to stale scripts.

In Codex (v11.33.4+), Octopus bundles no `SessionStart` hook. Codex skills
derive the plugin root from the loaded skill's `.codex-plugin/plugin.json`
ancestor and bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT`
before running helpers. For standalone commands that must use a particular
version, invoke the helper by its absolute path in that installation.

If you need to refresh the shared `~/.claude-octopus/plugin` entrypoint on
Linux or macOS, set `updated_root` to the absolute path of the updated
installation and run this in Bash. Passing `CLAUDE_PLUGIN_ROOT="$expected"`
explicitly instructs `ensure-plugin-root.sh` to repoint the shared entrypoint
to that installation even if it lives outside a standard host cache or rolls
back to an earlier version. The check verifies either a symlink target or a
wrapper directory's generated scripts at the time of repair. Another session
can change the shared entrypoint afterward.

```bash
(
    expected=$(cd -P -- "${updated_root:?Set updated_root to the updated installation}" && pwd -P) || exit 1
    CLAUDE_PLUGIN_ROOT="$expected" bash "$expected/scripts/helpers/ensure-plugin-root.sh" || exit 1
    stable="$HOME/.claude-octopus/plugin"
    ok=false
    if [[ -f "$expected/scripts/lib/plugin-root.sh" ]]; then
        source "$expected/scripts/lib/plugin-root.sh"
        if [[ -L "$stable" ]]; then
            actual=$(cd -P -- "$stable" 2>/dev/null && pwd -P) || actual=""
            if [[ "$actual" == "$expected" && -f "$stable/scripts/orchestrate.sh" && -x "$stable/scripts/orchestrate.sh" ]]; then
                ok=true
            fi
        elif [[ -d "$stable" ]]; then
            if octo_stable_shims_status "$expected" "$stable" >/dev/null 2>&1; then
                ok=true
            fi
        fi
        if [[ "$ok" == true ]]; then
            while IFS= read -r rel; do
                if [[ -e "$expected/$rel" || -L "$expected/$rel" || -e "$stable/$rel" || -L "$stable/$rel" ]]; then
                    if [[ ! -f "$expected/$rel" || ! -x "$expected/$rel" || ! -f "$stable/$rel" || ! -x "$stable/$rel" ]]; then
                        ok=false
                        break
                    fi
                fi
            done < <(_octo_stable_script_paths)
        fi
    fi
    if [[ "$ok" != true ]]; then
        printf 'Octopus shared entrypoint does not point to %s. Use the absolute helper path.\n' "$expected" >&2
        exit 1
    fi
)
```

The link is shared by every session on the machine. Running `orchestrate.sh`
from a development checkout repairs a missing or broken link but never replaces
a working one, and an older installed copy never replaces a newer one. A
Claude Code session that loads a checkout on purpose still claims the link at
`SessionStart`.

An installation older than this advisory cannot discover the new code by
itself. It needs one manual marketplace/plugin update. From then on, the local
advisory detects disabled auto-update and stale loaded sessions without adding
network or authentication risk to hooks.

## Review changed Codex hooks after updating

Starting in v11.33.4, the Codex plugin bundles zero hooks and the repository
omits root `hooks/hooks.json`, so Codex updates no longer trigger bundled hook
approval prompts.

If you are upgrading from an older Octopus release (v11.33.3 or earlier) or
manually configured local Codex hooks (`~/.codex/hooks.json` or
`.codex/hooks.json`) and Codex reports
`plugin contents changed; hook approval required`, review the changed hooks in
the host that loads the plugin. Some clients show only a generic
`PreToolUse hook failed` error. Check the hook source and review status in
Codex before retrying the blocked shell command.

1. In the Codex CLI, open `/hooks`. In the Codex app, open **Settings → Hooks**.
2. Inspect the changed hook commands and approve the ones you trust, or remove
   stale local hook entries.
3. If an existing session still reports the block after review, start a fresh
   Codex provider session and retry the command.

`orchestrate.sh doctor updates` also shows these recovery steps for Codex.
See [Review and trust hooks](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks)
in the Codex documentation.

## Prior art and host contracts

The design follows the host lifecycle instead of building a competing
self-updater:

- [Claude Code plugin auto-updates](https://code.claude.com/docs/en/discover-plugins#configure-auto-updates)
  are host-managed and opt-in for third-party marketplaces.
- [Claude Code marketplace management](https://code.claude.com/docs/en/plugin-marketplaces)
  provides the supported refresh and update commands.
- [claude-mem's version check](https://github.com/thedotmack/claude-mem/blob/4702c337d85aa12e8ab7f845264a78885676261f/plugin/scripts/version-check.js)
  demonstrates cooldown-limited update awareness, while Octopus keeps its hook
  strictly local.
- [Oh My Zsh update settings](https://github.com/ohmyzsh/ohmyzsh/wiki/Settings#update-settings)
  demonstrate the useful separation between notification cadence and an
  explicit update policy.
