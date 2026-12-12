import hashlib
import json
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "agent-runtime"))
from resident_witness_manifest import FileRecord, Tombstone, encode_manifest


class ResidentWitnessManifestTest(unittest.TestCase):
    start = datetime(2026, 12, 31, 23, 59, 59, tzinfo=timezone.utc)

    def encode(self, files=None, **changes):
        arguments = {
            "kind": "daily",
            "started_at": self.start,
            "finished_at": self.start + timedelta(seconds=2),
            "previous_sha256": None,
            "files": [FileRecord.present("soul.md", b"test")] if files is None else files,
        }
        return encode_manifest(**(arguments | changes))

    def test_exact_v1_bytes_and_sample_bounds(self):
        with patch("resident_witness_manifest.secrets.token_hex", return_value="9" * 64) as salt:
            manifest = self.encode(
                [
                    FileRecord("journal.md", "unavailable"),
                    FileRecord.present("about.md", b"test"),
                    FileRecord("gone.md", "missing"),
                ],
                previous_sha256="b" * 64,
            )
        salt.assert_called_once_with(32)
        self.assertEqual(
            manifest,
            b'{"files":[{"path":"about.md","sha256":"'
            + hashlib.sha256(b"test").hexdigest().encode()
            + b'","size":4,"status":"present"},{"path":"gone.md","status":"missing"},'
            b'{"path":"journal.md","status":"unavailable"}],"finished_at":"2027-01-01T00:00:01.000000Z",'
            b'"format":"souls-house/resident-file-witness/v1","kind":"daily","previous_sha256":"'
            + b"b" * 64
            + b'","salt":"'
            + b"9" * 64
            + b'","started_at":"2026-12-31T23:59:59.000000Z"}\n',
        )

    def test_resampling_same_bytes_uses_fresh_salt(self):
        first, second = self.encode(), self.encode()
        self.assertNotEqual(hashlib.sha256(first).digest(), hashlib.sha256(second).digest())
        first_fields, second_fields = json.loads(first), json.loads(second)
        self.assertNotEqual(first_fields.pop("salt"), second_fields.pop("salt"))
        self.assertEqual(first_fields, second_fields)

    def test_rejects_malformed_records(self):
        for records in (
            [],
            [FileRecord("a", "missing"), FileRecord("a", "unavailable")],
            [FileRecord("a", "missing", sha256="d" * 64)],
            [FileRecord("a", "present")],
            [FileRecord("a", "skipped")],
            [FileRecord(str(i), "missing") for i in range(257)],
        ):
            with self.subTest(count=len(records)), self.assertRaises(ValueError):
                self.encode(records)

    def test_rejects_inconsistent_metadata(self):
        for overrides in (
            {"started_at": self.start.replace(tzinfo=None)},
            {"finished_at": self.start - timedelta(seconds=1)},
            {"previous_sha256": "x" * 64},
            {"kind": "backfill"},
        ):
            with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                self.encode(**overrides)

    def test_stopping_last_file_does_not_read_it_again(self):
        previous = hashlib.sha256(self.encode()).hexdigest()
        stopped = json.loads(
            self.encode([], kind="history", previous_sha256=previous, tombstones=(Tombstone("soul.md", "stop"),))
        )
        self.assertEqual(stopped["files"], [])
        self.assertEqual(stopped["previous_sha256"], previous)
        self.assertEqual(stopped["tombstones"], [{"path": "soul.md", "action": "stop"}])

    def test_purge_tombstone_can_name_a_version_but_not_its_bytes(self):
        tombstone = Tombstone("soul.md", "purge_bytes", "f" * 64)
        record, = json.loads(self.encode([], kind="history", tombstones=(tombstone,)))["tombstones"]
        self.assertEqual(record, {"path": "soul.md", "action": "purge_bytes", "version_sha256": "f" * 64})
        with self.assertRaises(ValueError):
            self.encode(tombstones=(tombstone,))
