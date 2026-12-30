"""End-to-end file-witness capture tests across imported and VM home placements (#1321).

Exercises the full resident loop and CLI (enroll -> daily background tick ->
multi-resident HTTP batch -> detached .ots proof lookup -> export --bytes ->
independent 2-explorer Bitcoin PoW verification -> purge --keep-latest) across:
  1. Imported `mira_v1` home (`MIRA_ROOT`, nested manifest paths, decoy house path ignored);
  2. Imported `portable_v1` home (`SOULSHOUSE_HOME_ROOT`) with real two-way Git
     `standard_home_sync.py` (witness state stays outside the Git worktree);
  3. VM `house` home (`hetzner_cloud` runner env & volume layout, public house
     origin, the chain continuing on a copied `state` directory, and
     `backup_proxy.py` daily Restic exclusion of `state/witness`);
  4. VM GitHub-imported `portable_v1` home (`hetzner_cloud` + `IMPORTED_HOME_ENV_KEYS`).

No container or server is started: placements are the environments and directory
layouts the runner gives them, checked against the runner's source. The move to
a server is a directory copy, not the restic carry (`carry_restore_test.py`).

Written by Chris.
"""

from __future__ import annotations

import ast
import base64
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parents[2]
RUNTIME = REPO_ROOT / "agent-runtime"
HOST_RUNNER = REPO_ROOT / "host-runner"
if str(RUNTIME) not in sys.path:
    sys.path.insert(0, str(RUNTIME))

import imported_home  # noqa: E402
import resident_witness_loop  # noqa: E402
import resident_witness_store as witness  # noqa: E402
import resident_witness_verify as wv  # noqa: E402
import standard_home_sync  # noqa: E402

BATCH_DOMAIN = b"souls-house/resident-witness-batch/v1"


def load_witness_cli():
    loader = importlib.machinery.SourceFileLoader(
        "soulshouse_witness_cli", str(RUNTIME / "soulshouse-witness")
    )
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _varbytes(data: bytes) -> bytes:
    return wv.write_varuint(len(data)) + data


def _mine_easy_header(merkle_root_le: bytes, ts: int = 1_766_746_800) -> tuple[str, bytes]:
    """Mine a genuine 80-byte Bitcoin header satisfying regtest-style compact nBits."""
    bits = 0x207FFFFF
    prev_le = b"\x22" * 32
    target = wv.compact_bits_to_target(bits)
    for nonce in range(4096):
        hdr = struct.pack("<I32s32sIII", 0x20000000, prev_le, merkle_root_le, ts, bits, nonce)
        digest_le = hashlib.sha256(hashlib.sha256(hdr).digest()).digest()
        if int.from_bytes(digest_le, "little") <= target:
            return digest_le[::-1].hex(), hdr
    raise RuntimeError("failed to mine synthetic test header")


def build_batch_ots_proofs(
    manifest_digests_hex: list[str], *, block_height: int = 981_400
) -> tuple[dict[str, bytes], str, bytes]:
    """Build standard detached .ots proofs for a multi-resident batch (stdlib mirror of resident_witness_ots)."""
    unique_sorted = sorted({bytes.fromhex(d) for d in manifest_digests_hex})
    if not unique_sorted:
        raise ValueError("empty witness batch")

    # Track (current_32b_commitment, serialized_ops_from_leaf) per leaf.
    nodes: list[tuple[bytes, list[tuple[bytes, bytearray]]]] = []
    for leaf in unique_sorted:
        ops = bytearray()
        ops.append(wv.OP_APPEND)
        ops += _varbytes(BATCH_DOMAIN)
        ops.append(wv.OP_SHA256)
        committed = hashlib.sha256(leaf + BATCH_DOMAIN).digest()
        nodes.append((committed, [(leaf, ops)]))

    while len(nodes) > 1:
        next_level: list[tuple[bytes, list[tuple[bytes, bytearray]]]] = []
        idx = 0
        while idx < len(nodes):
            if idx + 1 == len(nodes):
                next_level.append(nodes[idx])
                idx += 1
                continue
            left_msg, left_leaves = nodes[idx]
            right_msg, right_leaves = nodes[idx + 1]
            parent_msg = hashlib.sha256(left_msg + right_msg).digest()
            merged: list[tuple[bytes, bytearray]] = []
            for leaf, ops in left_leaves:
                branch = bytearray(ops)
                branch.append(wv.OP_APPEND)
                branch += _varbytes(right_msg)
                branch.append(wv.OP_SHA256)
                merged.append((leaf, branch))
            for leaf, ops in right_leaves:
                branch = bytearray(ops)
                branch.append(wv.OP_PREPEND)
                branch += _varbytes(left_msg)
                branch.append(wv.OP_SHA256)
                merged.append((leaf, branch))
            next_level.append((parent_msg, merged))
            idx += 2
        nodes = next_level

    batch_root, leaf_paths = nodes[0]
    calendar_sibling = b"\x5a" * 32
    merkle_root_le = hashlib.sha256(hashlib.sha256(calendar_sibling + batch_root).digest()).digest()
    block_hash_hex, header_80 = _mine_easy_header(merkle_root_le)

    proofs: dict[str, bytes] = {}
    for leaf, ops in leaf_paths:
        stream = bytearray()
        stream += wv.OTS_MAGIC
        stream += wv.write_varuint(1)
        stream.append(wv.OP_SHA256)
        stream += leaf
        stream += ops
        stream.append(wv.OP_PREPEND)
        stream += _varbytes(calendar_sibling)
        stream.append(wv.OP_SHA256)
        stream.append(wv.OP_SHA256)
        stream.append(wv.TAG_ATTESTATION)
        stream += wv.ATTEST_BITCOIN
        stream += _varbytes(wv.write_varuint(block_height))
        proofs[leaf.hex()] = bytes(stream)

    return proofs, block_hash_hex, header_80


