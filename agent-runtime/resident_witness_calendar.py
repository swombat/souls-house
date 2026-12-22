"""Network boundary for house-side OpenTimestamps submission and upgrade."""

import http.client
import urllib.error
import urllib.request

from opentimestamps.core.notary import BitcoinBlockHeaderAttestation, PendingAttestation
from opentimestamps.core.serialize import BytesDeserializationContext, DeserializationError
from opentimestamps.core.timestamp import Timestamp


CALENDARS = (
    "https://alice.btc.calendar.opentimestamps.org",
    "https://bob.btc.calendar.opentimestamps.org",
)
MAX_RESPONSE_BYTES = 16_384
# A submitted root is a SHA-256. What a calendar hands back to be upgraded is
# its own commitment, longer than the root: alice and bob return 44 bytes
# (a 4-byte time, the 32-byte digest, an 8-byte tag).
ROOT_BYTES = 32
MAX_COMMITMENT_BYTES = 64
TIMEOUT_SECONDS = 5


class CalendarError(RuntimeError):
    """Redacted failure; do not log response bodies or commitment URLs."""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _request(calendar: str, message: bytes, *, submit: bool) -> Timestamp | None:
    if calendar not in CALENDARS:
        raise ValueError("calendar is not allowlisted")
    if type(message) is not bytes:
        raise ValueError("calendar message must be bytes")
    if submit and len(message) != ROOT_BYTES:
        raise ValueError("submitted root must be 32 bytes")
    if not ROOT_BYTES <= len(message) <= MAX_COMMITMENT_BYTES:
        raise ValueError("calendar commitment has an unsupported length")
    path = "/digest" if submit else "/timestamp/" + message.hex()
    request = urllib.request.Request(
        calendar + path,
        data=message if submit else None,
        headers={"Accept": "application/vnd.opentimestamps.v1", "User-Agent": "souls-house-witness/1"},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())
    try:
        with opener.open(request, timeout=TIMEOUT_SECONDS) as response:
            if response.status != 200:
                raise CalendarError("calendar returned an unexpected status")
            data = response.read(MAX_RESPONSE_BYTES + 1)
    except urllib.error.HTTPError as error:
        error.close()
        if not submit and error.code == 404:
            return None
        raise CalendarError(f"calendar returned HTTP {error.code}") from None
    except (OSError, ValueError, http.client.HTTPException):
        raise CalendarError("calendar request failed") from None

    if len(data) > MAX_RESPONSE_BYTES:
        raise CalendarError("calendar response exceeded the byte limit")
    try:
        context = BytesDeserializationContext(data)
        stamp = Timestamp.deserialize(context, message)
        context.assert_eof()
        attestations = tuple(stamp.all_attestations())
    except (DeserializationError, ValueError, RecursionError):
        raise CalendarError("calendar returned an invalid timestamp") from None
    if not attestations or any(
        not (
            isinstance(attestation, BitcoinBlockHeaderAttestation)
            or isinstance(attestation, PendingAttestation) and attestation.uri == calendar
        )
        for _, attestation in attestations
    ):
        raise CalendarError("calendar returned an unsupported attestation")
    return stamp


def submit_root(calendar: str, root: bytes) -> Timestamp:
    return _request(calendar, root, submit=True)


def upgrade_pending(calendar: str, commitment: bytes) -> Timestamp | None:
    """A missing calendar commitment is still pending, not a verification result."""
    return _request(calendar, commitment, submit=False)
