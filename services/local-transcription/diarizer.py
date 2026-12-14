"""CPU speaker diarizer (pyannote-segmentation-3.0 INT8 + WeSpeaker ResNet34 ONNX)."""
from __future__ import annotations

from pathlib import Path
import math
from typing import Callable
import numpy as np
import onnxruntime as ort
from scipy.cluster.hierarchy import fcluster, linkage
import sherpa_onnx

DEFAULT_COS_THRESHOLD = 0.65
MIN_COS_THRESHOLD = 0.55
MAX_COS_THRESHOLD = 0.68
DEFAULT_LINKAGE_METHOD = "average"
VALID_LINKAGE_METHODS = ("average", "complete")
DEFAULT_MIN_CLUSTER_TOTAL_S = 30.0
MIN_CLUSTER_TOTAL_S = 8.0
MAX_CLUSTER_TOTAL_S = 60.0
# Pre-allocation cap for dense (total_frames, K) float32 projection accounting
# for both global_timeline and posteriors arrays (2 * total_frames * K * 4 bytes).
# At 2 hours (~424k frames), 128 MiB covers up to ~39 remote speakers while
# staying safely inside the 3 GiB container memory envelope.
MAX_PROJECTION_BYTES = 128 * 1024 * 1024


class DiarizationBudgetExceeded(Exception):
    """Raised before allocating an oversized dense speaker-projection matrix."""


def validate_clustering_params(
    cos_threshold: float,
    linkage_method: str,
    min_cluster_total_s: float = DEFAULT_MIN_CLUSTER_TOTAL_S,
) -> tuple[float, str, float]:
    if isinstance(cos_threshold, bool) or not isinstance(cos_threshold, (int, float)):
        raise ValueError(
            f"cos_threshold must be a finite number in [{MIN_COS_THRESHOLD}, {MAX_COS_THRESHOLD}]"
        )
    threshold = float(cos_threshold)
    if not (math.isfinite(threshold) and MIN_COS_THRESHOLD <= threshold <= MAX_COS_THRESHOLD):
        raise ValueError(
            f"cos_threshold must be a finite number in [{MIN_COS_THRESHOLD}, {MAX_COS_THRESHOLD}]"
        )
    if not isinstance(linkage_method, str) or linkage_method not in VALID_LINKAGE_METHODS:
        raise ValueError(f"linkage must be one of {', '.join(VALID_LINKAGE_METHODS)}")
    if isinstance(min_cluster_total_s, bool) or not isinstance(min_cluster_total_s, (int, float)):
        raise ValueError(
            f"min_cluster_total_s must be a finite number in [{MIN_CLUSTER_TOTAL_S}, {MAX_CLUSTER_TOTAL_S}]"
        )
    min_cluster = float(min_cluster_total_s)
    if not (math.isfinite(min_cluster) and MIN_CLUSTER_TOTAL_S <= min_cluster <= MAX_CLUSTER_TOTAL_S):
        raise ValueError(
            f"min_cluster_total_s must be a finite number in [{MIN_CLUSTER_TOTAL_S}, {MAX_CLUSTER_TOTAL_S}]"
        )
    return threshold, linkage_method, min_cluster


def _build_powerset_mapping(num_classes: int, num_speakers: int, max_set: int) -> np.ndarray:
    m = np.zeros((num_classes, num_speakers), dtype=np.float32)
    k = 1
    for size in range(1, max_set + 1):
        if size == 1:
            for j in range(num_speakers):
                m[k, j] = 1.0
                k += 1
        elif size == 2:
            for j in range(num_speakers):
                for l in range(j + 1, num_speakers):
                    m[k, j] = 1.0
                    m[k, l] = 1.0
                    k += 1
    return m


