"""Local split-channel call transcription pipeline (Phonon-2.5-English + ONNX diarization)."""
from __future__ import annotations

import gc
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import time
from typing import Callable

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["DO_NOT_TRACK"] = "1"

import numpy as np

from audio import (
    MAX_ELIGIBLE_DURATION_S,
    SAMPLE_RATE,
    apply_loudspeaker_echo_gate,
    decode_channel_f32_16k,
    detect_local_acoustic_activity,
    extract_language_windows_file,
    merge_spans,
    probe_audio_file,
    probe_stereo_split_file,
    segment_local_channel,
    stream_echo_gated_right_16k,
)
from diarizer import (
    DEFAULT_COS_THRESHOLD,
    DEFAULT_LINKAGE_METHOD,
    DEFAULT_MIN_CLUSTER_TOTAL_S,
    VALID_LINKAGE_METHODS,
    DiarizationBudgetExceeded,
    FastOnnxDiarizer,
    validate_clustering_params,
)

ENGINE_ID = "phonon-2.5-en"
SERVICE_VERSION = "1"
ENGLISH_MIN_PROB = 0.60
NON_ENGLISH_REJECT_PROB = 0.60
MAX_HOTWORDS = 25
COS_THRESHOLD = DEFAULT_COS_THRESHOLD
LINKAGE_METHOD = DEFAULT_LINKAGE_METHOD
MIN_CLUSTER_TOTAL_S = DEFAULT_MIN_CLUSTER_TOTAL_S
REMOTE_ACTIVE_PROB = 0.35
REMOTE_OVERLAP_PROB = 0.55


class ClientDisconnected(Exception):
    """Raised when the HTTP caller closes the connection mid-job."""


def _trim_heap() -> None:
    gc.collect()
    if sys.platform.startswith("linux"):
        try:
            import ctypes
            ctypes.CDLL("libc.so.6").malloc_trim(0)
        except Exception:
            pass


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_model_dir(model_dir: str | Path, manifest_path: Path | None = None) -> dict[str, str]:
    """Verify every baked model artifact against model-sha256.json before loading."""
    root = Path(model_dir)
    mpath = manifest_path or Path(__file__).with_name("model-sha256.json")
    manifest = json.loads(mpath.read_text())
    if not isinstance(manifest, dict) or not manifest:
        raise RuntimeError("Invalid model integrity manifest")
    for rel_path, expected in manifest.items():
        target = root / rel_path
        if not target.is_file():
            raise RuntimeError(f"Missing model file: {rel_path}")
        actual = sha256_file(target)
        if actual != expected:
            raise RuntimeError(f"Model integrity check failed for {rel_path}")
    return manifest


def sanitize_hotwords(hotwords: list[str] | None) -> list[str]:
    if not hotwords:
        return []
    seen: set[str] = set()
    out: list[str] = []
    for item in hotwords:
        if not isinstance(item, str):
            continue
        term = item.strip()
        if not term or term in seen:
            continue
        seen.add(term)
        out.append(term)
        if len(out) >= MAX_HOTWORDS:
            break
    return out


def build_scribe_words(raw_words: list[dict]) -> list[dict]:
    """Format sorted words in ElevenLabs Scribe's exact {type, text, start, end, speaker_id} shape."""
    ordered = sorted(
        (w for w in raw_words if w.get("text")),
        key=lambda w: (float(w["start"]), float(w["end"])),
    )
    out: list[dict] = []
    last_idx = len(ordered) - 1
    for idx, w in enumerate(ordered):
        start = round(float(w["start"]), 3)
        end = round(max(float(w["end"]), start), 3)
        spk = str(w["speaker_id"])
        out.append(
            {
                "type": "word",
                "text": str(w["text"]),
                "start": start,
                "end": end,
                "speaker_id": spk,
            }
        )
        if idx < last_idx:
            out.append(
                {
                    "type": "spacing",
                    "text": " ",
                    "start": end,
                    "end": end,
                    "speaker_id": spk,
                }
            )
    return out


