import io
import os
from pathlib import Path
import random
import stat
import subprocess
import sys
import tempfile
import unittest
import wave


CLI = Path(__file__).resolve().parents[2] / "agent-runtime/soulshouse-listen"
CHAT = "Chat_1"
ATTACHMENT = f"/api/v1/conversations/{CHAT}/messages/Msg-2/attachments/42"
PRIVATE_MARKER = b"dummy-private-download-output"

DUMMY_DOWNLOAD = """\
#!/usr/bin/env python3
import errno
import os
from pathlib import Path
import shutil
import sys
import time

path, flag, output = sys.argv[1:]
assert flag == "-o"
work = Path(output).parent
assert work.stat().st_mode & 0o777 == 0o700
assert work.parent.samefile(os.environ["SOULSHOUSE_LISTEN_DIR"])
with open(os.environ["DUMMY_CALLS"], "a") as calls:
    calls.write(path + "\\n")
print("dummy-private-download-output", flush=True)
print("dummy-private-download-output", file=sys.stderr, flush=True)
mode = os.environ.get("DUMMY_MODE")
if mode in ("error", "timeout"):
    Path(output).with_name("partial").write_bytes(b"partial")
    if mode == "timeout":
        time.sleep(120)
    sys.exit(1)
if mode == "oversize":
    with Path(output).with_name("partial").open("wb", buffering=0) as partial:
        partial.seek(16 * 1024 * 1024)
        try:
            partial.write(b"!")
        except OSError as error:
            if error.errno != errno.EFBIG:
                raise
            Path(os.environ["DUMMY_LIMIT_HIT"]).touch()
    sys.exit(1)
shutil.copyfile(os.environ["DUMMY_SOURCE"], output)
"""


def wav_bytes(frames, *, rate=16000, channels=1, noisy=False):
    buffer = io.BytesIO()
    size = frames * 2 * channels
    with wave.open(buffer, "wb") as wav:
        wav.setparams((channels, 2, rate, 0, "NONE", ""))
        wav.writeframes(random.Random(0).randbytes(size) if noisy else b"\0" * size)
    return buffer.getvalue()


class ListenHelperTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.listen_dir = self.root / "listen"
        self.tmp = self.root / "tmp"
        self.listen_dir.mkdir(mode=0o700)
        self.tmp.mkdir(mode=0o700)
        downloader = self.root / "soulshouse-download"
        downloader.write_text(DUMMY_DOWNLOAD)
        downloader.chmod(0o700)
        self.source = self.root / "source"
        self.calls = self.root / "calls"
        self.limit_hit = self.root / "hit"
        self.report = self.root / "ffmpeg-report"
        self.clip = self.listen_dir / "clip.wav"
        self.env = {
            "PATH": f"{self.root}:{os.environ['PATH']}",
            "TMPDIR": str(self.tmp),
            "SOULSHOUSE_RUNTIME_CHAT_ID": CHAT,
            "SOULSHOUSE_LISTEN_DIR": str(self.listen_dir),
            "DUMMY_SOURCE": str(self.source),
            "DUMMY_CALLS": str(self.calls),
            "DUMMY_LIMIT_HIT": str(self.limit_hit),
            "FFREPORT": f"file={self.report}:level=32",
        }

    def listen(self, path=ATTACHMENT, *, mode="", short_timeout=False):
        command = [str(CLI), path]
        if short_timeout:
            # Keep the production bound without making the timeout test wait 30s.
            command = [
                sys.executable, "-c",
                "import runpy, sys; main = runpy.run_path(sys.argv[1])['main']; "
                "main.__globals__['DOWNLOAD_TIMEOUT'] = 1; sys.exit(main(sys.argv[2:]))",
                str(CLI), path,
            ]
        return subprocess.run(command, env={**self.env, "DUMMY_MODE": mode},
                              capture_output=True, timeout=10)

    def assert_clean(self):
        self.assertEqual(list(self.tmp.iterdir()), [])
        self.assertFalse(self.report.exists())
        self.assertFalse(any(self.listen_dir.glob(".listen-*")))

    def assert_failure(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")
        self.assertNotIn(PRIVATE_MARKER, result.stderr)
        self.assertNotIn(str(self.root).encode(), result.stderr)
        self.assertNotIn(ATTACHMENT.encode(), result.stderr)
        self.assert_clean()

    def assert_wav(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        self.assertIn(b"not heard yet", result.stdout)
        self.assertIn(b"End your turn now", result.stdout)
        self.assertNotIn(PRIVATE_MARKER, result.stdout)
        self.assertEqual(list(self.listen_dir.iterdir()), [self.clip])
        self.assertEqual(stat.S_IMODE(self.clip.stat().st_mode), 0o600)
        self.assert_clean()
        with wave.open(str(self.clip), "rb") as wav:
            self.assertEqual(wav.getparams()[:3], (1, 2, 16000))
            samples = wav.getnframes()
            self.assertEqual(len(wav.readframes(samples)), 2 * samples)
            return samples

    def test_normalizes_and_stages_only_one_clip(self):
        self.source.write_bytes(wav_bytes(4800, rate=48000, channels=2))
        self.assertEqual(self.assert_wav(self.listen()), 1600)
        saved = self.clip.read_bytes()
        self.source.write_bytes(wav_bytes(3200))
        self.assert_failure(self.listen())
        self.assertEqual(self.clip.read_bytes(), saved)
        self.assertEqual(self.calls.read_text().splitlines(), [ATTACHMENT])

    def test_help_requires_no_turn_and_does_not_download(self):
        result = subprocess.run([str(CLI), "--help"], env={"PATH": self.env["PATH"]},
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, b"")
        self.assertIn(b"soulshouse-listen DOWNLOAD_PATH", result.stdout)
        self.assertFalse(self.calls.exists())

    def test_rejects_bad_paths_and_missing_or_nonmatching_environment(self):
        for path in (
            ATTACHMENT.replace(CHAT, CHAT + "x"),
            ATTACHMENT.replace(CHAT, CHAT.lower()),
            ATTACHMENT + "?signature=dummy",
            ATTACHMENT + "\n",
            ATTACHMENT.replace(CHAT, "%43hat_1"),
            f"https://example.invalid{ATTACHMENT}",
            "/api/v1/field/files/file/download",
        ):
            with self.subTest(path=path):
                self.assert_failure(self.listen(path))
        for key in ("SOULSHOUSE_RUNTIME_CHAT_ID", "SOULSHOUSE_LISTEN_DIR"):
            with self.subTest(missing=key):
                value = self.env.pop(key)
                self.assert_failure(self.listen())
                self.env[key] = value
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.clip.exists())

    def test_existing_clip_symlink_is_not_followed_or_replaced(self):
        nonexistent = self.root / "nonexistent"
        self.clip.symlink_to(nonexistent)
        self.assert_failure(self.listen())
        self.assertEqual(self.clip.readlink(), nonexistent)
        self.assertFalse(nonexistent.exists())
        self.assertFalse(self.calls.exists())

    def test_downloader_failure_timeout_and_hard_file_limit_leave_no_clip(self):
        for mode in ("error", "timeout", "oversize"):
            with self.subTest(mode=mode):
                self.assert_failure(self.listen(mode=mode, short_timeout=mode == "timeout"))
                self.assertFalse(self.clip.exists())
        self.assertEqual(self.calls.read_text().splitlines(), [ATTACHMENT] * 3)
        self.assertTrue(self.limit_hit.is_file(), "oversized write was not stopped by RLIMIT_FSIZE")

    def test_rejects_unsupported_and_corrupt_audio_without_truncating(self):
        for data in (
            PRIVATE_MARKER,
            wav_bytes(0),
            wav_bytes(16000)[:-53],
            b"#EXTM3U\n#EXTINF:1,\n" + os.fsencode(self.root / "external.wav") + b"\n",
            b"ffconcat version 1.0\nfile external.wav\n",
        ):
            with self.subTest(prefix=data[:12]):
                self.source.write_bytes(data)
                self.assert_failure(self.listen())
                self.assertFalse(self.clip.exists())

    def test_exact_duration_limit_passes_and_one_extra_sample_fails(self):
        self.source.write_bytes(wav_bytes(120 * 16000 + 1))
        self.assert_failure(self.listen())
        self.assertFalse(self.clip.exists())
        self.source.write_bytes(wav_bytes(120 * 16000))
        self.assertEqual(self.assert_wav(self.listen()), 120 * 16000)

    def test_moov_at_end_m4a_is_decoded_from_seekable_stdin(self):
        encoded = self.root / "input.m4a"
        subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", "pipe:0",
             "-c:a", "aac", "-b:a", "128k", str(encoded)],
            input=wav_bytes(8 * 48000, rate=48000, noisy=True), check=True, timeout=10,
        )
        data = encoded.read_bytes()
        self.assertGreater(data.index(b"moov"), max(data.index(b"mdat"), 65536))
        self.source.write_bytes(data)
        samples = self.assert_wav(self.listen())
        self.assertAlmostEqual(samples / 16000, 8, delta=0.1)

    def test_concurrent_calls_publish_exactly_one_complete_clip(self):
        self.source.write_bytes(wav_bytes(16000))
        self.addCleanup(self.assert_clean)
        with (
            subprocess.Popen([str(CLI), ATTACHMENT], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE) as first,
            subprocess.Popen([str(CLI), ATTACHMENT], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE) as second,
        ):
            results = []
            for child in (first, second):
                try:
                    stdout, stderr = child.communicate(timeout=10)
                finally:
                    if child.poll() is None:
                        child.kill()
                results.append(subprocess.CompletedProcess(child.args, child.returncode, stdout, stderr))
        winner, loser = sorted(results, key=lambda result: result.returncode)
        self.assertEqual(self.assert_wav(winner), 16000)
        self.assert_failure(loser)


if __name__ == "__main__":
    unittest.main()
