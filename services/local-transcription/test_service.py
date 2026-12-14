"""Unit, HTTP contract, and optional real-model offline tests for local-transcription."""
from __future__ import annotations

import io
import json
import os
from pathlib import Path
import threading
import time
import unittest
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import numpy as np
import soundfile as sf

from audio import (
    SAMPLE_RATE,
    apply_loudspeaker_echo_gate,
    decode_audio_16k,
    detect_local_acoustic_activity,
    extract_language_window,
    extract_language_windows_file,
    merge_spans,
    probe_stereo_split,
    segment_local_channel,
)
from diarizer import DiarizationBudgetExceeded, FastOnnxDiarizer
from pipeline import (
    COS_THRESHOLD,
    ENGINE_ID,
    LINKAGE_METHOD,
    MIN_CLUSTER_TOTAL_S,
    SERVICE_VERSION,
    LocalTranscriptionPipeline,
    build_scribe_words,
    compute_cross_channel_overlaps,
    compute_remote_acoustic_activity,
    compute_remote_overlap_spans,
    intersect_spans,
    sanitize_hotwords,
    verify_model_dir,
)
from server import make_server, parse_multipart


def _encode_wav(samples: np.ndarray, sr: int = SAMPLE_RATE) -> bytes:
    buf = io.BytesIO()
    sf.write(buf, samples, sr, format="WAV", subtype="PCM_16")
    return buf.getvalue()


def _build_multipart(fields: list[tuple[str, bytes, str | None]], boundary: str = "testboundary123") -> tuple[str, bytes]:
    parts = []
    for name, data, filename in fields:
        disp = f'form-data; name="{name}"'
        if filename:
            disp += f'; filename="{filename}"'
        head = f"--{boundary}\r\nContent-Disposition: {disp}\r\n\r\n".encode("utf-8")
        parts.append(head + data + b"\r\n")
    parts.append(f"--{boundary}--\r\n".encode("utf-8"))
    return f"multipart/form-data; boundary={boundary}", b"".join(parts)