def compute_cross_channel_overlaps(remote_words: list[dict], local_words: list[dict]) -> list[tuple[float, float]]:
    """Return [start, end] intervals where remote (Left) and local (Right) words overlap."""
    if not remote_words or not local_words:
        return []
    r_spans = [(float(w["start"]), float(w["end"])) for w in remote_words]
    l_spans = [(float(w["start"]), float(w["end"])) for w in local_words]
    return intersect_spans(r_spans, l_spans)


def intersect_spans(
    spans_a: list[tuple[float, float] | list[float]],
    spans_b: list[tuple[float, float] | list[float]],
) -> list[tuple[float, float]]:
    """Return all non-empty intersections between two span lists."""
    if not spans_a or not spans_b:
        return []
    a_sorted = sorted((float(s), float(e)) for s, e in spans_a if float(e) > float(s))
    b_sorted = sorted((float(s), float(e)) for s, e in spans_b if float(e) > float(s))
    spans: list[tuple[float, float]] = []
    j = 0
    for rs, re_ in a_sorted:
        while j < len(b_sorted) and b_sorted[j][1] <= rs:
            j += 1
        k = j
        while k < len(b_sorted) and b_sorted[k][0] < re_:
            ls, le = b_sorted[k]
            ov_s = max(rs, ls)
            ov_e = min(re_, le)
            if ov_e > ov_s:
                spans.append((ov_s, ov_e))
            k += 1
    return spans


def compute_remote_acoustic_activity(
    posteriors: np.ndarray,
    frame_s: float,
    threshold: float = REMOTE_ACTIVE_PROB,
) -> list[tuple[float, float]]:
    """Return [start, end] spans where any remote speaker is acoustically active."""
    if posteriors.ndim != 2 or posteriors.shape[0] == 0 or posteriors.shape[1] == 0:
        return []
    active = posteriors.max(axis=1) > threshold
    idx = np.flatnonzero(active)
    if len(idx) == 0:
        return []
    splits = np.where(np.diff(idx) > 1)[0] + 1
    runs = np.split(idx, splits)
    return [(float(r[0]) * frame_s, float(r[-1] + 1) * frame_s) for r in runs if len(r) > 0]


def compute_remote_overlap_spans(posteriors: np.ndarray, frame_s: float) -> list[tuple[float, float]]:
    """Return [start, end] spans where >=2 remote speakers are simultaneously active."""
    if posteriors.ndim != 2 or posteriors.shape[1] < 2:
        return []
    active_count = (posteriors > REMOTE_OVERLAP_PROB).sum(axis=1)
    ov_idx = np.flatnonzero(active_count >= 2)
    if len(ov_idx) == 0:
        return []
    splits = np.where(np.diff(ov_idx) > 1)[0] + 1
    runs = np.split(ov_idx, splits)
    return [(float(r[0]) * frame_s, float(r[-1] + 1) * frame_s) for r in runs if len(r) > 0]


