"""Hermetic process fixtures for both OpenCode generations."""

from contextlib import suppress
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
from threading import Event
import time
import unittest

ROOT = Path(os.environ.get("OCTO_TEST_ROOT", Path(__file__).resolve().parents[3]))
STOP_EVENT = Event()
BASH_SETPGID_NOTICE = re.compile(
    "^" + re.escape(str(ROOT / "scripts/lib/heartbeat.sh"))
    + r": child setpgid \((\d+) to \1\): Operation not permitted\n", re.M)

UTILITIES = (
    "awk", "base64", "basename", "bash", "cat", "chmod", "cmp", "cp", "cut",
    "date", "dirname", "echo", "env", "expr", "false", "file", "find", "getconf",
    "git", "gtimeout", "grep", "head", "hostname", "id", "jq", "kill",
    "ln", "mkdir", "mktemp", "mv", "od", "openssl", "pgrep", "pkill",
    "printf", "ps", "readlink", "realpath", "rm", "rmdir", "sed", "setsid",
    "sh", "sha256sum", "shasum", "sleep", "sort", "stat", "tail", "tee",
    "timeout", "touch", "tr", "true", "uname", "uniq", "wc", "which",
    "whoami", "xargs",
)


def write_wrapper(path, executable):
    path.write_text("#!/bin/sh\nexec " + shlex.quote(executable) + ' "$@"\n')
    path.chmod(0o555)


