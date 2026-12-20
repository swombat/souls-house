import hashlib
import json
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "agent-runtime"))
from resident_witness_manifest import FileRecord, Tombstone, encode_manifest, open_rows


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

    def test_exact_v1_bytes_commit_only_to_salted_rows(self):
        salts = iter(["1" * 64, "2" * 64, "3" * 64])
        with patch("resident_witness_manifest.secrets.token_hex", side_effect=lambda n: next(salts)) as salt:
            encoded = self.encode(
                [
                    FileRecord("journal.md", "unavailable"),
                    FileRecord.present("about.md", b"test"),
                    FileRecord("gone.md", "missing"),
                ],
                previous_sha256="b" * 64,
            )
        self.assertEqual(salt.call_count, 3)
        digest = hashlib.sha256(b"test").hexdigest()
        self.assertEqual(encoded.rows, (
            b'{"path":"about.md","salt":"' + b"1" * 64 + b'","sha256":"' + digest.encode()
            + b'","size":4,"status":"present"}\n',
            b'{"path":"gone.md","salt":"' + b"2" * 64 + b'","status":"missing"}\n',
            b'{"path":"journal.md","salt":"' + b"3" * 64 + b'","status":"unavailable"}\n',
        ))
        entries = sorted(hashlib.sha256(row).hexdigest() for row in encoded.rows)
        self.assertEqual(
            encoded.manifest,
            b'{"entries":["' + b'","'.join(entry.encode() for entry in entries) + b'"],'
            b'"finished_at":"2027-01-01T00:00:01.000000Z",'
            b'"format":"souls-house/resident-file-witness/v1","previous_sha256":"'
            + b"b" * 64
            + b'","started_at":"2026-12-31T23:59:59.000000Z"}\n',
        )
        # Nothing about any file is in the committed bytes but its row digest.
        for word in (b"about", b"gone", b"journal", digest.encode(), b"daily", b"present"):
            self.assertNotIn(word, encoded.manifest)

    def test_one_row_opens_alone_and_the_others_stay_digests(self):
        encoded = self.encode([FileRecord.present("public.md", b"show"), FileRecord.present("private.md", b"keep")])
        public = next(row for row in encoded.rows if b"public.md" in row)
        self.assertIn(hashlib.sha256(public).hexdigest(), json.loads(encoded.manifest)["entries"])
        files, tombstones = open_rows(encoded.manifest, list(encoded.rows))
        self.assertEqual(sorted(row["path"] for row in files), ["private.md", "public.md"])
        self.assertEqual(tombstones, [])
        with self.assertRaises(ValueError):
            open_rows(encoded.manifest, [public])
        with self.assertRaises(ValueError):
            open_rows(encoded.manifest, [public.replace(b"public", b"PUBLIC"), *encoded.rows[1:]])

    def test_resampling_same_bytes_uses_fresh_salts(self):
        first, second = self.encode(), self.encode()
        self.assertNotEqual(first.manifest, second.manifest)
        self.assertNotEqual(first.rows, second.rows)
        strip = lambda rows: [{k: v for k, v in json.loads(row).items() if k != "salt"} for row in rows]
        self.assertEqual(strip(first.rows), strip(second.rows))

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
        previous = hashlib.sha256(self.encode().manifest).hexdigest()
        stopped = self.encode([], kind="history", previous_sha256=previous, tombstones=(Tombstone("soul.md", "stop"),))
        self.assertEqual(json.loads(stopped.manifest)["previous_sha256"], previous)
        files, tombstones = open_rows(stopped.manifest, list(stopped.rows))
        self.assertEqual(files, [])
        self.assertEqual(tombstones, [{"path": "soul.md", "action": "stop"}])

    def test_purge_tombstone_can_name_a_version_but_not_its_bytes(self):
        tombstone = Tombstone("soul.md", "purge_bytes", "f" * 64)
        encoded = self.encode([], kind="history", tombstones=(tombstone,))
        _, (record,) = open_rows(encoded.manifest, list(encoded.rows))
        self.assertEqual(record, {"path": "soul.md", "action": "purge_bytes", "version_sha256": "f" * 64})
        with self.assertRaises(ValueError):
            self.encode(tombstones=(tombstone,))


if __name__ == "__main__":
    unittest.main()
