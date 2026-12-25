import base64
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch

RUNTIME = Path(__file__).resolve().parents[2] / "agent-runtime"
sys.path.insert(0, str(RUNTIME))
import resident_witness_loop
import resident_witness_store as witness


def load_cli():
    loader = importlib.machinery.SourceFileLoader("soulshouse_witness_cli", str(RUNTIME / "soulshouse-witness"))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Clock:
    def __init__(self):
        self.time = datetime(2026, 12, 20, 9, 0, tzinfo=timezone.utc)

    def __call__(self):
        self.time += timedelta(seconds=1)
        return self.time

    def next_day(self, days=1):
        self.time += timedelta(days=days)


class House:
    """The two witness routes, as the resident sees them."""

    def __init__(self):
        self.entries = {}  # day -> digest
        self.proofs = {}
        self.calls = []
        self.off = False
        self.status = None  # an outage: this status and no body, for everything
        self.lookup = {}  # overrides for a lookup answer
        self.day = None

    def __call__(self, path, body):
        self.calls.append((path, dict(body)))
        if self.off:
            return 404, None
        if self.status is not None:
            return self.status, None
        if path.endswith("/entries"):
            existing = self.entries.get(self.day)
            if existing and existing != body["digest"]:
                return 409, {"error": "conflict"}
            self.entries[self.day] = body["digest"]
            return (200 if existing else 201), {"day": self.day, "state": "pending"}
        if body["digest"] not in self.entries.values():
            return 404, None
        proof = self.proofs.get(body["digest"])
        return 200, {"day": self.day, "state": "proof_available" if proof else "pending",
                     "proof": base64.b64encode(proof).decode() if proof else None, **self.lookup}


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        self.clock = Clock()
        self.store = witness.Store(Path(self.temp.name) / "witness", self.home, now=self.clock)
        self.house = House()
        self.house.day = "2026-12-20"
        (self.home / "soul.md").write_bytes(b"first\n")
        (self.home / "notes.md").write_bytes(b"notes\n")

    def tearDown(self):
        self.temp.cleanup()

    def advance(self):
        self.clock.next_day()
        self.house.day = self.clock.time.date().isoformat()

    def test_enrolling_freezes_the_bytes_and_writes_a_baseline(self):
        result = self.store.enroll(["soul.md"])
        self.assertEqual(result["kind"], "baseline")
        row = result["manifest"]["files"][0]
        self.assertEqual(row["sha256"], hashlib.sha256(b"first\n").hexdigest())
        self.assertEqual((self.store.root / "blobs" / row["sha256"]).read_bytes(), b"first\n")
        self.assertEqual(self.store.enrolled(), ["soul.md"])
        for path in (self.store.root, self.store.root / "blobs", self.store.root / "blobs" / row["sha256"]):
            self.assertEqual(path.stat().st_mode & 0o077, 0, path)

    def test_refuses_paths_that_cannot_be_witnessed_and_changes_nothing(self):
        (self.home / "link.md").symlink_to(self.home / "soul.md")
        for paths in (["absent.md"], ["link.md"], ["../soul.md"], [".env"], ["soul.md", "soul.md"], []):
            with self.subTest(paths=paths), self.assertRaises(witness.WitnessError):
                self.store.enroll(paths)
        self.assertEqual(self.store.enrolled(), [])
        self.assertEqual(self.store.chain(), [])

    def test_one_observation_per_utc_day_and_a_missed_day_stays_missed(self):
        self.store.enroll(["soul.md"])
        self.assertIsNone(self.store.observe_today())
        self.advance()
        (self.home / "soul.md").write_bytes(b"second\n")
        daily = self.store.observe_today()
        self.assertEqual(daily["kind"], "daily")
        self.assertEqual(daily["manifest"]["previous_sha256"], self.store.chain()[0]["sha256"])
        self.assertIsNone(self.store.observe_today())
        self.clock.next_day(3)
        self.store.observe_today()
        self.assertEqual(self.store.missed_days(), ["2026-12-22", "2026-12-23"])
        self.assertEqual([entry["kind"] for entry in self.store.chain()], ["baseline", "daily", "daily"])
        self.assertEqual(len(self.store.versions("soul.md")), 2)

    def test_missing_and_unreadable_are_told_apart(self):
        self.store.enroll(["soul.md", "notes.md"])
        self.advance()
        (self.home / "soul.md").unlink()
        (self.home / "notes.md").unlink()
        (self.home / "notes.md").symlink_to("/etc/hostname")
        rows = {row["path"]: row["status"] for row in self.store.observe_today()["manifest"]["files"]}
        self.assertEqual(rows, {"soul.md": "missing", "notes.md": "unavailable"})

    def test_a_full_budget_is_recorded_as_a_gap_not_as_present(self):
        store = witness.Store(self.store.root, self.home, now=self.clock, max_frozen_bytes=8)
        store.enroll(["soul.md"])
        self.advance()
        (self.home / "soul.md").write_bytes(b"too long for what is left\n")
        result = store.observe_today()
        self.assertEqual(result["manifest"]["files"][0], {"path": "soul.md", "status": "unavailable"})
        self.assertEqual(result["budget_gaps"], ["soul.md"])
        self.assertIn("budget", (store.root / "gaps.jsonl").read_text())
        self.assertEqual(len(list((store.root / "blobs").iterdir())), 1)

    def test_the_chain_head_is_submitted_once_a_day_and_only_its_digest_leaves(self):
        self.store.enroll(["soul.md"])
        first = self.store.sync(self.house)
        head = self.store.chain()[-1]["sha256"]
        self.assertEqual(first["submitted"]["digest"], head)
        self.store.stop(["soul.md"])
        self.assertIsNone(self.store.sync(self.house)["submitted"])
        for _path, body in self.house.calls:
            self.assertEqual(list(body), ["digest"])
        self.assertEqual([path for path, _ in self.house.calls if path.endswith("/entries")],
                         ["/api/v1/resident_witness/entries"])
        # The stop mark is the new head; it goes out the next day.
        self.advance()
        second = self.store.sync(self.house)
        self.assertEqual(second["submitted"]["digest"], self.store.chain()[-1]["sha256"])
        self.assertEqual(self.store.chain()[-1]["manifest"]["tombstones"], [{"action": "stop", "path": "soul.md"}])

    def test_a_manifest_that_was_never_sent_itself_is_shown_as_covered_by_the_next_one_that_was(self):
        self.store.enroll(["soul.md"])
        self.store.stop(["soul.md"])
        self.store.sync(self.house)
        self.assertEqual([row["state"] for row in self.store.history()], ["covered by #2 (pending)", "pending"])

    def test_house_off_or_refusing_is_reported_and_never_recorded_as_pending(self):
        self.store.enroll(["soul.md"])
        self.house.off = True
        self.assertEqual(self.store.sync(self.house)["house"], "off")
        self.assertEqual(self.store.submissions(), [])
        self.house.off = False
        self.house.entries["2026-12-20"] = "f" * 64
        self.assertEqual(self.store.sync(self.house)["house"], "refused")
        self.assertEqual([item["state"] for item in self.store.submissions()], ["refused"])
        self.assertEqual(self.store.history()[0]["state"], "refused")

    def test_an_outage_is_reported_and_the_same_digest_goes_out_afterwards(self):
        self.store.enroll(["soul.md"])
        for status in (0, 500):
            self.house.status = status
            self.assertEqual(self.store.sync(self.house)["house"], f"error {status}")
            self.assertEqual(self.store.submissions(), [])
        self.assertEqual(resident_witness_loop.tick(self.store, self.house), "error 500")
        self.house.status = None
        self.assertEqual(self.store.sync(self.house)["submitted"]["seq"], 1)

    def test_a_last_mark_that_was_refused_or_expired_is_offered_again_on_a_later_day(self):
        # Nothing is enrolled any more, so no later manifest will carry it.
        self.store.enroll(["soul.md"])
        self.store.stop(["soul.md"])
        mark = self.store.chain()[-1]["sha256"]
        self.house.entries[self.house.day] = "f" * 64
        self.assertEqual(self.store.sync(self.house)["house"], "refused")
        self.assertIsNone(self.store.sync(self.house)["submitted"])  # not again the same day
        self.advance()
        self.assertEqual(self.store.sync(self.house)["submitted"]["digest"], mark)

        self.house.lookup = {"state": "expired"}
        self.advance()
        self.store.sync(self.house)
        self.assertEqual(self.store.history()[-1]["state"], "expired")
        self.house.lookup = {}
        self.assertEqual(self.store.sync(self.house)["submitted"]["digest"], mark)
        self.assertEqual(self.store.history()[-1]["state"], "pending")
        self.house.proofs[mark] = b"\x00OpenTimestamps-fixture"
        self.assertEqual(self.store.sync(self.house)["proofs"], [mark])
        self.advance()
        self.assertIsNone(self.store.sync(self.house)["submitted"])
        self.assertEqual(self.store.history()[-1]["state"], "proof_available")

    def test_proof_is_stored_and_export_carries_the_chain_to_it(self):
        self.store.enroll(["soul.md"])
        self.store.sync(self.house)
        self.store.stop(["soul.md"])
        self.advance()
        self.store.sync(self.house)
        chain = self.store.chain()
        self.house.proofs[chain[-1]["sha256"]] = b"\x00OpenTimestamps-fixture"
        report = self.store.sync(self.house)
        self.assertEqual(report["proofs"], [chain[-1]["sha256"]])
        states = [row["state"] for row in self.store.history()]
        self.assertEqual(states, ["pending; covered by #2 (proof_available)", "proof_available"])

        out = Path(self.temp.name) / "export"
        result = self.store.export(1, out, include_bytes=True)
        self.assertEqual(result["manifests"], ["000001.json", "000002.json"])
        self.assertEqual((out / "000002.json.ots").read_bytes(), b"\x00OpenTimestamps-fixture")
        exported = (out / "000001.json").read_bytes()
        self.assertEqual(exported, chain[0]["file"].read_bytes())
        self.assertEqual(json.loads((out / "000002.json").read_bytes())["previous_sha256"],
                         hashlib.sha256(exported).hexdigest())
        self.assertEqual((out / "files" / hashlib.sha256(b"first\n").hexdigest()).read_bytes(), b"first\n")
        self.assertIn("ots verify 000002.json.ots", (out / "README.txt").read_text())
        with self.assertRaises(FileExistsError):
            self.store.export(1, out)

    def test_export_without_a_proof_says_so(self):
        self.store.enroll(["soul.md"])
        out = Path(self.temp.name) / "export"
        self.assertIsNone(self.store.export(1, out)["proof"])
        self.assertIn("no proof", (out / "README.txt").read_text())
        self.assertFalse((out / "files").exists())

    def test_an_oversized_or_malformed_proof_is_not_stored(self):
        self.store.enroll(["soul.md"])
        self.store.sync(self.house)
        digest = self.store.chain()[-1]["sha256"]
        self.house.proofs[digest] = b"x" * (witness.MAX_PROOF_BYTES + 1)
        self.assertEqual(self.store.sync(self.house)["proofs"], [])
        for proof in ("", "AAAA*AAAA", None, 7):
            self.house.lookup = {"state": "proof_available", "proof": proof}
            self.assertEqual(self.store.sync(self.house)["proofs"], [], proof)
        self.assertEqual(self.store.submissions()[0]["state"], "pending")
        self.assertEqual(list((self.store.root / "proofs").iterdir()), [])

    def test_purge_deletes_bytes_keeps_the_chain_and_leaves_a_mark(self):
        self.store.enroll(["soul.md", "notes.md"])
        self.advance()
        (self.home / "soul.md").write_bytes(b"second\n")
        self.store.observe_today()
        first, second = self.store.versions("soul.md")
        with self.assertRaises(witness.WitnessError):
            self.store.purge("soul.md")  # still enrolled: it would be frozen again
        with self.assertRaises(witness.WitnessError):
            self.store.purge("soul.md", sha(b"never held\n"))
        with self.assertRaises(witness.WitnessError):
            self.store.stop(["soul.md", "never.md"])
        self.assertEqual(self.store.enrolled(), ["notes.md", "soul.md"])
        one = self.store.purge("soul.md", first)
        self.assertEqual(one["deleted"], [first])
        self.assertFalse((self.store.root / "blobs" / first).exists())
        self.assertTrue((self.store.root / "blobs" / second).exists())
        self.assertEqual(one["manifest"]["tombstones"],
                         [{"action": "purge_bytes", "path": "soul.md", "version_sha256": first}])
        self.store.stop(["soul.md"])
        self.store.purge("soul.md")
        self.assertFalse((self.store.root / "blobs" / second).exists())
        notes = self.store.versions("notes.md")[0]
        self.assertTrue((self.store.root / "blobs" / notes).exists())
        chain = self.store.chain()
        for earlier, later in zip(chain, chain[1:]):
            self.assertEqual(later["manifest"]["previous_sha256"], earlier["sha256"])
        with self.assertRaises(witness.WitnessError):
            self.store.purge("never.md")

    def _hold(self, *contents, path="soul.md"):
        """Observe each content in turn, one a day, starting with enrollment."""
        for number, data in enumerate(contents):
            (self.home / path).write_bytes(data)
            if number == 0:
                self.store.enroll([path])
            else:
                self.clock.next_day()
                self.store.observe_today()

    def test_keep_latest_keeps_the_newest_observation_not_the_newest_content(self):
        self._hold(b"A", b"B", b"A")
        result = self.store.purge_older("soul.md")
        self.assertEqual(sha(b"A"), result["kept"])
        self.assertEqual([sha(b"B")], result["deleted"])
        self.assertEqual([sha(b"A")], [blob.name for blob in (self.store.root / "blobs").iterdir()])
        self.assertEqual(["soul.md"], self.store.enrolled())
        out = Path(self.temp.name) / "out"
        self.assertEqual(["soul.md"], self.store.export(1, out, path="soul.md", include_bytes=True)["bytes_copied"])

    def test_keep_latest_survives_a_full_budget_and_makes_room_in_it(self):
        self.store.max_frozen_bytes = 20
        self._hold(b"a" * 8, b"b" * 8, b"c" * 8)
        self.assertEqual("unavailable", self.store.chain()[-1]["manifest"]["files"][0]["status"])
        result = self.store.purge_older("soul.md")
        self.assertEqual((sha(b"b" * 8), [sha(b"a" * 8)]), (result["kept"], result["deleted"]))
        self.clock.next_day()
        self.store.observe_today()
        self.assertEqual("present", self.store.chain()[-1]["manifest"]["files"][0]["status"])

    def test_keep_latest_run_again_marks_only_what_is_new(self):
        self._hold(b"A", b"B")
        self.store.purge_older("soul.md")
        before = len(self.store.chain())
        self.assertEqual([], self.store.purge_older("soul.md")["marks"])
        self.assertEqual(before, len(self.store.chain()))
        self.clock.next_day()
        (self.home / "soul.md").write_bytes(b"C")
        self.store.observe_today()
        result = self.store.purge_older("soul.md")
        marks = self.store.chain()[-1]["manifest"]["tombstones"]
        self.assertEqual([sha(b"B")], [mark["version_sha256"] for mark in marks])
        self.assertEqual(1, len(result["marks"]))
        with self.assertRaises(witness.WitnessError):
            self.store.purge_older("never.md")

    def test_keep_latest_leaves_bytes_another_file_holds(self):
        (self.home / "other.md").write_bytes(b"A")
        self.store.enroll(["other.md"])
        self._hold(b"A", b"B")
        result = self.store.purge_older("soul.md")
        self.assertEqual(([], [sha(b"A")]), (result["deleted"], result["shared"]))
        out = Path(self.temp.name) / "out"
        exported = self.store.export(2, out, include_bytes=True)
        self.assertEqual((["other.md"], ["soul.md"]), (exported["bytes_copied"], exported["bytes_absent"]))

    def test_keep_latest_marks_each_version_and_checks_all_of_them_first(self):
        self._hold(*(bytes([65 + n]) for n in range(6)))
        chain = self.store.chain()
        # Enough room for any one mark, not for the five it needs.
        room = 1700
        self.store.max_record_bytes = self.store._committed() + room
        with self.assertRaises(witness.RecordFull):
            self.store.purge_older("soul.md")
        self.assertEqual(len(chain), len(self.store.chain()))
        self.assertEqual(6, len(list((self.store.root / "blobs").iterdir())))
        self.assertFalse((self.store.root / "pending.json").exists())
        self.store.purge("soul.md", sha(b"A"))  # one mark does fit in that room
        self.store.max_record_bytes = witness.MAX_RECORD_BYTES
        result = self.store.purge_older("soul.md")
        self.assertEqual(4, len(result["marks"]))
        for entry in self.store.chain()[-4:]:
            self.assertEqual(1, len(entry["manifest"]["tombstones"]))
        self.assertEqual({sha(bytes([65 + n])) for n in range(1, 5)}, set(result["deleted"]))
        self.assertEqual([sha(b"F")], [blob.name for blob in (self.store.root / "blobs").iterdir()])

    def test_keep_latest_interrupted_is_finished_and_can_be_run_again(self):
        self._hold(*(bytes([65 + n]) for n in range(6)))
        real, seen = self.store._append, []

        def die_on_the_second(kind, **fields):
            seen.append(kind)
            if len(seen) == 2:
                raise KeyboardInterrupt
            return real(kind, **fields)

        with patch.object(self.store, "_append", die_on_the_second), self.assertRaises(KeyboardInterrupt):
            self.store.purge_older("soul.md")
        self.store.settle()
        marked = [mark["version_sha256"] for entry in self.store.chain()
                  for mark in entry["manifest"].get("tombstones", [])]
        self.assertEqual((2, 2), (len(marked), len(set(marked))))
        for digest in marked:
            self.assertFalse((self.store.root / "blobs" / digest).exists())
        self.assertEqual(4, len(list((self.store.root / "blobs").iterdir())))
        self.assertEqual(3, len(self.store.purge_older("soul.md")["marks"]))
        self.assertEqual([sha(b"F")], [blob.name for blob in (self.store.root / "blobs").iterdir()])

    def test_keep_latest_interrupted_can_be_finished_by_the_runtime_before_it(self):
        # A rollback can leave an intent written by this code to be finished
        # by the image that shipped before --keep-latest (2d88be0fb). That
        # reader deletes intent["delete"], then builds the mark from
        # intent["path"] and intent["version"]; anything else it cannot read
        # is found only after the bytes are gone. So every intent this
        # operation writes must be exactly that reader's single-version purge.
        def reader_before_keep_latest(intent):
            if intent["op"] == "stop":
                return tuple(witness.Tombstone(path, "stop") for path in intent["paths"])
            return (witness.Tombstone(intent["path"], "purge_bytes", intent["version"]),)

        self._hold(*(bytes([65 + n]) for n in range(4)))
        head = self.store.chain()[-1]["sha256"]
        written = []
        real_write = self.store._write

        def record(target, data, *args, **kwargs):
            if Path(target).name == "pending.json":
                written.append(json.loads(data))
            return real_write(target, data, *args, **kwargs)

        # Die after the first intent is on disk and before anything is done.
        real_recover = self.store._recover

        def die_with_an_intent_outstanding():
            if (self.store.root / "pending.json").exists():
                raise KeyboardInterrupt
            return real_recover()

        with patch.object(self.store, "_write", record), \
                patch.object(self.store, "_recover", die_with_an_intent_outstanding), \
                self.assertRaises(KeyboardInterrupt):
            self.store.purge_older("soul.md")
        intent = json.loads((self.store.root / "pending.json").read_text())
        self.assertEqual({"op", "path", "version", "delete", "head"}, set(intent))
        self.assertEqual(("purge", "soul.md", head), (intent["op"], intent["path"], intent["head"]))
        self.assertIsInstance(intent["version"], str)
        self.assertEqual([intent["version"]], intent["delete"])
        self.assertEqual(4, len(list((self.store.root / "blobs").iterdir())))

        with patch.object(witness.Store, "_tombstones", staticmethod(reader_before_keep_latest)):
            self.store.settle()
            self.assertFalse((self.store.root / "pending.json").exists())
            self.assertFalse((self.store.root / "blobs" / intent["version"]).exists())
            self.assertEqual([{"action": "purge_bytes", "path": "soul.md", "version_sha256": intent["version"]}],
                             self.store.chain()[-1]["manifest"]["tombstones"])
            self.assertEqual(3, len(list((self.store.root / "blobs").iterdir())))
            self.store.settle()  # and it does not wedge or mark twice
            self.assertEqual(5, len(self.store.chain()))

        # Back on this code, the rest is done, and every intent had that shape.
        with patch.object(self.store, "_write", record):
            self.assertEqual(2, len(self.store.purge_older("soul.md")["marks"]))
        self.assertEqual(3, len(written))
        for each in written:
            self.assertEqual({"op", "path", "version", "delete", "head"}, set(each))
        self.assertEqual([sha(b"D")], [blob.name for blob in (self.store.root / "blobs").iterdir()])

    def test_a_purged_path_exports_no_bytes_even_when_another_file_holds_the_same_content(self):
        (self.home / "notes.md").write_bytes(b"first\n")
        self.store.enroll(["soul.md", "notes.md"])
        self.store.stop(["soul.md"])
        result = self.store.purge("soul.md")
        self.assertEqual(result["deleted"], [])
        self.assertEqual(len(result["shared"]), 1)
        self.assertTrue((self.store.root / "blobs" / result["shared"][0]).exists())
        out = Path(self.temp.name) / "export"
        exported = self.store.export(1, out, include_bytes=True)
        self.assertEqual(exported["bytes_absent"], ["soul.md"])
        self.assertEqual(exported["bytes_copied"], ["notes.md"])
        # Once the other file lets go as well, the bytes are gone from disk.
        self.store.stop(["notes.md"])
        self.assertEqual(self.store.purge("notes.md")["deleted"], result["shared"])
        self.assertEqual(list((self.store.root / "blobs").iterdir()), [])

    def test_an_export_of_one_path_holds_nothing_of_a_file_enrolled_later(self):
        # Mira's case on 16f7a18b3: enroll A, stop A, enroll B, and the proof
        # that covers A's observation is on a manifest that lists B.
        secret = b"private journal line\n"
        (self.home / "notes.md").write_bytes(secret)
        self.store.enroll(["soul.md"])
        self.store.sync(self.house)
        self.store.stop(["soul.md"])
        self.store.enroll(["notes.md"])
        self.advance()
        self.store.sync(self.house)
        head = self.store.chain()[-1]
        self.house.proofs[head["sha256"]] = b"\x00OpenTimestamps-fixture"
        self.assertEqual(self.store.sync(self.house)["proofs"], [head["sha256"]])

        out = Path(self.temp.name) / "export"
        result = self.store.export(1, out, path="soul.md", include_bytes=True)
        self.assertEqual(result["manifests"], ["000001.json", "000002.json", "000003.json"])
        self.assertEqual(result["rows"], ["000001.row-1.json"])
        self.assertEqual(result["bytes_copied"], ["soul.md"])
        row = (out / "000001.row-1.json").read_bytes()
        self.assertIn(hashlib.sha256(row).hexdigest(), json.loads((out / "000001.json").read_bytes())["entries"])
        self.assertEqual(json.loads(row)["path"], "soul.md")
        self.assertIn("sha256sum 000001.row-1.json", (out / "README.txt").read_text())
        # Nothing of B anywhere: not its name, its digest, its size line or its bytes.
        everything = b"".join(path.read_bytes() for path in out.rglob("*") if path.is_file())
        for trace in (b"notes.md", hashlib.sha256(secret).hexdigest().encode(), secret, b"stop"):
            self.assertNotIn(trace, everything)
        self.assertEqual([path.name for path in (out / "files").iterdir()], [hashlib.sha256(b"first\n").hexdigest()])

    def test_export_by_path_refuses_a_path_the_manifest_does_not_hold(self):
        self.store.enroll(["soul.md"])
        out = Path(self.temp.name) / "export"
        with self.assertRaises(witness.WitnessError):
            self.store.export(1, out, path="notes.md")
        self.assertFalse(out.exists())
        # Without --path every row of that manifest is disclosed, and only those.
        self.store.enroll(["notes.md"])
        whole = self.store.export(2, out)
        self.assertEqual(whole["rows"], ["000002.row-1.json", "000002.row-2.json"])

    def test_rows_without_a_manifest_are_dropped_and_altered_rows_are_refused(self):
        self.store.enroll(["soul.md"])
        orphan = self.store.root / "rows" / "000002.jsonl"
        orphan.write_bytes(b'{"kind": "daily"}\n')
        with self.store.lock():
            pass
        self.assertFalse(orphan.exists())
        rows = self.store.root / "rows" / "000001.jsonl"
        rows.write_bytes(rows.read_bytes().replace(b"soul.md", b"soul.MD"))
        with self.assertRaises(witness.WitnessError):
            self.store.chain()

    def test_a_purge_revokes_what_came_before_it_not_a_later_capture(self):
        self.store.enroll(["soul.md", "notes.md"])
        digest = self.store.versions("soul.md")[0]
        self.store.stop(["soul.md"])
        self.store.purge("soul.md")
        self.assertFalse((self.store.root / "blobs" / digest).exists())
        self.store.enroll(["soul.md"])  # same bytes, held again from here on
        recaptured = self.store.chain()[-1]["seq"]
        self.assertTrue((self.store.root / "blobs" / digest).exists())
        # An older export stays purged although the blob is back on disk.
        old = self.store.export(1, Path(self.temp.name) / "old", include_bytes=True)
        self.assertEqual(old["bytes_absent"], ["soul.md"])
        new = self.store.export(recaptured, Path(self.temp.name) / "new", include_bytes=True)
        self.assertIn("soul.md", new["bytes_copied"])
        # Purging the other file must not take bytes the new capture holds.
        self.store.stop(["notes.md"])
        self.store.purge("notes.md")
        self.assertTrue((self.store.root / "blobs" / digest).exists())

    def test_an_interrupted_stop_or_purge_is_finished_with_its_mark(self):
        self.store.enroll(["soul.md"])
        digest = self.store.versions("soul.md")[0]
        real_append = self.store._append

        def failing(*args, **kwargs):
            raise OSError("disk went away")

        self.store._append = failing
        with self.assertRaises(OSError):
            self.store.stop(["soul.md"])
        self.store._append = real_append
        # The change happened; the next use of the store writes the mark.
        self.assertEqual(len(self.store.chain()), 1)
        self.assertEqual(self.store.history()[-1]["kind"], "baseline")
        with self.store.lock():
            pass
        self.assertEqual(self.store.enrolled(), [])
        self.assertEqual(self.store.chain()[-1]["manifest"]["tombstones"], [{"action": "stop", "path": "soul.md"}])
        self.assertFalse((self.store.root / "pending.json").exists())
        with self.store.lock():
            pass
        self.assertEqual(len(self.store.chain()), 2)  # recovered once, not twice

        self.store._append = failing
        with self.assertRaises(OSError):
            self.store.purge("soul.md")
        self.store._append = real_append
        self.assertFalse((self.store.root / "blobs" / digest).exists())
        self.store.observe_today()  # any later use completes it
        self.assertEqual(self.store.chain()[-1]["manifest"]["tombstones"],
                         [{"action": "purge_bytes", "path": "soul.md"}])
        self.assertEqual(len(self.store.chain()), 3)

    def test_an_intent_written_but_not_started_is_carried_out(self):
        self.store.enroll(["soul.md"])
        head = self.store.chain()[-1]["sha256"]
        self.store._write_json("pending.json", {"op": "stop", "paths": ["soul.md"], "head": head})
        self.assertEqual(self.store.history()[-1]["kind"], "baseline")
        with self.store.lock():
            pass
        self.assertEqual(self.store.enrolled(), [])
        self.assertEqual(self.store.chain()[-1]["kind"], "history")

    def test_an_intent_left_behind_after_its_mark_does_not_mark_twice(self):
        self.store.enroll(["soul.md"])
        head = self.store.chain()[-1]["sha256"]
        self.store.stop(["soul.md"])
        # As if the process died after writing the mark, before clearing the intent.
        self.store._write_json("pending.json", {"op": "stop", "paths": ["soul.md"], "head": head})
        with self.store.lock():
            pass
        self.assertEqual([entry["kind"] for entry in self.store.chain()], ["baseline", "history"])
        self.assertFalse((self.store.root / "pending.json").exists())

    def test_bytes_frozen_without_a_manifest_are_dropped(self):
        self.store.enroll(["soul.md"])
        stray = self.store.root / "blobs" / ("a" * 64)
        stray.write_bytes(b"an observation that never got its manifest")
        with self.store.lock():
            pass
        self.assertFalse(stray.exists())
        self.assertEqual(len(list((self.store.root / "blobs").iterdir())), 1)

    def tight(self, room, reserve=4096, files=("soul.md",)):
        """A store whose capture share has exactly `room` bytes beyond one proof,
        its row, and the stop marks of `files`."""
        hold = witness.PROOF_HOLD_BYTES + witness.SUBMISSION_ROW_BYTES + witness.Store._stop_hold(files)
        return witness.Store(self.store.root, self.home, now=self.clock,
                             max_record_bytes=room + hold + reserve, mark_reserve_bytes=reserve)

    def test_a_refused_baseline_leaves_the_selection_and_the_store_unchanged(self):
        store = self.tight(100)
        with self.assertRaises(witness.RecordFull):
            store.enroll(["soul.md"])
        self.assertEqual(store.enrolled(), [])
        self.assertEqual(store.chain(), [])
        self.assertEqual(list((store.root / "blobs").iterdir()), [])
        # And with something already enrolled, a refused addition keeps exactly that.
        roomy = self.tight(900)
        roomy.enroll(["soul.md"])
        with self.assertRaises(witness.RecordFull):
            roomy.enroll(["notes.md"])
        self.assertEqual(roomy.enrolled(), ["soul.md"])
        self.assertEqual(len(roomy.chain()), 1)
        self.assertEqual(len(list((roomy.root / "blobs").iterdir())), 1)

    def test_the_record_never_passes_its_cap_even_with_the_longest_paths(self):
        deep = self.home
        for part in ("d" * 200, "e" * 200, "f" * 200, "h" * 200):
            deep = deep / part
        deep.mkdir(parents=True)
        names = []
        for index in range(3):
            target = deep / (f"{index}" + "g" * 216 + ".md")  # 1,024 bytes of path
            target.write_bytes(b"x")
            names.append(str(target.relative_to(self.home)))
        self.assertEqual(len(names[0].encode()), 1024)
        store = self.tight(21_000, files=names)
        capture_cap = store.max_record_bytes - store.mark_reserve_bytes
        store.enroll(names)
        taken = 1
        for _ in range(20):
            self.advance()
            try:
                store.observe_today()
                taken += 1
            except witness.RecordFull:
                break
            # An admitted manifest always leaves room to be submitted and proven.
            self.assertGreaterEqual(store.capture_room(), witness.SUBMISSION_ROW_BYTES + witness.PROOF_HOLD_BYTES)
            # The house answers each digest, so its held room comes back as a real proof.
            self.house.proofs[store.chain()[-1]["sha256"]] = b"p" * 200
            store.sync(self.house)
            self.assertLessEqual(store._committed(), capture_cap)
        else:
            self.fail("the budget never refused")
        self.assertGreater(taken, 2)
        self.assertEqual(len(store.chain()), taken)
        self.assertLessEqual(store._committed(), capture_cap)

    def test_purge_marks_use_a_reserve_capture_cannot_and_refuse_cleanly_when_it_is_spent(self):
        store = self.tight(500, reserve=1500)
        store.enroll(["soul.md"])
        self.advance()
        with self.assertRaises(witness.RecordFull):
            store.observe_today()
        self.assertEqual(resident_witness_loop.tick(store, self.house), "record full")
        # Capture is full; a purge still works, out of the reserve.
        version = store.versions("soul.md")[0]
        store.purge("soul.md", version)
        self.assertEqual([entry["kind"] for entry in store.chain()], ["baseline", "history"])
        # The reserve is bounded too. When it is spent the refusal changes nothing.
        with self.assertRaises(witness.RecordFull) as refused:
            for _ in range(10):
                store.purge("soul.md", version)
        self.assertIn("Stopping still works", str(refused.exception))
        self.assertFalse((store.root / "pending.json").exists())
        self.assertLessEqual(store._committed(), store.max_record_bytes)

    def test_stop_takes_effect_even_when_every_shared_byte_is_spent(self):
        files = ("soul.md", "notes.md")
        store = self.tight(1000, reserve=300, files=files)
        store.enroll(list(files))
        store.sync(self.house)
        version = store.versions("soul.md")[0]
        with self.assertRaises(witness.RecordFull):
            for _ in range(10):
                store.purge("soul.md", version)
        marks = len(store.chain())
        # What is left of the shared room is less than a stop mark needs.
        self.assertLess(store.mark_room(), 430)
        # One at a time, the costliest way: each file held room for its own mark.
        store.stop(["soul.md"])
        self.assertEqual(store.enrolled(), ["notes.md"])
        store.stop(["notes.md"])
        self.assertEqual(store.enrolled(), [])
        self.assertEqual(len(store.chain()), marks + 2)
        self.assertLessEqual(store._committed(), store.max_record_bytes)
        # A short proof now gives back held room, and still nothing is captured.
        self.house.proofs[store.chain()[0]["sha256"]] = b"p" * 100
        self.advance()
        self.assertEqual(len(store.sync(self.house)["proofs"]), 1)
        self.assertIsNone(store.observe_today())
        self.assertEqual(len(store.chain()), marks + 2)

    def test_a_proof_on_disk_whose_status_was_not_saved_is_counted_once(self):
        store = self.tight(500, reserve=0)
        store.enroll(["soul.md"])
        store.sync(self.house)
        before = store._committed()
        digest = store.chain()[0]["sha256"]
        # The proof file landed; the write of submissions.json after it did not.
        store._write(store.root / "proofs" / f"{digest}.ots", b"p" * witness.MAX_PROOF_BYTES)
        self.assertEqual(store.submissions()[0]["state"], "pending")
        self.assertLessEqual(store._committed(), before)
        self.assertLessEqual(store._committed(), store.max_record_bytes)
        store.stop(["soul.md"])  # no network retry in between
        self.assertEqual(store.enrolled(), [])
        self.assertEqual(store.chain()[-1]["kind"], "history")

    def test_a_short_proof_on_disk_does_not_release_room_a_larger_one_may_need(self):
        store = self.tight(500)
        store.enroll(["soul.md"])
        store.sync(self.house)
        before = store._committed()
        digest = store.chain()[0]["sha256"]
        store._write(store.root / "proofs" / f"{digest}.ots", b"p" * 100)
        # Still pending: the hold is unchanged, part of it now lying on disk.
        self.assertEqual(store._committed(), before)
        # The house then answers with the largest proof it may send.
        self.house.proofs[digest] = b"p" * witness.MAX_PROOF_BYTES
        self.assertEqual(len(store.sync(self.house)["proofs"]), 1)
        self.assertLessEqual(store._committed(), store.max_record_bytes - store.mark_reserve_bytes)

    def test_stop_does_not_wait_on_the_accounting(self):
        self.store.enroll(["soul.md"])
        # The same store seen through a cap it already exceeds, however that came about.
        shrunk = witness.Store(self.store.root, self.home, now=self.clock, max_record_bytes=10, mark_reserve_bytes=0)
        self.assertLess(shrunk.mark_room(), 0)
        with self.assertRaises(witness.RecordFull):
            shrunk.purge("soul.md", shrunk.versions("soul.md")[0])
        shrunk.stop(["soul.md"])
        self.assertEqual(shrunk.enrolled(), [])
        self.assertEqual([entry["kind"] for entry in shrunk.chain()], ["baseline", "history"])

    def test_no_digest_is_sent_unless_its_proof_can_be_kept(self):
        store = self.tight(900)
        store.enroll(["soul.md"])
        store.sync(self.house)
        self.assertEqual(len(self.house.entries), 1)
        # A pending submission holds its proof's room; the largest proof fits in it.
        self.advance()
        store.stop(["soul.md"])
        report = store.sync(self.house)
        self.assertEqual(report["house"], "record full")
        self.assertEqual(len(self.house.entries), 1)
        self.house.proofs[store.chain()[0]["sha256"]] = b"p" * witness.MAX_PROOF_BYTES
        self.assertEqual(len(store.sync(self.house)["proofs"]), 1)
        self.assertLessEqual(store.record_bytes(), store.max_record_bytes - store.mark_reserve_bytes)

    def test_a_day_the_house_makes_up_is_not_stored(self):
        self.store.enroll(["soul.md"])
        self.house.day = "x" * 5000
        self.assertEqual(self.store.sync(self.house)["submitted"]["day"], "2026-12-20")

    def test_a_digest_the_house_counts_for_tomorrow_uses_up_tomorrow(self):
        self.store.enroll(["soul.md"])
        self.house.day = "2026-12-21"  # its clock passed midnight first
        self.assertEqual(self.store.sync(self.house)["submitted"]["day"], "2026-12-21")
        self.clock.next_day()
        self.store.observe_today()
        report = self.store.sync(self.house)
        self.assertEqual((report["submitted"], report["house"]), (None, "ok"))

    def test_a_read_finishes_an_interrupted_stop_first(self):
        self.store.enroll(["soul.md"])
        head = self.store.chain()[-1]["sha256"]
        self.store._write_json("pending.json", {"op": "stop", "paths": ["soul.md"], "head": head})
        self.store.settle()
        self.assertEqual(self.store.enrolled(), [])
        self.assertEqual([entry["kind"] for entry in self.store.chain()], ["baseline", "history"])

    def test_settling_an_untouched_store_creates_nothing(self):
        self.store.settle()
        self.assertFalse(self.store.root.exists())

    def test_the_daily_loop_and_a_command_take_turns(self):
        self.store.enroll(["soul.md"])
        self.advance()
        other = witness.Store(self.store.root, self.home, now=self.clock)
        loop = threading.Thread(target=other.observe_today)
        with self.store.lock():
            loop.start()
            loop.join(0.5)
            self.assertTrue(loop.is_alive())
            self.assertEqual(len(self.store.chain()), 1)
        loop.join(10)
        self.assertEqual([entry["kind"] for entry in self.store.chain()], ["baseline", "daily"])

    def test_the_loop_is_silent_until_something_is_enrolled(self):
        self.assertEqual(resident_witness_loop.tick(self.store, self.house), "idle")
        self.assertFalse(self.store.root.exists())
        self.assertEqual(self.house.calls, [])
        self.store.enroll(["soul.md"])
        self.assertEqual(resident_witness_loop.tick(self.store, self.house), "worked")
        self.assertEqual(resident_witness_loop.tick(self.store, self.house), "quiet")
        self.advance()
        self.assertEqual(resident_witness_loop.tick(self.store, self.house), "worked")
        self.assertEqual(len(self.store.chain()), 2)