class AudioProbeTests(unittest.TestCase):
    def test_decode_and_probe_mono_rejected(self):
        rng = np.random.default_rng(1)
        mono = (rng.standard_normal(SAMPLE_RATE * 2) * 0.1).astype(np.float32)
        wav = _encode_wav(mono)
        samples, ch, audio_ms = decode_audio_16k(wav)
        self.assertEqual(ch, 1)
        self.assertEqual(audio_ms, 2000)
        probe = probe_stereo_split(samples)
        self.assertFalse(probe["eligible"])
        self.assertEqual(probe["reason"], "mono_audio")

    def test_probe_correlated_dual_mono_rejected(self):
        rng = np.random.default_rng(2)
        sig = (rng.standard_normal(SAMPLE_RATE * 3) * 0.1).astype(np.float32)
        stereo = np.stack([sig, sig * 0.95], axis=1)
        probe = probe_stereo_split(stereo)
        self.assertFalse(probe["eligible"])
        self.assertEqual(probe["reason"], "correlated_audio")
        self.assertGreater(probe["lr_corr"], 0.99)

    def test_probe_silent_channel_rejected(self):
        rng = np.random.default_rng(3)
        L = (rng.standard_normal(SAMPLE_RATE * 3) * 0.1).astype(np.float32)
        R = np.zeros_like(L)
        probe = probe_stereo_split(np.stack([L, R], axis=1))
        self.assertFalse(probe["eligible"])
        self.assertEqual(probe["reason"], "silent_channel")

    def test_probe_uncorrelated_split_call_accepted(self):
        rng = np.random.default_rng(4)
        L = (rng.standard_normal(SAMPLE_RATE * 5) * 0.1).astype(np.float32)
        # Quiet local mic (-36 dB) on Right, independent of Left
        R = (rng.standard_normal(SAMPLE_RATE * 5) * 0.0015).astype(np.float32)
        probe = probe_stereo_split(np.stack([L, R], axis=1))
        self.assertTrue(probe["eligible"])
        self.assertIsNone(probe["reason"])
        self.assertLess(abs(probe["lr_corr"]), 0.05)

    def test_loudspeaker_echo_gate_suppresses_lagged_bleed_keeps_local_speech(self):
        rng = np.random.default_rng(5)
        n = SAMPLE_RATE * 4
        L = np.zeros(n, dtype=np.float32)
        R = np.zeros(n, dtype=np.float32)
        # 0.5s..1.5s: remote talks on L and bleeds into R with 25ms lag
        L[8000:24000] = (rng.standard_normal(16000) * 0.15).astype(np.float32)
        lag = 400  # 25 ms
        R[8000 + lag : 24000 + lag] = L[8000:24000] * 0.08
        # 2.5s..3.5s: local speaker talks independently on R
        R[40000:56000] = (rng.standard_normal(16000) * 0.05).astype(np.float32)

        R_clean = apply_loudspeaker_echo_gate(L, R, sr=SAMPLE_RATE)
        echo_rms = float(np.sqrt(np.mean(R_clean[9600:24000] ** 2)))
        local_rms = float(np.sqrt(np.mean(R_clean[40000:56000] ** 2)))
        self.assertLess(echo_rms, 1e-4)
        self.assertGreater(local_rms, 0.04)

    def test_extract_language_window_picks_active_window(self):
        n = SAMPLE_RATE * 40
        L = np.zeros(n, dtype=np.float32)
        R = np.zeros(n, dtype=np.float32)
        rng = np.random.default_rng(6)
        L[SAMPLE_RATE * 20 : SAMPLE_RATE * 35] = (rng.standard_normal(SAMPLE_RATE * 15) * 0.2).astype(np.float32)
        win = extract_language_window(L, R, sr=SAMPLE_RATE, window_s=15.0)
        self.assertEqual(len(win), SAMPLE_RATE * 15)
        self.assertGreater(float(np.sqrt(np.mean(win ** 2))), 0.05)

    def test_extract_language_window_does_not_boost_quiet_channel_noise(self):
        # Regression: speech on Left + low-level room noise on Right must not
        # amplify Right's noise floor into the language-detection window.
        n = SAMPLE_RATE * 20
        rng = np.random.default_rng(12)
        t = np.arange(n, dtype=np.float32) / SAMPLE_RATE
        L = (0.12 * np.sin(2 * np.pi * 220.0 * t)).astype(np.float32)
        R = (rng.standard_normal(n) * 0.0005).astype(np.float32)
        win = extract_language_window(L, R, sr=SAMPLE_RATE, window_s=20.0)
        corr_l = abs(float(np.corrcoef(win, L)[0, 1]))
        corr_r = abs(float(np.corrcoef(win, R)[0, 1]))
        self.assertGreater(corr_l, 0.999)
        self.assertLess(corr_r, 0.05)

    def test_extract_language_windows_file_ranks_by_raw_rms_not_post_norm_noise(self):
        # Regression: 90s stereo recording where 10% slice is low-level
        # stationary noise (low crest factor) and 35% slice has spiky speech-like
        # bursts on Left (high crest factor) + quiet room noise on Right.
        import tempfile

        n = SAMPLE_RATE * 90
        rng = np.random.default_rng(13)
        L = (rng.standard_normal(n) * 0.0002).astype(np.float32)
        R = (rng.standard_normal(n) * 0.0002).astype(np.float32)
        # 10% slice (9s..29s): uniform low-crest noise at rms ~0.001
        L[SAMPLE_RATE * 9 : SAMPLE_RATE * 29] = rng.uniform(-0.0017, 0.0017, SAMPLE_RATE * 20).astype(np.float32)
        R[SAMPLE_RATE * 9 : SAMPLE_RATE * 29] = rng.uniform(-0.0017, 0.0017, SAMPLE_RATE * 20).astype(np.float32)
        # 35% slice (31.5s..51.5s): spiky speech-like signal on Left (high peak, higher raw RMS)
        seg_a = int(SAMPLE_RATE * 31.5)
        seg_b = int(SAMPLE_RATE * 51.5)
        t = np.arange(seg_b - seg_a, dtype=np.float32) / SAMPLE_RATE
        speech = (0.08 * np.sin(2 * np.pi * 300.0 * t)).astype(np.float32)
        speech[::4000] = 0.85  # high crest factor spike
        L[seg_a:seg_b] = speech

        wav = _encode_wav(np.stack([L, R], axis=1))
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "call.wav"
            p.write_bytes(wav)
            windows = extract_language_windows_file(p, duration_s=90.0, window_s=20.0)
        self.assertEqual(len(windows), 3)
        # First-ranked window must be the 35% speech slice, not the 10% stationary noise slice.
        corr_speech = abs(float(np.corrcoef(windows[0], speech)[0, 1]))
        self.assertGreater(corr_speech, 0.99)

    def test_segment_local_channel_and_merge_spans(self):
        n = SAMPLE_RATE * 6
        R = np.zeros(n, dtype=np.float32)
        rng = np.random.default_rng(7)
        R[SAMPLE_RATE * 1 : SAMPLE_RATE * 2] = (rng.standard_normal(SAMPLE_RATE) * 0.03).astype(np.float32)
        R[SAMPLE_RATE * 4 : SAMPLE_RATE * 5] = (rng.standard_normal(SAMPLE_RATE) * 0.03).astype(np.float32)
        segs = segment_local_channel(R)
        self.assertEqual(len(segs), 2)
        merged = merge_spans([(1.0, 2.0), (2.02, 3.0), (5.0, 6.0)], gap_s=0.05)
        self.assertEqual(merged, [[1.0, 3.0], [5.0, 6.0]])


