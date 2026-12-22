"""Small JSON/stdin subprocess boundary for the house witness job.

The job owns retry state. This process gets no house credentials or resident
data other than salted digests; only a batch root is posted to a calendar.
"""

import base64
import binascii
import io
import json
import re
import sys

from opentimestamps.core.notary import BitcoinBlockHeaderAttestation, PendingAttestation
from opentimestamps.core.serialize import BytesDeserializationContext, DeserializationError, StreamSerializationContext
from opentimestamps.core.timestamp import Timestamp

from resident_witness_calendar import (
    CALENDARS,
    MAX_COMMITMENT_BYTES,
    ROOT_BYTES,
    CalendarError,
    submit_root,
    upgrade_pending,
)
from resident_witness_ots import detached_proof, prepare_batch


MAX_INPUT_BYTES = 512 * 1024
MAX_RECEIPT_BYTES = 16_384
MAX_PENDING_COMMITMENTS = 4
HEX_DIGEST = re.compile(r"[0-9a-f]{64}")


def _encoded_bytes(timestamp: Timestamp) -> str:
    buffer = io.BytesIO()
    timestamp.serialize(StreamSerializationContext(buffer))
    data = buffer.getvalue()
    if len(data) > MAX_RECEIPT_BYTES:
        raise ValueError("receipt exceeded the byte limit")
    return base64.b64encode(data).decode("ascii")


def _restore_timestamp(encoded: str, root: bytes) -> Timestamp:
    if not isinstance(encoded, str) or len(encoded) > (MAX_RECEIPT_BYTES + 2) // 3 * 4:
        raise ValueError("invalid receipt")
    raw = base64.b64decode(encoded, validate=True)
    if not 0 < len(raw) <= MAX_RECEIPT_BYTES:
        raise ValueError("invalid receipt size")
    context = BytesDeserializationContext(raw)
    result = Timestamp.deserialize(context, root)
    context.assert_eof()
    return result


def _bitcoin_path_available(timestamp: Timestamp) -> bool:
    # A claim about the receipt's format, not about the Bitcoin chain.
    return any(isinstance(attestation, BitcoinBlockHeaderAttestation) for _, attestation in timestamp.all_attestations())


def _advance(timestamp: Timestamp, calendar: str) -> None:
    if _bitcoin_path_available(timestamp):
        return
    pending = {
        message
        for message, attestation in timestamp.all_attestations()
        if isinstance(attestation, PendingAttestation) and attestation.uri == calendar
    }
    if not 1 <= len(pending) <= MAX_PENDING_COMMITMENTS or any(
        not ROOT_BYTES <= len(message) <= MAX_COMMITMENT_BYTES for message in pending
    ):
        raise ValueError("invalid pending calendar commitments")

    def visit(node: Timestamp) -> None:
        if node.msg in pending:
            pending.remove(node.msg)
            upgraded = upgrade_pending(calendar, node.msg)
            if upgraded is not None:
                node.merge(upgraded)
                if _bitcoin_path_available(upgraded):
                    return
        for child in tuple(node.ops.values()):
            if pending:
                visit(child)

    visit(timestamp)


def _digest(value: str) -> bytes:
    if not isinstance(value, str) or not HEX_DIGEST.fullmatch(value):
        raise ValueError("invalid manifest digest")
    return bytes.fromhex(value)


def handle(request: dict) -> dict:
    if not isinstance(request, dict) or not isinstance(digests := request.get("digests"), list):
        raise ValueError("invalid bridge request")
    batch = prepare_batch([_digest(value) for value in digests])
    match request.get("operation"):
        case "advance":
            calendar = request.get("calendar")
            if calendar not in CALENDARS or request.keys() != {"operation", "digests", "calendar", "receipt"}:
                raise ValueError("invalid advance request")
            if request["receipt"] is None:
                timestamp = submit_root(calendar, batch.root.msg)
            else:
                timestamp = _restore_timestamp(request["receipt"], batch.root.msg)
                _advance(timestamp, calendar)
            return {"receipt": _encoded_bytes(timestamp), "proof_available": _bitcoin_path_available(timestamp)}
        case "proofs":
            if request.keys() != {"operation", "digests", "receipt", "members"} or not isinstance(request["members"], list):
                raise ValueError("invalid proof request")
            members = [_digest(value) for value in request["members"]]
            if len(members) > 64 or len(set(members)) != len(members) or any(digest not in batch.leaves for digest in members):
                raise ValueError("invalid proof members")
            timestamp = _restore_timestamp(request["receipt"], batch.root.msg)
            if not _bitcoin_path_available(timestamp):
                raise ValueError("Bitcoin path unavailable")
            batch.root.merge(timestamp)
            return {
                "proofs": {
                    digest.hex(): base64.b64encode(detached_proof(digest, batch.leaves[digest])).decode("ascii")
                    for digest in members
                }
            }
    raise ValueError("invalid bridge operation")


def main() -> int:
    try:
        raw = sys.stdin.buffer.read(MAX_INPUT_BYTES + 1)
        if len(raw) > MAX_INPUT_BYTES:
            raise ValueError("request exceeds size limit")
        result = handle(json.loads(raw))
    except CalendarError:
        print('{"error":"calendar_unavailable"}')
        return 2
    except (ValueError, DeserializationError, binascii.Error, RecursionError):
        print('{"error":"invalid_witness_exchange"}')
        return 2
    print(json.dumps(result, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