class OpenCodeFixture(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        template = tempfile.TemporaryDirectory(prefix="octo-test-utilities-")
        cls.addClassCleanup(template.cleanup)
        cls.utility_bin = Path(template.name)
        for name in UTILITIES:
            executable = shutil.which(name)
            if executable:
                target = Path(executable).resolve()
                entry = cls.utility_bin / name
                # System binaries are already protected from fixture writes.
                # A link avoids an extra shell exec for repeatedly used tools.
                if target.parent in (Path("/bin"), Path("/usr/bin"), Path("/usr/sbin")):
                    entry.symlink_to(target)
                else:
                    write_wrapper(entry, executable)
        write_wrapper(cls.utility_bin / "python3", sys.executable)

    def run(self, result=None):
        try:
            if STOP_EVENT.is_set():
                raise KeyboardInterrupt
            return super().run(result)
        except KeyboardInterrupt:
            STOP_EVENT.set()
            # unittest skips instance cleanups when KeyboardInterrupt escapes.
            self.doCleanups()
            raise

    def setUp(self, *, python_executable=None):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.bin = self.base / "bin"
        self.bin.mkdir()
        # Tests may shadow utilities here. No host PATH entries are inherited.
        self.fixture_path = os.pathsep.join((str(self.bin), str(self.utility_bin)))
        if python_executable is not None:
            write_wrapper(self.bin / "python3", python_executable)
        self.data = self.base / "data" / "opencode"
        self.data.mkdir(parents=True)
        self.marker = self.base / "called"
        self.cli = self.bin / "opencode"
        self.cli.write_text("""#!/bin/sh
printf called >> "$PROBE_MARKER"
if [ "$1" = --version ]; then sleep "${VERSION_DELAY:-0}"; printf '%s\\n' "${CLI_VERSION:-1.18.34}"; exit 0; fi
if [ "$1" = --pure ]; then exit 64; fi
if [ "$1" = run ]; then
    [ "$OPENCODE_PURE" = 1 ] || exit 65
    printf '%s\\n' "$*"
else
    [ "$1 $2" = 'auth list' ] || exit 66
    case "${CLI_VERSION:-1.18.34}" in
        2.*) [ "$*" = 'auth list --standalone --format json' ] || exit 67 ;;
    esac
    sleep "${AUTH_DELAY:-0}"
    if [ -n "${AUTH_LIST_FILE:-}" ]; then cat "$AUTH_LIST_FILE"; exit 0; fi
    case "$*" in
        *--format*) [ "$*" = 'auth list --standalone --format json' ] || exit 67; printf '%s\\n' "$AUTH_JSON" ;;
        *) printf '%s\\n' "$AUTH_LIST" ;;
    esac
    exit "${AUTH_RC:-0}"
fi
""")
        self.cli.chmod(0o755)
        self.env = {
            "PATH": self.fixture_path,
            "HOME": str(self.base / "home"),
            "TMPDIR": str(self.base),
            "XDG_DATA_HOME": str(self.base / "data"),
            "PLUGIN_DIR": str(ROOT),
            "PROBE_MARKER": str(self.marker),
            "AUTH_LIST": "└  2 credentials",
            "AUTH_JSON": json.dumps([{"id": "openai", "connections": [{"type": "credential", "label": "Default"}]}]),
            "OCTO_ALLOWED_PROVIDERS": "opencode",
            "OCTOPUS_SKIP_PROVIDER_PROBES": "false",
        }
        Path(self.env["HOME"]).mkdir()

    def shell(self, script, *, root=ROOT, timeout=30, env=None):
        if STOP_EVENT.is_set():
            raise KeyboardInterrupt
        args = ["bash", "-c", script]
        with subprocess.Popen(args, env=self.env if env is None else env, cwd=root,
                              text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              start_new_session=True) as process:
            deadline = time.monotonic() + timeout
            try:
                while not STOP_EVENT.is_set():
                    remaining = deadline - time.monotonic()
                    try:
                        stdout, stderr = process.communicate(timeout=max(0, min(0.1, remaining)))
                        # macOS: the parent may set the job's process group first. Bash then
                        # prints this harmless notice from the child.
                        stderr = BASH_SETPGID_NOTICE.sub("", stderr)
                        return subprocess.CompletedProcess(args, process.returncode, stdout, stderr)
                    except subprocess.TimeoutExpired as error:
                        if remaining <= 0.1:
                            raise subprocess.TimeoutExpired(args, timeout, error.output, error.stderr) from None
                raise KeyboardInterrupt
            except (KeyboardInterrupt, subprocess.TimeoutExpired):
                # Let Bash supervisors forward TERM to their own probe groups.
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.communicate(timeout=1)
                except subprocess.TimeoutExpired:
                    with suppress(ProcessLookupError):
                        os.killpg(process.pid, signal.SIGKILL)
                raise

    def shell_env_matrix(self, setup, command, settings, *, source_row):
        # Keep one row's environment visible during sourcing as well as execution.
        separate = self.shell(f"{setup}\n{command}", env={**self.env, **settings[source_row]})
        results = self.shell_checks(f'{setup}\ncheck() {{ export "$@"; {command}; }}', [
            ("check", *(f"{name}={value}" for name, value in row.items()))
            for index, row in enumerate(settings) if index != source_row
        ])
        results.insert(source_row, separate)
        return results

    def shell_checks(self, setup, checks):
        """Source once for read-only checks and capture each check independently."""
        with tempfile.TemporaryDirectory(dir=self.base) as output:
            directory = Path(output)
            commands = [setup]
            for index, args in enumerate(checks):
                stdout = shlex.quote(str(directory / f"{index}.out"))
                stderr = shlex.quote(str(directory / f"{index}.err"))
                # The subshell prevents variables, options and exit calls from
                # carrying over into the next check.
                commands.append(f'( {shlex.join(args)} ) >{stdout} 2>{stderr}\n'
                                'printf "%s\\n" "$?"')
            batch = self.shell("\n".join(commands), timeout=8 * len(checks))
            self.assertEqual(batch.returncode, 0, batch.stderr)
            codes = batch.stdout.splitlines()
            self.assertEqual(len(codes), len(checks), batch.stdout + batch.stderr)
            return [
                subprocess.CompletedProcess(args, int(code),
                                            (directory / f"{index}.out").read_text(),
                                            (directory / f"{index}.err").read_text())
                for index, (args, code) in enumerate(zip(checks, codes))
            ]

    def production_inventory(self):
        return next(line for line in (ROOT / "scripts/orchestrate.sh").read_text().splitlines()
                    if line.startswith("AVAILABLE_AGENTS=")) + "\n"

    def readiness(self, kind):
        result = self.shell(f'source scripts/lib/preflight.sh; octo_provider_readiness_result opencode {kind}')
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)