class Clock:
    def __init__(self, start: datetime | None = None):
        self.time = start or datetime(2026, 12, 26, 9, 0, tzinfo=timezone.utc)

    def __call__(self) -> datetime:
        self.time += timedelta(seconds=1)
        return self.time

    def advance_days(self, days: int = 1) -> str:
        self.time += timedelta(days=days)
        return self.day

    @property
    def day(self) -> str:
        return self.time.date().isoformat()


class HouseWitnessServer:
    """Real HTTP server mirroring Api::V1::ResidentWitness::EntriesController + SweepJob."""

    def __init__(self, clock: Clock):
        self.clock = clock
        self.tokens_to_agent: dict[str, str] = {}
        self.batches: dict[str, dict[str, str]] = {}  # day -> {agent_id: digest}
        self.sealed_days: set[str] = set()
        self.proofs: dict[tuple[str, str], bytes] = {}  # (agent_id, digest) -> raw .ots
        self.wire_log: list[tuple[str, str | None, bytes]] = []
        self._lock = threading.Lock()

        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get("Content-Length") or "0")
                raw = self.rfile.read(length)
                auth = self.headers.get("Authorization")
                ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip()
                with outer._lock:
                    outer.wire_log.append((self.path, auth, raw))
                    agent_id = outer._authenticate(auth)
                    if agent_id is None:
                        self._reply(404, {"error": "Not found"})
                        return
                    if ctype != "application/json":
                        self._reply(415, {"error": "Unsupported media type"})
                        return
                    try:
                        body = json.loads(raw.decode("utf-8"))
                    except ValueError:
                        self._reply(422, {"error": "Invalid JSON"})
                        return

                    if self.path == "/api/v1/resident_witness/entries":
                        self._handle_create(agent_id, body)
                    elif self.path == "/api/v1/resident_witness/proofs/lookup":
                        self._handle_lookup(agent_id, body)
                    else:
                        self._reply(404, {"error": "Not found"})

            def _handle_create(self, agent_id: str, body: object):
                if (
                    not isinstance(body, dict)
                    or list(body.keys()) != ["digest"]
                    or not isinstance(body["digest"], str)
                    or len(body["digest"]) != 64
                    or any(c not in "0123456789abcdef" for c in body["digest"])
                ):
                    self._reply(422, {"error": "digest must be a lowercase 64-character hexadecimal string"})
                    return
                digest = body["digest"]
                day = outer.clock.day
                day_entries = outer.batches.setdefault(day, {})
                existing = day_entries.get(agent_id)
                if existing is not None:
                    if existing == digest:
                        self._reply(200, {"day": day, "state": "pending"})
                    else:
                        self._reply(409, {"error": "Witness entry conflicts with the day's collection"})
                    return
                if day in outer.sealed_days or digest in day_entries.values():
                    self._reply(409, {"error": "Witness entry conflicts with the day's collection"})
                    return
                day_entries[agent_id] = digest
                self._reply(201, {"day": day, "state": "pending"})

            def _handle_lookup(self, agent_id: str, body: object):
                if (
                    not isinstance(body, dict)
                    or list(body.keys()) != ["digest"]
                    or not isinstance(body["digest"], str)
                    or len(body["digest"]) != 64
                ):
                    self._reply(404, {"error": "Not found"})
                    return
                digest = body["digest"]
                matched_day = None
                for day, entries in sorted(outer.batches.items(), reverse=True):
                    if entries.get(agent_id) == digest:
                        matched_day = day
                        break
                if matched_day is None:
                    self._reply(404, {"error": "Not found"})
                    return
                proof = outer.proofs.get((agent_id, digest))
                self._reply(
                    200,
                    {
                        "day": matched_day,
                        "state": "proof_available" if proof else "pending",
                        "proof": base64.b64encode(proof).decode("ascii") if proof else None,
                    },
                )

            def _reply(self, status: int, payload: dict):
                encoded = json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)

            def log_message(self, *args):
                pass

        self._server = HTTPServer(("127.0.0.1", 0), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self._server.server_port}"

    def register_runtime_token(self, agent_id: str, token: str) -> None:
        with self._lock:
            self.tokens_to_agent[token] = agent_id

    def _authenticate(self, header: str | None) -> str | None:
        if not header or not header.startswith("Bearer "):
            return None
        return self.tokens_to_agent.get(header.removeprefix("Bearer ").strip())

    def seal_day(self, day: str, *, block_height: int = 981_400) -> tuple[str, bytes]:
        with self._lock:
            entries = dict(self.batches.get(day) or {})
            self.sealed_days.add(day)
            proofs_by_digest, block_hash_hex, header_80 = build_batch_ots_proofs(
                list(entries.values()), block_height=block_height
            )
            for agent_id, digest in entries.items():
                self.proofs[(agent_id, digest)] = proofs_by_digest[digest]
            return block_hash_hex, header_80

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()


def _ast_assigns(py_path: Path) -> dict[str, ast.AST]:
    tree = ast.parse(py_path.read_text(encoding="utf-8"), filename=str(py_path))
    out: dict[str, ast.AST] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    out[target.id] = node.value
    return out


def _eval_str_collection(node: ast.AST, table: dict[str, ast.AST]) -> set[str]:
    if isinstance(node, ast.Name):
        return _eval_str_collection(table[node.id], table)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.BitOr):
        return _eval_str_collection(node.left, table) | _eval_str_collection(node.right, table)
    if isinstance(node, ast.Call) and node.args:
        return _eval_str_collection(node.args[0], table)
    if isinstance(node, (ast.Set, ast.Tuple, ast.List)):
        return {elt.value for elt in node.elts if isinstance(elt, ast.Constant) and isinstance(elt.value, str)}
    raise AssertionError(f"unsupported AST node: {ast.dump(node)}")


