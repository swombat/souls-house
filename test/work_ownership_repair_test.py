"""The background work-volume repair (#1254): fd-relative, never follows, path-free errors."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).parents[1] / "agent-runtime/work_ownership_repair.py"
spec = importlib.util.spec_from_file_location("work_ownership_repair", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class WorkOwnershipRepairTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.work, self.state, self.outside = base / "work", base / "state", base / "outside"
        for path in (self.work / "project/deep/deeper", self.state, self.outside):
            path.mkdir(parents=True)
        (self.work / "top.txt").write_text("x")
        (self.work / "project/deep/deeper/needed.txt").write_text("x")
        (self.outside / "secret.txt").write_text("x")
        os.symlink(self.outside, self.work / "project/escape")
        self.calls = []

    def tearDown(self):
        self.tmp.cleanup()

    def record(self, name, uid, gid, *, dir_fd=None, follow_symlinks=True):
        self.calls.append((name, dir_fd is not None, follow_symlinks))

    def run_repair(self, uid, gid):
        with patch.object(module, "UID", uid), patch.object(module, "GID", gid), \
             patch.object(module.os, "chown", side_effect=self.record):
            return module.repair(str(self.work))

    def test_an_owned_volume_is_only_read(self):
        counts = self.run_repair(os.getuid(), os.getgid())
        self.assertEqual([], self.calls)
        self.assertEqual(0, counts["changed"])
        # top.txt, project, deep, deeper, needed.txt, escape: the symlink is checked, never entered.
        self.assertEqual(6, counts["checked"])

    def test_right_uid_wrong_gid_is_repaired_at_every_depth_without_following(self):
        counts = self.run_repair(os.getuid(), os.getgid() + 4242)
        names = sorted(name for name, _, _ in self.calls)
        self.assertEqual(sorted(["top.txt", "project", "deep", "deeper", "needed.txt", "escape"]), names)
        self.assertNotIn("secret.txt", names)
        self.assertTrue(all(relative and not follow for _, relative, follow in self.calls))
        self.assertEqual({"checked": 6, "changed": 6, "vanished": 0, "errors": {}}, counts)

    def test_vanished_files_are_quiet_and_real_errors_are_counted_without_paths(self):
        def flaky(name, uid, gid, *, dir_fd=None, follow_symlinks=True):
            if name == "top.txt":
                raise FileNotFoundError(2, "gone", name)
            if name == "needed.txt":
                raise PermissionError(13, "denied", name)
        with patch.object(module, "UID", os.getuid() + 4242), patch.object(module.os, "chown", side_effect=flaky):
            counts = module.repair(str(self.work))
        self.assertEqual(1, counts["vanished"])
        self.assertEqual({"EACCES": 1}, counts["errors"])
        self.assertNotIn("needed", json.dumps(counts))

    def test_receipt_replaces_a_planted_symlink_instead_of_writing_through_it(self):
        target = self.outside / "secret.txt"
        os.symlink(target, self.state / module.RECEIPT)
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()):
            code = module.main(["repair", str(self.work), str(self.state)])
        self.assertEqual(0, code)
        self.assertEqual("x", target.read_text())
        receipt = self.state / module.RECEIPT
        self.assertFalse(receipt.is_symlink())
        self.assertEqual("done", json.loads(receipt.read_text())["status"])

    def test_a_missing_root_is_an_error_not_a_crash(self):
        counts = module.repair(str(self.work / "nope"))
        self.assertEqual({}, counts["errors"])
        self.assertEqual(1, counts["vanished"])


if __name__ == "__main__":
    unittest.main()
