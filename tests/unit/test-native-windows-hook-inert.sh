#!/usr/bin/env bash
# Claude Code hooks remain inert on native Windows shells.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

native_windows_hook_inert_cases() {
    test_suite "Native Windows hooks stay inert"
    test_case "every registered Claude Code hook is inert on native Windows shells"
    if OCTOPUS_TEST_PROJECT_ROOT="$PROJECT_ROOT" python3 -I - <<'PY'
"""Every registered Claude Code hook must be inert on native Windows shells."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest

ROOT = Path(os.environ["OCTOPUS_TEST_PROJECT_ROOT"])


class NativeWindowsHooks(unittest.TestCase):
    def test_registered_hooks_leave_fresh_home_untouched(self):
        config = json.loads((ROOT / "hooks/claude-hooks.json").read_text())
        commands = {h["command"] for groups in config["hooks"].values()
                    for group in groups for h in group["hooks"]
                    if h.get("type") == "command"}
        for platform in ["MINGW64_NT-10.0", "MSYS_NT-10.0", "CYGWIN_NT-10.0"]:
            with tempfile.TemporaryDirectory() as temporary:
                base = Path(temporary)
                home, binary = base / "home", base / "bin"
                home.mkdir()
                binary.mkdir()
                uname = binary / "uname"
                uname.write_text("#!/bin/sh\necho " + platform + "\n")
                uname.chmod(0o755)
                env = dict(os.environ, HOME=str(home), OSTYPE=platform.split("_")[0].lower(), CLAUDE_PLUGIN_ROOT=str(ROOT),
                           PATH=str(binary) + os.pathsep + os.environ["PATH"])
                for command in sorted(commands):
                    with self.subTest(platform=platform, command=command):
                        script = command.replace("${CLAUDE_PLUGIN_ROOT}", str(ROOT))
                        result = subprocess.run(["bash", *shlex.split(script)], input='{"tool_name":"Bash"}',
                                                text=True, capture_output=True, timeout=3, env=env)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(result.stdout, "")
                        self.assertEqual(result.stderr, "")
                        self.assertEqual(list(home.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
PY
    then
        test_pass
    else
        test_fail "one or more registered hooks were not inert on native Windows shells"
    fi

    test_case "PreToolUse guard runs runtime/hooks/guard.mjs on Windows while advisory hooks stay inert"
    if OCTOPUS_TEST_PROJECT_ROOT="$PROJECT_ROOT" python3 -I - <<'PY'
"""PreToolUse safety guard uses runtime/hooks/guard.mjs on Windows; advisory hooks stay inert."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(os.environ["OCTOPUS_TEST_PROJECT_ROOT"])


class WindowsHookCommandRouting(unittest.TestCase):
    def test_command_windows_routing(self):
        config = json.loads((ROOT / "hooks/claude-hooks.json").read_text())
        guard_seen = False
        for event_name, groups in config["hooks"].items():
            for group in groups:
                for hook in group.get("hooks", []):
                    if hook.get("type") != "command":
                        continue
                    cmd = hook.get("command", "")
                    win_cmd = hook.get("commandWindows", "")
                    if event_name == "PreToolUse" and "guard.sh" in cmd:
                        guard_seen = True
                        self.assertEqual(hook.get("onFailure"), "block")
                        self.assertEqual(
                            win_cmd,
                            'node "${CLAUDE_PLUGIN_ROOT}/runtime/hooks/guard.mjs"',
                        )
                    else:
                        self.assertEqual(
                            win_cmd,
                            "cmd /d /c exit 0",
                            f"advisory hook {event_name}:{cmd} should stay inert on Windows until ported",
                        )
        self.assertTrue(guard_seen, "expected PreToolUse guard.sh entry in hooks/claude-hooks.json")

    def test_node_guard_enforces_safety_and_dormant_fast_exit(self):
        guard_js = ROOT / "runtime/hooks/guard.mjs"
        self.assertTrue(guard_js.is_file(), f"missing {guard_js}")
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "PATH": os.environ.get("PATH", ""),
                "HOME": tmp,
                "TMPDIR": tmp,
                "CLAUDE_PLUGIN_ROOT": str(ROOT),
            }
            dormant = subprocess.run(
                ["node", str(guard_js)],
                input=json.dumps({"tool_name": "Read", "tool_input": {"file_path": "/tmp/a.txt"}}),
                text=True, capture_output=True, timeout=5, env=env,
            )
            self.assertEqual(dormant.returncode, 0, dormant.stderr)
            self.assertEqual(dormant.stdout, "")

            blocked = subprocess.run(
                ["node", str(guard_js)],
                input=json.dumps({"tool_name": "Bash", "tool_input": {"command": 'codex "hello"'}}),
                text=True, capture_output=True, timeout=5, env=env,
            )
            self.assertEqual(blocked.returncode, 0, blocked.stderr)
            parsed = json.loads(blocked.stdout)
            self.assertEqual(parsed["hookSpecificOutput"]["permissionDecision"], "deny")


if __name__ == "__main__":
    unittest.main()
PY
    then
        test_pass
    else
        test_fail "PreToolUse Windows guard routing or advisory inertness contract failed"
    fi
    test_summary
}

run_isolated_test_groups --supervised native_windows_hook_inert_cases