def _git(cwd: Path, *args: str, home: Path) -> str:
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home),
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_AUTHOR_NAME": "Resident Test",
        "GIT_AUTHOR_EMAIL": "resident@example.invalid",
        "GIT_COMMITTER_NAME": "Resident Test",
        "GIT_COMMITTER_EMAIL": "resident@example.invalid",
    }
    completed = subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    return completed.stdout


class ResidentWitnessPlacementsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.clock = Clock()
        self.house = HouseWitnessServer(self.clock)
        self.addCleanup(self.house.close)
        self.cli = load_witness_cli()

    def _run_cli(self, env: dict[str, str], *argv: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with (
            patch.dict(os.environ, env, clear=True),
            patch.dict(witness.Store.__init__.__kwdefaults__, {"now": self.clock}),
            redirect_stdout(out),
            redirect_stderr(err),
        ):
            code = self.cli.main(list(argv))
        return code, out.getvalue(), err.getvalue()

    def _run_loop_tick(self, env: dict[str, str]) -> str:
        with (
            patch.dict(os.environ, env, clear=True),
            patch.dict(witness.Store.__init__.__kwdefaults__, {"now": self.clock}),
            patch.object(resident_witness_loop, "CLI", str(RUNTIME / "soulshouse-witness")),
        ):
            post = resident_witness_loop._house_post()
            return resident_witness_loop.tick(witness.Store(), post)

    def _init_portable_git_home(
        self,
        name: str,
        identity_id: str,
        *,
        soul_bytes: bytes,
        journal_bytes: bytes,
    ) -> tuple[Path, Path, dict]:
        remote = self.base / f"{name}-origin.git"
        remote.mkdir(parents=True)
        _git(remote, "init", "--bare", "-b", "main", home=self.base)

        checkout = self.base / f"{name}-identity"
        checkout.mkdir(parents=True)
        _git(checkout, "init", "--template=", "-b", "main", home=self.base)
        _git(checkout, "config", "user.name", "Portable Resident", home=self.base)
        _git(checkout, "config", "user.email", "portable@example.invalid", home=self.base)

        sync_cfg = {
            "auto_commit_paths": ["journals"],
            "append_only_paths": ["journals"],
        }
        manifest = {
            "format": "souls-home/v1",
            "profile": "portable_v1",
            "identity_id": identity_id,
            "graph": "external",
            "instructions": "instructions.md",
            "soul": "soul.md",
            "narrative": "self-narrative.md",
            "journal_reader": "automation/journal_reader.py",
            "hooks": ".chaos/hooks.json",
            "standard_sync": sync_cfg,
        }
        (checkout / "instructions.md").write_text("# Imported instructions\n", encoding="utf-8")
        (checkout / "soul.md").write_bytes(soul_bytes)
        (checkout / "self-narrative.md").write_text("# Self-narrative\n", encoding="utf-8")
        (checkout / "automation").mkdir()
        (checkout / "automation" / "journal_reader.py").write_text("print('ok')\n", encoding="utf-8")
        (checkout / "journals").mkdir()
        (checkout / "journals" / "2026-12-26.md").write_bytes(journal_bytes)
        (checkout / ".chaos").mkdir()
        hooks = {
            "hooks": {
                ev: [{"hooks": [{"type": "command", "command": "true"}]}]
                for ev in ("SessionStart", "BeforeTurn", "Stop")
            }
        }
        (checkout / ".chaos" / "hooks.json").write_text(json.dumps(hooks), encoding="utf-8")
        (checkout / "resident-home.json").write_text(json.dumps(manifest), encoding="utf-8")

        _git(checkout, "add", ".", home=self.base)
        _git(checkout, "commit", "-m", "Initial portable home", home=self.base)
        _git(checkout, "remote", "add", "origin", str(remote), home=self.base)
        _git(checkout, "push", "-u", "origin", "main", home=self.base)
        return remote, checkout, sync_cfg

    def test_runner_and_backup_contracts_cover_every_witness_placement(self):
        runner_assigns = _ast_assigns(HOST_RUNNER / "souls_house_runner.py")
        runner_allowed_env = _eval_str_collection(runner_assigns["RESIDENT_ENV_KEYS"], runner_assigns)
        imported_vm_env = _eval_str_collection(runner_assigns["IMPORTED_HOME_ENV_KEYS"], runner_assigns)
        mounts = ast.literal_eval(runner_assigns["VOLUME_MOUNTS"])

        self.assertEqual(
            dict(mounts),
            {
                "identity": "/home/agent/identity",
                "chaos": "/home/agent/.chaos",
                "repo": "/home/agent/repo",
                "work": "/home/agent/work",
                "state": "/home/agent/state",
            },
        )
        required_vm_witness_env = {
            "SOULSHOUSE_APP_URL",
            "SOULSHOUSE_BEARER_TOKEN",
            "HELIXKIT_APP_URL",
            "HELIXKIT_BEARER_TOKEN",
            "SOULSHOUSE_HOME_PROFILE",
            "SOULSHOUSE_PORTABLE_HOME_ID",
            "SOULSHOUSE_HOME_ROOT",
            "AGENT_REPO_PATH",
            "SOULSHOUSE_HOME_SYNC_STRATEGY",
            "SOULSHOUSE_HOME_SYNC_CONFIGURATION",
        }
        self.assertTrue(required_vm_witness_env.issubset(runner_allowed_env))
        self.assertIn("SOULSHOUSE_HOME_ROOT", imported_vm_env)
        self.assertNotIn("MIRA_ROOT", runner_allowed_env)

        backup_assigns = _ast_assigns(HOST_RUNNER / "backup_proxy.py")
        self.assertEqual(ast.literal_eval(backup_assigns["ROLES"]), ("identity", "chaos", "repo", "work"))
        self.assertEqual(ast.literal_eval(backup_assigns["TRANSCRIPTS_SUBPATH"]), "claude/projects")

        carry_assigns = _ast_assigns(HOST_RUNNER / "carry_restore.py")
        self.assertEqual(ast.literal_eval(carry_assigns["CARRY_ROLES"]), ("chaos", "state"))

        dockerfile = (RUNTIME / "Dockerfile").read_text(encoding="utf-8")
        self.assertIn("COPY --chmod=0755 soulshouse-witness /usr/local/bin/soulshouse-witness", dockerfile)
        self.assertIn("resident_witness_loop.py", dockerfile)
        self.assertIn("COPY imported_home.py", dockerfile)
        self.assertIn("/home/agent/", dockerfile)

        entrypoint = (RUNTIME / "entrypoint.sh").read_text(encoding="utf-8")
        self.assertIn("gosu agent python3 /usr/local/share/helixkit-agent/resident_witness_loop.py &", entrypoint)

    def test_imported_mira_v1_captures_from_mira_root_over_http_without_touching_home_or_decoy(self):
        container_home = self.base / "mira-container-home"
        (container_home / "state").mkdir(parents=True, mode=0o700)
        mira_root = self.base / "mira-imported-volume"
        mira_root.mkdir()
        decoy_stock = self.base / "decoy-stock-identity"
        decoy_stock.mkdir()
        (decoy_stock / "soul.md").write_bytes(b"WRONG STOCK DECOY BYTES\n")

        manifest = {
            "format": "souls-home/v1",
            "identity_id": "mira-tenner-test",
            "profile": "mira_v1",
            "instructions": "instructions.md",
            "soul": "soul.md",
            "narrative": "self-narrative.md",
            "hooks": ".chaos/hooks.json",
            "graph": "external",
            "journal_reader": "shared/automation/journal_entries.py",
        }
        mira_soul_v1 = b"Mira v1 imported soul day 1.\n"
        mira_soul_v2 = b"Mira v1 imported soul day 2.\n"
        mira_reader = b"def entries():\n    return []\n"
        (mira_root / "instructions.md").write_text("# Mira instructions\n", encoding="utf-8")
        (mira_root / "soul.md").write_bytes(mira_soul_v1)
        (mira_root / "self-narrative.md").write_text("# Mira narrative\n", encoding="utf-8")
        (mira_root / "shared" / "automation" / "scripts").mkdir(parents=True)
        (mira_root / "shared" / "automation" / "journal_entries.py").write_bytes(mira_reader)
        (mira_root / "shared" / "automation" / "scripts" / "git_sync.py").write_text("pass\n", encoding="utf-8")
        (mira_root / ".chaos").mkdir()
        (mira_root / ".chaos" / "hooks.json").write_text(
            json.dumps(
                {
                    "hooks": {
                        ev: [{"hooks": [{"type": "command", "command": "true"}]}]
                        for ev in ("SessionStart", "BeforeTurn", "Stop")
                    }
                }
            ),
            encoding="utf-8",
        )
        (mira_root / "resident-home.json").write_text(json.dumps(manifest), encoding="utf-8")

        before_tree = sorted(p.relative_to(mira_root).as_posix() for p in mira_root.rglob("*"))

        self.house.register_runtime_token("agent-mira", "synthetic_mira_runtime_token")
        env = {
            "HOME": str(container_home),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "SOULSHOUSE_HOME_PROFILE": "mira_v1",
            "SOULSHOUSE_PORTABLE_HOME_ID": "mira-tenner-test",
            "MIRA_ROOT": str(mira_root),
            "AGENT_REPO_PATH": str(mira_root),
            "AGENT_IDENTITY_PATH": str(decoy_stock),
            "SOULSHOUSE_APP_URL": self.house.url,
            "SOULSHOUSE_BEARER_TOKEN": "synthetic_mira_runtime_token",
            "TZ": "Europe/Madrid",
        }

        with patch.dict(os.environ, env, clear=True):
            self.assertEqual(imported_home.validate()[0], mira_root)
            self.assertEqual(witness.default_home(), mira_root)
            self.assertEqual(witness.default_root(), container_home / "state" / "witness")

        self.assertEqual(self._run_loop_tick(env), "idle")
        self.assertFalse((container_home / "state" / "witness").exists())

        # Named / wrong token is refused by the house as 404 ("off") without losing local baseline.
        bad_token_env = {**env, "SOULSHOUSE_BEARER_TOKEN": "synthetic_named_extra_key"}
        code, out, err = self._run_cli(
            bad_token_env, "enroll", "soul.md", "shared/automation/journal_entries.py", "--yes"
        )
        self.assertEqual(code, 0, err)
        self.assertIn("switched off", out)

        # Real runtime key submits #1 and background loop stays quiet on the same UTC day.
        self.assertEqual(self._run_loop_tick(env), "worked")
        self.assertEqual(self._run_loop_tick(env), "quiet")

        # Next UTC day: edit MIRA_ROOT/soul.md and capture via background loop (no model wake).
        self.clock.advance_days(1)
        (mira_root / "soul.md").write_bytes(mira_soul_v2)
        self.assertEqual(self._run_loop_tick(env), "worked")

        bhash, hdr80 = self.house.seal_day(self.clock.day, block_height=981_400)
        self.assertEqual(self._run_loop_tick(env), "worked")
        mira_export = self.base / "export-mira-v1"
        code, out, err = self._run_cli(env, "export", "1", str(mira_export), "--bytes")
        self.assertEqual(code, 0, err)
        receipt = wv.verify_export_directory(
            mira_export,
            fetcher=lambda _u, h: (bhash, hdr80) if h == 981_400 else ("", b""),
        )
        self.assertEqual(receipt["chain_length"], 2)
        self.assertEqual(
            sorted(receipt["verified_frozen_files"]),
            ["shared/automation/journal_entries.py", "soul.md"],
        )
        self.assertEqual((mira_export / "files" / sha256_hex(mira_soul_v1)).read_bytes(), mira_soul_v1)

        mira_export_d2 = self.base / "export-mira-v1-d2"
        code, out, err = self._run_cli(env, "export", "2", str(mira_export_d2), "--bytes")
        self.assertEqual(code, 0, err)
        receipt_d2 = wv.verify_export_directory(
            mira_export_d2,
            fetcher=lambda _u, h: (bhash, hdr80) if h == 981_400 else ("", b""),
        )
        self.assertEqual(receipt_d2["chain_length"], 1)
        self.assertEqual(
            sorted(receipt_d2["verified_frozen_files"]),
            ["shared/automation/journal_entries.py", "soul.md"],
        )
        self.assertEqual((mira_export_d2 / "files" / sha256_hex(mira_soul_v2)).read_bytes(), mira_soul_v2)

        after_tree = sorted(p.relative_to(mira_root).as_posix() for p in mira_root.rglob("*"))
        self.assertEqual(before_tree, after_tree)

        store = witness.Store(container_home / "state" / "witness", mira_root, now=self.clock)
        self.assertEqual(store.versions("soul.md"), [sha256_hex(mira_soul_v1), sha256_hex(mira_soul_v2)])
        self.assertEqual(store.versions("shared/automation/journal_entries.py"), [sha256_hex(mira_reader)])
        self.assertNotIn(sha256_hex(b"WRONG STOCK DECOY BYTES\n"), store.versions("soul.md"))

        for _route, _auth, payload in self.house.wire_log:
            self.assertNotIn(b"soul.md", payload)
            self.assertNotIn(b"journal_entries.py", payload)
            self.assertNotIn(mira_soul_v1.strip(), payload)
            self.assertNotIn(mira_soul_v2.strip(), payload)

    def test_imported_portable_v1_captures_across_two_way_standard_git_sync_without_dirtying_worktree(self):
        container_home = self.base / "portable-container-home"
        (container_home / "state").mkdir(parents=True, mode=0o700)

        soul_v1 = b"Portable v1 resident soul.\n"
        journal_v1 = b"# 2026-12-26\n\n## 09:00 - Arrival\nInitial entry.\n"
        remote, checkout, sync_cfg = self._init_portable_git_home(
            "lume-local",
            "portable-local-test",
            soul_bytes=soul_v1,
            journal_bytes=journal_v1,
        )

        self.house.register_runtime_token("agent-portable-local", "synthetic_portable_local_token")
        env = {
            "HOME": str(container_home),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "SOULSHOUSE_HOME_PROFILE": "portable_v1",
            "SOULSHOUSE_PORTABLE_HOME_ID": "portable-local-test",
            "SOULSHOUSE_HOME_ROOT": str(checkout),
            "AGENT_REPO_PATH": str(checkout),
            "SOULSHOUSE_HOME_SYNC_STRATEGY": "standard",
            "SOULSHOUSE_HOME_SYNC_CONFIGURATION": json.dumps(sync_cfg),
            "SOULSHOUSE_APP_URL": self.house.url,
            "SOULSHOUSE_BEARER_TOKEN": "synthetic_portable_local_token",
            "TZ": "Europe/Madrid",
        }

        with patch.dict(os.environ, env, clear=True):
            self.assertEqual(imported_home.validate()[0], checkout)

        code, out, err = self._run_cli(env, "enroll", "soul.md", "journals/2026-12-26.md", "--yes")
        self.assertEqual(code, 0, err)
        self.assertIn("with the house", out)
        self.assertEqual(_git(checkout, "status", "--porcelain", home=self.base), "")

        # Another body pushes an append to origin/main while this container appends locally.
        peer_clone = self.base / "peer-body-clone"
        _git(self.base, "clone", str(remote), str(peer_clone), home=self.base)
        _git(peer_clone, "config", "user.name", "Other Body", home=self.base)
        _git(peer_clone, "config", "user.email", "other@example.invalid", home=self.base)
        remote_append = b"\n## 12:00 - Remote Note\nFrom second body.\n"
        (peer_clone / "journals" / "2026-12-26.md").write_bytes(journal_v1 + remote_append)
        _git(peer_clone, "add", "journals/2026-12-26.md", home=self.base)
        _git(peer_clone, "commit", "-m", "Remote journal append", home=self.base)
        _git(peer_clone, "push", "origin", "main", home=self.base)

        local_append = b"\n## 14:00 - Local Note\nFrom hosted body.\n"
        (checkout / "journals" / "2026-12-26.md").write_bytes(journal_v1 + local_append)

        # standard_home_sync merges cleanly because witness state lives in $HOME/state/witness.
        with patch.dict(os.environ, env, clear=True):
            sync_status, sync_code = standard_home_sync.Sync(checkout, "main", sync_cfg).run()
        self.assertEqual(sync_code, 0)
        self.assertEqual(sync_status["state"], "ok")
        self.assertEqual(sync_status["reason_code"], "synced")
        expected_merged = journal_v1 + remote_append + local_append
        self.assertEqual((checkout / "journals" / "2026-12-26.md").read_bytes(), expected_merged)
        self.assertEqual(_git(checkout, "status", "--porcelain", home=self.base), "")

        # Next UTC day: background loop captures the merged file and submits #2.
        self.clock.advance_days(1)
        self.assertEqual(self._run_loop_tick(env), "worked")

        store = witness.Store(container_home / "state" / "witness", checkout, now=self.clock)
        self.assertEqual(
            store.versions("journals/2026-12-26.md"),
            [sha256_hex(journal_v1), sha256_hex(expected_merged)],
        )

        bhash, hdr80 = self.house.seal_day(self.clock.day, block_height=981_401)
        self.assertEqual(self._run_cli(env, "sync")[0], 0)
        portable_export = self.base / "export-portable-v1"
        code, out, err = self._run_cli(env, "export", "2", str(portable_export), "--bytes")
        self.assertEqual(code, 0, err)
        receipt = wv.verify_export_directory(
            portable_export,
            fetcher=lambda _u, h: (bhash, hdr80) if h == 981_401 else ("", b""),
        )
        self.assertEqual(receipt["chain_length"], 1)
        self.assertEqual(sorted(receipt["verified_frozen_files"]), ["journals/2026-12-26.md", "soul.md"])
        self.assertEqual(
            (portable_export / "files" / sha256_hex(expected_merged)).read_bytes(),
            expected_merged,
        )

        # purge --keep-latest deletes the pre-merge frozen copy, writes mark #3, and leaves Git clean.
        code, out, err = self._run_cli(env, "purge", "journals/2026-12-26.md", "--keep-latest")
        self.assertEqual(code, 0, err)
        self.assertIn("Deleted 1 frozen copy; marked in manifest #3.", out)
        self.assertEqual(_git(checkout, "status", "--porcelain", home=self.base), "")

    def test_vm_stock_and_vm_github_import_capture_carry_and_verify_end_to_end_in_shared_batch(self):
        # 1. Shared-host stock resident enrolls #1, then its home is copied to a VM layout.
        house_home = self.base / "shared-host-container"
        house_identity = house_home / "identity"
        house_state = house_home / "state"
        (house_identity / "memory" / "daily-journals").mkdir(parents=True)
        (house_state / "claude" / "projects").mkdir(parents=True, mode=0o700)
        (house_state / "claude" / "projects" / "turn-1.jsonl").write_text('{"ok":true}\n', encoding="utf-8")

        vm_stock_soul = b"Stock resident soul moving to its own VM.\n"
        vm_stock_journal_d1 = b"# Daily Journal: 2026-12-26\n\n## 10:00 - Before VM Move\n"
        vm_stock_journal_d2 = vm_stock_journal_d1 + b"\n## 09:15 - First Morning on VM\n"
        (house_identity / "soul.md").write_bytes(vm_stock_soul)
        (house_identity / "memory" / "daily-journals" / "2026-12-26.md").write_bytes(vm_stock_journal_d1)

        self.house.register_runtime_token("agent-vm-stock", "synthetic_vm_stock_token")
        self.house.register_runtime_token("agent-vm-import", "synthetic_vm_import_token")
        self.house.register_runtime_token("agent-peer-mira", "synthetic_peer_mira_token")

        shared_host_env = {
            "HOME": str(house_home),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "AGENT_ID": "019f88d5-0000-7000-8000-000000000001",
            "AGENT_SLUG": "vm-stock-resident",
            "AGENT_PROVIDER": "house",
            "AGENT_DEFAULT_MODEL": "deepseek/deepseek-v3.2",
            "AGENT_IDENTITY_PATH": str(house_identity),
            "TRIGGER_BEARER_TOKEN": "trig-stock",
            "SOULSHOUSE_BEARER_TOKEN": "synthetic_vm_stock_token",
            "SOULSHOUSE_APP_URL": self.house.url,
            "SOULSHOUSE_ACTIVITY_ORIGIN": self.house.url,
            "HELIXKIT_BEARER_TOKEN": "synthetic_vm_stock_token",
            "HELIXKIT_APP_URL": self.house.url,
        }
        code, out, err = self._run_cli(
            shared_host_env, "enroll", "soul.md", "memory/daily-journals/2026-12-26.md", "--yes"
        )
        self.assertEqual(code, 0, err)
        self.assertIn("with the house", out)

        # copytree stands in for the restic carry; carry_shape.sh, which the real carry is
        # checked with, must see the same tree on both sides.
        carry_script = HOST_RUNNER / "carry_shape.sh"
        before_shape = subprocess.run(
            ["bash", str(carry_script), str(house_state)],
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        self.assertRegex(before_shape, r"\Aentries [1-9][0-9]*\nshape [0-9a-f]{64}\n\Z")

        vm_stock_container = self.base / "vm-stock-container"
        vm_stock_identity = vm_stock_container / "identity"
        vm_stock_state = vm_stock_container / "state"
        vm_stock_container.mkdir()
        shutil.copytree(house_identity, vm_stock_identity, symlinks=True)
        shutil.copytree(house_state, vm_stock_state, symlinks=True)

        after_shape = subprocess.run(
            ["bash", str(carry_script), str(vm_stock_state)],
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        self.assertEqual(before_shape, after_shape)
        stale_house_decoy = b"# Daily Journal: 2026-12-26\n\nSTALE SHARED-HOST DECOY AFTER MOVE\n"
        (house_identity / "memory" / "daily-journals" / "2026-12-26.md").write_bytes(stale_house_decoy)

        # 2. VM GitHub-imported (`portable_v1`) resident boots with RemoteRuntime + ImportedHomeEnv keys.
        vm_import_container = self.base / "vm-import-container"
        (vm_import_container / "state").mkdir(parents=True, mode=0o700)
        vm_imp_soul = b"GitHub-imported resident running on dedicated Hetzner VM.\n"
        vm_imp_journal_d1 = b"# 2026-12-26\n\n## 10:30 - Imported VM Boot\n"
        vm_imp_journal_d2 = vm_imp_journal_d1 + b"\n## 09:20 - Second UTC Day on Imported VM\n"
        _remote, vm_imp_checkout, vm_imp_sync_cfg = self._init_portable_git_home(
            "vm-github-import",
            "vm-portable-home-id",
            soul_bytes=vm_imp_soul,
            journal_bytes=vm_imp_journal_d1,
        )

        # Bind both VM envs to souls_house_runner.py's live RESIDENT_ENV_KEYS allowlist.
        runner_assigns = _ast_assigns(HOST_RUNNER / "souls_house_runner.py")
        runner_allowed = _eval_str_collection(runner_assigns["RESIDENT_ENV_KEYS"], runner_assigns)

        vm_stock_runner_env = {
            "AGENT_ID": "019f88d5-0000-7000-8000-000000000001",
            "AGENT_SLUG": "vm-stock-resident",
            "AGENT_PROVIDER": "house",
            "AGENT_DEFAULT_MODEL": "deepseek/deepseek-v3.2",
            "TRIGGER_BEARER_TOKEN": "trig-stock",
            "SOULSHOUSE_BEARER_TOKEN": "synthetic_vm_stock_token",
            "SOULSHOUSE_APP_URL": self.house.url,
            "SOULSHOUSE_ACTIVITY_ORIGIN": self.house.url,
            "HELIXKIT_BEARER_TOKEN": "synthetic_vm_stock_token",
            "HELIXKIT_APP_URL": self.house.url,
            "SOULSHOUSE_REQUIRE_HOUSE_TRUST": "1",
        }
        vm_import_runner_env = {
            "AGENT_ID": "019f88d5-0000-7000-8000-000000000002",
            "AGENT_SLUG": "vm-imported-resident",
            "AGENT_PROVIDER": "anthropic",
            "AGENT_DEFAULT_MODEL": "claude-opus-5-5",
            "ANTHROPIC_API_KEY": "sk-ant-synthetic",
            "TRIGGER_BEARER_TOKEN": "trig-import",
            "SOULSHOUSE_BEARER_TOKEN": "synthetic_vm_import_token",
            "SOULSHOUSE_APP_URL": self.house.url,
            "SOULSHOUSE_ACTIVITY_ORIGIN": self.house.url,
            "HELIXKIT_BEARER_TOKEN": "synthetic_vm_import_token",
            "HELIXKIT_APP_URL": self.house.url,
            "SOULSHOUSE_HOME_PROFILE": "portable_v1",
            "SOULSHOUSE_PORTABLE_HOME_ID": "vm-portable-home-id",
            "SOULSHOUSE_HOME_ROOT": str(vm_imp_checkout),
            "AGENT_REPO_PATH": str(vm_imp_checkout),
            "TZ": "Europe/Madrid",
            "SOULSHOUSE_GITHUB_IMPORT_ID": "77",
            "SOULSHOUSE_GITHUB_IMPORT_FINGERPRINT": "sha256:synthetic",
            "SOULSHOUSE_GITHUB_IMPORT_REPOSITORY": "example/vm-resident",
            "SOULSHOUSE_GITHUB_IMPORT_BRANCH": "main",
            "SOULSHOUSE_HOME_SYNC_STRATEGY": "standard",
            "SOULSHOUSE_HOME_SYNC_CONFIGURATION": json.dumps(vm_imp_sync_cfg),
            "SOULSHOUSE_GITHUB_IMPORT_CONNECTION": "svc_github_77",
        }
        self.assertTrue(set(vm_stock_runner_env).issubset(runner_allowed))
        self.assertTrue(set(vm_import_runner_env).issubset(runner_allowed))

        vm_stock_exec_env = {
            **vm_stock_runner_env,
            "HOME": str(vm_stock_container),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "AGENT_IDENTITY_PATH": str(vm_stock_identity),
        }
        vm_import_exec_env = {
            **vm_import_runner_env,
            "HOME": str(vm_import_container),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        }

        code, out, err = self._run_cli(
            vm_import_exec_env, "enroll", "soul.md", "journals/2026-12-26.md", "--yes"
        )
        self.assertEqual(code, 0, err)
        self.assertIn("with the house", out)

        # 3. Advance to Day 2: both VM homes update files and run background witness ticks;
        # a third resident (`agent-peer-mira`) also submits so the batch has >=3 leaves.
        day2 = self.clock.advance_days(1)
        (vm_stock_identity / "memory" / "daily-journals" / "2026-12-26.md").write_bytes(vm_stock_journal_d2)
        (vm_imp_checkout / "journals" / "2026-12-26.md").write_bytes(vm_imp_journal_d2)
        with patch.dict(os.environ, vm_import_exec_env, clear=True):
            vm_sync_status, vm_sync_code = standard_home_sync.Sync(vm_imp_checkout, "main", vm_imp_sync_cfg).run()
            self.assertEqual((vm_sync_code, vm_sync_status["reason_code"]), (0, "synced"))

        self.assertEqual(self._run_loop_tick(vm_stock_exec_env), "worked")
        self.assertEqual(self._run_loop_tick(vm_import_exec_env), "worked")

        peer_digest = "9" * 64
        with patch.dict(
            os.environ,
            {"SOULSHOUSE_APP_URL": self.house.url, "SOULSHOUSE_BEARER_TOKEN": "synthetic_peer_mira_token"},
            clear=True,
        ):
            status, _ = self.cli.house_post("/api/v1/resident_witness/entries", {"digest": peer_digest})
            self.assertEqual(status, 201)

        # Cross-resident lookup is isolated (404).
        vm_import_store = witness.Store(vm_import_container / "state" / "witness", vm_imp_checkout, now=self.clock)
        vm_import_head = vm_import_store.chain()[-1]["sha256"]
        with patch.dict(os.environ, vm_stock_exec_env, clear=True):
            cross_status, _ = self.cli.house_post(
                "/api/v1/resident_witness/proofs/lookup", {"digest": vm_import_head}
            )
            self.assertEqual(cross_status, 404)

        # 4. House seals Day 2 batch and mints detached .ots proofs anchored to a mined Bitcoin header.
        block_height = 981_402
        block_hash_hex, header_80 = self.house.seal_day(day2, block_height=block_height)

        # Both VM runtimes collect proofs, verify #1 --bytes (chained through #2.ots), and verify #2 --bytes!
        fetcher = lambda _explorer, height: (
            (block_hash_hex, header_80)
            if height == block_height
            else (_ for _ in ()).throw(AssertionError(f"unexpected height {height}"))
        )
        for (
            label,
            exec_env,
            home_root,
            state_root,
            expected_soul,
            expected_d1_journal,
            expected_d2_journal,
            journal_rel,
        ) in (
            (
                "vm-stock",
                vm_stock_exec_env,
                vm_stock_identity,
                vm_stock_state,
                vm_stock_soul,
                vm_stock_journal_d1,
                vm_stock_journal_d2,
                "memory/daily-journals/2026-12-26.md",
            ),
            (
                "vm-github-import",
                vm_import_exec_env,
                vm_imp_checkout,
                vm_import_container / "state",
                vm_imp_soul,
                vm_imp_journal_d1,
                vm_imp_journal_d2,
                "journals/2026-12-26.md",
            ),
        ):
            with self.subTest(placement=label):
                placement_store = witness.Store(state_root / "witness", home_root, now=self.clock)
                self.assertEqual(
                    placement_store.versions(journal_rel),
                    [sha256_hex(expected_d1_journal), sha256_hex(expected_d2_journal)],
                )
                self.assertNotIn(sha256_hex(stale_house_decoy), placement_store.versions(journal_rel))

                code, out, err = self._run_cli(exec_env, "sync")
                self.assertEqual(code, 0, err)
                self.assertIn("1 new proof(s).", out)

                export_dir = self.base / f"export-{label}"
                code, out, err = self._run_cli(exec_env, "export", "1", str(export_dir), "--bytes")
                self.assertEqual(code, 0, err)
                self.assertTrue((export_dir / "000001.json").is_file())
                self.assertTrue((export_dir / "000002.json").is_file())
                self.assertTrue((export_dir / "000002.json.ots").is_file())

                ots_raw = (export_dir / "000002.json.ots").read_bytes()
                self.assertNotIn(bytes.fromhex(peer_digest), ots_raw)
                self.assertNotIn(b"soul.md", ots_raw)
                self.assertNotIn(expected_soul.strip(), ots_raw)
                self.assertNotIn(expected_d1_journal.strip(), ots_raw)
                self.assertNotIn(expected_d2_journal.strip(), ots_raw)

                # Offline CLI verification passes without network.
                code, out, err = self._run_cli(exec_env, "verify", str(export_dir), "--offline")
                self.assertEqual(code, 0, err)
                self.assertIn("CHECKED OFFLINE, NOT AGAINST BITCOIN", out)

                # Full 2-explorer Bitcoin PoW + Merkle root + manifest chain + frozen-byte verification.
                report = wv.verify_export_directory(export_dir, fetcher=fetcher)
                self.assertEqual(report["chain_length"], 2)
                self.assertEqual(sorted(report["verified_frozen_files"]), sorted(["soul.md", journal_rel]))
                self.assertEqual(report["verified_blocks"][0]["height"], block_height)
                self.assertEqual(report["verified_blocks"][0]["block_hash"], block_hash_hex)
                self.assertEqual(
                    report["verified_blocks"][0]["explorers_confirmed"],
                    ["mempool.space", "blockstream.info"],
                )
                self.assertEqual(
                    (export_dir / "files" / sha256_hex(expected_soul)).read_bytes(),
                    expected_soul,
                )
                self.assertEqual(
                    (export_dir / "files" / sha256_hex(expected_d1_journal)).read_bytes(),
                    expected_d1_journal,
                )
                self.assertFalse((export_dir / "files" / sha256_hex(expected_d2_journal)).exists())

                # Also export #2 with --bytes and verify exact Day 2 frozen journal bytes directly against #2.ots.
                export_d2_dir = self.base / f"export-{label}-d2"
                code, out, err = self._run_cli(exec_env, "export", "2", str(export_d2_dir), "--bytes")
                self.assertEqual(code, 0, err)
                self.assertFalse((export_d2_dir / "000001.json").exists())
                self.assertTrue((export_d2_dir / "000002.json").is_file())
                self.assertTrue((export_d2_dir / "000002.json.ots").is_file())

                code, out, err = self._run_cli(exec_env, "verify", str(export_d2_dir), "--offline")
                self.assertEqual(code, 0, err)
                self.assertIn("CHECKED OFFLINE, NOT AGAINST BITCOIN", out)

                report_d2 = wv.verify_export_directory(export_d2_dir, fetcher=fetcher)
                self.assertEqual(report_d2["chain_length"], 1)
                self.assertEqual(sorted(report_d2["verified_frozen_files"]), sorted(["soul.md", journal_rel]))
                self.assertEqual(report_d2["verified_blocks"][0]["height"], block_height)
                self.assertEqual(report_d2["verified_blocks"][0]["block_hash"], block_hash_hex)
                self.assertEqual(
                    report_d2["verified_blocks"][0]["explorers_confirmed"],
                    ["mempool.space", "blockstream.info"],
                )
                self.assertEqual(
                    (export_d2_dir / "files" / sha256_hex(expected_soul)).read_bytes(),
                    expected_soul,
                )
                self.assertEqual(
                    (export_d2_dir / "files" / sha256_hex(expected_d2_journal)).read_bytes(),
                    expected_d2_journal,
                )
                self.assertFalse((export_d2_dir / "files" / sha256_hex(expected_d1_journal)).exists())


if __name__ == "__main__":
    unittest.main()