class LocalTranscriptionPipeline:
    """End-to-end offline CPU transcription + diarization pipeline."""

    def __init__(self, model_dir: str | Path, num_threads: int = 4, verify: bool = True):
        self.model_dir = Path(model_dir)
        self.num_threads = num_threads
        os.environ["FERMION_CPU_THREADS"] = str(num_threads)
        if verify:
            verify_model_dir(self.model_dir)

        import fermion
        from faster_whisper import WhisperModel

        self.speech = fermion.load_speech(str(self.model_dir / "phonon"), quiet=True)
        self.diarizer = FastOnnxDiarizer(
            self.model_dir / "diar" / "pyannote-segmentation-3-0-int8.onnx",
            self.model_dir / "diar" / "wespeaker_en_voxceleb_resnet34_LM.onnx",
            num_threads=num_threads,
        )
        self.lid_model = WhisperModel(
            str(self.model_dir / "whisper-tiny"),
            device="cpu",
            compute_type="int8",
            cpu_threads=num_threads,
            local_files_only=True,
        )

    def warmup(self) -> None:
        """Run a short synthetic pass through all three models before advertising readiness."""
        rng = np.random.default_rng(0)
        sample = (rng.standard_normal(SAMPLE_RATE * 2) * 0.02).astype(np.float32)
        self.speech.transcribe_array_detailed(sample)
        self.diarizer.diarize(sample)
        self.lid_model.detect_language(sample)

    def transcribe_bytes(
        self,
        audio_bytes: bytes,
        *,
        hotwords: list[str] | None = None,
        tmp_dir: str | Path | None = None,
        check_cancelled: Callable[[], None] | None = None,
        max_duration_s: float = MAX_ELIGIBLE_DURATION_S,
        cos_threshold: float = COS_THRESHOLD,
        linkage_method: str = LINKAGE_METHOD,
        min_cluster_total_s: float = MIN_CLUSTER_TOTAL_S,
    ) -> dict:
        if not audio_bytes:
            raise ValueError("Empty audio payload")
        cos_threshold, linkage_method, min_cluster_total_s = validate_clustering_params(
            cos_threshold, linkage_method, min_cluster_total_s
        )
        t0 = time.perf_counter()
        clean_hotwords = sanitize_hotwords(hotwords)

        with tempfile.TemporaryDirectory(dir=tmp_dir, prefix="lt-") as work:
            in_path = Path(work) / "input.bin"
            in_path.write_bytes(audio_bytes)
            # Drop the caller's bytes reference inside this scope once written.
            del audio_bytes

            if check_cancelled:
                check_cancelled()
            channels, duration_s = probe_audio_file(in_path)
            audio_ms = int(round(duration_s * 1000.0))

            if duration_s > max_duration_s:
                return {
                    "eligible": False,
                    "reason": "too_long",
                    "metrics": {
                        "audio_ms": audio_ms,
                        "processing_ms": int(round((time.perf_counter() - t0) * 1000.0)),
                    },
                }

            if check_cancelled:
                check_cancelled()
            probe = probe_stereo_split_file(in_path, channels=channels, duration_s=duration_s)
            if not probe["eligible"]:
                return {
                    "eligible": False,
                    "reason": probe["reason"],
                    "metrics": {
                        "audio_ms": audio_ms,
                        "processing_ms": int(round((time.perf_counter() - t0) * 1000.0)),
                        "lr_corr": probe["lr_corr"],
                    },
                }

            if check_cancelled:
                check_cancelled()
            lang_windows = extract_language_windows_file(in_path, duration_s=duration_s, window_s=20.0)
            lang = ""
            lang_prob_f = 0.0
            best_en_prob = -1.0
            best_other: tuple[str, float] = ("", 0.0)
            confident_other: tuple[str, float] | None = None
            for win in lang_windows:
                if check_cancelled:
                    check_cancelled()
                w_lang, w_prob, _ = self.lid_model.detect_language(win)
                w_lang = str(w_lang or "")
                w_prob_f = float(w_prob or 0.0)
                if w_lang and w_lang != "en" and w_prob_f >= NON_ENGLISH_REJECT_PROB:
                    confident_other = (w_lang, w_prob_f)
                    break
                if w_lang == "en" and w_prob_f > best_en_prob:
                    best_en_prob = w_prob_f
                elif w_prob_f > best_other[1]:
                    best_other = (w_lang, w_prob_f)
            if confident_other is not None:
                lang, lang_prob_f = confident_other
            elif best_en_prob >= 0.0:
                lang, lang_prob_f = "en", best_en_prob
            else:
                lang, lang_prob_f = best_other
            del lang_windows
            if lang != "en" or lang_prob_f < ENGLISH_MIN_PROB:
                return {
                    "eligible": False,
                    "reason": "non_english",
                    "metrics": {
                        "audio_ms": audio_ms,
                        "processing_ms": int(round((time.perf_counter() - t0) * 1000.0)),
                        "lr_corr": probe["lr_corr"],
                        "language": lang,
                        "language_prob": round(lang_prob_f, 4),
                    },
                }

            # 1) Remote system audio on Left: decode Left only, run Phonon ASR + ONNX diarization -> speaker_1..K
            if check_cancelled:
                check_cancelled()
            L = decode_channel_f32_16k(in_path, 0)
            if audio_ms == 0:
                audio_ms = int(round((len(L) / float(SAMPLE_RATE)) * 1000.0))

            if check_cancelled:
                check_cancelled()
            res_L = self.speech.transcribe_array_detailed(L, hotwords=clean_hotwords)

            if check_cancelled:
                check_cancelled()
            try:
                post_L, frame_s = self.diarizer.diarize(
                    L,
                    cos_threshold=cos_threshold,
                    linkage_method=linkage_method,
                    min_cluster_total_s=min_cluster_total_s,
                    check_cancelled=check_cancelled,
                )
            except DiarizationBudgetExceeded:
                del L, res_L
                _trim_heap()
                return {
                    "eligible": False,
                    "reason": "diarization_budget_exceeded",
                    "metrics": {
                        "audio_ms": audio_ms,
                        "processing_ms": int(round((time.perf_counter() - t0) * 1000.0)),
                        "lr_corr": probe["lr_corr"],
                        "language": lang,
                        "language_prob": round(lang_prob_f, 4),
                    },
                }
            remote_words: list[dict] = []
            for w in res_L.words:
                text = str(w.get("text", "")).strip()
                if not text:
                    continue
                ws = float(w["start"])
                we = float(w["end"])
                fa = min(len(post_L) - 1, max(0, int(ws / frame_s)))
                fb = min(len(post_L), max(fa + 1, int(np.ceil(we / frame_s))))
                mean_p = post_L[fa:fb].mean(axis=0)
                pk = int(np.argmax(mean_p))
                remote_words.append(
                    {
                        "start": ws,
                        "end": we,
                        "text": text,
                        "speaker_id": f"speaker_{pk + 1}",
                    }
                )

            remote_overlaps = compute_remote_overlap_spans(post_L, frame_s)
            remote_activity = merge_spans(
                compute_remote_acoustic_activity(post_L, frame_s)
                + [(w["start"], w["end"]) for w in remote_words],
                gap_s=0.10,
            )
            # Free Left channel and posteriors before streaming Right to keep peak RSS bounded.
            del L, post_L, res_L
            _trim_heap()

            # 2) Local microphone on Right: stream echo-gated Right, detect acoustic activity + ASR -> speaker_0
            if check_cancelled:
                check_cancelled()
            R_clean = stream_echo_gated_right_16k(in_path, check_cancelled=check_cancelled)
            local_acoustic = detect_local_acoustic_activity(R_clean, sr=SAMPLE_RATE)
            local_segs = segment_local_channel(R_clean, sr=SAMPLE_RATE)
            local_words: list[dict] = []
            for s_sec, e_sec in local_segs:
                if check_cancelled:
                    check_cancelled()
                chunk = R_clean[int(s_sec * SAMPLE_RATE) : int(e_sec * SAMPLE_RATE)].copy()
                if len(chunk) == 0:
                    continue
                c_rms = float(np.sqrt(np.dot(chunk, chunk) / len(chunk)))
                if c_rms > 0:
                    chunk = np.clip(chunk * (0.05 / c_rms), -0.98, 0.98).astype(np.float32)
                res_R = self.speech.transcribe_array_detailed(chunk, hotwords=clean_hotwords)
                for w in res_R.words:
                    text = str(w.get("text", "")).strip()
                    if not text:
                        continue
                    local_words.append(
                        {
                            "start": s_sec + float(w["start"]),
                            "end": s_sec + float(w["end"]),
                            "text": text,
                            "speaker_id": "speaker_0",
                        }
                    )
            del R_clean
            _trim_heap()

            local_activity = merge_spans(
                local_acoustic + [(w["start"], w["end"]) for w in local_words],
                gap_s=0.10,
            )
            cross_overlaps = intersect_spans(remote_activity, local_activity)
            overlap_spans = merge_spans(remote_overlaps + cross_overlaps, gap_s=0.10)

            all_words = remote_words + local_words
            scribe_words = build_scribe_words(all_words)
            unique_speakers = {w["speaker_id"] for w in all_words}
            processing_ms = int(round((time.perf_counter() - t0) * 1000.0))

            return {
                "eligible": True,
                "engine": ENGINE_ID,
                "words": scribe_words,
                "overlap_spans": overlap_spans,
                "metrics": {
                    "audio_ms": audio_ms,
                    "processing_ms": processing_ms,
                    "lr_corr": probe["lr_corr"],
                    "language": lang,
                    "language_prob": round(lang_prob_f, 4),
                    "speaker_count": len(unique_speakers),
                    "local_speaker_id": "speaker_0",
                },
            }
