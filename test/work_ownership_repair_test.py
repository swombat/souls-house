"""The background work-volume repair (#1254): fd-pinned, never follows, bounded fds, path-free errors."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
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

    def record(self, path, uid, gid, *, dir_fd=None, follow_symlinks=True):
        if isinstance(path, str) and path.startswith("/proc/self/fd/"):
            self.calls.append((os.path.basename(os.readlink(path)), "pinned"))
        else:
            self.assertIsNotNone(dir_fd)
            self.assertFalse(follow_symlinks)
            self.calls.append((path, "lchown"))

    def run_repair(self, uid, gid, mounts=frozenset()):
        with patch.object(module, "UID", uid), patch.object(module, "GID", gid), \
             patch.object(module, "mount_points_below", return_value=set(mounts)), \
             patch.object(module.os, "chown", side_effect=self.record):
            return module.repair(str(self.work))

    def test_an_owned_volume_is_only_read(self):
        counts = self.run_repair(os.getuid(), os.getgid())
        self.assertEqual([], self.calls)
        # top.txt, project, deep, deeper, needed.txt, escape: the symlink is checked, never entered.
        self.assertEqual({"checked": 6, "changed": 0, "vanished": 0, "errors": {}}, counts)

    def test_right_uid_wrong_gid_is_repaired_at_every_depth_through_pinned_inodes(self):
        counts = self.run_repair(os.getuid(), os.getgid() + 4242)
        self.assertEqual(sorted([("top.txt", "pinned"), ("project", "pinned"), ("deep", "pinned"),
                                 ("deeper", "pinned"), ("needed.txt", "pinned"), ("escape", "lchown")]),
                         sorted(self.calls))
        self.assertNotIn("secret.txt", [name for name, _ in self.calls])
        self.assertEqual({"checked": 6, "changed": 6, "vanished": 0, "errors": {}}, counts)

    def test_a_mount_point_below_the_root_is_neither_changed_nor_entered(self):
        deep = os.stat(self.work / "project/deep")
        counts = self.run_repair(os.getuid(), os.getgid() + 4242, {(deep.st_dev, deep.st_ino)})
        names = [name for name, _ in self.calls]
        self.assertNotIn("deep", names)
        self.assertNotIn("deeper", names)
        self.assertNotIn("needed.txt", names)
        self.assertEqual(3, counts["changed"])

    def test_vanished_files_are_quiet_and_real_errors_are_counted_without_paths(self):
        def flaky(path, uid, gid, *, dir_fd=None, follow_symlinks=True):
            name = os.path.basename(os.readlink(path)) if path.startswith("/proc/") else path
            if name == "top.txt":
                raise FileNotFoundError(2, "gone", path)
            if name == "needed.txt":
                raise PermissionError(13, "denied", path)
        with patch.object(module, "UID", os.getuid() + 4242), patch.object(module.os, "chown", side_effect=flaky):
            counts = module.repair(str(self.work))
        self.assertEqual(1, counts["vanished"])
        self.assertEqual({"EACCES": 1}, counts["errors"])
        self.assertNotIn("needed", json.dumps(counts))

    def test_a_missing_root_is_a_failure_not_a_quiet_done(self):
        counts = module.repair(str(self.work / "nope"))
        self.assertEqual({"root_ENOENT": 1}, counts["errors"])
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()):
            code = module.main(["repair", str(self.work / "nope"), str(self.state), "boot-1"])
        self.assertEqual(1, code)
        self.assertEqual("failed", json.loads((self.state / module.RECEIPT).read_text())["status"])

    def test_too_deep_a_tree_fails_visibly(self):
        with patch.object(module, "MAX_DEPTH", 2), patch.object(module, "UID", os.getuid()), \
             patch.object(module, "GID", os.getgid()):
            counts = module.repair(str(self.work))
        self.assertEqual({"too_deep": 1}, counts["errors"])

    def test_a_wide_tree_walks_under_a_low_descriptor_limit(self):
        wide = self.work / "wide"
        for index in range(300):
            (wide / f"d{index}" / "inner").mkdir(parents=True)
        program = (
            "import resource, importlib.util, json, os, sys\n"
            "resource.setrlimit(resource.RLIMIT_NOFILE, (32, 32))\n"
            f"spec = importlib.util.spec_from_file_location('r', {str(SCRIPT)!r})\n"
            "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)\n"
            "m.UID, m.GID = os.getuid(), os.getgid()\n"
            f"print(json.dumps(m.repair({str(self.work)!r})))\n"
        )
        result = subprocess.run([sys.executable, "-c", program], capture_output=True, text=True, check=True)
        counts = json.loads(result.stdout)
        self.assertEqual({}, counts["errors"])
        self.assertEqual(6 + 1 + 600, counts["checked"])

    def test_receipt_carries_the_boot_id_and_replaces_a_planted_symlink(self):
        target = self.outside / "secret.txt"
        os.symlink(target, self.state / module.RECEIPT)
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()):
            code = module.main(["repair", str(self.work), str(self.state), "boot-7"])
        self.assertEqual(0, code)
        self.assertEqual("x", target.read_text())
        receipt = self.state / module.RECEIPT
        self.assertFalse(receipt.is_symlink())
        self.assertEqual(("boot-7", "done"), tuple(json.loads(receipt.read_text())[k] for k in ("boot", "status")))

    def test_a_receipt_that_cannot_be_written_is_reported_and_fails(self):
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()):
            result = subprocess.run([sys.executable, str(SCRIPT), str(self.work), str(self.state / "missing"), "boot-9"],
                                    capture_output=True, text=True)
        self.assertEqual(1, result.returncode)
        self.assertIn('"receipt_error": "ENOENT"', result.stderr)
        self.assertNotIn(str(self.state), result.stderr)


if __name__ == "__main__":
    unittest.main()
