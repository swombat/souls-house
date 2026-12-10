"""Download and SHA256-verify all pinned models at Docker build time only."""
from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tarfile
from urllib.request import urlopen

os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["DO_NOT_TRACK"] = "1"

PHONON_REPO = "FermionResearch/Phonon-2.5-English"
SEG_TAR_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
)
SEG_TAR_SHA256 = "24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488"
EMB_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx"
)
WHISPER_REPO = "Systran/faster-whisper-tiny"
WHISPER_REV = "d90ca5fe260221311c53c58e660288d3deb8d356"
WHISPER_FILES = ("config.json", "model.bin", "tokenizer.json", "vocabulary.txt")


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _fetch_bytes(url: str, timeout: int = 300) -> bytes:
    with urlopen(url, timeout=timeout) as resp:
        return resp.read()


def download(destination: str | Path) -> None:
    dest = Path(destination)
    manifest = json.loads(Path(__file__).with_name("model-sha256.json").read_text())

    # 1) Phonon-2.5-English (unpacked via fermion-research's pinned fetch, then SHA256-verified)
    from fermion._speech import fetch
    from fermion.transcribe import _resolve

    repo, key, pin, _ = _resolve(PHONON_REPO)
    phonon_cache = Path(fetch.ensure(repo, key, pin))
    phonon_out = dest / "phonon"
    phonon_out.mkdir(parents=True, exist_ok=True)
    for fname in ("config.json", "model.fermion", "packed_manifest.json"):
        src = phonon_cache / fname
        dst = phonon_out / fname
        shutil.copy2(src, dst)
        rel = f"phonon/{fname}"
        if _sha256_file(dst) != manifest[rel]:
            raise RuntimeError(f"SHA256 mismatch for {rel}")

    # 2) pyannote-segmentation-3.0 INT8 ONNX
    diar_out = dest / "diar"
    diar_out.mkdir(parents=True, exist_ok=True)
    tar_bytes = _fetch_bytes(SEG_TAR_URL)
    if _sha256_bytes(tar_bytes) != SEG_TAR_SHA256:
        raise RuntimeError("SHA256 mismatch for pyannote-segmentation tarball")
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:bz2") as tf:
        member = next(m for m in tf.getmembers() if m.name.endswith("/model.int8.onnx"))
        seg_bytes = tf.extractfile(member).read()
    seg_rel = "diar/pyannote-segmentation-3-0-int8.onnx"
    if _sha256_bytes(seg_bytes) != manifest[seg_rel]:
        raise RuntimeError(f"SHA256 mismatch for {seg_rel}")
    (dest / seg_rel).write_bytes(seg_bytes)

    # 3) WeSpeaker ResNet34 LM ONNX
    emb_bytes = _fetch_bytes(EMB_URL)
    emb_rel = "diar/wespeaker_en_voxceleb_resnet34_LM.onnx"
    if _sha256_bytes(emb_bytes) != manifest[emb_rel]:
        raise RuntimeError(f"SHA256 mismatch for {emb_rel}")
    (dest / emb_rel).write_bytes(emb_bytes)

    # 4) faster-whisper-tiny (MIT) for 20s English language ID
    whisper_out = dest / "whisper-tiny"
    whisper_out.mkdir(parents=True, exist_ok=True)
    for fname in WHISPER_FILES:
        url = f"https://huggingface.co/{WHISPER_REPO}/resolve/{WHISPER_REV}/{fname}"
        data = _fetch_bytes(url)
        rel = f"whisper-tiny/{fname}"
        if _sha256_bytes(data) != manifest[rel]:
            raise RuntimeError(f"SHA256 mismatch for {rel}")
        (dest / rel).write_bytes(data)


if __name__ == "__main__":
    download(sys.argv[1])
