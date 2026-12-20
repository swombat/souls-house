import base64
import hashlib
import unittest
from unittest.mock import patch

from opentimestamps.core.notary import BitcoinBlockHeaderAttestation, PendingAttestation
from opentimestamps.core.op import OpSHA256
from opentimestamps.core.serialize import BytesDeserializationContext
from opentimestamps.core.timestamp import DetachedTimestampFile, Timestamp

from resident_witness_bridge import handle
from resident_witness_calendar import CALENDARS
from resident_witness_ots import prepare_batch


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.payload = b"private synthetic manifest"
        self.digest = hashlib.sha256(self.payload).digest()
        self.other = hashlib.sha256(b"another synthetic manifest").digest()
        self.digests = [self.digest.hex(), self.other.hex()]
        self.root = prepare_batch([self.digest, self.other]).root.msg
        self.request = {
            "operation": "advance",
            "calendar": CALENDARS[0],
            "digests": self.digests,
            "receipt": None,
        }

    def test_submit_then_upgrade_uses_saved_root_and_proves_requested_member_only(self):
        calendar_result = Timestamp(self.root)
        pending = calendar_result.ops.add(OpSHA256())
        pending.attestations.add(PendingAttestation(CALENDARS[0]))
        with patch("resident_witness_bridge.submit_root", return_value=calendar_result) as submit:
            submitted = handle(self.request)
        submit.assert_called_once_with(CALENDARS[0], self.root)
        self.assertFalse(submitted["proof_available"])
        self.request["receipt"] = submitted["receipt"]
        self.request["digests"] = list(reversed(self.digests))
        with patch("resident_witness_bridge.upgrade_pending", return_value=None):
            self.assertEqual(handle(self.request), submitted)

        # A simulated calendar upgrade demonstrates the path is portable, not
        # that the named block exists or commits to this fixture.
        extension = Timestamp(pending.msg)
        extension.attestations.add(BitcoinBlockHeaderAttestation(100))
        with patch("resident_witness_bridge.upgrade_pending", return_value=extension) as upgrade:
            upgraded = handle(self.request)
        upgrade.assert_called_once_with(CALENDARS[0], pending.msg)
        self.assertTrue(upgraded["proof_available"])
        proof = handle({
            "operation": "proofs",
            "digests": self.digests,
            "receipt": upgraded["receipt"],
            "members": [self.digest.hex()],
        })["proofs"]
        self.assertEqual(list(proof), [self.digest.hex()])
        decoded = DetachedTimestampFile.deserialize(BytesDeserializationContext(base64.b64decode(proof[self.digest.hex()])))
        self.assertEqual(decoded.file_digest, hashlib.sha256(self.payload).digest())
        self.assertNotEqual(decoded.file_digest, hashlib.sha256(self.payload + b"!").digest())

    def test_invalid_calendar_and_request_shapes_are_rejected_without_transport(self):
        with patch("resident_witness_bridge.submit_root") as submit:
            for overrides in (
                {"calendar": "https://calendar.test"},
                {"digests": ["x" * 64]},
                {"received": True},
                {"receipt": "not base64"},
            ):
                with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                    handle(self.request | overrides)
            submit.assert_not_called()

    def test_proof_cannot_be_requested_for_non_member(self):
        with self.assertRaisesRegex(ValueError, "invalid proof members"):
            handle({
                "operation": "proofs",
                "digests": self.digests,
                "receipt": "",
                "members": ["a" * 64],
            })
