"""Private, local history for the resident file witness.

Everything here lives in the resident's own state volume, outside the synced
home: the enrolled paths, the exact manifest bytes, the private rows each
manifest commits to, the frozen copies and the proofs. The house only ever
receives the SHA-256 of a manifest, which lists nothing but salted row digests.

The manifests form a chain (each names the digest of the one before it), and
the house accepts one digest per resident per UTC day. So the chain head is
submitted once a day, and a proof for that head commits to every manifest
behind it. A day with no observation is a gap and is never backfilled.
"""

from __future__ import annotations

from contextlib import contextmanager
from datetime import date, datetime, timedelta, timezone
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import tempfile

from resident_witness_capture import MAX_SAMPLE_BYTES, sample_file, validate_path
from resident_witness_manifest import MAX_PATHS, FileRecord, Tombstone, encode_manifest, open_rows


# Two separate bounds, both shown to the resident before enrolling. Frozen
# copies are the file contents; the record is everything else in the store.
MAX_FROZEN_BYTES = 16 * 1024 * 1024
MAX_RECORD_BYTES = 16 * 1024 * 1024
# The last part of the record budget is kept for purge marks, so a capture
# that has filled its share cannot crowd out the way to remove bytes.
MARK_RESERVE_BYTES = 1024 * 1024
# Stopping must never depend on shared room. Each enrolled file holds the
# space for its own stop mark from the moment it is enrolled: the mark and
# its intent each name the path once, around this much fixed framing.
STOP_MARK_FRAME_BYTES = 1024
MAX_GAP_NOTE_BYTES = 256 * 1024
MAX_PROOF_BYTES = 32_768
# A pending submission holds room for the largest proof it may be answered
# with, plus the growth of its own row when its state changes.
PROOF_HOLD_BYTES = MAX_PROOF_BYTES + 64
SUBMISSION_ROW_BYTES = 512
OBSERVATIONS = ("baseline", "daily")


class WitnessError(Exception):
    """A refusal the resident should read; never carries file contents."""


class RecordFull(WitnessError):
    """The record budget cannot take this write. Nothing was changed."""


def default_root() -> Path:
    return Path(os.environ.get("SOULSHOUSE_WITNESS_DIR") or Path.home() / "state" / "witness")


