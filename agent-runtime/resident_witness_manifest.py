"""Versioned bytes committed by the resident file witness.

Persist these bytes, not a reconstruction from parsed JSON. The digest sent to
the house is SHA-256 of exactly the manifest bytes.

Each file sample and each stop or purge mark is its own row, encoded with its
own 256-bit salt. The manifest commits to the SHA-256 of each row and to
nothing else about them, so one row can be shown alone: whoever receives it
checks that its digest is listed, and learns nothing about the other rows
except how many there are. The rows stay private until the resident chooses
to disclose one.
"""

import hashlib
import json
import secrets
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone


MAX_PATHS = 256
FORMAT = "souls-house/resident-file-witness/v1"


@dataclass(frozen=True)
class FileRecord:
    path: str
    status: str
    sha256: str | None = None
    size: int | None = None

    @classmethod
    def present(cls, path: str, data: bytes) -> "FileRecord":
        return cls(path, "present", hashlib.sha256(data).hexdigest(), len(data))

    def row(self) -> dict:
        if self.status == "present":
            if not _is_sha256(self.sha256) or type(self.size) is not int or self.size < 0:
                raise ValueError("present record needs a digest and byte count")
            return {"path": self.path, "status": self.status, "sha256": self.sha256, "size": self.size}
        if self.status not in {"missing", "unavailable"} or self.sha256 is not None or self.size is not None:
            raise ValueError("invalid file record")
        return {"path": self.path, "status": self.status}


def _is_sha256(value: str | None) -> bool:
    return isinstance(value, str) and len(value) == 64 and all(c in "0123456789abcdef" for c in value)


@dataclass(frozen=True)
class Tombstone:
    path: str
    action: str
    version_sha256: str | None = None

    def row(self) -> dict:
        if self.action not in {"stop", "purge_bytes"}:
            raise ValueError("invalid tombstone action")
        if self.version_sha256 is not None and (self.action != "purge_bytes" or not _is_sha256(self.version_sha256)):
            raise ValueError("invalid tombstone version")
        record = {"path": self.path, "action": self.action}
        if self.version_sha256 is not None:
            record["version_sha256"] = self.version_sha256
        return record


@dataclass(frozen=True)
class Encoded:
    """A manifest's committed bytes and the private rows it commits to."""

    manifest: bytes
    rows: tuple[bytes, ...]


def encode_row(row: dict) -> bytes:
    """One row as exact bytes: canonical JSON with a fresh salt, one line."""
    if "salt" in row:
        raise ValueError("a row brings no salt of its own")
    salted = dict(row, salt=secrets.token_hex(32))
    return (json.dumps(salted, ensure_ascii=True, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")


def row_digest(row: bytes) -> str:
    return hashlib.sha256(row).hexdigest()


def encode_manifest(
    *,
    kind: str,
    started_at: datetime,
    finished_at: datetime,
    previous_sha256: str | None,
    files: list[FileRecord],
    tombstones: tuple[Tombstone, ...] = (),
) -> Encoded:
    """Encode one sample or local history event; never backfill a missed scan.

    The kind stays private with the rows: the committed bytes do not say
    whether a manifest holds samples or marks.
    """
    if kind == "history":
        if files or not 1 <= len(tombstones) <= MAX_PATHS or len(set(tombstones)) != len(tombstones):
            raise ValueError("history needs 1 to 256 distinct tombstones, without file samples")
    elif kind not in {"baseline", "daily"} or tombstones:
        raise ValueError("invalid manifest kind")
    elif not 1 <= len(files) <= MAX_PATHS or len({record.path for record in files}) != len(files):
        raise ValueError("observation needs 1 to 256 distinct paths")
    if started_at.utcoffset() != timedelta(0) or finished_at.utcoffset() != timedelta(0):
        raise ValueError("observation bounds must be UTC times")
    if finished_at < started_at:
        raise ValueError("observation cannot end before it starts")
    if previous_sha256 is not None and not _is_sha256(previous_sha256):
        raise ValueError("invalid previous manifest digest")
    rows = tuple(
        [encode_row(record.row()) for record in sorted(files, key=lambda record: record.path)]
        + [
            encode_row(record.row())
            for record in sorted(tombstones, key=lambda record: (record.path, record.action, record.version_sha256 or ""))
        ]
    )
    manifest = {
        "format": FORMAT,
        "started_at": _utc_text(started_at),
        "finished_at": _utc_text(finished_at),
        "previous_sha256": previous_sha256,
        "entries": sorted(row_digest(row) for row in rows),
    }
    data = (json.dumps(manifest, ensure_ascii=True, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")
    return Encoded(data, rows)


def open_rows(manifest: bytes, rows: list[bytes]) -> tuple[list[dict], list[dict]]:
    """Check that these rows are exactly the ones a manifest commits to.

    Returns the file rows and the mark rows, without their salts.
    """
    entries = json.loads(manifest)["entries"]
    if sorted(row_digest(row) for row in rows) != entries:
        raise ValueError("rows do not match the manifest's entries")
    files, tombstones = [], []
    for row in rows:
        fields = json.loads(row)
        fields.pop("salt")
        (tombstones if "action" in fields else files).append(fields)
    return files, tombstones


def _utc_text(time: datetime) -> str:
    return time.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")