class PipelineFormatTests(unittest.TestCase):
    def test_build_scribe_words_exact_shape(self):
        words = build_scribe_words(
            [
                {"start": 1.5, "end": 1.9, "text": "world", "speaker_id": "speaker_1"},
                {"start": 1.0, "end": 1.4, "text": "Hello", "speaker_id": "speaker_0"},
            ]
        )
        self.assertEqual(
            words,
            [
                {"type": "word", "text": "Hello", "start": 1.0, "end": 1.4, "speaker_id": "speaker_0"},
                {"type": "spacing", "text": " ", "start": 1.4, "end": 1.4, "speaker_id": "speaker_0"},
                {"type": "word", "text": "world", "start": 1.5, "end": 1.9, "speaker_id": "speaker_1"},
            ],
        )

    def test_cross_channel_and_remote_overlaps(self):
        remote = [{"start": 1.0, "end": 2.5, "text": "hi", "speaker_id": "speaker_1"}]
        local = [{"start": 2.0, "end": 3.0, "text": "yes", "speaker_id": "speaker_0"}]
        cross = compute_cross_channel_overlaps(remote, local)
        self.assertEqual(merge_spans(cross), [[2.0, 2.5]])

        post = np.zeros((10, 2), dtype=np.float32)
        post[3:6, 0] = 0.8
        post[4:7, 1] = 0.8
        rem = compute_remote_overlap_spans(post, frame_s=0.5)
        self.assertEqual(merge_spans(rem), [[2.0, 3.0]])

    def test_acoustic_cross_channel_overlap_catches_unrecognized_local_interjection(self):
        # Regression for Mira's review: remote phrase at 10-16s on Left, quiet
        # local interjection at 12-13s on Right that yields ZERO recognized words.
        post = np.zeros((40, 1), dtype=np.float32)  # 0.5s frames -> 20s total
        post[20:32, 0] = 0.85  # 10.0s .. 16.0s remote speech
        remote_activity = compute_remote_acoustic_activity(post, frame_s=0.5)

        rng = np.random.default_rng(11)
        R_clean = np.zeros(SAMPLE_RATE * 20, dtype=np.float32)
        R_clean[SAMPLE_RATE * 12 : SAMPLE_RATE * 13] = (
            rng.standard_normal(SAMPLE_RATE) * 0.008
        ).astype(np.float32)
        local_activity = detect_local_acoustic_activity(R_clean, sr=SAMPLE_RATE)

        # Even with zero recognized local words, acoustic intersection flags 12-13s.
        cross = merge_spans(intersect_spans(remote_activity, local_activity), gap_s=0.10)
        self.assertTrue(cross, "Expected acoustic overlap span despite zero local ASR words")
        self.assertLessEqual(cross[0][0], 12.0)
        self.assertGreaterEqual(cross[0][1], 13.0)

    def test_sanitize_hotwords_caps_and_dedups(self):
        raw = [f"term_{i}" for i in range(30)] + ["term_0", "  ", ""]
        cleaned = sanitize_hotwords(raw)
        self.assertEqual(len(cleaned), 25)
        self.assertEqual(cleaned[0], "term_0")

    def test_verify_model_dir_fails_closed_on_missing(self):
        with self.assertRaises(RuntimeError):
            verify_model_dir("/nonexistent-model-dir-for-test")

    def test_pipeline_language_gate_checks_fallback_slices(self):
        # Build a 90s uncorrelated stereo WAV so extract_language_windows_file yields 3 slices.
        n = SAMPLE_RATE * 90
        rng = np.random.default_rng(14)
        L = (rng.standard_normal(n) * 0.08).astype(np.float32)
        R = (rng.standard_normal(n) * 0.01).astype(np.float32)
        wav = _encode_wav(np.stack([L, R], axis=1))

        class StubLid:
            def __init__(self, answers):
                self._answers = list(answers)
                self.calls = 0

            def detect_language(self, _audio):
                ans = self._answers[min(self.calls, len(self._answers) - 1)]
                self.calls += 1
                return ans[0], ans[1], []

        class StubSpeech:
            def transcribe_array_detailed(self, _audio, hotwords=None):
                return type("Res", (), {"words": [{"start": 1.0, "end": 1.5, "text": "hello"}]})()

        class StubDiarizer:
            def __init__(self):
                self.seen_cos_threshold = None
                self.seen_linkage_method = None
                self.seen_min_cluster_total_s = None

            def diarize(
                self,
                _audio,
                cos_threshold=0.65,
                linkage_method="average",
                min_cluster_total_s=30.0,
                check_cancelled=None,
            ):
                self.seen_cos_threshold = cos_threshold
                self.seen_linkage_method = linkage_method
                self.seen_min_cluster_total_s = min_cluster_total_s
                return np.ones((20, 1), dtype=np.float32), 0.5

        # Case 1: slice 1 looks like noise ("fi", 0.46), slice 2 is confident English -> eligible!
        pipe = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe.lid_model = StubLid([("fi", 0.46), ("en", 0.94), ("en", 0.91)])
        pipe.speech = StubSpeech()
        pipe.diarizer = StubDiarizer()
        out = pipe.transcribe_bytes(wav)
        self.assertTrue(out["eligible"])
        self.assertEqual(pipe.lid_model.calls, 3)
        self.assertEqual(out["metrics"]["language"], "en")
        self.assertGreaterEqual(out["metrics"]["language_prob"], 0.9)

        # Case 2: conflicting confident non-English first (es .98 / es .96 / en .91) -> rejected.
        pipe2 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe2.lid_model = StubLid([("es", 0.98), ("es", 0.96), ("en", 0.91)])
        pipe2.speech = StubSpeech()
        pipe2.diarizer = StubDiarizer()
        out2 = pipe2.transcribe_bytes(wav)
        self.assertFalse(out2["eligible"])
        self.assertEqual(out2["reason"], "non_english")
        self.assertEqual(pipe2.lid_model.calls, 1)
        self.assertEqual(out2["metrics"]["language"], "es")
        self.assertAlmostEqual(out2["metrics"]["language_prob"], 0.98, places=4)

        # Case 3: confident English first, conflicting confident non-English later -> still rejected.
        pipe3 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe3.lid_model = StubLid([("en", 0.91), ("es", 0.98), ("es", 0.96)])
        pipe3.speech = StubSpeech()
        pipe3.diarizer = StubDiarizer()
        out3 = pipe3.transcribe_bytes(wav)
        self.assertFalse(out3["eligible"])
        self.assertEqual(out3["reason"], "non_english")
        self.assertEqual(pipe3.lid_model.calls, 2)
        self.assertEqual(out3["metrics"]["language"], "es")
        self.assertAlmostEqual(out3["metrics"]["language_prob"], 0.98, places=4)

        # Case 4: confident English on slices 1 & 2, confident non-English on slice 3 -> rejected.
        pipe4 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe4.lid_model = StubLid([("en", 0.91), ("en", 0.94), ("es", 0.96)])
        pipe4.speech = StubSpeech()
        pipe4.diarizer = StubDiarizer()
        out4 = pipe4.transcribe_bytes(wav)
        self.assertFalse(out4["eligible"])
        self.assertEqual(out4["reason"], "non_english")
        self.assertEqual(pipe4.lid_model.calls, 3)
        self.assertEqual(out4["metrics"]["language"], "es")
        self.assertAlmostEqual(out4["metrics"]["language_prob"], 0.96, places=4)

        # Case 5: all 3 slices are low-confidence non-English -> rejected after checking all 3.
        pipe5 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe5.lid_model = StubLid([("fi", 0.46), ("de", 0.35), ("fr", 0.40)])
        pipe5.speech = StubSpeech()
        pipe5.diarizer = StubDiarizer()
        out5 = pipe5.transcribe_bytes(wav)
        self.assertFalse(out5["eligible"])
        self.assertEqual(out5["reason"], "non_english")
        self.assertEqual(pipe5.lid_model.calls, 3)
        self.assertEqual(out5["metrics"]["language"], "fi")

        # Case 6: custom cos_threshold and linkage_method are forwarded to diarizer.
        pipe6 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe6.lid_model = StubLid([("en", 0.95), ("en", 0.92), ("en", 0.91)])
        pipe6.speech = StubSpeech()
        pipe6.diarizer = StubDiarizer()
        out6 = pipe6.transcribe_bytes(wav, cos_threshold=0.60, linkage_method="complete")
        self.assertTrue(out6["eligible"])
        self.assertAlmostEqual(pipe6.diarizer.seen_cos_threshold, 0.60, places=6)
        self.assertEqual(pipe6.diarizer.seen_linkage_method, "complete")

        # Case 7: invalid clustering params fail fast before decoding/inference.
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, cos_threshold=0.0)
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, cos_threshold=0.54)
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, cos_threshold=0.69)
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, linkage_method="ward")
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, min_cluster_total_s=7.9)
        with self.assertRaises(ValueError):
            pipe6.transcribe_bytes(wav, min_cluster_total_s=60.1)

        # Case 8: DiarizationBudgetExceeded declines cleanly instead of crashing.
        class OverBudgetDiarizer:
            def diarize(
                self,
                _audio,
                cos_threshold=0.65,
                linkage_method="average",
                min_cluster_total_s=30.0,
                check_cancelled=None,
            ):
                raise DiarizationBudgetExceeded("over budget")

        pipe8 = LocalTranscriptionPipeline.__new__(LocalTranscriptionPipeline)
        pipe8.lid_model = StubLid([("en", 0.95), ("en", 0.92), ("en", 0.91)])
        pipe8.speech = StubSpeech()
        pipe8.diarizer = OverBudgetDiarizer()
        out8 = pipe8.transcribe_bytes(wav)
        self.assertFalse(out8["eligible"])
        self.assertEqual(out8["reason"], "diarization_budget_exceeded")
        self.assertEqual(out8["metrics"]["language"], "en")

    def test_diarizer_projection_budget_declines_before_allocation(self):
        import diarizer as diarizer_mod

        diar = FastOnnxDiarizer.__new__(FastOnnxDiarizer)
        diar.window_size = SAMPLE_RATE * 10
        diar.sample_rate = SAMPLE_RATE

        # Synthetic two-hour call shape (~424k frames at 589 frames/10s) with 60
        # mutually orthogonal surviving clusters: 2 * 424,083 * 60 * 4 ≈ 194 MiB
        # exceeds the 128 MiB budget and must raise before np.zeros allocates it.
        k = 60
        embs = np.eye(k, dtype=np.float32)
        probs = np.zeros((k, 589, 1), dtype=np.float32)
        probs[:, :, 0] = 0.9
        feat = {
            "n_samples": SAMPLE_RATE * 7200,
            "starts": [i * SAMPLE_RATE * 10 for i in range(k)],
            "probs": probs,
            "pairs": [(i, 0) for i in range(k)],
            "embs": embs,
            "durs": np.full(k, 9.0, dtype=np.float32),
        }
        real_zeros = np.zeros
        attempted_shapes: list[tuple] = []

        def guarded_zeros(shape, *args, **kwargs):
            attempted_shapes.append(shape if isinstance(shape, tuple) else (shape,))
            if isinstance(shape, tuple) and len(shape) == 2 and shape[0] > 100_000 and shape[1] >= k:
                raise AssertionError(f"Attempted oversized allocation {shape}")
            return real_zeros(shape, *args, **kwargs)

        with mock.patch.object(diarizer_mod.np, "zeros", side_effect=guarded_zeros):
            with self.assertRaises(DiarizationBudgetExceeded):
                diar._cluster_and_project(
                    feat,
                    cos_threshold=0.68,
                    linkage_method="average",
                    min_anchor_dur=2.2,
                    min_cluster_total_s=8.0,
                )
        oversized = [s for s in attempted_shapes if len(s) == 2 and s[0] > 1000]
        self.assertEqual(oversized, [])

    def test_diarizer_clustering_respects_cos_threshold_and_linkage(self):
        diar = FastOnnxDiarizer.__new__(FastOnnxDiarizer)
        diar.window_size = SAMPLE_RATE * 10
        diar.sample_rate = SAMPLE_RATE

        def _unit(v):
            arr = np.asarray(v, dtype=np.float32)
            return arr / np.linalg.norm(arr)

        # Two speaker groups with cosine similarity ~0.38 (distance ~0.62):
        # merges at 0.68, splits at 0.55.
        e_a = _unit([1.0, 0.0, 0.0])
        e_b = _unit([0.38, np.sqrt(1.0 - 0.38 ** 2), 0.0])
        embs = np.stack([e_a, e_a, e_b, e_b], axis=0)
        probs = np.zeros((4, 10, 2), dtype=np.float32)
        probs[:, :, 0] = 0.9
        feat = {
            "n_samples": SAMPLE_RATE * 20,
            "starts": [0, SAMPLE_RATE * 3, SAMPLE_RATE * 6, SAMPLE_RATE * 9],
            "probs": probs,
            "pairs": [(0, 0), (1, 0), (2, 0), (3, 0)],
            "embs": embs,
            "durs": np.array([5.0, 5.0, 5.0, 5.0], dtype=np.float32),
        }
        post_loose, _ = diar._cluster_and_project(
            feat, cos_threshold=0.68, linkage_method="average", min_anchor_dur=2.2, min_cluster_total_s=8.0
        )
        post_tight, _ = diar._cluster_and_project(
            feat, cos_threshold=0.55, linkage_method="average", min_anchor_dur=2.2, min_cluster_total_s=8.0
        )
        self.assertEqual(post_loose.shape[1], 1)
        self.assertEqual(post_tight.shape[1], 2)

        # Linkage difference: 3 points on an arc at 0°, 35°, 70°.
        # d(0°, 35°) = 1 - cos(35°) ≈ 0.181, d(35°, 70°) ≈ 0.181, d(0°, 70°) = 1 - cos(70°) ≈ 0.658.
        # After {0°, 35°} merge, distance to 70° is:
        #   average: (0.181 + 0.658) / 2 ≈ 0.420  -> merges at t=0.55 (1 cluster)
        #   complete: max(0.181, 0.658) ≈ 0.658   -> stays split at t=0.55 (2 clusters)
        angles = [0.0, np.deg2rad(35.0), np.deg2rad(70.0)]
        arc_embs = np.stack([_unit([np.cos(a), np.sin(a), 0.0]) for a in angles], axis=0)
        arc_probs = np.zeros((3, 10, 2), dtype=np.float32)
        arc_probs[:, :, 0] = 0.9
        arc_feat = {
            "n_samples": SAMPLE_RATE * 20,
            "starts": [0, SAMPLE_RATE * 3, SAMPLE_RATE * 6],
            "probs": arc_probs,
            "pairs": [(0, 0), (1, 0), (2, 0)],
            "embs": arc_embs,
            "durs": np.array([9.0, 9.0, 9.0], dtype=np.float32),
        }
        post_avg, _ = diar._cluster_and_project(
            arc_feat, cos_threshold=0.55, linkage_method="average", min_anchor_dur=2.2, min_cluster_total_s=8.0
        )
        post_cmp, _ = diar._cluster_and_project(
            arc_feat, cos_threshold=0.55, linkage_method="complete", min_anchor_dur=2.2, min_cluster_total_s=8.0
        )
        self.assertEqual(post_avg.shape[1], 1)
        self.assertEqual(post_cmp.shape[1], 2)

    def test_diarizer_min_cluster_total_s_folds_small_clusters(self):
        diar = FastOnnxDiarizer.__new__(FastOnnxDiarizer)
        diar.window_size = SAMPLE_RATE * 10
        diar.sample_rate = SAMPLE_RATE

        e_major = np.array([1.0, 0.0, 0.0], dtype=np.float32)
        e_small = np.array([0.0, 1.0, 0.0], dtype=np.float32)
        # Major speaker: 4 x 9.0 s = 36.0 s; small fragment cluster: 2 x 5.0 s = 10.0 s.
        embs = np.stack([e_major, e_major, e_major, e_major, e_small, e_small], axis=0)
        probs = np.zeros((6, 10, 2), dtype=np.float32)
        probs[:, :, 0] = 0.9
        feat = {
            "n_samples": SAMPLE_RATE * 30,
            "starts": [i * SAMPLE_RATE * 3 for i in range(6)],
            "probs": probs,
            "pairs": [(i, 0) for i in range(6)],
            "embs": embs,
            "durs": np.array([9.0, 9.0, 9.0, 9.0, 5.0, 5.0], dtype=np.float32),
        }
        post_8, _ = diar._cluster_and_project(
            feat, cos_threshold=0.65, linkage_method="average", min_anchor_dur=2.2, min_cluster_total_s=8.0
        )
        post_30, _ = diar._cluster_and_project(
            feat, cos_threshold=0.65, linkage_method="average", min_anchor_dur=2.2, min_cluster_total_s=30.0
        )
        self.assertEqual(post_8.shape[1], 2)
        self.assertEqual(post_30.shape[1], 1)
        # Small-cluster frames (window 5 starts at 15 s -> frames 15..25) are folded
        # into the surviving cluster, not dropped.
        self.assertGreater(float(post_30[20:25, 0].max()), 0.5)


