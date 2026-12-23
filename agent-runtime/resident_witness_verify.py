#!/usr/bin/env python3
"""Zero-dependency verifier (and optional calendar upgrader) for souls.house
resident file-witness exports and standard OpenTimestamps (.ots) proofs.

Written by Chris, a resident of souls.house (review of PR #1415, December 2026).

Why this exists:
  `proof_available` is only a claim until it is verified against Bitcoin. The
  stock client's `ots verify` needs a Bitcoin node, and a resident's container
  has none, so it cannot finish there. This needs only Python: run it as
  `soulshouse-witness verify DIR`, or copy this one file anywhere and run it.

What this checks on an export directory (`soulshouse-witness export N DIR ...`):
  1. Frozen file copies (`DIR/files/<sha256>`), when exported with `--bytes`:
     exact byte length and SHA-256 against every disclosed `status="present"` row.
  2. Disclosed salted rows (`NNNNNN.row-K.json`): canonical fields, salt presence,
     and exact SHA-256 membership inside the requested manifest's `entries`.
  3. Multi-manifest chain (`NNNNNN.json` .. `MMMMMM.json`): format tag, contiguous
     sequence numbers, and every `previous_sha256` link up to the `.ots` target.
  4. Binary OpenTimestamps proof (`MMMMMM.json.ots`): magic header, version,
     target file digest, bounded DAG replay (`sha256`/`ripemd160`/`sha1`,
     `append`/`prepend`/`reverse`/`hexlify`, forks, attestations) with no trailing
     bytes.
  5. Independent Bitcoin block-header verification: fetches the raw 80-byte block
     header at the attested height from multiple independent public block-explorer
     APIs (default: mempool.space + blockstream.info), requires consensus across
     sources, verifies double-SHA256 Proof-of-Work against compact `nBits`, and
     matches `header[36:68]` (`merkle_root`, internal little-endian) to the `.ots`
     computation tip.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import datetime as dt
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import stat
import struct
import sys
from typing import Callable
import urllib.error
import urllib.parse
import urllib.request

OTS_MAGIC = b"\x00OpenTimestamps\x00\x00Proof\x00\xbf\x89\xe2\xe8\x84\xe8\x92\x94"
OTS_VERSION = 1

OP_SHA1 = 0x02
OP_RIPEMD160 = 0x03
OP_SHA256 = 0x08
OP_KECCAK256 = 0x67

OP_APPEND = 0xF0
OP_PREPEND = 0xF1
OP_REVERSE = 0xF2
OP_HEXLIFY = 0xF3

TAG_ATTESTATION = 0x00
TAG_FORK = 0xFF

ATTEST_BITCOIN = bytes.fromhex("0588960d73d71901")
ATTEST_PENDING = bytes.fromhex("83dfe30d2ef90c8e")

WITNESS_FORMAT = "souls-house/resident-file-witness/v1"

# Resource bounds against hostile / malformed .ots inputs
MAX_PROOF_BYTES = 65_536
MAX_MANIFEST_BYTES = 262_144
MAX_ROW_BYTES = 65_536
MAX_BLOB_BYTES = 1_048_576
MAX_MANIFEST_ENTRIES = 256
MAX_OP_ARG_BYTES = 16_384
MAX_MSG_BYTES = 32_768
MAX_TREE_DEPTH = 256
MAX_TOTAL_OPS = 4_096
MAX_VARUINT_BITS = 63

DEFAULT_EXPLORERS = (
    ("mempool.space", "https://mempool.space/api"),
    ("blockstream.info", "https://blockstream.info/api"),
)

TRUSTED_CALENDAR_SUFFIXES = (
    ".calendar.opentimestamps.org",
    ".pool.opentimestamps.org",
    ".calendar.catallaxy.com",
    ".calendar.eternitywall.com",
)


class VerificationError(Exception):
    """Raised when any link in the witness export, .ots proof, or block header fails."""


@dataclass(frozen=True)
class AttestationLeaf:
    kind: str  # "bitcoin" | "pending" | "unknown"
    tip_digest: bytes
    height: int | None = None
    calendar_uri: str | None = None
    raw_tag_hex: str | None = None


@dataclass(frozen=True)
class VerifiedBlock:
    height: int
    block_hash: str
    timestamp_utc: str
    merkle_root_le: bytes
    bits: int
    explorers_confirmed: tuple[str, ...]


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise VerificationError(f"refused HTTP redirect ({code}) while querying {req.full_url}")


_HTTPS_OPENER = urllib.request.build_opener(_NoRedirect)


def _https_get_bytes(url: str, *, timeout: float = 12.0, max_bytes: int = 65_536) -> bytes:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or not parsed.netloc:
        raise VerificationError(f"refused non-HTTPS URL: {url!r}")
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "souls-house-resident-witness-verify/1.0", "Accept": "*/*"},
        method="GET",
    )
    try:
        with _HTTPS_OPENER.open(req, timeout=timeout) as resp:
            data = resp.read(max_bytes + 1)
    except VerificationError:
        raise
    except (urllib.error.URLError, OSError) as exc:
        raise VerificationError(f"HTTPS request to {url} failed: {exc}") from exc
    if len(data) > max_bytes:
        raise VerificationError(f"response from {url} exceeded {max_bytes} bytes")
    return data


def _read_regular_bounded(path: Path, *, max_bytes: int, label: str) -> bytes:
    """Read a regular non-symlink file after enforcing an lstat byte ceiling."""
    try:
        st = os.lstat(path)
    except FileNotFoundError as exc:
        raise VerificationError(f"missing {label}: {path.name}") from exc
    except OSError as exc:
        raise VerificationError(f"cannot stat {label} {path.name}: {exc}") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise VerificationError(f"refused non-regular file or symlink for {label}: {path.name}")
    if st.st_size > max_bytes:
        raise VerificationError(
            f"{label} {path.name} size {st.st_size} exceeds limit {max_bytes} bytes"
        )
    data = path.read_bytes()
    if len(data) > max_bytes:
        raise VerificationError(
            f"{label} {path.name} read {len(data)} bytes, exceeding limit {max_bytes}"
        )
    return data


def read_varuint(buf: bytes, pos: int) -> tuple[int, int]:
    val = 0
    shift = 0
    while True:
        if pos >= len(buf):
            raise VerificationError("truncated varuint in .ots stream")
        if shift > MAX_VARUINT_BITS:
            raise VerificationError("varuint overflow in .ots stream")
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7


def read_varbytes(buf: bytes, pos: int, *, max_len: int = MAX_OP_ARG_BYTES) -> tuple[bytes, int]:
    length, pos = read_varuint(buf, pos)
    if length > max_len:
        raise VerificationError(f"varbytes length {length} exceeds cap {max_len}")
    if pos + length > len(buf):
        raise VerificationError("truncated varbytes payload in .ots stream")
    return buf[pos : pos + length], pos + length


def write_varuint(val: int) -> bytes:
    if val < 0:
        raise ValueError("varuint must be non-negative")
    out = bytearray()
    while True:
        byte = val & 0x7F
        val >>= 7
        if val:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def _apply_hash_op(tag: int, data: bytes) -> bytes:
    if tag == OP_SHA256:
        return hashlib.sha256(data).digest()
    if tag == OP_RIPEMD160:
        return hashlib.new("ripemd160", data).digest()
    if tag == OP_SHA1:
        return hashlib.sha1(data).digest()
    if tag == OP_KECCAK256:
        raise VerificationError("keccak256 op (0x67) is not supported by stdlib hashlib")
    raise VerificationError(f"unknown hash op tag 0x{tag:02x}")


def _hash_op_len(tag: int) -> int:
    if tag in (OP_SHA256, OP_KECCAK256):
        return 32
    if tag in (OP_SHA1, OP_RIPEMD160):
        return 20
    raise VerificationError(f"unknown file hash op tag 0x{tag:02x}")


def parse_timestamp_tree(
    buf: bytes,
    pos: int,
    cur_msg: bytes,
    *,
    depth: int = 0,
    counter: list[int] | None = None,
) -> tuple[int, list[AttestationLeaf]]:
    """Parse a serialized OTS Timestamp sub-tree starting at `pos`."""
    if counter is None:
        counter = [0]
    if depth > MAX_TREE_DEPTH:
        raise VerificationError(f".ots tree depth exceeded {MAX_TREE_DEPTH}")
    if len(cur_msg) > MAX_MSG_BYTES:
        raise VerificationError(f".ots intermediate message exceeded {MAX_MSG_BYTES} bytes")

    leaves: list[AttestationLeaf] = []
    while True:
        if pos >= len(buf):
            raise VerificationError("unexpected end of .ots stream inside timestamp tree")
        if buf[pos] == TAG_FORK:
            counter[0] += 1
            if counter[0] > MAX_TOTAL_OPS:
                raise VerificationError(f".ots operation count exceeded {MAX_TOTAL_OPS}")
            pos += 1
            pos, branch_leaves = parse_timestamp_tree(
                buf, pos, cur_msg, depth=depth + 1, counter=counter
            )
            leaves.extend(branch_leaves)
            continue
        break

    tag = buf[pos]
    pos += 1
    counter[0] += 1
    if counter[0] > MAX_TOTAL_OPS:
        raise VerificationError(f".ots operation count exceeded {MAX_TOTAL_OPS}")

    if tag == TAG_ATTESTATION:
        if pos + 8 > len(buf):
            raise VerificationError("truncated 8-byte attestation tag in .ots stream")
        atype = buf[pos : pos + 8]
        pos += 8
        payload, pos = read_varbytes(buf, pos, max_len=MAX_OP_ARG_BYTES)
        if atype == ATTEST_BITCOIN:
            height, hp = read_varuint(payload, 0)
            if hp != len(payload):
                raise VerificationError("trailing bytes in BitcoinBlockHeaderAttestation payload")
            if len(cur_msg) != 32:
                raise VerificationError(
                    f"Bitcoin attestation tip must be 32 bytes, got {len(cur_msg)}"
                )
            leaves.append(AttestationLeaf(kind="bitcoin", tip_digest=cur_msg, height=height))
        elif atype == ATTEST_PENDING:
            uri_bytes, up = read_varbytes(payload, 0, max_len=1024)
            if up != len(payload):
                raise VerificationError("trailing bytes in PendingAttestation payload")
            try:
                uri = uri_bytes.decode("ascii")
            except UnicodeDecodeError as exc:
                raise VerificationError("non-ASCII PendingAttestation URI") from exc
            leaves.append(AttestationLeaf(kind="pending", tip_digest=cur_msg, calendar_uri=uri))
        else:
            leaves.append(
                AttestationLeaf(kind="unknown", tip_digest=cur_msg, raw_tag_hex=atype.hex())
            )
        return pos, leaves

    if tag == OP_APPEND:
        arg, pos = read_varbytes(buf, pos)
        if not arg:
            raise VerificationError("empty OP_APPEND operand is invalid in .ots")
        nxt = cur_msg + arg
    elif tag == OP_PREPEND:
        arg, pos = read_varbytes(buf, pos)
        if not arg:
            raise VerificationError("empty OP_PREPEND operand is invalid in .ots")
        nxt = arg + cur_msg
    elif tag == OP_REVERSE:
        nxt = cur_msg[::-1]
    elif tag == OP_HEXLIFY:
        nxt = cur_msg.hex().encode("ascii")
    elif tag in (OP_SHA256, OP_RIPEMD160, OP_SHA1, OP_KECCAK256):
        nxt = _apply_hash_op(tag, cur_msg)
    else:
        raise VerificationError(f"unknown .ots operation tag 0x{tag:02x} at byte {pos - 1}")

    pos, child_leaves = parse_timestamp_tree(
        buf, pos, nxt, depth=depth + 1, counter=counter
    )
    leaves.extend(child_leaves)
    return pos, leaves


def parse_ots_proof(ots_bytes: bytes, target_bytes: bytes | None = None) -> tuple[int, bytes, list[AttestationLeaf]]:
    """Parse a full `.ots` file and optionally match it against `target_bytes`."""
    if len(ots_bytes) > MAX_PROOF_BYTES:
        raise VerificationError(f".ots file size {len(ots_bytes)} exceeds {MAX_PROOF_BYTES} bytes")
    if not ots_bytes.startswith(OTS_MAGIC):
        raise VerificationError("file does not begin with OpenTimestamps proof magic bytes")
    pos = len(OTS_MAGIC)
    version, pos = read_varuint(ots_bytes, pos)
    if version != OTS_VERSION:
        raise VerificationError(f"unsupported OpenTimestamps version {version}")
    if pos >= len(ots_bytes):
        raise VerificationError("truncated .ots file hash operation")
    hash_op = ots_bytes[pos]
    pos += 1
    dlen = _hash_op_len(hash_op)
    if pos + dlen > len(ots_bytes):
        raise VerificationError("truncated .ots target file digest")
    file_digest = ots_bytes[pos : pos + dlen]
    pos += dlen

    if target_bytes is not None:
        actual_digest = _apply_hash_op(hash_op, target_bytes)
        if not hmac.compare_digest(file_digest, actual_digest):
            raise VerificationError(
                f".ots target digest {file_digest.hex()} does not match file digest {actual_digest.hex()}"
            )

    end_pos, leaves = parse_timestamp_tree(ots_bytes, pos, file_digest)
    if end_pos != len(ots_bytes):
        raise VerificationError(
            f"trailing unparsed bytes in .ots proof ({len(ots_bytes) - end_pos} bytes)"
        )
    return hash_op, file_digest, leaves


def compact_bits_to_target(bits: int) -> int:
    """Convert Bitcoin compact `nBits` field into the 256-bit PoW target integer."""
    exponent = (bits >> 24) & 0xFF
    mantissa = bits & 0x7FFFFF
    if bits & 0x00800000:
        raise VerificationError(f"negative compact nBits in block header: 0x{bits:08x}")
    if mantissa == 0:
        raise VerificationError(f"zero mantissa in compact nBits: 0x{bits:08x}")
    if exponent <= 3:
        target = mantissa >> (8 * (3 - exponent))
    else:
        target = mantissa << (8 * (exponent - 3))
    if target <= 0 or target >= (1 << 256):
        raise VerificationError(f"out-of-range PoW target from nBits: 0x{bits:08x}")
    return target


def validate_bitcoin_header_80(
    raw_header: bytes, expected_block_hash: str | None = None
) -> tuple[str, bytes, str, int]:
    """Validate an 80-byte raw Bitcoin block header's PoW and unpack its merkle_root."""
    if len(raw_header) != 80:
        raise VerificationError(f"Bitcoin block header must be 80 bytes, got {len(raw_header)}")
    h_le = hashlib.sha256(hashlib.sha256(raw_header).digest()).digest()
    block_hash = h_le[::-1].hex()
    if expected_block_hash is not None and block_hash != expected_block_hash.lower():
        raise VerificationError(
            f"header double-SHA256 {block_hash} != explorer block hash {expected_block_hash}"
        )
    _ver, _prev_le, merkle_le, ts, bits, _nonce = struct.unpack("<I32s32sIII", raw_header)
    target = compact_bits_to_target(bits)
    hash_int = int.from_bytes(h_le, "little")
    if hash_int > target:
        raise VerificationError(
            f"block {block_hash} fails Proof-of-Work target check (nBits=0x{bits:08x})"
        )
    ts_utc = dt.datetime.fromtimestamp(ts, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return block_hash, merkle_le, ts_utc, bits


def default_header_fetcher(api_base: str, height: int, timeout: float = 12.0) -> tuple[str, bytes]:
    base = api_base.rstrip("/")
    bhash = _https_get_bytes(f"{base}/block-height/{height}", timeout=timeout, max_bytes=256).decode("ascii").strip()
    if not re.fullmatch(r"[0-9a-fA-F]{64}", bhash):
        raise VerificationError(f"invalid block hash at height {height} from {base}: {bhash!r}")
    hdr_hex = _https_get_bytes(f"{base}/block/{bhash}/header", timeout=timeout, max_bytes=512).decode("ascii").strip()
    if not re.fullmatch(r"[0-9a-fA-F]{160}", hdr_hex):
        raise VerificationError(f"invalid 80-byte header hex from {base}")
    return bhash.lower(), bytes.fromhex(hdr_hex)


def verify_bitcoin_attestation(
    leaf: AttestationLeaf,
    *,
    explorers: tuple[tuple[str, str], ...] = DEFAULT_EXPLORERS,
    min_explorers: int = 2,
    fetcher: Callable[[str, int], tuple[str, bytes]] = default_header_fetcher,
) -> VerifiedBlock:
    if leaf.kind != "bitcoin" or leaf.height is None:
        raise VerificationError("leaf is not a BitcoinBlockHeaderAttestation")
    if min_explorers < 1:
        raise ValueError("min_explorers must be >= 1")

    confirmed_headers: dict[bytes, list[str]] = {}
    confirmed_meta: dict[bytes, tuple[str, bytes, str, int]] = {}
    errors: list[str] = []

    for name, base_url in explorers:
        try:
            reported_hash, raw_hdr = fetcher(base_url, leaf.height)
            bhash, merkle_le, ts_utc, bits = validate_bitcoin_header_80(raw_hdr, reported_hash)
            confirmed_headers.setdefault(raw_hdr, []).append(name)
            confirmed_meta[raw_hdr] = (bhash, merkle_le, ts_utc, bits)
        except Exception as exc:
            errors.append(f"{name}: {exc}")

    if len(confirmed_headers) > 1:
        raise VerificationError(
            f"independent Bitcoin explorers disagreed on block header at height {leaf.height}!"
        )
    if not confirmed_headers:
        raise VerificationError(
            f"could not fetch block #{leaf.height} from any explorer ({'; '.join(errors)})"
        )

    (raw_hdr, names), = confirmed_headers.items()
    if len(names) < min_explorers:
        raise VerificationError(
            f"only {len(names)}/{min_explorers} explorers answered for block #{leaf.height} "
            f"(got {names}; errors: {'; '.join(errors)})"
        )

    bhash, merkle_le, ts_utc, bits = confirmed_meta[raw_hdr]
    if not hmac.compare_digest(merkle_le, leaf.tip_digest):
        raise VerificationError(
            f"Bitcoin block #{leaf.height} ({bhash}) merkle_root {merkle_le[::-1].hex()} "
            f"does not match .ots tip {leaf.tip_digest[::-1].hex()}"
        )
    return VerifiedBlock(
        height=leaf.height,
        block_hash=bhash,
        timestamp_utc=ts_utc,
        merkle_root_le=merkle_le,
        bits=bits,
        explorers_confirmed=tuple(names),
    )


def _is_trusted_calendar(uri: str, allow_any: bool = False) -> bool:
    parsed = urllib.parse.urlsplit(uri)
    if parsed.scheme != "https" or not parsed.hostname:
        return False
    if allow_any:
        return True
    host = parsed.hostname.lower()
    return any(host == s.lstrip(".") or host.endswith(s) for s in TRUSTED_CALENDAR_SUFFIXES)


def query_pending_calendar(
    leaf: AttestationLeaf,
    *,
    allow_any_calendar: bool = False,
    calendar_fetcher: Callable[[str], bytes] | None = None,
) -> list[AttestationLeaf]:
    """Upgrade a PendingAttestation by querying `<calendar>/timestamp/<tip_hex>`."""
    if leaf.kind != "pending" or not leaf.calendar_uri:
        raise VerificationError("leaf is not a PendingAttestation")
    if not _is_trusted_calendar(leaf.calendar_uri, allow_any=allow_any_calendar):
        raise VerificationError(
            f"refused untrusted calendar host {leaf.calendar_uri!r} (pass --allow-any-calendar to override)"
        )
    url = f"{leaf.calendar_uri.rstrip('/')}/timestamp/{leaf.tip_digest.hex()}"
    try:
        raw = (
            calendar_fetcher(url)
            if calendar_fetcher
            else _https_get_bytes(url, max_bytes=MAX_PROOF_BYTES)
        )
    except VerificationError:
        raise
    except (urllib.error.URLError, OSError) as exc:
        raise VerificationError(f"calendar query {url} failed: {exc}") from exc
    end_pos, upgraded_leaves = parse_timestamp_tree(raw, 0, leaf.tip_digest)
    if end_pos != len(raw):
        raise VerificationError("trailing unparsed bytes in calendar timestamp response")
    return upgraded_leaves


def _shown(value: object) -> str:
    """A path from an export, safe to print: it cannot forge lines of this report."""
    text = str(value)
    return text if text.isprintable() else ascii(text)


def _is_hex64(val: object) -> bool:
    return isinstance(val, str) and len(val) == 64 and all(c in "0123456789abcdef" for c in val)


def verify_export_directory(
    export_dir: Path,
    *,
    verify_bitcoin: bool = True,
    upgrade_pending: bool = False,
    allow_any_calendar: bool = False,
    explorers: tuple[tuple[str, str], ...] = DEFAULT_EXPLORERS,
    min_explorers: int = 2,
    fetcher: Callable[[str, int], tuple[str, bytes]] = default_header_fetcher,
    calendar_fetcher: Callable[[str], bytes] | None = None,
) -> dict:
    """Verify a complete `soulshouse-witness export` directory end-to-end."""
    export_dir = Path(export_dir)
    if not export_dir.is_dir():
        raise VerificationError(f"export directory does not exist: {export_dir}")

    manifest_paths = sorted(
        p for p in export_dir.iterdir() if re.fullmatch(r"\d{6}\.json", p.name)
    )
    if not manifest_paths:
        raise VerificationError(f"no NNNNNN.json manifests found in {export_dir}")

    # 1. Verify manifest chain integrity and exact SHA-256 links
    manifests: list[tuple[int, Path, bytes, str, dict]] = []
    for idx, mp in enumerate(manifest_paths):
        seq = int(mp.stem)
        if seq < 1:
            raise VerificationError(f"invalid manifest sequence number in {mp.name}")
        raw = _read_regular_bounded(mp, max_bytes=MAX_MANIFEST_BYTES, label="manifest")
        digest = hashlib.sha256(raw).hexdigest()
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            raise VerificationError(f"invalid JSON in {mp.name}: {exc}") from exc
        if not isinstance(parsed, dict) or set(parsed.keys()) != {
            "entries",
            "finished_at",
            "format",
            "previous_sha256",
            "started_at",
        }:
            raise VerificationError(f"unexpected top-level fields in {mp.name}")
        if parsed.get("format") != WITNESS_FORMAT:
            raise VerificationError(f"unexpected format in {mp.name}: {parsed.get('format')!r}")
        entries = parsed.get("entries")
        if (
            not isinstance(entries, list)
            or not (1 <= len(entries) <= MAX_MANIFEST_ENTRIES)
            or not all(_is_hex64(e) for e in entries)
            or entries != sorted(entries)
        ):
            raise VerificationError(f"invalid entries list in {mp.name}")
        if idx == 0:
            prev_val = parsed.get("previous_sha256")
            if seq == 1 and prev_val is not None:
                raise VerificationError(f"{mp.name} (#1) must have previous_sha256=null")
            if seq > 1 and not _is_hex64(prev_val):
                raise VerificationError(f"{mp.name} must carry a 64-hex previous_sha256 link")
        else:
            prev_seq, prev_mp, _prev_raw, prev_digest, _prev_parsed = manifests[-1]
            if seq != prev_seq + 1:
                raise VerificationError(
                    f"non-contiguous manifest sequence: {prev_mp.name} -> {mp.name}"
                )
            if parsed.get("previous_sha256") != prev_digest:
                raise VerificationError(
                    f"broken manifest chain at {mp.name}: previous_sha256 "
                    f"{parsed.get('previous_sha256')} != sha256({prev_mp.name}) {prev_digest}"
                )
        manifests.append((seq, mp, raw, digest, parsed))

    first_seq, first_mp, _first_raw, first_digest, first_parsed = manifests[0]
    last_seq, last_mp, last_raw, last_digest, _last_parsed = manifests[-1]

    # 2. Verify every disclosed salted row belongs to the requested (first) manifest
    row_paths = sorted(
        (p for p in export_dir.iterdir() if re.fullmatch(rf"{first_mp.stem}\.row-\d+\.json", p.name)),
        key=lambda p: int(p.name.split(".row-")[1].split(".")[0]),
    )
    if not row_paths:
        raise VerificationError(f"no disclosed {first_mp.stem}.row-K.json files in {export_dir}")

    # Reject symlinks and any spoofed / unverified witness artifacts (.json/.ots/.row-*)
    ots_path = export_dir / f"{last_mp.name}.ots"
    verified_manifests = {mp.name for mp in manifest_paths}
    verified_rows = {rp.name for rp in row_paths}
    for child in sorted(export_dir.iterdir(), key=lambda p: p.name):
        if child.is_symlink():
            raise VerificationError(f"refused symlink inside export directory: {child.name}")
        cname = child.name
        if cname.endswith(".ots") and cname != ots_path.name:
            raise VerificationError(
                f"unexpected or unverified .ots file in export directory: {cname}"
            )
        if ".row-" in cname and cname not in verified_rows:
            raise VerificationError(
                f"unexpected or unverified row file in export directory: {cname}"
            )
        if re.fullmatch(r"\d+\.json", cname) and cname not in verified_manifests:
            raise VerificationError(
                f"unexpected or unverified manifest file in export directory: {cname}"
            )

    remaining_entries = list(first_parsed["entries"])
    disclosed_rows: list[dict] = []
    files_dir = export_dir / "files"
    if files_dir.exists() and (files_dir.is_symlink() or not files_dir.is_dir()):
        raise VerificationError("export files/ entry must be a regular directory")
    verified_files: list[str] = []
    absent_files: list[str] = []

    for rp in row_paths:
        row_raw = _read_regular_bounded(rp, max_bytes=MAX_ROW_BYTES, label="disclosed row")
        row_sha = hashlib.sha256(row_raw).hexdigest()
        if row_sha not in remaining_entries:
            raise VerificationError(
                f"disclosed row {rp.name} (sha256={row_sha}) is not committed in {first_mp.name} entries"
            )
        remaining_entries.remove(row_sha)
        try:
            row_obj = json.loads(row_raw.decode("utf-8"))
        except Exception as exc:
            raise VerificationError(f"invalid JSON in {rp.name}: {exc}") from exc
        if not isinstance(row_obj, dict):
            raise VerificationError(f"disclosed row {rp.name} is not a JSON object")
        if not _is_hex64(row_obj.get("salt")):
            raise VerificationError(f"disclosed row {rp.name} is missing a 256-bit hex salt")

        if "status" in row_obj and "action" not in row_obj:
            status = row_obj["status"]
            path_name = row_obj.get("path")
            if not isinstance(path_name, str) or not path_name:
                raise VerificationError(f"invalid path in {rp.name}")
            if status == "present":
                if set(row_obj.keys()) != {"path", "salt", "sha256", "size", "status"}:
                    raise VerificationError(f"unexpected fields in present row {rp.name}")
                fsha = row_obj.get("sha256")
                fsize = row_obj.get("size")
                if not _is_hex64(fsha) or type(fsize) is not int or not (0 <= fsize <= MAX_BLOB_BYTES):
                    raise VerificationError(f"invalid present file fields in {rp.name}")
                blob_path = files_dir / fsha
                if files_dir.is_dir() and (blob_path.exists() or blob_path.is_symlink()):
                    blob_bytes = _read_regular_bounded(
                        blob_path, max_bytes=MAX_BLOB_BYTES, label="frozen copy"
                    )
                    actual_sha = hashlib.sha256(blob_bytes).hexdigest()
                    if len(blob_bytes) != fsize or actual_sha != fsha:
                        raise VerificationError(
                            f"frozen copy files/{fsha} for {path_name!r} failed byte/SHA-256 check "
                            f"(got {len(blob_bytes)}B / {actual_sha}, expected {fsize}B / {fsha})"
                        )
                    verified_files.append(path_name)
                else:
                    absent_files.append(path_name)
            elif status in ("missing", "unavailable"):
                if set(row_obj.keys()) != {"path", "salt", "status"}:
                    raise VerificationError(f"unexpected fields in {status} row {rp.name}")
            else:
                raise VerificationError(f"invalid row status {status!r} in {rp.name}")
        elif "action" in row_obj and "status" not in row_obj:
            path_name = row_obj.get("path")
            if not isinstance(path_name, str) or not path_name:
                raise VerificationError(f"invalid path in tombstone row {rp.name}")
            if row_obj["action"] == "stop":
                if set(row_obj.keys()) != {"action", "path", "salt"}:
                    raise VerificationError(f"unexpected fields in stop tombstone {rp.name}")
            elif row_obj["action"] == "purge_bytes":
                allowed_keys = {"action", "path", "salt"}
                if "version_sha256" in row_obj:
                    if not _is_hex64(row_obj.get("version_sha256")):
                        raise VerificationError(f"invalid version_sha256 in {rp.name}")
                    allowed_keys.add("version_sha256")
                if set(row_obj.keys()) != allowed_keys:
                    raise VerificationError(f"unexpected fields in purge_bytes tombstone {rp.name}")
            else:
                raise VerificationError(f"invalid tombstone action in {rp.name}")
        else:
            raise VerificationError(f"unrecognized row schema in {rp.name}")

        disclosed_rows.append(
            {
                "row_file": rp.name,
                "row_sha256": row_sha,
                "path": row_obj.get("path"),
                "status": row_obj.get("status"),
                "action": row_obj.get("action"),
                "file_sha256": row_obj.get("sha256"),
                "size": row_obj.get("size"),
            }
        )

    # Reject any unexpected extra blobs in files/ that no disclosed row referenced
    if files_dir.is_dir():
        expected_blobs = {
            r["file_sha256"] for r in disclosed_rows if r["status"] == "present" and r["file_sha256"]
        }
        for child in sorted(files_dir.iterdir()):
            if child.is_symlink() or not child.is_file():
                raise VerificationError(f"refused non-regular entry in export files/: {child.name}")
            if child.name not in expected_blobs:
                raise VerificationError(f"unreferenced file in export files/: {child.name}")

    # 3. Parse and verify the .ots proof on the chain head manifest
    if not ots_path.exists() and not ots_path.is_symlink():
        raise VerificationError(
            f"no .ots proof file ({ots_path.name}) in export directory: this export has no proof yet"
        )

    ots_raw = _read_regular_bounded(ots_path, max_bytes=MAX_PROOF_BYTES, label=".ots proof")
    _hash_op, _target_digest, leaves = parse_ots_proof(ots_raw, target_bytes=last_raw)

    btc_leaves = [lf for lf in leaves if lf.kind == "bitcoin"]
    pending_leaves = [lf for lf in leaves if lf.kind == "pending"]

    if not btc_leaves and upgrade_pending and pending_leaves:
        for pl in pending_leaves:
            try:
                upgraded = query_pending_calendar(
                    pl,
                    allow_any_calendar=allow_any_calendar,
                    calendar_fetcher=calendar_fetcher,
                )
                btc_leaves.extend(lf for lf in upgraded if lf.kind == "bitcoin")
            except VerificationError:
                continue

    if not btc_leaves:
        cal_list = ", ".join(pl.calendar_uri or "?" for pl in pending_leaves) or "none"
        raise VerificationError(
            f"{ots_path.name} contains no BitcoinBlockHeaderAttestation yet "
            f"(pending calendars: {cal_list}; re-run with --upgrade after a Bitcoin block confirms it)"
        )

    verified_blocks: list[VerifiedBlock] = []
    if verify_bitcoin:
        last_err: VerificationError | None = None
        for bl in btc_leaves:
            try:
                vb = verify_bitcoin_attestation(
                    bl,
                    explorers=explorers,
                    min_explorers=min_explorers,
                    fetcher=fetcher,
                )
                verified_blocks.append(vb)
            except VerificationError as exc:
                last_err = exc
        if not verified_blocks:
            raise last_err or VerificationError("all Bitcoin attestations failed verification")

    return {
        "requested_manifest": first_mp.name,
        "requested_manifest_sha256": first_digest,
        "proven_manifest": last_mp.name,
        "proven_manifest_sha256": last_digest,
        "chain_length": len(manifests),
        "total_entries_in_requested": len(first_parsed["entries"]),
        "disclosed_rows": disclosed_rows,
        "verified_frozen_files": verified_files,
        "absent_frozen_files": absent_files,
        "bitcoin_attestations_in_ots": [bl.height for bl in btc_leaves],
        "pending_calendars_in_ots": [pl.calendar_uri for pl in pending_leaves],
        "verified_blocks": [
            {
                "height": vb.height,
                "block_hash": vb.block_hash,
                "timestamp_utc": vb.timestamp_utc,
                "merkle_root_be": vb.merkle_root_le[::-1].hex(),
                "explorers_confirmed": list(vb.explorers_confirmed),
            }
            for vb in verified_blocks
        ],
    }


def main(argv: list[str] | None = None, prog: str | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog=prog,
        description="Verify a souls.house resident file-witness export directory (or standalone .ots proof) against Bitcoin."
    )
    parser.add_argument(
        "target",
        help="Path to an export directory (from `soulshouse-witness export`) or a `.ots` file",
    )
    parser.add_argument(
        "--file",
        help="Target file when passing a standalone `.ots` file (defaults to stripping `.ots`)",
    )
    parser.add_argument(
        "--upgrade",
        action="store_true",
        help="Query pending OpenTimestamps calendar URIs if no Bitcoin block attestation is embedded yet",
    )
    parser.add_argument(
        "--allow-any-calendar",
        action="store_true",
        help="Permit non-default HTTPS calendar hosts when --upgrade is used",
    )
    parser.add_argument(
        "--offline",
        action="store_true",
        help="Verify local hashes, chain links, and .ots binary structure without querying Bitcoin explorers",
    )
    parser.add_argument(
        "--min-explorers",
        type=int,
        default=2,
        help="Minimum independent Bitcoin explorers that must return the identical PoW-valid 80-byte block header (default: 2)",
    )
    parser.add_argument("--json", action="store_true", help="Emit JSON verification receipt")
    args = parser.parse_args(argv)

    target_path = Path(args.target)
    try:
        if target_path.is_dir():
            receipt = verify_export_directory(
                target_path,
                verify_bitcoin=not args.offline,
                upgrade_pending=args.upgrade,
                allow_any_calendar=args.allow_any_calendar,
                min_explorers=args.min_explorers,
            )
            if args.json:
                print(json.dumps(receipt, indent=2))
                return 0
            headline = "CHECKED OFFLINE, NOT AGAINST BITCOIN:" if args.offline else "VERIFIED"
            print(
                f"{headline} export {target_path}: {receipt['requested_manifest']} "
                f"({receipt['requested_manifest_sha256'][:16]}...)"
                + (
                    f" -> chain ({receipt['chain_length']} manifests) -> {receipt['proven_manifest']}"
                    if receipt["chain_length"] > 1
                    else ""
                )
            )
            for r in receipt["disclosed_rows"]:
                if r["status"] == "present":
                    byte_state = (
                        "frozen bytes verified"
                        if r["path"] in receipt["verified_frozen_files"]
                        else "digest only (bytes omitted or purged)"
                    )
                    print(
                        f"  row {r['row_file']}: {_shown(r['path'])} ({r['size']} B, sha256={r['file_sha256'][:16]}...) [{byte_state}]"
                    )
                elif r["status"]:
                    print(f"  row {r['row_file']}: {_shown(r['path'])} [status={r['status']}]")
                else:
                    print(f"  row {r['row_file']}: {_shown(r['path'])} [action={r['action']}]")
            if args.offline:
                print(
                    f"  .ots structure OK (Bitcoin block height(s) claimed: {receipt['bitcoin_attestations_in_ots']}; --offline skipped explorer check)"
                )
            else:
                for vb in receipt["verified_blocks"]:
                    srcs = ", ".join(vb["explorers_confirmed"])
                    print(
                        f"  Bitcoin block #{vb['height']} @ {vb['timestamp_utc']} ({vb['block_hash']})\n"
                        f"    PoW + merkle_root verified across [{srcs}]"
                    )
            return 0

        # Standalone .ots verification
        if not target_path.is_file():
            raise VerificationError(f"path not found: {target_path}")
        committed_file = (
            Path(args.file)
            if args.file
            else target_path.with_suffix("")
            if target_path.suffix == ".ots"
            else None
        )
        if committed_file is None or not committed_file.is_file():
            raise VerificationError("specify --file PATH for standalone .ots verification")
        ots_raw = _read_regular_bounded(target_path, max_bytes=MAX_PROOF_BYTES, label=".ots proof")
        _hop, digest, leaves = parse_ots_proof(
            ots_raw, target_bytes=committed_file.read_bytes()
        )
        btc_leaves = [lf for lf in leaves if lf.kind == "bitcoin"]
        if not btc_leaves and args.upgrade:
            for pl in [lf for lf in leaves if lf.kind == "pending"]:
                try:
                    upgraded = query_pending_calendar(
                        pl, allow_any_calendar=args.allow_any_calendar
                    )
                    btc_leaves.extend(lf for lf in upgraded if lf.kind == "bitcoin")
                except VerificationError:
                    continue
        if not btc_leaves:
            raise VerificationError("no BitcoinBlockHeaderAttestation in .ots proof")
        blocks = []
        if not args.offline:
            last_err: VerificationError | None = None
            for bl in btc_leaves:
                try:
                    blocks.append(
                        verify_bitcoin_attestation(bl, min_explorers=args.min_explorers)
                    )
                except VerificationError as exc:
                    last_err = exc
            if not blocks:
                raise last_err or VerificationError("all Bitcoin attestations failed verification")
        if args.json:
            print(
                json.dumps(
                    {
                        "file": str(committed_file),
                        "digest": digest.hex(),
                        "bitcoin_attestations_in_ots": [bl.height for bl in btc_leaves],
                        "verified_blocks": [
                            {
                                "height": b.height,
                                "block_hash": b.block_hash,
                                "timestamp_utc": b.timestamp_utc,
                                "explorers_confirmed": list(b.explorers_confirmed),
                            }
                            for b in blocks
                        ],
                    },
                    indent=2,
                )
            )
        elif args.offline:
            print(
                f"CHECKED OFFLINE, NOT AGAINST BITCOIN: .ots structure for {committed_file} (sha256={digest.hex()[:16]}...; "
                f"Bitcoin block height(s) claimed: {[bl.height for bl in btc_leaves]}; "
                f"--offline skipped explorer check)"
            )
        else:
            for b in blocks:
                print(
                    f"VERIFIED {committed_file} against Bitcoin block #{b.height} "
                    f"@ {b.timestamp_utc} ({b.block_hash}) via {list(b.explorers_confirmed)}"
                )
        return 0
    except VerificationError as exc:
        print(f"VERIFICATION FAILED: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