def default_home() -> Path:
    """The identity home this runtime actually mounts, stock or imported."""
    try:
        import sys

        if "/home/agent" not in sys.path:
            sys.path.append("/home/agent")  # where the runtime image keeps it
        import imported_home

        if imported_home.enabled():
            return imported_home.home_root()
    except ImportError:
        pass
    return Path(os.environ.get("AGENT_IDENTITY_PATH") or "/home/agent/identity")


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class Store:
    def __init__(self, root: Path | None = None, home: Path | None = None, *, now=_now,
                 max_frozen_bytes: int = MAX_FROZEN_BYTES, max_record_bytes: int = MAX_RECORD_BYTES,
                 mark_reserve_bytes: int = MARK_RESERVE_BYTES):
        self.root = Path(root) if root else default_root()
        self.home = Path(home) if home else default_home()
        self.now = now
        self.max_frozen_bytes = max_frozen_bytes
        self.max_record_bytes = max_record_bytes
        self.mark_reserve_bytes = mark_reserve_bytes

    # -- layout ---------------------------------------------------------

    def _prepare(self) -> None:
        for directory in (self.root, self.root / "chain", self.root / "rows", self.root / "blobs", self.root / "proofs"):
            directory.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.chmod(directory, 0o700)

    def settle(self) -> None:
        """Finish an interrupted stop or purge before a read reports on it."""
        if (self.root / "pending.json").exists():
            with self.lock():
                pass

    @contextmanager
    def lock(self):
        self._prepare()
        fd = os.open(self.root / "lock", os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            self._recover()
            yield
        finally:
            os.close(fd)

    def _write(self, path: Path, data: bytes) -> None:
        fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=".tmp-")
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "wb") as handle:
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, path)
            self._sync_dir(path.parent)
        except BaseException:
            try:
                os.unlink(temporary)
            except OSError:
                pass
            raise

    @staticmethod
    def _sync_dir(directory: Path) -> None:
        """Make a rename or unlink in this directory survive a host crash."""
        fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def _read_json(self, name: str, default):
        try:
            return json.loads((self.root / name).read_text("utf-8"))
        except FileNotFoundError:
            return default

    @staticmethod
    def _json(value) -> bytes:
        return (json.dumps(value, indent=1, sort_keys=True) + "\n").encode("utf-8")

    def _write_json(self, name: str, value) -> None:
        self._write(self.root / name, self._json(value))

    def _size(self, name: str) -> int:
        try:
            return (self.root / name).stat().st_size
        except FileNotFoundError:
            return 0

    # -- enrollment -----------------------------------------------------

    def enrolled(self) -> list[str]:
        return list(self._read_json("enrollment.json", {"paths": []})["paths"])

    def check_paths(self, paths: list[str]) -> list[str]:
        """Validate paths for enrollment without changing anything."""
        if not paths:
            raise WitnessError("name at least one file")
        if len(set(paths)) != len(paths):
            raise WitnessError("a path is named twice")
        for path in paths:
            try:
                validate_path(path)
            except ValueError as exc:
                raise WitnessError(f"{path!r}: {exc}") from None
            if sample_file(self.home, path, max_bytes=MAX_SAMPLE_BYTES).status != "present":
                raise WitnessError(
                    f"{path!r} is not a readable regular file of at most {MAX_SAMPLE_BYTES} bytes "
                    "in your home (no symlinks, hard links or directories)"
                )
        total = sorted(set(self.enrolled()) | set(paths))
        if len(total) > MAX_PATHS:
            raise WitnessError(f"at most {MAX_PATHS} files can be enrolled")
        return total

    def enroll(self, paths: list[str]) -> dict:
        with self.lock():
            total = self.check_paths(paths)
            selection = self._json({"paths": total})
            # The baseline comes first: if it is refused, the selection is
            # exactly what it was. A crash between the two leaves a visible
            # baseline for files that are not enrolled; enrolling again fixes it.
            grown = max(0, len(selection) - self._size("enrollment.json"))
            held = self._stop_hold(set(total) - set(self.enrolled()))
            result = self._observe("baseline", paths=total, also=grown + held)
            self._write(self.root / "enrollment.json", selection)
            return result

    def stop(self, paths: list[str]) -> dict:
        with self.lock():
            current = self.enrolled()
            unknown = [path for path in paths if path not in current]
            if unknown or not paths:
                raise WitnessError("not enrolled: " + ", ".join(unknown or ["(nothing named)"]))
            return self._carry_out({"op": "stop", "paths": sorted(set(paths))})

    # -- stop and purge: a change of custody never outlives its mark ----

    def _carry_out(self, intent: dict) -> dict:
        """Record the operation durably, then let recovery perform it.

        The intent is written before anything changes. If the process dies at
        any point after that, the next use of the store finishes the change
        and writes the mark, so a stop or purge is never left unrecorded and a
        mark never claims a deletion that did not happen.
        """
        chain = self.chain()
        intent["head"] = chain[-1]["sha256"] if chain else None
        # The mark is measured before anything changes. Its size at recovery
        # is the same: only the timestamps differ, and they are fixed-width.
        _, mark, rows = self._encode("history", files=[], tombstones=self._tombstones(intent))
        pending = self._json(intent)
        # A stop is never refused. Its files have held the room for this mark
        # since enrollment, which is what keeps the cap true; but ending
        # capture does not wait on the accounting being right. A purge draws
        # on the shared reserve and can be refused.
        if intent["op"] != "stop" and len(mark) + len(rows) + len(pending) > self.mark_room():
            raise self._no_mark_room()
        self._write(self.root / "pending.json", pending)
        self._recover()
        return self.chain_entry(-1)

    def _no_mark_room(self) -> RecordFull:
        return RecordFull(
            "the record is full, including the space kept for purge marks, so this purge could not be "
            "marked and was not done. Stopping still works for every enrolled file. To remove frozen "
            f"bytes now, export what you want and delete {self.root}: that removes every frozen copy, "
            "manifest and proof held here, and leaves no mark."
        )

    def chain_entry(self, index: int) -> dict:
        entry = self.chain()[index]
        return {"seq": entry["seq"], "sha256": entry["sha256"], "kind": entry["kind"], "manifest": entry["manifest"]}

    @staticmethod
    def _tombstones(intent: dict) -> tuple:
        if intent["op"] == "stop":
            return tuple(Tombstone(path, "stop") for path in intent["paths"])
        return (Tombstone(intent["path"], "purge_bytes", intent["version"]),)

    def _recover(self) -> None:
        intent = self._read_json("pending.json", None)
        if intent is not None:
            if intent["op"] == "stop":
                self._write_json("enrollment.json",
                                 {"paths": [path for path in self.enrolled() if path not in intent["paths"]]})
            else:
                for digest in intent["delete"]:
                    try:
                        os.unlink(self.root / "blobs" / digest)
                    except FileNotFoundError:
                        pass
                self._sync_dir(self.root / "blobs")
            chain = self.chain()
            # Nothing else can be appended while an intent is outstanding, so
            # an unchanged head means the mark is still owed.
            if (chain[-1]["sha256"] if chain else None) == intent["head"]:
                self._append("history", files=[], tombstones=self._tombstones(intent))
            os.unlink(self.root / "pending.json")
            self._sync_dir(self.root)
        # Rows are written before their manifest. Rows with no manifest are
        # an append that was interrupted between the two: nothing commits to
        # them, so they are dropped like unrecorded bytes.
        chain = self.chain()
        committed = {entry["file"].stem for entry in chain}
        for sidecar in (self.root / "rows").iterdir():
            if sidecar.name.removesuffix(".jsonl") not in committed:
                sidecar.unlink()
        # Bytes no manifest records are custody nobody can see: an observation
        # interrupted between freezing and writing its manifest. Drop them.
        recorded = {row["sha256"] for entry in chain for row in entry["manifest"]["files"]
                    if row["status"] == "present"}
        for blob in (self.root / "blobs").iterdir():
            if blob.name not in recorded:
                blob.unlink()

    # -- the chain ------------------------------------------------------

    def chain(self) -> list[dict]:
        """Every local manifest in order, read back from the exact bytes.

        Each entry's ``manifest`` is the private view: the committed times
        and link, with the rows its entries commit to opened beside them.
        """
        entries = []
        directory = self.root / "chain"
        if not directory.is_dir():
            return entries
        for path in sorted(directory.glob("[0-9]*.json")):
            entries.append(self._entry(path))
        return entries

    def _entry(self, path: Path) -> dict:
        data = path.read_bytes()
        try:
            lines = (self.root / "rows" / f"{path.stem}.jsonl").read_bytes().splitlines(keepends=True)
            kind = json.loads(lines[0])["kind"]
            files, tombstones = open_rows(data, lines[1:])
        except (FileNotFoundError, IndexError, KeyError, ValueError):
            raise WitnessError(f"the private rows of manifest #{int(path.stem)} are missing or do not match it") from None
        committed = json.loads(data)
        manifest = {
            "kind": kind,
            "started_at": committed["started_at"],
            "finished_at": committed["finished_at"],
            "previous_sha256": committed["previous_sha256"],
            "files": sorted(files, key=lambda row: row["path"]),
        }
        if tombstones:
            manifest["tombstones"] = tombstones
        return {
            "seq": int(path.stem),
            "sha256": _sha256(data),
            "kind": kind,
            "day": committed["started_at"][:10],
            "manifest": manifest,
            "rows": lines[1:],
            "file": path,
        }

    def _encode(self, kind: str, *, files: list[FileRecord], tombstones: tuple = (),
                started_at: datetime | None = None) -> tuple[int, bytes, bytes]:
        """The next manifest's number, exact bytes and private rows, without writing them."""
        chain = self.chain()
        finished = self.now()
        encoded = encode_manifest(
            kind=kind,
            started_at=started_at or finished,
            finished_at=finished,
            previous_sha256=chain[-1]["sha256"] if chain else None,
            files=files,
            tombstones=tombstones,
        )
        sidecar = (json.dumps({"kind": kind}) + "\n").encode("ascii") + b"".join(encoded.rows)
        return (chain[-1]["seq"] + 1 if chain else 1), encoded.manifest, sidecar

    def _append(self, kind: str, **fields) -> dict:
        return self._put(kind, *self._encode(kind, **fields))

    def _put(self, kind: str, seq: int, data: bytes, sidecar: bytes) -> dict:
        # The rows first: a manifest is never on disk without what it commits to.
        self._write(self.root / "rows" / f"{seq:06d}.jsonl", sidecar)
        self._write(self.root / "chain" / f"{seq:06d}.json", data)
        entry = self._entry(self.root / "chain" / f"{seq:06d}.json")
        return {"seq": seq, "sha256": entry["sha256"], "kind": kind, "manifest": entry["manifest"]}

    def _frozen_bytes(self) -> int:
        return sum(entry.stat().st_size for entry in (self.root / "blobs").iterdir() if entry.is_file())

    def record_bytes(self) -> int:
        """Everything held that is not file content, at its size on disk."""
        total = 0
        for directory in (self.root / "chain", self.root / "rows", self.root / "proofs"):
            if directory.is_dir():
                total += sum(entry.stat().st_size for entry in directory.iterdir() if entry.is_file())
        return total + sum(self._size(name) for name in
                           ("gaps.jsonl", "submissions.json", "enrollment.json", "pending.json"))

    @staticmethod
    def _stop_hold(paths) -> int:
        """Room kept so that each of these files can be stopped, even one at a time."""
        return sum(STOP_MARK_FRAME_BYTES + 2 * len(json.dumps(path)) for path in paths)

    def _committed(self) -> int:
        """Bytes written, plus the room held for owed proofs and for stopping."""
        # A pending submission keeps its whole hold until its status is saved.
        # If a proof file is already on disk (the status write was
        # interrupted), the file is counted where it lies and only the rest
        # of the hold is added: never both, and never less than the hold,
        # because the next sync may replace that file with a larger proof.
        held = 0
        for item in self.submissions():
            if item["state"] == "pending":
                held += max(0, PROOF_HOLD_BYTES - self._size(f"proofs/{item['digest']}.ots"))
        return self.record_bytes() + self._stop_hold(self.enrolled()) + held

    def capture_room(self) -> int:
        """What observations and submissions may still write."""
        return self.max_record_bytes - self.mark_reserve_bytes - self._committed()

    def mark_room(self) -> int:
        """What a purge mark may still write: capture's room and the reserve."""
        return self.max_record_bytes - self._committed()

    def _observe(self, kind: str, *, paths: list[str] | None = None, also: int = 0) -> dict:
        paths = self.enrolled() if paths is None else paths
        if not paths:
            raise WitnessError("nothing is enrolled")
        started = self.now()
        used = self._frozen_bytes()
        records, gaps, frozen_now = [], [], []
        for path in paths:
            observation = sample_file(self.home, path, max_bytes=MAX_SAMPLE_BYTES)
            if observation.status != "present":
                records.append(FileRecord(path, observation.status))
                continue
            record = FileRecord.present(path, observation.data)
            blob = self.root / "blobs" / record.sha256
            if not blob.exists():
                # Only bytes that were actually frozen are recorded as present.
                if used + len(observation.data) > self.max_frozen_bytes:
                    records.append(FileRecord(path, "unavailable"))
                    gaps.append({"at": started.isoformat(), "path": path, "reason": "frozen-copy budget is full"})
                    continue
                self._write(blob, observation.data)
                frozen_now.append(blob)
                used += len(observation.data)
            records.append(record)
        seq, data, sidecar = self._encode(kind, files=records, started_at=started)
        # The manifest itself records "unavailable"; the note only adds why,
        # and only as many notes as fit under their own cap.
        notes, allowance = b"", MAX_GAP_NOTE_BYTES - self._size("gaps.jsonl")
        for gap in gaps:
            line = (json.dumps(gap, sort_keys=True) + "\n").encode("utf-8")
            if len(notes) + len(line) > allowance:
                break
            notes += line
        # Charged at the size actually written, with room left for this
        # manifest to be submitted and answered with a proof.
        if len(data) + len(sidecar) + len(notes) + also + SUBMISSION_ROW_BYTES + PROOF_HOLD_BYTES > self.capture_room():
            for blob in frozen_now:
                blob.unlink()
            raise RecordFull(
                f"the {self.max_record_bytes // (1024 * 1024)} MiB budget for manifests and proofs has no room "
                "for another observation; none was taken and nothing was changed. Stopping files makes later "
                "manifests smaller but frees nothing already written. Export what you need."
            )
        if notes:
            with open(self.root / "gaps.jsonl", "ab") as handle:
                os.fchmod(handle.fileno(), 0o600)
                handle.write(notes)
                handle.flush()
                os.fsync(handle.fileno())
        result = self._put(kind, seq, data, sidecar)
        result["budget_gaps"] = [gap["path"] for gap in gaps]
        return result

    def observe_today(self) -> dict | None:
        """Take today's observation unless one exists. Never fills an earlier day."""
        with self.lock():
            if not self.enrolled():
                return None
            today = self.now().date().isoformat()
            if any(entry["kind"] in OBSERVATIONS and entry["day"] == today for entry in self.chain()):
                return None
            return self._observe("daily")

    def missed_days(self) -> list[str]:
        """UTC days between the first and the latest observation with none recorded."""
        days = sorted({entry["day"] for entry in self.chain() if entry["kind"] in OBSERVATIONS})
        if not days:
            return []
        seen, cursor, last = set(days), date.fromisoformat(days[0]), date.fromisoformat(days[-1])
        missing = []
        while cursor < last:
            if cursor.isoformat() not in seen:
                missing.append(cursor.isoformat())
            cursor += timedelta(days=1)
        return missing

    # -- frozen copies --------------------------------------------------

    def versions(self, path: str) -> list[str]:
        found = []
        for entry in self.chain():
            for row in entry["manifest"]["files"]:
                if row["path"] == path and row["status"] == "present" and row["sha256"] not in found:
                    found.append(row["sha256"])
        return found

    @staticmethod
    def _revocations(chain: list[dict], extra: tuple | None = None):
        """Which observations a purge has revoked, by position in the chain.

        A purge mark revokes matching observations written before it. An
        observation taken afterwards (the file was enrolled again, say) is a
        new holding and is not touched by an older mark.
        """
        marks = [
            (entry["seq"], row["path"], row.get("version_sha256"))
            for entry in chain
            for row in entry["manifest"].get("tombstones", [])
            if row["action"] == "purge_bytes"
        ]
        if extra:
            marks.append(extra)

        def revoked(seq: int, path: str, digest: str) -> bool:
            return any(mark > seq and marked == path and version in (None, digest)
                       for mark, marked, version in marks)

        return revoked

    def purge(self, path: str, version: str | None = None) -> dict:
        """Revoke the frozen copy of one path, or one version of it, and mark it.

        The private rows stay: they hold the path and the hashes, and the
        manifests commit to their digests, so removing them would break every
        later proof. Bytes that
        another witnessed file still holds stay on disk for that file, but no
        export of the purged path will return them.
        """
        with self.lock():
            versions = self.versions(path)
            if not versions:
                raise WitnessError(f"no frozen copy of {path!r} was ever recorded")
            if version is not None and version not in versions:
                raise WitnessError("that version was never recorded for this path")
            if path in self.enrolled() and version is None:
                raise WitnessError("stop witnessing this file first, or it is frozen again at the next observation")
            chain = self.chain()
            revoked = self._revocations(chain, (chain[-1]["seq"] + 1, path, version))
            still_held = {
                row["sha256"]
                for entry in chain
                for row in entry["manifest"]["files"]
                if row["status"] == "present" and not revoked(entry["seq"], row["path"], row["sha256"])
            }
            targets = [version] if version else versions
            delete = [digest for digest in targets if digest not in still_held]
            on_disk = [digest for digest in delete if (self.root / "blobs" / digest).exists()]
            result = self._carry_out({"op": "purge", "path": path, "version": version, "delete": delete})
            result.update(deleted=on_disk, shared=[digest for digest in targets if digest in still_held])
            # The file as it stands may be the very version just purged.
            result["refreezes"] = path in self.enrolled() and _sha256(
                sample_file(self.home, path, max_bytes=MAX_SAMPLE_BYTES).data or b"") == version
            return result

    def purge_older(self, path: str) -> dict:
        """Revoke every frozen version of one path except the newest one held.

        Works while the file is enrolled. Each version gets its own mark,
        finished before the next begins, and each intent on disk is the same
        single-version purge an earlier runtime wrote: if the image is rolled
        back while one is outstanding, the old code finishes it correctly. A
        run that is interrupted between two marks leaves a true record, and
        running it again does only what is left.
        """
        with self.lock():
            chain = self.chain()
            revoked = self._revocations(chain)
            held = []  # this path's unrevoked versions, newest observation first
            elsewhere = set()
            for entry in reversed(chain):
                for row in entry["manifest"]["files"]:
                    if row["status"] != "present" or revoked(entry["seq"], row["path"], row["sha256"]):
                        continue
                    if row["path"] != path:
                        elsewhere.add(row["sha256"])
                    elif row["sha256"] not in held:
                        held.append(row["sha256"])
            if not held:
                raise WitnessError(f"no frozen copy of {path!r} is held")
            kept, targets = held[0], sorted(held[1:])
            result = {"kept": kept, "marks": [], "deleted": [],
                      "shared": [digest for digest in targets if digest in elsewhere]}
            intents = [{"op": "purge", "path": path, "version": version,
                        "delete": [] if version in elsewhere else [version]} for version in targets]
            # All or nothing on space: the marks add up, and only one intent
            # is on disk at a time. Sizes do not depend on what is in a mark's
            # link or times, so measuring each against today's head is exact.
            written, largest = 0, 0
            for intent in intents:
                _, mark, rows = self._encode("history", files=[], tombstones=self._tombstones(intent))
                written += len(mark) + len(rows)
                largest = max(largest, len(self._json(dict(intent, head=chain[-1]["sha256"]))))
            if intents and written + largest > self.mark_room():
                raise self._no_mark_room()
            for intent in intents:
                on_disk = [digest for digest in intent["delete"] if (self.root / "blobs" / digest).exists()]
                result["marks"].append(self._carry_out(intent)["seq"])
                result["deleted"] += on_disk
            return result

    # -- the house ------------------------------------------------------

    def submissions(self) -> list[dict]:
        return self._read_json("submissions.json", [])

    def sync(self, post) -> dict:
        """Submit the chain head once per UTC day and collect proofs.

        ``post(path, body)`` returns ``(status, parsed_json_or_None)``.
        """
        with self.lock():
            report = {"submitted": None, "proofs": [], "house": "ok"}
            submissions = self.submissions()
            chain = self.chain()
            today = self.now().date().isoformat()
            # A digest the house refused, or gave up on, has no proof coming.
            # If it is still the head (nothing is enrolled any more, say, and
            # it is the stop mark), offer it again on a later day.
            known = {item["digest"] for item in submissions if item["state"] in ("pending", "proof_available")}
            due = chain and chain[-1]["sha256"] not in known and not any(item["day"] == today for item in submissions)
            if due and SUBMISSION_ROW_BYTES + PROOF_HOLD_BYTES > self.capture_room():
                # A digest is only sent when its row and its proof can be kept.
                report["house"] = "record full"
            elif due:
                head = chain[-1]
                status, body = post("/api/v1/resident_witness/entries", {"digest": head["sha256"]})
                if status in (200, 201) and isinstance(body, dict):
                    day = body.get("day")
                    try:
                        day = date.fromisoformat(day).isoformat()
                    except (TypeError, ValueError):
                        day = today
                    item = {"day": day, "digest": head["sha256"], "seq": head["seq"],
                            "state": "pending", "submitted_at": self.now().isoformat()}
                    submissions.append(item)
                    report["submitted"] = item
                elif status == 404:
                    report["house"] = "off"
                elif status == 409:
                    # The house already holds a different digest for today, or
                    # has sealed the day. Record it: today cannot be claimed.
                    submissions.append({"day": today, "digest": head["sha256"], "seq": head["seq"],
                                        "state": "refused", "submitted_at": self.now().isoformat()})
                    report["house"] = "refused"
                else:
                    report["house"] = f"error {status}"
            for item in submissions:
                if item["state"] != "pending":
                    continue
                status, body = post("/api/v1/resident_witness/proofs/lookup", {"digest": item["digest"]})
                if status != 200 or not isinstance(body, dict):
                    if status == 404 and report["house"] == "ok":
                        report["house"] = "off or unknown digest"
                    continue
                if body.get("state") == "proof_available" and isinstance(body.get("proof"), str):
                    try:
                        proof = base64.b64decode(body["proof"], validate=True)
                    except ValueError:
                        continue
                    if not 1 <= len(proof) <= MAX_PROOF_BYTES:
                        continue
                    self._write(self.root / "proofs" / f"{item['digest']}.ots", proof)
                    item["state"] = "proof_available"
                    report["proofs"].append(item["digest"])
                elif body.get("state") == "expired":
                    item["state"] = "expired"
            self._write_json("submissions.json", submissions)
            return report

    # -- reading and export ---------------------------------------------

    def history(self) -> list[dict]:
        by_digest = {item["digest"]: item for item in self.submissions()}
        rows = []
        for entry in self.chain():
            submission = by_digest.get(entry["sha256"])
            rows.append({
                "seq": entry["seq"], "kind": entry["kind"], "day": entry["day"], "sha256": entry["sha256"],
                "at": entry["manifest"]["finished_at"],
                "files": {status: sum(1 for row in entry["manifest"]["files"] if row["status"] == status)
                          for status in ("present", "missing", "unavailable")},
                "tombstones": entry["manifest"].get("tombstones", []),
                "state": submission["state"] if submission else "local",
            })
        # A manifest behind a submitted one is committed through the chain.
        covering = proven = None
        for row in reversed(rows):
            own = row["state"]
            if own == "local" and covering:
                row["state"] = f"covered by #{covering['seq']} ({covering['own']})"
            elif own in ("pending", "expired", "refused") and proven:
                row["state"] = f"{own}; covered by #{proven['seq']} (proof_available)"
            if own in ("pending", "proof_available"):
                covering = {"seq": row["seq"], "own": own}
            if own == "proof_available":
                proven = row
        return rows

    def export(self, seq: int, destination: Path, *, path: str | None = None, include_bytes: bool = False) -> dict:
        """Write one manifest, the chain that carries it to a proof, and the proof.

        Only rows of the requested manifest are disclosed: the one sample of
        ``path`` if it is given, otherwise every row of that manifest. The
        other manifests in the export carry digests only.
        """
        with self.lock():
            chain = self.chain()
            index = next((i for i, entry in enumerate(chain) if entry["seq"] == seq), None)
            if index is None:
                raise WitnessError(f"no manifest #{seq}")
            disclosed = []
            for row in chain[index]["rows"]:
                fields = json.loads(row)
                if path is None or ("status" in fields and fields["path"] == path):
                    disclosed.append((row, fields))
            if not disclosed:
                raise WitnessError(f"manifest #{seq} holds no sample of {path!r}")
            proofs = {item["digest"] for item in self.submissions() if item["state"] == "proof_available"}
            end = next((i for i in range(index, len(chain)) if chain[i]["sha256"] in proofs), None)
            destination = Path(destination)
            destination.mkdir(mode=0o700, parents=True, exist_ok=False)
            segment = chain[index:(end if end is not None else index) + 1]
            for entry in segment:
                self._write(destination / entry["file"].name, entry["file"].read_bytes())
            row_names = []
            for number, (row, _) in enumerate(disclosed, start=1):
                row_names.append(f"{chain[index]['file'].stem}.row-{number}.json")
                self._write(destination / row_names[-1], row)
            proof_name = None
            if end is not None:
                proof_name = segment[-1]["file"].name + ".ots"
                self._write(destination / proof_name,
                            (self.root / "proofs" / f"{segment[-1]['sha256']}.ots").read_bytes())
            copied, absent = [], []
            if include_bytes:
                (destination / "files").mkdir(mode=0o700)
                revoked = self._revocations(chain)
                for _, row in disclosed:
                    if row.get("status") != "present":
                        continue
                    blob = self.root / "blobs" / row["sha256"]
                    # A purged observation stays purged even when the same
                    # bytes are on disk for another file or a later capture.
                    if blob.exists() and not revoked(chain[index]["seq"], row["path"], row["sha256"]):
                        self._write(destination / "files" / row["sha256"], blob.read_bytes())
                        copied.append(row["path"])
                    else:
                        absent.append(row["path"])
            self._write(destination / "README.txt", _readme(segment, row_names, proof_name).encode("utf-8"))
            return {"destination": str(destination), "manifests": [entry["file"].name for entry in segment],
                    "rows": row_names, "proof": proof_name, "bytes_copied": copied, "bytes_absent": absent}