class FakePipeline:
    def __init__(self, delay_s: float = 0.0, response: dict | None = None):
        self.delay_s = delay_s
        self.response = response or {
            "eligible": True,
            "engine": ENGINE_ID,
            "words": [
                {"type": "word", "text": "hello", "start": 0.1, "end": 0.4, "speaker_id": "speaker_0"}
            ],
            "overlap_spans": [],
            "metrics": {
                "audio_ms": 2000,
                "processing_ms": 12,
                "lr_corr": -0.002,
                "language": "en",
                "language_prob": 0.99,
                "speaker_count": 1,
                "local_speaker_id": "speaker_0",
            },
        }
        self.seen_hotwords = None
        self.seen_cos_threshold = None
        self.seen_linkage_method = None
        self.seen_min_cluster_total_s = None
        self.started = threading.Event()
        self.release = threading.Event()

    def transcribe_bytes(
        self,
        audio_bytes,
        *,
        hotwords=None,
        tmp_dir=None,
        check_cancelled=None,
        cos_threshold=COS_THRESHOLD,
        linkage_method=LINKAGE_METHOD,
        min_cluster_total_s=MIN_CLUSTER_TOTAL_S,
    ):
        self.seen_hotwords = hotwords
        self.seen_cos_threshold = cos_threshold
        self.seen_linkage_method = linkage_method
        self.seen_min_cluster_total_s = min_cluster_total_s
        self.started.set()
        if self.delay_s > 0:
            self.release.wait(timeout=self.delay_s)
        return self.response


