"""The resident's export, checked with the stock OpenTimestamps library.

The store and the house-side batch are written separately; this is the one
place they meet. A proof built by the house's batch code for two residents
must open as a standard detached timestamp for the exact manifest bytes one
resident exported, and must stop matching if those bytes change.
"""
import base64
import hashlib
from pathlib import Path
import tempfile
import unittest

from opentimestamps.core.notary import PendingAttestation
from opentimestamps.core.serialize import BytesDeserializationContext
from opentimestamps.core.timestamp import DetachedTimestampFile

from resident_witness_ots import detached_proof, prepare_batch
import resident_witness_store as witness


class ExportVerifiesTests(unittest.TestCase):
    def test_exported_manifest_matches_the_house_built_proof(self):
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp) / "home"
            home.mkdir()
            (home / "soul.md").write_bytes(b"who I am\n")
            store = witness.Store(Path(temp) / "witness", home)
            store.enroll(["soul.md"])
            submitted = {}

            def house(path, body):
                if path.endswith("/entries"):
                    submitted["digest"] = body["digest"]
                    return 201, {"day": "2026-12-20", "state": "pending"}
                if "proof" not in submitted:
                    return 200, {"day": "2026-12-20", "state": "pending", "proof": None}
                return 200, {"day": "2026-12-20", "state": "proof_available",
                             "proof": base64.b64encode(submitted["proof"]).decode()}

            store.sync(house)
            mine = bytes.fromhex(submitted["digest"])
            other = hashlib.sha256(b"another resident's manifest").digest()
            batch = prepare_batch([mine, other])
            # A pending calendar reply, as a fixture: not Bitcoin evidence.
            batch.root.attestations.add(PendingAttestation("https://calendar.invalid"))
            submitted["proof"] = detached_proof(mine, batch.leaves[mine])
            self.assertEqual(store.sync(house)["proofs"], [submitted["digest"]])

            out = Path(temp) / "export"
            result = store.export(1, out)
            manifest = (out / result["manifests"][-1]).read_bytes()
            proof = (out / result["proof"]).read_bytes()
            detached = DetachedTimestampFile.deserialize(BytesDeserializationContext(proof))
            self.assertEqual(detached.file_digest, hashlib.sha256(manifest).digest())
            self.assertNotEqual(detached.file_digest, hashlib.sha256(manifest + b" ").digest())
            self.assertNotIn(other, proof)
            self.assertNotIn(b"soul.md", proof)


if __name__ == "__main__":
    unittest.main()
