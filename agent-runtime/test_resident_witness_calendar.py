import http.client
import io
import unittest
import urllib.error
from unittest.mock import MagicMock, patch

from opentimestamps.core.notary import BitcoinBlockHeaderAttestation, PendingAttestation
from opentimestamps.core.serialize import StreamSerializationContext
from opentimestamps.core.timestamp import Timestamp

from resident_witness_calendar import (
    CALENDARS,
    MAX_RESPONSE_BYTES,
    CalendarError,
    submit_root,
    upgrade_pending,
)


ROOT = b"x" * 32


def receipt(attestation):
    buffer = io.BytesIO()
    stamp = Timestamp(ROOT)
    stamp.attestations.add(attestation)
    stamp.serialize(StreamSerializationContext(buffer))
    return buffer.getvalue()


class CalendarTests(unittest.TestCase):
    def setUp(self):
        stub = patch("resident_witness_calendar.urllib.request.build_opener")
        self.addCleanup(stub.stop)
        self.opener = stub.start().return_value

    def response(self, data):
        reply = MagicMock(status=200)
        reply.read.return_value = data
        self.opener.open.return_value.__enter__.return_value = reply
        return reply

    def test_submit_sends_only_batch_root(self):
        self.response(receipt(PendingAttestation(CALENDARS[0])))
        self.assertEqual(submit_root(CALENDARS[0], ROOT).msg, ROOT)
        request = self.opener.open.call_args.args[0]
        self.assertEqual(request.full_url, CALENDARS[0] + "/digest")
        self.assertEqual(request.get_method(), "POST")
        self.assertEqual(request.data, ROOT)
        self.assertNotIn("Authorization", request.headers)

    def test_upgrade_asks_for_a_calendar_commitment_longer_than_the_root(self):
        # alice and bob hand back 44 bytes: time, digest, tag.
        commitment = b"t" * 4 + ROOT + b"m" * 8
        self.opener.open.side_effect = urllib.error.HTTPError(CALENDARS[0], 404, "", {}, io.BytesIO())
        self.assertIsNone(upgrade_pending(CALENDARS[0], commitment))
        request = self.opener.open.call_args.args[0]
        self.assertEqual(request.full_url, CALENDARS[0] + "/timestamp/" + commitment.hex())
        self.assertEqual(request.get_method(), "GET")

    def test_message_lengths_are_bounded_before_any_request(self):
        for call, message in (
            (submit_root, b"x" * 44),
            (submit_root, b"x" * 31),
            (upgrade_pending, b"x" * 31),
            (upgrade_pending, b"x" * 65),
        ):
            with self.subTest(call=call.__name__, length=len(message)), self.assertRaises(ValueError):
                call(CALENDARS[0], message)
        self.opener.open.assert_not_called()

    def test_upgrade_404_is_still_pending_and_other_errors_are_redacted(self):
        for status in (404, 302):
            self.opener.open.side_effect = urllib.error.HTTPError(
                "https://calendar.test/private", status, "private response", {}, io.BytesIO()
            )
            if status == 404:
                self.assertIsNone(upgrade_pending(CALENDARS[0], ROOT))
            else:
                with self.assertRaisesRegex(CalendarError, "^calendar returned HTTP 302$"):
                    upgrade_pending(CALENDARS[0], ROOT)
        request = self.opener.open.call_args.args[0]
        self.assertEqual(request.get_method(), "GET")

    def test_invalid_or_unrelated_responses_are_rejected(self):
        for body in (
            b"unparseable",
            b"A" * (MAX_RESPONSE_BYTES + 1),
            receipt(PendingAttestation("https://calendar.test")),
            receipt(BitcoinBlockHeaderAttestation(100)) + b"trailing",
        ):
            with self.subTest(length=len(body)):
                response = self.response(body)
                with self.assertRaises(CalendarError):
                    submit_root(CALENDARS[0], ROOT)
                response.read.assert_called_once_with(MAX_RESPONSE_BYTES + 1)

    def test_unallowlisted_calendar_never_calls_transport(self):
        with self.assertRaises(ValueError):
            upgrade_pending("https://calendar.test", ROOT)
        self.opener.open.assert_not_called()

    def test_partial_http_body_is_a_redacted_failure(self):
        response = self.response(b"")
        response.read.side_effect = http.client.IncompleteRead(b"not for logs")
        with self.assertRaisesRegex(CalendarError, "^calendar request failed$"):
            submit_root(CALENDARS[0], ROOT)
