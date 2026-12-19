import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "agent-runtime"))
from resident_witness_capture import (
    MAX_COMPONENT_BYTES,
    MAX_COMPONENTS,
    MAX_PATH_BYTES,
    MAX_SAMPLE_BYTES,
    sample_file,
    validate_path,
)


class ValidatePathTests(unittest.TestCase):
    def test_accepts_canonical_relative_paths(self):
        self.assertEqual(validate_path("about.md"), ("about.md",))
        self.assertEqual(validate_path("journals/2026-01.md"), ("journals", "2026-01.md"))

    def test_rejects_noncanonical_or_sensitive_paths(self):
        for path in (
            "",
            "/absolute",
            "a//b",
            "a/",
            "./a",
            "a/../b",
            ".env",
            "notes/.git/config",
            "credentials/store",
            "private/key",
            "a\\b",
            "a\nb",
            "nul\x00byte",
        ):
            with self.subTest(path=path), self.assertRaises(ValueError):
                validate_path(path)

    def test_path_bounds_are_explicit(self):
        with self.assertRaises(ValueError):
            validate_path("a" * (MAX_COMPONENT_BYTES + 1))
        with self.assertRaises(ValueError):
            validate_path("/".join(["a"] * (MAX_COMPONENTS + 1)))
        with self.assertRaises(ValueError):
            validate_path("a" * (MAX_PATH_BYTES + 1))


class SampleFileTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_reads_regular_file_with_a_strict_byte_limit(self):
        (self.home / "note.txt").write_bytes(b"abcdef")
        observation = sample_file(self.home, "note.txt", max_bytes=6)
        self.assertEqual(observation.status, "present")
        self.assertEqual(observation.data, b"abcdef")
        with patch("resident_witness_capture.os.read", side_effect=AssertionError("oversized read")):
            oversized = sample_file(self.home, "note.txt", max_bytes=3)
        self.assertEqual((oversized.status, oversized.data), ("unavailable", None))

    def test_zero_limit_accepts_only_an_empty_file(self):
        (self.home / "note.txt").touch()
        observation = sample_file(self.home, "note.txt", max_bytes=0)
        self.assertEqual((observation.status, observation.data), ("present", b""))

    def test_changed_during_read_is_unavailable(self):
        path = self.home / "note.txt"
        path.write_bytes(b"original")
        read = os.read

        def read_then_replace(fd, n):
            part = read(fd, n)
            path.write_bytes(b"second version")
            return part

        with patch("resident_witness_capture.os.read", side_effect=read_then_replace):
            self.assertEqual(sample_file(self.home, "note.txt", max_bytes=8).status, "unavailable")

    def test_missing_leaf_and_parent_are_missing(self):
        self.assertEqual(
            sample_file(self.home, "absent.txt", max_bytes=10).status, "missing"
        )
        self.assertEqual(
            sample_file(self.home, "absent/note.txt", max_bytes=10).status,
            "missing",
        )

    def test_symlinks_and_non_regular_files_are_unavailable(self):
        target = self.home / "target.txt"
        target.write_text("safe")
        (self.home / "link.txt").symlink_to(target)
        (self.home / "directory").mkdir()
        self.assertEqual(
            sample_file(self.home, "link.txt", max_bytes=10).status,
            "unavailable",
        )
        self.assertEqual(
            sample_file(self.home, "directory", max_bytes=10).status,
            "unavailable",
        )

    def test_hard_linked_file_is_unavailable(self):
        original = self.home / "original.txt"
        original.write_text("content")
        os.link(original, self.home / "linked.txt")
        self.assertEqual(
            sample_file(self.home, "linked.txt", max_bytes=10).status,
            "unavailable",
        )

    def test_symlink_home_is_unavailable(self):
        other = self.home.parent / (self.home.name + "-other")
        other.mkdir()
        try:
            alias = self.home.parent / (self.home.name + "-alias")
            alias.symlink_to(other, target_is_directory=True)
            self.assertEqual(
                sample_file(alias, "note.txt", max_bytes=1).status,
                "unavailable",
            )
        finally:
            other.rmdir()

    def test_invalid_or_unbounded_limits_raise(self):
        (self.home / "note.txt").write_text("content")
        for amount in (-1, MAX_SAMPLE_BYTES + 1, True, 1.5):
            with self.subTest(amount=amount), self.assertRaises(ValueError):
                sample_file(self.home, "note.txt", max_bytes=amount)


if __name__ == "__main__":
    unittest.main()
