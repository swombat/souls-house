"""The resident's own startup script, ~/state/on-boot.sh (YMxgQJ)."""
from fnmatch import fnmatchcase
import errno
import json
import os
from pathlib import Path
import signal
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

RUNTIME = Path(__file__).resolve().parents[2] / "agent-runtime"
sys.path.insert(0, str(RUNTIME))
import resident_on_boot  # noqa: E402

SHIM = RUNTIME / "trigger_shim.py"


def shim_excludes(env):
    """trigger_shim.shell_env_excludes, without importing the shim (it needs Flask and a token)."""
    source = SHIM.read_text()
    start = source.index("SHELL_ENV_ALLOWED_KEYS = ")
    scope = {"json": json}
    exec(source[start:source.index("\ndef run_chaos(", start)], scope)
    return json.loads(scope["shell_env_excludes"](env))


class ResidentOnBootTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.state = self.home / "state"
        self.state.mkdir()
        self.log = self.state / "on-boot.log"

    def script(self, text):
        (self.state / "on-boot.sh").write_text(text)

    def boot(self, **env):
        return resident_on_boot.run(self.home, {"PATH": os.environ["PATH"], "HOME": str(self.home), **env})

    def test_no_script_leaves_no_trace(self):
        self.assertIsNone(self.boot())
        self.assertEqual([], list(self.state.iterdir()))

    def test_it_runs_without_an_executable_bit_and_logs_output_and_exit_code(self):
        self.script("pwd; echo oops >&2; exit 7\n")
        self.assertEqual(7, self.boot())
        log = self.log.read_text()
        self.assertRegex(log, r"starting on-boot\.sh\n")
        self.assertIn(f"{self.home}\noops\n", log)
        self.assertRegex(log, r"on-boot\.sh exited with code 7 after \d+s\n$")
        self.assertEqual(0o600, self.log.stat().st_mode & 0o777)

    def test_each_boot_starts_the_log_afresh(self):
        self.log.write_text("last boot\n")
        self.log.chmod(0o644)
        self.script("true\n")
        self.boot()
        self.assertNotIn("last boot", self.log.read_text())
        self.assertEqual(0o600, self.log.stat().st_mode & 0o777)

    def test_a_program_it_leaves_running_outlives_it(self):
        self.script("sleep 60 & echo $! > pid\n")
        self.assertEqual(0, self.boot())
        pid = int((self.home / "pid").read_text())
        os.kill(pid, 0)
        self.assertEqual(500, int(Path(f"/proc/{pid}/oom_score_adj").read_text()))
        os.kill(pid, signal.SIGKILL)

    def test_a_script_that_kills_itself_is_reported(self):
        self.script("kill -9 $$\n")
        self.boot()
        self.assertIn("was killed by signal 9", self.log.read_text())

    def test_an_unopenable_log_does_not_stop_the_script(self):
        self.log.mkdir()
        self.script("touch ran\n")
        self.assertEqual(0, self.boot())
        self.assertTrue((self.home / "ran").exists())

    def test_it_is_skipped_after_three_starts_in_ten_minutes_and_keeps_the_last_log(self):
        self.script("echo ran >> count; echo clue\n")
        for _ in range(4):
            self.boot()
        self.assertEqual("ran\n" * 3, (self.home / "count").read_text())
        log = self.log.read_text()
        self.assertIn("clue", log)
        self.assertIn("skipped on-boot.sh: it was started 3 times", log)
        first = int((self.state / "on-boot.starts").read_text().split()[0])
        again = time.strftime("%H:%M:%S", time.localtime(first + resident_on_boot.WINDOW_SECONDS))
        self.assertIn(f"A restart after {again}", log)

        old = int(time.time()) - resident_on_boot.WINDOW_SECONDS - 1
        (self.state / "on-boot.starts").write_text(f"{old}\n{old}\nnonsense\n{old}\n")
        self.assertEqual(0, self.boot())

    def test_a_start_that_cannot_be_counted_does_not_happen(self):
        self.script("echo ran >> count\n")
        starts = self.state / "on-boot.starts"

        starts.mkdir()  # unreadable: a directory where the count should be
        self.boot()
        self.assertFalse((self.home / "count").exists())
        self.assertIn("could not count its starts", self.log.read_text())

        starts.rmdir()  # readable (absent), but the write fails
        with patch.object(Path, "write_text", side_effect=OSError(errno.ENOSPC, "No space left on device")):
            self.boot()
        self.assertFalse((self.home / "count").exists())
        self.assertIn("No space left on device", self.log.read_text())

        starts.write_text("one\ntwo\n")
        with patch.object(os, "replace", side_effect=OSError(errno.EIO, "I/O error")):
            self.boot()
        self.assertFalse((self.home / "count").exists())
        self.assertEqual("one\ntwo\n", starts.read_text())

        starts.write_bytes(b"\xff\xfe junk")  # damaged, but countable again from here
        self.assertEqual(0, self.boot())
        self.assertEqual("ran\n", (self.home / "count").read_text())

    def test_it_gets_exactly_the_names_a_tool_shell_gets(self):
        env = {name: "x" for name in (
            "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "OPENROUTER_API_KEY", "KEYRING_PATH",
            "AWS_SECRET", "TRIGGER_BEARER_TOKEN", "SOULSHOUSE_BEARER_TOKEN", "SOULSHOUSE_APP_URL", "HF_TOKEN",
            "CHAOS_HOME", "MONKEY", "PATH")}
        # Chaos matches these patterns without regard to case.
        patterns = [pattern.upper() for pattern in shim_excludes(env)]
        shell = {name for name in env if not any(fnmatchcase(name.upper(), pattern) for pattern in patterns)}
        self.assertEqual(shell, set(resident_on_boot.script_env(env)))
        self.assertNotIn("TRIGGER_BEARER_TOKEN", shell)
        self.assertIn("SOULSHOUSE_BEARER_TOKEN", shell)

    def test_the_entrypoint_starts_it_last_as_the_agent_and_does_not_wait(self):
        entrypoint = (RUNTIME / "entrypoint.sh").read_text()
        launch = ("(gosu agent python3 /usr/local/share/helixkit-agent/resident_on_boot.py "
                  "</dev/null >/dev/null &)\n\nexec gosu agent \"$@\"\n")
        self.assertTrue(entrypoint.endswith(launch))
        self.assertIn("resident_on_boot.py /usr/local/share/helixkit-agent/", (RUNTIME / "Dockerfile").read_text())


if __name__ == "__main__":
    unittest.main()