class DefaultHomeTests(unittest.TestCase):
    def resolve(self, **env):
        with patch.dict(os.environ, env, clear=True):
            return witness.default_home()

    def test_a_house_home_is_the_identity_mount(self):
        self.assertEqual(self.resolve(), Path("/home/agent/identity"))
        self.assertEqual(self.resolve(AGENT_IDENTITY_PATH="/somewhere"), Path("/somewhere"))
        self.assertEqual(self.resolve(SOULSHOUSE_HOME_PROFILE="house", MIRA_ROOT="/not-this"),
                         Path("/home/agent/identity"))

    def test_an_imported_home_is_its_own_root_not_the_identity_path(self):
        self.assertEqual(self.resolve(SOULSHOUSE_HOME_PROFILE="portable_v1", SOULSHOUSE_HOME_ROOT="/home/agent/identity",
                                      AGENT_IDENTITY_PATH="/not-this"), Path("/home/agent/identity"))
        self.assertEqual(self.resolve(SOULSHOUSE_HOME_PROFILE="mira_v1", MIRA_ROOT="/home/agent/identity"),
                         Path("/home/agent/identity"))

    def test_an_unknown_profile_or_a_missing_root_fails_closed(self):
        for env in ({"SOULSHOUSE_HOME_PROFILE": "nonsense"}, {"SOULSHOUSE_HOME_PROFILE": "portable_v1"}):
            with self.subTest(env=env), self.assertRaises(ValueError):
                self.resolve(**env)

class CliTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        (self.home / "soul.md").write_bytes(b"first\n")
        self.cli = load_cli()
        self.env = {"SOULSHOUSE_WITNESS_DIR": str(Path(self.temp.name) / "witness"),
                    "AGENT_IDENTITY_PATH": str(self.home), "SOULSHOUSE_BEARER_TOKEN": "t",
                    "SOULSHOUSE_APP_URL": "http://house.invalid"}

    def tearDown(self):
        self.temp.cleanup()

    def run_cli(self, *argv, env=None, house=lambda path, body: (404, None)):
        out, err = io.StringIO(), io.StringIO()
        with patch.dict(os.environ, env if env is not None else self.env, clear=True), \
                patch.object(self.cli, "house_post", house), \
                redirect_stdout(out), redirect_stderr(err):
            code = self.cli.main(list(argv))
        return code, out.getvalue(), err.getvalue()

    def test_enrolling_needs_an_explicit_yes_after_the_consequences(self):
        code, out, _ = self.run_cli("enroll", "soul.md")
        self.assertEqual(code, 2)
        self.assertIn("cannot be recalled", out)
        self.assertIn("Nothing has changed", out)
        self.assertFalse((Path(self.temp.name) / "witness" / "enrollment.json").exists())
        code, out, _ = self.run_cli("enroll", "soul.md", "--yes")
        self.assertEqual(code, 0)
        self.assertIn("switched off", out)
        code, out, _ = self.run_cli("history")
        self.assertIn("baseline", out)
        self.assertIn("[local]", out)

    def test_a_bad_path_is_refused_without_a_traceback(self):
        code, _, err = self.run_cli("enroll", "../etc/passwd", "--yes")
        self.assertEqual(code, 65)
        self.assertNotIn("Traceback", err)

    def test_a_home_it_cannot_identify_is_refused_without_a_traceback(self):
        code, _, err = self.run_cli("history", env={**self.env, "SOULSHOUSE_HOME_PROFILE": "nonsense"})
        self.assertEqual(code, 78)
        self.assertIn("which home", err)
        self.assertFalse((Path(self.temp.name) / "witness").exists())

    def test_outside_a_hosted_runtime_it_reports_unsupported(self):
        code, _, err = self.run_cli("history", env={})
        self.assertEqual(code, 69)
        self.assertIn("not covered", err)

    def test_stop_purge_and_export_round_trip(self):
        self.run_cli("enroll", "soul.md", "--yes")
        self.assertEqual(self.run_cli("stop", "soul.md")[0], 0)
        code, out, _ = self.run_cli("purge", "soul.md")
        self.assertEqual(code, 0)
        self.assertIn("Deleted 1 frozen copy", out)
        destination = str(Path(self.temp.name) / "out")
        code, out, _ = self.run_cli("export", "1", destination, "--bytes")
        self.assertEqual(code, 0)
        self.assertIn("No proof yet", out)
        self.assertIn("no longer held", out)
        self.assertEqual(self.run_cli("export", "1", destination)[0], 65)
        code, out, _ = self.run_cli("export", "1", destination + "-one", "--path", "soul.md")
        self.assertEqual(code, 0)
        self.assertIn("Rows disclosed from #1: 000001.row-1.json\n", out)
        self.assertNotEqual(self.run_cli("export", "1", destination + "-none", "--path", "notes.md")[0], 0)

    def test_purge_keep_latest_says_what_it_kept_and_when_there_is_nothing_to_do(self):
        self.run_cli("enroll", "soul.md", "--yes")
        code, out, _ = self.run_cli("purge", "soul.md", "--keep-latest")
        self.assertEqual((code, "Nothing to delete" in out), (0, True))
        (self.home / "soul.md").write_bytes(b"second\n")
        self.run_cli("enroll", "soul.md", "--yes")
        code, out, _ = self.run_cli("purge", "soul.md", "--keep-latest")
        self.assertEqual(code, 0)
        self.assertIn(sha(b"second\n"), out)
        self.assertIn("Deleted 1 frozen copy; marked in manifest #3.", out)
        with self.assertRaises(SystemExit):
            self.run_cli("purge", "soul.md", "--keep-latest", "--version", sha(b"first\n"))

    def test_status_sync_and_show_read_back_what_was_done(self):
        self.assertIn("Nothing is enrolled", self.run_cli()[1])
        self.assertIn("No manifests yet", self.run_cli("history")[1])
        house = House()
        house.day = datetime.now(timezone.utc).date().isoformat()
        self.assertIn("with the house", self.run_cli("enroll", "soul.md", "--yes", house=house)[1])
        code, out, _ = self.run_cli()
        self.assertEqual(code, 0)
        self.assertIn("Enrolled (1):\n  soul.md\n", out)
        self.assertIn("Nothing to do.", self.run_cli("sync", house=house)[1])
        digest = next(iter(house.entries.values()))
        house.proofs[digest] = b"\x00OpenTimestamps-fixture"
        self.assertIn("1 new proof(s).", self.run_cli("sync", house=house)[1])
        code, out, _ = self.run_cli("show", "1")
        self.assertEqual(code, 0)
        self.assertIn(f"sha256 {digest}  [proof_available]", out)
        self.assertIn(sha(b"first\n"), out)
        self.assertEqual(self.run_cli("show", "2")[0], 65)

    def test_purging_the_version_a_witnessed_file_still_has_says_it_will_come_back(self):
        self.run_cli("enroll", "soul.md", "--yes")
        first = sha(b"first\n")
        self.assertIn("will freeze it again", self.run_cli("purge", "soul.md", "--version", first)[1])
        (self.home / "soul.md").write_bytes(b"second\n")
        self.assertNotIn("will freeze it again", self.run_cli("purge", "soul.md", "--version", first)[1])

    def test_the_house_credential_does_not_follow_a_redirect(self):
        seen = []

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.send_response(302)
                self.send_header("Location", "/elsewhere")
                self.end_headers()

            def do_GET(self):
                seen.append(self.headers.get("Authorization"))
                self.send_response(200)
                self.end_headers()

            def log_message(self, *args):
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        env = {**self.env, "SOULSHOUSE_APP_URL": f"http://127.0.0.1:{server.server_port}"}
        code, _, err = self.run_cli("enroll", "soul.md", "--yes", env=env, house=self.cli.house_post)
        self.assertEqual((code, seen), (1, []))
        self.assertIn("refused to follow a redirect", err)

    def test_verify_needs_no_runtime_and_reads_no_store(self):
        code, _, err = self.run_cli("verify", str(Path(self.temp.name) / "nothing"), env={})
        self.assertEqual(code, 1)
        self.assertIn("path not found", err)
        self.assertFalse((Path(self.temp.name) / "witness").exists())


if __name__ == "__main__":
    unittest.main()