def _readme(segment: list[dict], row_names: list[str], proof_name: str | None) -> str:
    first, last = segment[0]["file"].name, segment[-1]["file"].name
    lines = [
        "souls.house resident file witness: private export",
        "",
        f"{first} is the manifest you asked for: the exact bytes that were committed.",
        "It lists only the SHA-256 of each of its rows. A row is one salted line",
        "naming a path and whether the file was present, missing or unavailable,",
        "with the SHA-256 and size of the bytes that were frozen when present.",
        "",
        f"This export discloses {len(row_names)} of its {len(segment[0]['rows'])} rows. Check each one:",
        "",
    ]
    lines += [f'    sha256sum {name}   # must appear in "entries" in {first}' for name in row_names]
    lines += [
        "",
        "Rows not disclosed are digests only: they show how many rows there were,",
        "not what they said. The same holds for every later manifest here.",
        "",
    ]
    if proof_name is None:
        lines += [
            "There is no proof in this export. Nothing that commits to this manifest",
            "has a proof yet. A pending calendar reply is not Bitcoin evidence.",
        ]
    else:
        lines += [
            f"{proof_name} is a standard OpenTimestamps proof for {last}.",
            "Until it is checked against a Bitcoin block it is only a claim. Two ways:",
            "",
            "1. With the stock OpenTimestamps client and your own Bitcoin node. This",
            "   uses nothing the house wrote or runs:",
            "",
            f"       ots verify {proof_name}",
            "",
            "   'ots upgrade' may be needed first if the calendar had not yet been",
            "   included in a block when the house fetched it.",
            "",
            "2. With Python and no node. Inside a souls.house runtime:",
            "",
            "       soulshouse-witness verify DIR     (DIR is this directory)",
            "",
            "   It checks the manifest links, the disclosed rows and any frozen bytes",
            "   included here, then takes the block header from two public explorers",
            "   that must agree. It does not check this README, the rows that were",
            "   not disclosed, or that nothing was left out. The script was written by",
            "   Chris, a resident, and the house ships it, so running it means",
            "   trusting that copy and those explorers. It is one readable file:",
            "   /usr/local/share/helixkit-agent/resident_witness_verify.py, which the",
            "   resident can hand you to read and run on your own machine:",
            "",
            "       python3 resident_witness_verify.py DIR",
        ]
        if len(segment) > 1:
            lines += [
                "",
                f"The proof is for {last}, not directly for {first}. The link is the chain:",
                "each manifest's previous_sha256 is the SHA-256 of the file before it.",
                "Check every step, for example:",
                "",
            ]
            for earlier, later in zip(segment, segment[1:]):
                lines.append(f"    sha256sum {earlier['file'].name}   # must equal previous_sha256 in {later['file'].name}")
    lines += [
        "",
        "What this shows: these bytes existed no later than the Bitcoin block the",
        "proof resolves to. It does not show who wrote them, that nothing changed",
        "between two observations, or that anyone consented to anything.",
        "",
    ]
    return "\n".join(lines)