class FastOnnxDiarizer:
    """Sliding-window pyannote segmentation + clean-speech WeSpeaker clustering."""

    def __init__(self, seg_model: str | Path, emb_model: str | Path, num_threads: int = 4):
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = num_threads
        opts.inter_op_num_threads = 1
        self.seg_sess = ort.InferenceSession(
            str(seg_model), sess_options=opts, providers=["CPUExecutionProvider"]
        )
        meta = self.seg_sess.get_modelmeta().custom_metadata_map
        self.window_size = int(meta["window_size"])
        self.sample_rate = int(meta["sample_rate"])
        self.num_local_spk = int(meta["num_speakers"])
        self.mapping = _build_powerset_mapping(
            int(meta["num_classes"]), self.num_local_spk, int(meta["powerset_max_classes"])
        )
        self.in_name = self.seg_sess.get_inputs()[0].name
        self.out_name = self.seg_sess.get_outputs()[0].name

        emb_cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(
            model=str(emb_model), num_threads=num_threads, provider="cpu"
        )
        self.extractor = sherpa_onnx.SpeakerEmbeddingExtractor(emb_cfg)

    def diarize(
        self,
        audio: np.ndarray,
        *,
        shift_s: float = 2.5,
        min_emb_dur_s: float = 1.2,
        cos_threshold: float = DEFAULT_COS_THRESHOLD,
        linkage_method: str = DEFAULT_LINKAGE_METHOD,
        min_anchor_dur: float = 2.2,
        min_cluster_total_s: float = DEFAULT_MIN_CLUSTER_TOTAL_S,
        max_projection_bytes: int = MAX_PROJECTION_BYTES,
        check_cancelled: Callable[[], None] | None = None,
    ) -> tuple[np.ndarray, float]:
        cos_threshold, linkage_method, min_cluster_total_s = validate_clustering_params(
            cos_threshold, linkage_method, min_cluster_total_s
        )
        feat = self._extract_features(
            audio,
            shift_s=shift_s,
            min_emb_dur_s=min_emb_dur_s,
            check_cancelled=check_cancelled,
        )
        if check_cancelled:
            check_cancelled()
        return self._cluster_and_project(
            feat,
            cos_threshold=cos_threshold,
            linkage_method=linkage_method,
            min_anchor_dur=min_anchor_dur,
            min_cluster_total_s=min_cluster_total_s,
            max_projection_bytes=max_projection_bytes,
        )

    def _extract_features(
        self,
        audio: np.ndarray,
        *,
        shift_s: float,
        min_emb_dur_s: float,
        check_cancelled: Callable[[], None] | None,
    ) -> dict:
        shift = int(shift_s * self.sample_rate)
        n = len(audio)
        if n < self.window_size:
            padded = np.pad(audio, (0, self.window_size - n))
            starts = [0]
        else:
            padded = None
            starts = list(range(0, n - self.window_size + 1, shift))
            if starts[-1] + self.window_size < n:
                starts.append(n - self.window_size)

        outs = []
        bs = 32
        for i in range(0, len(starts), bs):
            if check_cancelled:
                check_cancelled()
            batch_starts = starts[i : i + bs]
            if padded is not None:
                batch = padded[None, None, :].astype(np.float32)
            else:
                batch = np.stack(
                    [audio[s : s + self.window_size] for s in batch_starts], axis=0
                )[:, None, :].astype(np.float32)
            (y,) = self.seg_sess.run([self.out_name], {self.in_name: batch})
            outs.append(y)
        log_probs = np.vstack(outs)
        probs = np.exp(log_probs) @ self.mapping
        hard = (probs > 0.5).astype(np.int8)

        num_frames = probs.shape[1]
        frame_samples = self.window_size / num_frames
        min_clean_frames = int(min_emb_dur_s * self.sample_rate / frame_samples)
        clean_hard = hard * (hard.sum(axis=-1, keepdims=True) == 1)

        pairs = []
        embs = []
        durs = []
        for ci, s_off in enumerate(starts):
            if check_cancelled and (ci % 16 == 0):
                check_cancelled()
            for sj in range(self.num_local_spk):
                mask = clean_hard[ci, :, sj]
                if int(mask.sum()) < min_clean_frames:
                    continue
                idx = np.flatnonzero(mask)
                splits = np.where(np.diff(idx) > 1)[0] + 1
                runs = np.split(idx, splits)
                pieces = []
                for r in runs:
                    a = s_off + int(r[0] * frame_samples)
                    b = min(n, s_off + int((r[-1] + 1) * frame_samples))
                    if b > a:
                        pieces.append(audio[a:b])
                if not pieces:
                    continue
                wav_piece = np.concatenate(pieces)
                stream = self.extractor.create_stream()
                stream.accept_waveform(self.sample_rate, wav_piece)
                stream.input_finished()
                if self.extractor.is_ready(stream):
                    v = np.asarray(self.extractor.compute(stream), dtype=np.float32)
                    norm = float(np.linalg.norm(v))
                    if norm > 0 and np.all(np.isfinite(v)):
                        pairs.append((ci, sj))
                        embs.append(v / norm)
                        durs.append(len(wav_piece) / float(self.sample_rate))

        return {
            "n_samples": n,
            "starts": starts,
            "probs": probs,
            "pairs": pairs,
            "embs": np.asarray(embs, dtype=np.float32),
            "durs": np.asarray(durs, dtype=np.float32),
        }

    def _cluster_and_project(
        self,
        feat: dict,
        *,
        cos_threshold: float,
        linkage_method: str = DEFAULT_LINKAGE_METHOD,
        min_anchor_dur: float,
        min_cluster_total_s: float = DEFAULT_MIN_CLUSTER_TOTAL_S,
        max_projection_bytes: int = MAX_PROJECTION_BYTES,
    ) -> tuple[np.ndarray, float]:
        cos_threshold, linkage_method, min_cluster_total_s = validate_clustering_params(
            cos_threshold, linkage_method, min_cluster_total_s
        )
        n = feat["n_samples"]
        starts = feat["starts"]
        probs = feat["probs"]
        pairs = feat["pairs"]
        embs = feat["embs"]
        durs = feat["durs"]
        _, F, S = probs.shape
        frame_samples = self.window_size / F
        frame_s = frame_samples / float(self.sample_rate)
        total_frames = int(np.ceil(n / frame_samples)) + 2

        if len(embs) == 0:
            return np.zeros((total_frames, 1), dtype=np.float32), frame_s

        anchor_mask = durs >= min_anchor_dur
        if int(anchor_mask.sum()) < 2:
            anchor_mask = np.ones(len(durs), dtype=bool)
        anchor_embs = embs[anchor_mask]
        anchor_durs = durs[anchor_mask]

        if len(anchor_embs) == 1:
            raw_labels = np.array([1])
        else:
            Z = linkage(anchor_embs, method=linkage_method, metric="cosine")
            raw_labels = fcluster(Z, t=cos_threshold, criterion="distance")

        uniq = sorted(set(raw_labels))
        clus_dur = {u: float(anchor_durs[raw_labels == u].sum()) for u in uniq}
        major = [u for u in uniq if clus_dur[u] >= min_cluster_total_s]
        if not major:
            major = [max(uniq, key=lambda u: clus_dur[u])]

        centroids = []
        for u in major:
            m = raw_labels == u
            w = anchor_durs[m][:, None]
            c = (anchor_embs[m] * w).sum(axis=0)
            c /= max(1e-9, float(np.linalg.norm(c)))
            centroids.append(c)
        centroids = np.stack(centroids, axis=0)

        sims = embs @ centroids.T
        assign = np.argmax(sims, axis=1)
        K = centroids.shape[0]
        # Check dense projection budget (global_timeline + posteriors, both float32)
        # before allocating either array so an over-split result declines cleanly.
        projected_bytes = int(total_frames) * int(K) * 4 * 2
        if projected_bytes > max_projection_bytes:
            raise DiarizationBudgetExceeded(
                f"Diarization projection requires {projected_bytes} bytes "
                f"({total_frames} frames x {K} clusters), exceeding {max_projection_bytes} byte budget"
            )
        for k in range(K):
            m = (assign == k) & (durs >= min_anchor_dur)
            if m.any():
                c = (embs[m] * durs[m][:, None]).sum(axis=0)
                c /= max(1e-9, float(np.linalg.norm(c)))
                centroids[k] = c
        assign = np.argmax(embs @ centroids.T, axis=1)

        pair_to_k = {pair: int(k) for pair, k in zip(pairs, assign)}
        global_timeline = np.zeros((total_frames, K), dtype=np.float32)
        global_weight = np.zeros((total_frames, 1), dtype=np.float32)

        for ci, s_off in enumerate(starts):
            f_off = int(round(s_off / frame_samples))
            f_end = min(total_frames, f_off + F)
            flen = f_end - f_off
            p_chunk = probs[ci, :flen, :]

            mapped = {}
            unmapped = []
            for sj in range(S):
                if p_chunk[:, sj].max() < 0.35:
                    continue
                if (ci, sj) in pair_to_k:
                    mapped[sj] = pair_to_k[(ci, sj)]
                else:
                    unmapped.append(sj)

            if unmapped and global_weight[f_off:f_end].sum() > 0:
                existing = global_timeline[f_off:f_end] / np.maximum(global_weight[f_off:f_end], 1e-6)
                for sj in unmapped:
                    overlap_scores = (p_chunk[:, sj : sj + 1] * existing).sum(axis=0)
                    if float(overlap_scores.max()) > 1.0:
                        mapped[sj] = int(np.argmax(overlap_scores))

            for sj, k in mapped.items():
                global_timeline[f_off:f_end, k] += p_chunk[:, sj]
            global_weight[f_off:f_end, 0] += 1.0

        posteriors = global_timeline / np.maximum(global_weight, 1e-6)
        return posteriors, frame_s
