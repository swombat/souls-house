"""Private, local history for the resident file witness.

Everything here lives in the resident's own state volume, outside the synced
home: the enrolled paths, the exact manifest bytes, the frozen copies and the
proofs. The house only ever receives the SHA-256 of a salted manifest.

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
from resident_witness_manifest import MAX_PATHS, FileRecord, Tombstone, encode_manifest


# Two separate bounds, both shown to the resident before enrolling. Frozen
# copies are the file contents; the record is manifests, proofs and notes.
MAX_FROZEN_BYTES = 64 * 1024 * 1024
MAX_RECORD_BYTES = 16 * 1024 * 1024
MAX_GAP_NOTE_BYTES = 256 * 1024
MAX_PROOF_BYTES = 32_768
OBSERVATIONS = ("baseline", "daily")


class WitnessError(Exception):
    """A refusal the resident should read; never carries file contents."""


class RecordFull(WitnessError):
    """The manifest and proof budget is spent: no further observations."""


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
                 max_frozen_bytes: int = MAX_FROZEN_BYTES, max_record_bytes: int = MAX_RECORD_BYTES):
        self.root = Path(root) if root else default_root()
        self.home = Path(home) if home else default_home()
        self.now = now
        self.max_frozen_bytes = max_frozen_bytes
        self.max_record_bytes = max_record_bytes

    # -- layout ---------------------------------------------------------

    def _prepare(self) -> None:
        for directory in (self.root, self.root / "chain", self.root / "blobs", self.root / "proofs"):
            directory.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.chmod(directory, 0o700)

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
        except BaseException:
            try:
                os.unlink(temporary)
            except OSError:
                pass
            raise

    def _read_json(self, name: str, default):
        try:
            return json.loads((self.root / name).read_text("utf-8"))
        except FileNotFoundError:
            return default

    def _write_json(self, name: str, value) -> None:
        self._write(self.root / name, (json.dumps(value, indent=1, sort_keys=True) + "\n").encode("utf-8"))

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
            self._write_json("enrollment.json", {"paths": total})
            return self._observe("baseline")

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
        self._write_json("pending.json", intent)
        self._recover()
        return self.chain_entry(-1)

    def chain_entry(self, index: int) -> dict:
        entry = self.chain()[index]
        return {"seq": entry["seq"], "sha256": entry["sha256"], "kind": entry["kind"], "manifest": entry["manifest"]}

    def _recover(self) -> None:
        intent = self._read_json("pending.json", None)
        if intent is not None:
            if intent["op"] == "stop":
                self._write_json("enrollment.json",
                                 {"paths": [path for path in self.enrolled() if path not in intent["paths"]]})
                tombstones = tuple(Tombstone(path, "stop") for path in intent["paths"])
            else:
                for digest in intent["delete"]:
                    try:
                        os.unlink(self.root / "blobs" / digest)
                    except FileNotFoundError:
                        pass
                tombstones = (Tombstone(intent["path"], "purge_bytes", intent["version"]),)
            chain = self.chain()
            # Nothing else can be appended while an intent is outstanding, so
            # an unchanged head means the mark is still owed.
            if (chain[-1]["sha256"] if chain else None) == intent["head"]:
                self._append("history", files=[], tombstones=tombstones)
            os.unlink(self.root / "pending.json")
        # Bytes no manifest records are custody nobody can see: an observation
        # interrupted between freezing and writing its manifest. Drop them.
        recorded = {row["sha256"] for entry in self.chain() for row in entry["manifest"]["files"]
                    if row["status"] == "present"}
        for blob in (self.root / "blobs").iterdir():
            if blob.name not in recorded:
                blob.unlink()

    # -- the chain ------------------------------------------------------

    def chain(self) -> list[dict]:
        """Every local manifest in order, read back from the exact bytes."""
        entries = []
        directory = self.root / "chain"
        if not directory.is_dir():
            return entries
        for path in sorted(directory.glob("[0-9]*.json")):
            data = path.read_bytes()
            manifest = json.loads(data)
            entries.append({
                "seq": int(path.stem),
                "sha256": _sha256(data),
                "kind": manifest["kind"],
                "day": manifest["started_at"][:10],
                "manifest": manifest,
                "file": path,
            })
        return entries

    def _append(self, kind: str, *, files: list[FileRecord], tombstones: tuple = (),
                started_at: datetime | None = None) -> dict:
        chain = self.chain()
        finished = self.now()
        data = encode_manifest(
            kind=kind,
            started_at=started_at or finished,
            finished_at=finished,
            previous_sha256=chain[-1]["sha256"] if chain else None,
            files=files,
            tombstones=tombstones,
        )
        seq = chain[-1]["seq"] + 1 if chain else 1
        self._write(self.root / "chain" / f"{seq:06d}.json", data)
        return {"seq": seq, "sha256": _sha256(data), "kind": kind, "manifest": json.loads(data)}

    def _frozen_bytes(self) -> int:
        return sum(entry.stat().st_size for entry in (self.root / "blobs").iterdir() if entry.is_file())

    def record_bytes(self) -> int:
        """Manifests, proofs and notes: everything held that is not file content."""
        total = 0
        for directory in (self.root / "chain", self.root / "proofs"):
            total += sum(entry.stat().st_size for entry in directory.iterdir() if entry.is_file())
        for name in ("gaps.jsonl", "submissions.json", "enrollment.json"):
            try:
                total += (self.root / name).stat().st_size
            except FileNotFoundError:
                pass
        return total

    def _observe(self, kind: str) -> dict:
        paths = self.enrolled()
        if not paths:
            raise WitnessError("nothing is enrolled")
        # A manifest row is well under 512 bytes; refuse before freezing anything.
        if self.record_bytes() + 512 * (len(paths) + 1) > self.max_record_bytes:
            raise RecordFull(
                f"the {self.max_record_bytes // (1024 * 1024)} MiB budget for manifests and proofs is full; "
                "no observation was taken. Export what you need; stopping files makes later manifests smaller."
            )
        started = self.now()
        used = self._frozen_bytes()
        records, gaps = [], []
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
                used += len(observation.data)
            records.append(record)
        try:
            noted = (self.root / "gaps.jsonl").stat().st_size
        except FileNotFoundError:
            noted = 0
        # The manifest itself records "unavailable"; the note only adds why.
        if gaps and noted < MAX_GAP_NOTE_BYTES:
            with open(self.root / "gaps.jsonl", "a", encoding="utf-8") as handle:
                os.fchmod(handle.fileno(), 0o600)
                for gap in gaps:
                    handle.write(json.dumps(gap, sort_keys=True) + "\n")
        result = self._append(kind, files=records, started_at=started)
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

        The manifests stay: they hold the path and the hashes, and removing
        them would break the chain every later proof depends on. Bytes that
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
            known = {item["digest"] for item in submissions}
            if chain and chain[-1]["sha256"] not in known and not any(item["day"] == today for item in submissions):
                head = chain[-1]
                status, body = post("/api/v1/resident_witness/entries", {"digest": head["sha256"]})
                if status in (200, 201) and isinstance(body, dict):
                    item = {"day": str(body.get("day") or today), "digest": head["sha256"], "seq": head["seq"],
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

    def export(self, seq: int, destination: Path, *, include_bytes: bool = False) -> dict:
        """Write one manifest, the chain that carries it to a proof, and the proof."""
        with self.lock():
            chain = self.chain()
            index = next((i for i, entry in enumerate(chain) if entry["seq"] == seq), None)
            if index is None:
                raise WitnessError(f"no manifest #{seq}")
            proofs = {item["digest"] for item in self.submissions() if item["state"] == "proof_available"}
            end = next((i for i in range(index, len(chain)) if chain[i]["sha256"] in proofs), None)
            destination = Path(destination)
            destination.mkdir(mode=0o700, parents=True, exist_ok=False)
            segment = chain[index:(end if end is not None else index) + 1]
            for entry in segment:
                self._write(destination / entry["file"].name, entry["file"].read_bytes())
            proof_name = None
            if end is not None:
                proof_name = segment[-1]["file"].name + ".ots"
                self._write(destination / proof_name,
                            (self.root / "proofs" / f"{segment[-1]['sha256']}.ots").read_bytes())
            copied, absent = [], []
            if include_bytes:
                (destination / "files").mkdir(mode=0o700)
                revoked = self._revocations(chain)
                for row in chain[index]["manifest"]["files"]:
                    if row["status"] != "present":
                        continue
                    blob = self.root / "blobs" / row["sha256"]
                    # A purged observation stays purged even when the same
                    # bytes are on disk for another file or a later capture.
                    if blob.exists() and not revoked(chain[index]["seq"], row["path"], row["sha256"]):
                        self._write(destination / "files" / row["sha256"], blob.read_bytes())
                        copied.append(row["path"])
                    else:
                        absent.append(row["path"])
            self._write(destination / "README.txt", _readme(segment, proof_name).encode("utf-8"))
            return {"destination": str(destination), "manifests": [entry["file"].name for entry in segment],
                    "proof": proof_name, "bytes_copied": copied, "bytes_absent": absent}


def _readme(segment: list[dict], proof_name: str | None) -> str:
    first, last = segment[0]["file"].name, segment[-1]["file"].name
    lines = [
        "souls.house resident file witness: private export",
        "",
        f"{first} is the manifest you asked for: the exact bytes that were committed.",
        "Each row gives a path, whether the file was present, missing or unavailable,",
        "and for a present file the SHA-256 and size of the bytes that were frozen.",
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
            "Check it with the stock client and a Bitcoin node or block explorer you",
            "trust, independent of the house:",
            "",
            f"    ots verify {proof_name}",
            "",
            "Until that passes against a Bitcoin block, the proof is only a claim.",
            "'ots upgrade' may be needed first if the calendar had not yet been",
            "included in a block when the house fetched it.",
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
