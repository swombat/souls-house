"""Bounded OpenTimestamps batching for salted resident-manifest digests.

The caller supplies SHA256 digests of the exact salted manifest bytes.  This
module only builds the local OpenTimestamps commitment tree and detached
proofs; submitting a commitment to calendars is deliberately out of scope.
"""

from __future__ import annotations

import io
from dataclasses import dataclass

from opentimestamps.core.op import OpAppend, OpSHA256
from opentimestamps.core.serialize import StreamSerializationContext
from opentimestamps.core.timestamp import (
    DetachedTimestampFile,
    Timestamp,
    make_merkle_tree,
)

_DIGEST_LENGTH = 32
MAX_LEAVES = 4096
_BATCH_DOMAIN = b"souls-house/resident-witness-batch/v1"


@dataclass(frozen=True)
class Batch:
    root: Timestamp
    leaves: dict[bytes, Timestamp]


def _validate_digest(digest: bytes, *, name: str = "digest") -> None:
    if type(digest) is not bytes:
        raise TypeError(f"{name} must be bytes")
    if len(digest) != _DIGEST_LENGTH:
        raise ValueError(f"{name} must be exactly {_DIGEST_LENGTH} bytes")


def prepare_batch(manifest_digests: list[bytes]) -> Batch:
    """Build a deterministic, bounded batch using portable OTS operations.

    Hash each leaf with a domain label first, so neither the single-resident
    root nor an exported sibling value is another resident's submitted digest.
    """
    if type(manifest_digests) is not list:
        raise TypeError("manifest_digests must be a list")
    if not manifest_digests:
        raise ValueError("manifest_digests must not be empty")
    if len(manifest_digests) > MAX_LEAVES:
        raise ValueError(f"manifest_digests exceeds the {MAX_LEAVES}-leaf limit")

    for digest in manifest_digests:
        _validate_digest(digest, name="manifest digest")
    if len(set(manifest_digests)) != len(manifest_digests):
        raise ValueError("manifest_digests must not contain duplicates")

    leaves = {digest: Timestamp(digest) for digest in sorted(manifest_digests)}
    commitments = [leaf.ops.add(OpAppend(_BATCH_DOMAIN)).ops.add(OpSHA256()) for leaf in leaves.values()]
    return Batch(make_merkle_tree(commitments), leaves)


def detached_proof(digest: bytes, tip: Timestamp) -> bytes:
    """Serialize a standard OTS detached file proof for one manifest digest.

    ``tip`` is the corresponding leaf Timestamp returned by ``prepare_batch``;
    its OTS operations carry that leaf to the shared batch root.
    """
    _validate_digest(digest)
    if not isinstance(tip, Timestamp):
        raise TypeError("tip must be an OpenTimestamps Timestamp")
    if tip.msg != digest:
        raise ValueError("tip does not commit to digest")

    detached = DetachedTimestampFile(OpSHA256(), tip)
    output = io.BytesIO()
    detached.serialize(StreamSerializationContext(output))
    return output.getvalue()
