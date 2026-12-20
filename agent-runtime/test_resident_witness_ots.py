import hashlib
import io
import unittest

from opentimestamps.core.notary import PendingAttestation
from opentimestamps.core.serialize import (
    BytesDeserializationContext,
    StreamSerializationContext,
)
from opentimestamps.core.timestamp import DetachedTimestampFile, Timestamp

from resident_witness_ots import detached_proof, prepare_batch


def _manifest(label: bytes) -> bytes:
    # A test fixture stands in for the exact salted manifest payload.
    return b"salted-manifest:" + label


def _tip(stamp: Timestamp) -> Timestamp:
    while stamp.ops:
        # A leaf's spent path is linear; branching happens at the root where
        # the distinct leaf paths converge.
        stamp = next(iter(stamp.ops.values()))
    return stamp


class ResidentWitnessOtsTests(unittest.TestCase):
    def test_batch_paths_share_attested_root_and_bind_manifest_bytes(self):
        manifests = [_manifest(b"one"), _manifest(b"two"), _manifest(b"three")]
        digests = [hashlib.sha256(manifest).digest() for manifest in manifests]
        batch = prepare_batch(digests)
        root_bytes, paths = batch.root.msg, batch.leaves
        tips = [_tip(stamp) for stamp in paths.values()]
        self.assertTrue(all(tip is tips[0] for tip in tips))
        root = tips[0]
        self.assertIs(root, batch.root)
        self.assertEqual(root.msg, root_bytes)
        self.assertEqual({stamp.msg for stamp in paths.values()}, set(digests))
        self.assertTrue(all(paths[digest] is not root for digest in digests))

        # A synthetic test-only attestation represents a calendar result.  It
        # is deliberately attached locally; no network calendar is contacted.
        attested_root = Timestamp(root_bytes)
        attested_root.attestations.add(PendingAttestation("http://calendar.test"))
        root.merge(attested_root)
        proof = detached_proof(digests[1], paths[digests[1]])
        for sibling in (digests[0], digests[2]):
            self.assertNotIn(sibling, proof)
        portable = DetachedTimestampFile.deserialize(BytesDeserializationContext(proof))
        self.assertEqual(portable.file_digest, digests[1])
        self.assertEqual(portable.timestamp.msg, digests[1])
        self.assertEqual(
            hashlib.sha256(manifests[1]).digest(),
            portable.file_hash_op.hash_fd(io.BytesIO(manifests[1])),
        )
        self.assertNotEqual(portable.file_digest, portable.file_hash_op.hash_fd(io.BytesIO(manifests[1] + b"!")))
        self.assertIn(
            "http://calendar.test",
            {attestation.uri for _, attestation in portable.timestamp.all_attestations()},
        )

        # Check the regular serializer path is usable by a portable .ots reader.
        roundtrip = io.BytesIO()
        portable.serialize(StreamSerializationContext(roundtrip))
        again = DetachedTimestampFile.deserialize(BytesDeserializationContext(roundtrip.getvalue()))
        self.assertEqual(again.file_digest, digests[1])

    def test_single_leaf_root_is_not_the_submitted_digest(self):
        digest = hashlib.sha256(_manifest(b"single")).digest()
        batch = prepare_batch([digest])
        paths = batch.leaves
        self.assertNotEqual(batch.root.msg, digest)
        self.assertEqual(paths[digest].msg, digest)
        batch.root.attestations.add(PendingAttestation("http://calendar.test"))
        proof = DetachedTimestampFile.deserialize(
            BytesDeserializationContext(detached_proof(digest, paths[digest]))
        )
        self.assertEqual(proof.file_digest, digest)

    def test_input_order_does_not_change_frozen_batch_root(self):
        a, b = bytes(32), b"b" * 32
        self.assertEqual(prepare_batch([a, b]).root.msg, prepare_batch([b, a]).root.msg)

    def test_rejects_empty_oversized_duplicate_and_bad_digests(self):
        with self.assertRaises(ValueError):
            prepare_batch([])
        with self.assertRaises(ValueError):
            prepare_batch([b"x" * 31])
        with self.assertRaises(TypeError):
            prepare_batch([bytearray(32)])
        with self.assertRaises(ValueError):
            prepare_batch([b"x" * 32, b"x" * 32])
        with self.assertRaises(ValueError):
            prepare_batch([bytes(32)] * 4097)
        with self.assertRaises(ValueError):
            detached_proof(bytes(32), Timestamp(b"x" * 32))
        with self.assertRaises(ValueError):
            detached_proof(b"x" * 31, Timestamp(b"x" * 31))


if __name__ == "__main__":
    unittest.main()
