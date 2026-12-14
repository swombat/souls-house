"""The background work-volume repair (#1254): fd-pinned, never follows, bounded fds, path-free errors."""
import errno
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr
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

    def record(self, fd, uid, gid):
        self.calls.append(os.path.basename(os.readlink(f"/proc/self/fd/{fd}")))

    def run_repair(self, uid, gid, other_mount=None):
        real = module.statx_fd

        def statx(fd):
            info = real(fd)
            if other_mount and os.path.basename(os.readlink(f"/proc/self/fd/{fd}")) == other_mount:
                info.mnt_id += 1
            return info
        with patch.object(module, "UID", uid), patch.object(module, "GID", gid), \
             patch.object(module, "REQUIRE_MOUNT_ROOT", False), \
             patch.object(module, "statx_fd", side_effect=statx), \
             patch.object(module, "fchown_pinned", side_effect=self.record):
            return module.repair(str(self.work))

    def test_an_owned_volume_is_only_read(self):
        counts = self.run_repair(os.getuid(), os.getgid())
        self.assertEqual([], self.calls)
        # top.txt, project, deep, deeper, needed.txt, escape: the symlink is checked, never entered.
        self.assertEqual({"checked": 6, "changed": 0, "vanished": 0, "other_mount": 0, "errors": {}}, counts)

    def test_right_uid_wrong_gid_is_repaired_at_every_depth_through_pinned_descriptors(self):
        counts = self.run_repair(os.getuid(), os.getgid() + 4242)
        # The symlink itself is changed (its pinned fd), and its target outside is never reached.
        self.assertEqual(sorted(["top.txt", "project", "deep", "deeper", "needed.txt", "escape"]), sorted(self.calls))
        self.assertNotIn("secret.txt", self.calls)
        self.assertEqual({"checked": 6, "changed": 6, "vanished": 0, "other_mount": 0, "errors": {}}, counts)

    def test_an_entry_on_another_mount_is_neither_changed_nor_entered(self):
        counts = self.run_repair(os.getuid(), os.getgid() + 4242, other_mount="deep")
        for name in ("deep", "deeper", "needed.txt"):
            self.assertNotIn(name, self.calls)
        self.assertEqual(1, counts["other_mount"])
        self.assertEqual(3, counts["changed"])

    def test_a_root_that_is_not_its_own_mount_is_refused(self):
        with patch.object(module, "fchown_pinned", side_effect=self.record):
            counts = module.repair(str(self.work))
        self.assertEqual({"root_not_a_mount": 1}, counts["errors"])
        self.assertEqual([], self.calls)

    def test_an_unreadable_mount_id_fails_closed(self):
        with patch.object(module, "statx_fd", side_effect=OSError(95, "no mount id")), \
             patch.object(module, "fchown_pinned", side_effect=self.record):
            counts = module.repair(str(self.work))
        self.assertEqual({"root_mount_" + errno.errorcode[95]: 1}, counts["errors"])
        self.assertEqual([], self.calls)

    def test_vanished_files_are_quiet_and_real_errors_are_counted_without_paths(self):
        def flaky(fd, uid, gid):
            name = os.path.basename(os.readlink(f"/proc/self/fd/{fd}"))
            if name == "top.txt":
                raise FileNotFoundError(2, "gone")
            if name == "needed.txt":
                raise PermissionError(13, "denied")
        with patch.object(module, "UID", os.getuid() + 4242), patch.object(module, "REQUIRE_MOUNT_ROOT", False), \
             patch.object(module, "fchown_pinned", side_effect=flaky):
            counts = module.repair(str(self.work))
        self.assertEqual(1, counts["vanished"])
        self.assertEqual({"EACCES": 1}, counts["errors"])
        self.assertNotIn("needed", json.dumps(counts))

    def test_a_failing_directory_iteration_is_counted(self):
        class Broken:
            def __iter__(self):
                return self

            def __next__(self):
                raise OSError(5, "io")

            def close(self):
                pass
        with patch.object(module, "REQUIRE_MOUNT_ROOT", False), patch.object(module.os, "scandir", return_value=Broken()):
            counts = module.repair(str(self.work))
        self.assertEqual({"EIO": 1}, counts["errors"])

    def test_a_missing_root_is_a_failure_not_a_quiet_done(self):
        counts = module.repair(str(self.work / "nope"))
        self.assertEqual({"root_ENOENT": 1}, counts["errors"])
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()):
            code = module.main(["repair", str(self.work / "nope"), str(self.state), "boot-1"])
        self.assertEqual(1, code)
        self.assertEqual("failed", json.loads((self.state / module.RECEIPT).read_text())["status"])

    def test_too_deep_a_tree_fails_visibly(self):
        with patch.object(module, "MAX_DEPTH", 2), patch.object(module, "UID", os.getuid()), \
             patch.object(module, "REQUIRE_MOUNT_ROOT", False), \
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
            "m.REQUIRE_MOUNT_ROOT = False\n"
            f"print(json.dumps(m.repair({str(self.work)!r})))\n"
        )
        result = subprocess.run([sys.executable, "-c", program], capture_output=True, text=True, check=True)
        counts = json.loads(result.stdout)
        self.assertEqual({}, counts["errors"])
        self.assertEqual(6 + 1 + 600, counts["checked"])

    def test_receipt_carries_the_boot_id_and_replaces_a_planted_symlink(self):
        target = self.outside / "secret.txt"
        os.symlink(target, self.state / module.RECEIPT)
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()), \
             patch.object(module, "REQUIRE_MOUNT_ROOT", False):
            code = module.main(["repair", str(self.work), str(self.state), "boot-7"])
        self.assertEqual(0, code)
        self.assertEqual("x", target.read_text())
        receipt = self.state / module.RECEIPT
        self.assertFalse(receipt.is_symlink())
        self.assertEqual(("boot-7", "done"), tuple(json.loads(receipt.read_text())[k] for k in ("boot", "status")))

    def test_a_receipt_that_cannot_be_written_is_reported_and_fails(self):
        # The repair itself succeeds here, so the exit code is the receipt's alone.
        stderr = io.StringIO()
        with patch.object(module, "UID", os.getuid()), patch.object(module, "GID", os.getgid()), \
             patch.object(module, "REQUIRE_MOUNT_ROOT", False), redirect_stderr(stderr):
            code = module.main(["repair", str(self.work), str(self.state / "missing"), "boot-9"])
        self.assertEqual(1, code)
        self.assertIn('"errors": {}', stderr.getvalue())
        self.assertIn('"receipt_error": "ENOENT"', stderr.getvalue())
        self.assertNotIn(str(self.state), stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
