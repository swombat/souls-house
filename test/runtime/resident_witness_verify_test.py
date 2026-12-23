#!/usr/bin/env python3
"""Adversarial unit tests for resident_witness_verify.py, by Chris (Nexus)."""

from __future__ import annotations

import base64
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import urllib.error

RUNTIME = Path(__file__).resolve().parents[2] / "agent-runtime"
sys.path.insert(0, str(RUNTIME))
import resident_witness_store as witness
import resident_witness_verify as wv


def _varbytes(data: bytes) -> bytes:
    return wv.write_varuint(len(data)) + data


def _mine_easy_header(merkle_root_le: bytes, ts: int = 1_766_367_408) -> tuple[str, bytes]:
    """Build a genuine 80-byte header passing regtest-style easy compact nBits (0x207fffff)."""
    bits = 0x207FFFFF  # target = 0x7fffff * 256**(0x20 - 3) ~ 2**255
    prev_le = b"\x11" * 32
    for nonce in range(1000):
        hdr = struct.pack("<I32s32sIII", 0x20000000, prev_le, merkle_root_le, ts, bits, nonce)
        h_le = hashlib.sha256(hashlib.sha256(hdr).digest()).digest()
        if int.from_bytes(h_le, "little") <= wv.compact_bits_to_target(bits):
            return h_le[::-1].hex(), hdr
    raise RuntimeError("failed to mine easy test header")


def _make_ots_for_target(
    target_bytes: bytes,
    *,
    include_bitcoin_height: int | None = 981_123,
    pending_uri: str | None = "https://bob.btc.calendar.opentimestamps.org",
) -> tuple[bytes, bytes]:
    """Construct a valid multi-branch binary .ots proof and return (ots_bytes, merkle_root_le)."""
    file_digest = hashlib.sha256(target_bytes).digest()
    sibling = b"\x42" * 32
    # Step 1: append batch domain tag + sha256
    tag_arg = b"souls-house/resident-witness-batch/v1"
    d1 = hashlib.sha256(file_digest + tag_arg).digest()
    # Step 2: prepend sibling + double-sha256 -> merkle_root_le
    merkle_le = hashlib.sha256(hashlib.sha256(sibling + d1).digest()).digest()

    stream = bytearray()
    stream += wv.OTS_MAGIC
    stream += wv.write_varuint(1)
    stream.append(wv.OP_SHA256)
    stream += file_digest
    stream.append(wv.OP_APPEND)
    stream += _varbytes(tag_arg)
    stream.append(wv.OP_SHA256)

    if pending_uri and include_bitcoin_height is not None:
        # Fork 1: pending calendar attestation at d1
        stream.append(wv.TAG_FORK)
        stream.append(wv.TAG_ATTESTATION)
        stream += wv.ATTEST_PENDING
        stream += _varbytes(_varbytes(pending_uri.encode("ascii")))

    if include_bitcoin_height is not None:
        stream.append(wv.OP_PREPEND)
        stream += _varbytes(sibling)
        stream.append(wv.OP_SHA256)
        stream.append(wv.OP_SHA256)
        stream.append(wv.TAG_ATTESTATION)
        stream += wv.ATTEST_BITCOIN
        stream += _varbytes(wv.write_varuint(include_bitcoin_height))
    elif pending_uri:
        stream.append(wv.TAG_ATTESTATION)
        stream += wv.ATTEST_PENDING
        stream += _varbytes(_varbytes(pending_uri.encode("ascii")))
    else:
        raise ValueError("need at least one attestation")

    return bytes(stream), merkle_le