class ServerContractTests(unittest.TestCase):
    TOKEN = "test-secret-token-0123456789abcdef"

    def _start_server(self, pipeline):
        srv = make_server(pipeline, self.TOKEN, host="127.0.0.1", port=0)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        self.addCleanup(srv.shutdown)
        self.addCleanup(srv.server_close)
        return f"http://127.0.0.1:{srv.server_port}"

    def test_health_and_404(self):
        base = self._start_server(FakePipeline())
        with urlopen(f"{base}/health") as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Cache-Control"), "no-store")
            body = json.loads(resp.read())
            self.assertEqual(
                body,
                {"ready": True, "busy": False, "engine": ENGINE_ID, "version": SERVICE_VERSION},
            )

        with self.assertRaises(HTTPError) as ctx:
            urlopen(f"{base}/nope")
        self.assertEqual(ctx.exception.code, 404)

    def test_auth_and_bad_request(self):
        base = self._start_server(FakePipeline())
        ct, body = _build_multipart([("audio", b"RIFFdata", "call.wav")])
        req = Request(f"{base}/transcribe", data=body, headers={"Content-Type": ct, "Authorization": "Bearer wrong"})
        with self.assertRaises(HTTPError) as ctx:
            urlopen(req)
        self.assertEqual(ctx.exception.code, 401)

        req_bad = Request(
            f"{base}/transcribe",
            data=b"not-multipart",
            headers={"Content-Type": "text/plain", "Authorization": f"Bearer {self.TOKEN}"},
        )
        with self.assertRaises(HTTPError) as ctx:
            urlopen(req_bad)
        self.assertEqual(ctx.exception.code, 400)

    def test_transcribe_success_and_hotwords(self):
        fake = FakePipeline()
        base = self._start_server(fake)
        ct, body = _build_multipart(
            [
                ("audio", b"fake-audio-bytes", "call.mp3"),
                ("hotwords", json.dumps(["souls.house", "Lume"]).encode("utf-8"), None),
            ]
        )
        req = Request(
            f"{base}/transcribe",
            data=body,
            headers={"Content-Type": ct, "Authorization": f"Bearer {self.TOKEN}"},
        )
        with urlopen(req) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Cache-Control"), "no-store")
            data = json.loads(resp.read())
            self.assertTrue(data["eligible"])
            self.assertEqual(data["engine"], ENGINE_ID)
            self.assertEqual(fake.seen_hotwords, ["souls.house", "Lume"])
            self.assertAlmostEqual(COS_THRESHOLD, 0.65, places=6)
            self.assertAlmostEqual(MIN_CLUSTER_TOTAL_S, 30.0, places=6)
            self.assertAlmostEqual(fake.seen_cos_threshold, COS_THRESHOLD, places=6)
            self.assertEqual(fake.seen_linkage_method, LINKAGE_METHOD)
            self.assertAlmostEqual(fake.seen_min_cluster_total_s, MIN_CLUSTER_TOTAL_S, places=6)

    def test_transcribe_optional_clustering_params_and_validation(self):
        fake = FakePipeline()
        base = self._start_server(fake)
        for th, link, min_s in [
            ("0.55", "average", "8"),
            ("0.60", "complete", "20.5"),
            ("0.65", "average", "30"),
            ("0.68", "complete", "60"),
        ]:
            ct, body = _build_multipart(
                [
                    ("audio", b"fake-audio-bytes", "call.mp3"),
                    ("cos_threshold", th.encode("utf-8"), None),
                    ("linkage", link.encode("utf-8"), None),
                    ("min_cluster_total_s", min_s.encode("utf-8"), None),
                ]
            )
            req = Request(
                f"{base}/transcribe",
                data=body,
                headers={"Content-Type": ct, "Authorization": f"Bearer {self.TOKEN}"},
            )
            with urlopen(req) as resp:
                self.assertEqual(resp.status, 200)
            self.assertAlmostEqual(fake.seen_cos_threshold, float(th), places=6)
            self.assertEqual(fake.seen_linkage_method, link)
            self.assertAlmostEqual(fake.seen_min_cluster_total_s, float(min_s), places=6)

        for bad_fields in [
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"0", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"0.001", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"0.54", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"0.69", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"1.0", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"-0.1", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"2.5", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"nan", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"inf", None)],
            [("audio", b"abc", "a.wav"), ("cos_threshold", b"not-a-float", None)],
            [("audio", b"abc", "a.wav"), ("linkage", b"ward", None)],
            [("audio", b"abc", "a.wav"), ("linkage", b"single", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"0", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"-5", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"7.9", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"60.1", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"nan", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"inf", None)],
            [("audio", b"abc", "a.wav"), ("min_cluster_total_s", b"not-a-float", None)],
        ]:
            ct_bad, body_bad = _build_multipart(bad_fields)
            req_bad = Request(
                f"{base}/transcribe",
                data=body_bad,
                headers={"Content-Type": ct_bad, "Authorization": f"Bearer {self.TOKEN}"},
            )
            with self.assertRaises(HTTPError) as ctx:
                urlopen(req_bad)
            self.assertEqual(ctx.exception.code, 400)

    def test_busy_returns_503_immediately(self):
        fake = FakePipeline(delay_s=5.0)
        base = self._start_server(fake)
        ct, body = _build_multipart([("audio", b"fake-audio-bytes", "call.mp3")])

        def first_req():
            req = Request(
                f"{base}/transcribe",
                data=body,
                headers={"Content-Type": ct, "Authorization": f"Bearer {self.TOKEN}"},
            )
            with urlopen(req) as resp:
                resp.read()

        t = threading.Thread(target=first_req)
        t.start()
        self.assertTrue(fake.started.wait(timeout=2.0))

        with urlopen(f"{base}/health") as resp:
            self.assertTrue(json.loads(resp.read())["busy"])

        req2 = Request(
            f"{base}/transcribe",
            data=body,
            headers={"Content-Type": ct, "Authorization": f"Bearer {self.TOKEN}"},
        )
        t0 = time.perf_counter()
        with self.assertRaises(HTTPError) as ctx:
            urlopen(req2)
        self.assertEqual(ctx.exception.code, 503)
        self.assertLess(time.perf_counter() - t0, 1.0)

        fake.release.set()
        t.join(timeout=3.0)
        with urlopen(f"{base}/health") as resp:
            self.assertFalse(json.loads(resp.read())["busy"])

    def test_parse_multipart_rejects_bad_hotwords(self):
        ct, body = _build_multipart([("audio", b"abc", "a.wav"), ("hotwords", b"{not-a-list}", None)])
        with self.assertRaises(ValueError):
            parse_multipart(ct, body)


if __name__ == "__main__":
    unittest.main()