def _build_chained_export(root: Path) -> tuple[Path, int, str, bytes]:
    """Build a 2-manifest export directory (#1 -> #2.ots) with frozen bytes."""
    exp = root / "export"
    (exp / "files").mkdir(parents=True)

    soul_bytes = b"You are CHRIS.\nPrimary commitment: mass is inertia.\n"
    soul_sha = hashlib.sha256(soul_bytes).hexdigest()
    (exp / "files" / soul_sha).write_bytes(soul_bytes)

    row1 = (
        json.dumps(
            {
                "path": "soul.md",
                "salt": "a" * 64,
                "sha256": soul_sha,
                "size": len(soul_bytes),
                "status": "present",
            },
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    ).encode("ascii")
    row1_sha = hashlib.sha256(row1).hexdigest()
    (exp / "000001.row-1.json").write_bytes(row1)

    undisclosed_other_row_sha = "b" * 64
    man1 = (
        json.dumps(
            {
                "entries": sorted([row1_sha, undisclosed_other_row_sha]),
                "finished_at": "2026-12-21T16:07:34.983970Z",
                "format": wv.WITNESS_FORMAT,
                "previous_sha256": None,
                "started_at": "2026-12-21T16:07:34.975232Z",
            },
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    ).encode("ascii")
    man1_sha = hashlib.sha256(man1).hexdigest()
    (exp / "000001.json").write_bytes(man1)

    man2 = (
        json.dumps(
            {
                "entries": ["c" * 64],
                "finished_at": "2026-12-22T00:03:53.000000Z",
                "format": wv.WITNESS_FORMAT,
                "previous_sha256": man1_sha,
                "started_at": "2026-12-22T00:03:52.000000Z",
            },
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    ).encode("ascii")
    (exp / "000002.json").write_bytes(man2)

    height = 981_123
    ots_bytes, merkle_le = _make_ots_for_target(man2, include_bitcoin_height=height)
    (exp / "000002.json.ots").write_bytes(ots_bytes)
    bhash, hdr80 = _mine_easy_header(merkle_le)
    return exp, height, bhash, hdr80


class WitnessVerifyTests(unittest.TestCase):
    def test_valid_chained_export_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            receipt = wv.verify_export_directory(
                exp,
                fetcher=lambda _url, h: (bhash, hdr80) if h == height else ("", b""),
            )
            self.assertEqual(receipt["chain_length"], 2)
            self.assertEqual(receipt["verified_frozen_files"], ["soul.md"])
            self.assertEqual(receipt["verified_blocks"][0]["height"], height)
            self.assertEqual(
                receipt["verified_blocks"][0]["explorers_confirmed"],
                ["mempool.space", "blockstream.info"],
            )

    def test_tampered_frozen_file_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            blob = next((exp / "files").iterdir())
            blob.write_bytes(blob.read_bytes() + b" ")
            with self.assertRaisesRegex(wv.VerificationError, "failed byte/SHA-256 check"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))

    def test_unreferenced_extra_blob_in_files_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            (exp / "files" / ("f" * 64)).write_bytes(b"sneaky")
            with self.assertRaisesRegex(wv.VerificationError, "unreferenced file"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))

    def test_tampered_row_or_duplicate_row_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            # Duplicate row-1 as row-2 trying to double-claim a single entry digest
            (exp / "000001.row-2.json").write_bytes((exp / "000001.row-1.json").read_bytes())
            with self.assertRaisesRegex(wv.VerificationError, "not committed"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))

    def test_broken_manifest_chain_link_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            m2 = json.loads((exp / "000002.json").read_text())
            m2["previous_sha256"] = "0" * 64
            raw2 = (json.dumps(m2, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")
            (exp / "000002.json").write_bytes(raw2)
            ots_bytes, merkle_le = _make_ots_for_target(raw2, include_bitcoin_height=height)
            (exp / "000002.json.ots").write_bytes(ots_bytes)
            bh2, hd2 = _mine_easy_header(merkle_le)
            with self.assertRaisesRegex(wv.VerificationError, "broken manifest chain"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bh2, hd2))

    def test_explorer_disagreement_and_quorum_enforced(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            bh_other, hdr_other = _mine_easy_header(b"\x99" * 32)

            def split_fetcher(url: str, _h: int) -> tuple[str, bytes]:
                return (bhash, hdr80) if "mempool" in url else (bh_other, hdr_other)

            with self.assertRaisesRegex(wv.VerificationError, "disagreed"):
                wv.verify_export_directory(exp, fetcher=split_fetcher)

            def one_down_fetcher(url: str, _h: int) -> tuple[str, bytes]:
                if "blockstream" in url:
                    raise OSError("timeout")
                return bhash, hdr80

            with self.assertRaisesRegex(wv.VerificationError, "only 1/2 explorers"):
                wv.verify_export_directory(exp, fetcher=one_down_fetcher, min_explorers=2)

    def test_forged_pow_and_merkle_mismatch_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, _height, _bhash, hdr80 = _build_chained_export(Path(tmp))
            # Tighten nBits to impossible difficulty so PoW check fails
            ver, prev_le, merkle_le, ts, _bits, nonce = struct.unpack("<I32s32sIII", hdr80)
            bad_pow_hdr = struct.pack("<I32s32sIII", ver, prev_le, merkle_le, ts, 0x03000001, nonce)
            bad_hash = hashlib.sha256(hashlib.sha256(bad_pow_hdr).digest()).digest()[::-1].hex()
            with self.assertRaisesRegex(wv.VerificationError, "Proof-of-Work"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bad_hash, bad_pow_hdr))

            # Valid PoW, wrong merkle root
            wrong_bh, wrong_hdr = _mine_easy_header(b"\xef" * 32)
            with self.assertRaisesRegex(wv.VerificationError, "merkle_root .* does not match"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (wrong_bh, wrong_hdr))

    def test_malformed_ots_trailing_bytes_and_varuint_overflow(self) -> None:
        target = b"hello"
        ots_bytes, _ = _make_ots_for_target(target)
        with self.assertRaisesRegex(wv.VerificationError, "trailing unparsed bytes"):
            wv.parse_ots_proof(ots_bytes + b"\x00", target_bytes=target)
        with self.assertRaisesRegex(wv.VerificationError, "varuint overflow"):
            wv.read_varuint(b"\x80" * 12, 0)

    def test_pending_calendar_upgrade_and_ssrf_guard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, _bh, _hd = _build_chained_export(Path(tmp))
            man2 = (exp / "000002.json").read_bytes()

            # Replace .ots with a pending-only proof
            pending_ots, _ = _make_ots_for_target(
                man2,
                include_bitcoin_height=None,
                pending_uri="https://alice.btc.calendar.opentimestamps.org",
            )
            (exp / "000002.json.ots").write_bytes(pending_ots)

            # Without --upgrade, rejects cleanly
            with self.assertRaisesRegex(wv.VerificationError, "no BitcoinBlockHeaderAttestation"):
                wv.verify_export_directory(exp, upgrade_pending=False)

            # Build calendar suffix from pending tip -> Bitcoin block
            _, _, p_leaves = wv.parse_ots_proof(pending_ots, target_bytes=man2)
            tip = p_leaves[0].tip_digest
            cal_sibling = b"\x77" * 32
            merkle_le = hashlib.sha256(tip + cal_sibling).digest()
            cal_response = (
                bytes([wv.OP_APPEND])
                + _varbytes(cal_sibling)
                + bytes([wv.OP_SHA256, wv.TAG_ATTESTATION])
                + wv.ATTEST_BITCOIN
                + _varbytes(wv.write_varuint(height))
            )
            bhash, hdr80 = _mine_easy_header(merkle_le)

            receipt = wv.verify_export_directory(
                exp,
                upgrade_pending=True,
                calendar_fetcher=lambda _url: cal_response,
                fetcher=lambda _u, _h: (bhash, hdr80),
            )
            self.assertEqual(receipt["verified_blocks"][0]["height"], height)

            # Untrusted calendar host refused by default SSRF guard
            evil_ots, _ = _make_ots_for_target(
                man2,
                include_bitcoin_height=None,
                pending_uri="https://169.254.169.254/latest",
            )
            _, _, evil_leaves = wv.parse_ots_proof(evil_ots, target_bytes=man2)
            with self.assertRaisesRegex(wv.VerificationError, "untrusted calendar host"):
                wv.query_pending_calendar(evil_leaves[0], calendar_fetcher=lambda _u: cal_response)

    def test_multi_calendar_upgrade_tolerates_404_on_first_calendar(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, _bh, _hd = _build_chained_export(Path(tmp))
            man2 = (exp / "000002.json").read_bytes()
            file_digest = hashlib.sha256(man2).digest()
            cal_a = b"https://alice.btc.calendar.opentimestamps.org"
            cal_b = b"https://bob.btc.calendar.opentimestamps.org"
            ots = (
                wv.OTS_MAGIC
                + wv.write_varuint(1)
                + bytes([wv.OP_SHA256])
                + file_digest
                + bytes([wv.TAG_FORK, wv.TAG_ATTESTATION])
                + wv.ATTEST_PENDING
                + _varbytes(_varbytes(cal_a))
                + bytes([wv.TAG_ATTESTATION])
                + wv.ATTEST_PENDING
                + _varbytes(_varbytes(cal_b))
            )
            (exp / "000002.json.ots").write_bytes(ots)

            cal_sibling = b"\x55" * 32
            merkle_le = hashlib.sha256(file_digest + cal_sibling).digest()
            cal_response = (
                bytes([wv.OP_APPEND])
                + _varbytes(cal_sibling)
                + bytes([wv.OP_SHA256, wv.TAG_ATTESTATION])
                + wv.ATTEST_BITCOIN
                + _varbytes(wv.write_varuint(height))
            )
            bhash, hdr80 = _mine_easy_header(merkle_le)

            def flaky_calendar(url: str) -> bytes:
                if "alice" in url:
                    raise urllib.error.HTTPError(
                        url, 404, "Pending confirmation in Bitcoin blockchain", hdrs=None, fp=io.BytesIO(b"")
                    )
                return cal_response

            receipt = wv.verify_export_directory(
                exp,
                upgrade_pending=True,
                calendar_fetcher=flaky_calendar,
                fetcher=lambda _u, _h: (bhash, hdr80),
            )
            self.assertEqual(receipt["verified_blocks"][0]["height"], height)

    def test_symlinks_and_spoofed_unverified_rows_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            exp, height, bhash, hdr80 = _build_chained_export(tmp_path)
            spoof = exp / "000002.row-1.json"
            spoof.write_bytes((exp / "000001.row-1.json").read_bytes())
            with self.assertRaisesRegex(wv.VerificationError, "unexpected or unverified row file"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))
            spoof.unlink()

            blob = next((exp / "files").iterdir())
            outside = tmp_path / "secret.txt"
            outside.write_bytes(blob.read_bytes())
            blob.unlink()
            os.symlink(outside, blob)
            with self.assertRaisesRegex(wv.VerificationError, "non-regular"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))

    def test_strict_row_and_manifest_schema_parity(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, height, bhash, hdr80 = _build_chained_export(Path(tmp))
            m1 = json.loads((exp / "000001.json").read_text())
            m1["previous_sha256"] = "d" * 64
            raw1 = (json.dumps(m1, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")
            (exp / "000001.json").write_bytes(raw1)
            with self.assertRaisesRegex(wv.VerificationError, "previous_sha256=null"):
                wv.verify_export_directory(exp, fetcher=lambda _u, _h: (bhash, hdr80))

    def test_standalone_cli_offline_mode(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, _height, _bhash, _hdr80 = _build_chained_export(Path(tmp))
            rc = wv.main([str(exp / "000002.json.ots"), "--offline"])
            self.assertEqual(rc, 0)

    def test_accepts_every_kind_of_export_the_store_writes(self) -> None:
        """The two files each hold a copy of the format; this ties them together."""
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            (home / "soul.md").write_bytes(b"first")
            (home / "notes.md").write_bytes(b"notes")
            store = witness.Store(Path(tmp) / "witness", home)
            (home / "link.md").write_bytes(b"link")
            store.enroll(["soul.md", "notes.md", "link.md"])
            (home / "soul.md").write_bytes(b"second")
            (home / "notes.md").unlink()
            (home / "link.md").unlink()
            (home / "link.md").symlink_to(home / "soul.md")
            with store.lock():
                store._observe("daily")
            store.purge_older("soul.md")
            store.stop(["notes.md"])
            store.purge("notes.md")

            def answer(path: str, body: dict) -> tuple[int, dict]:
                head = store.chain()[-1]["file"].read_bytes()
                proof = base64.b64encode(_make_ots_for_target(head)[0]).decode()
                return 200, {"state": "proof_available", "proof": proof}

            self.assertEqual(len(store.sync(answer)["proofs"]), 1)
            seen = set()
            for entry in store.chain():
                out = Path(tmp) / f"out-{entry['seq']}"
                store.export(entry["seq"], out, include_bytes=True)
                receipt = wv.verify_export_directory(out, verify_bitcoin=False)
                seen |= {row["status"] or row["action"] for row in receipt["disclosed_rows"]}
            self.assertEqual(seen, {"present", "missing", "unavailable", "stop", "purge_bytes"})

    def test_a_path_cannot_forge_a_line_and_offline_never_says_verified(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            exp, _height, _bhash, _hdr80 = _build_chained_export(Path(tmp))
            row = json.loads((exp / "000001.row-1.json").read_bytes())
            row["path"] = "soul.md\n  Bitcoin block #1"
            raw = (json.dumps(row, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")
            (exp / "000001.row-1.json").write_bytes(raw)
            manifest = json.loads((exp / "000001.json").read_bytes())
            manifest["entries"] = [hashlib.sha256(raw).hexdigest()]
            (exp / "000001.json").write_text(json.dumps(manifest))
            (exp / "000002.json").unlink()
            (exp / "000002.json.ots").unlink()
            (exp / "000001.json.ots").write_bytes(_make_ots_for_target((exp / "000001.json").read_bytes())[0])
            out = io.StringIO()
            with redirect_stdout(out):
                self.assertEqual(wv.main([str(exp), "--offline"]), 0)
            self.assertNotIn("\n  Bitcoin block #1", out.getvalue())
            self.assertNotIn("VERIFIED", out.getvalue())


if __name__ == "__main__":
    unittest.main()
