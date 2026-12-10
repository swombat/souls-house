"""Audio decoding, split-channel stereo probe, echo gating and span utilities."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import numpy as np
import soundfile as sf

SAMPLE_RATE = 16000
MAX_DURATION_S = 6 * 3600
CORR_THRESHOLD = 0.05
DIFF_RATIO_MIN = 0.20
SILENCE_RMS_MIN = 1e-6


def decode_audio_16k(audio_bytes: bytes, tmp_dir: str | Path | None = None) -> tuple[np.ndarray, int, int]:
    """Decode raw uploaded audio bytes to 16 kHz float32, preserving native channels.

    Returns (samples_2d, channels, audio_ms). Raises ValueError on invalid or
    unreadable audio.
    """
    if not audio_bytes:
        raise ValueError("Empty audio payload")

    with tempfile.TemporaryDirectory(dir=tmp_dir, prefix="lt-") as work:
        in_path = Path(work) / "input.bin"
        out_path = Path(work) / "decoded.wav"
        in_path.write_bytes(audio_bytes)

        probe = subprocess.run(
            [
                "ffprobe",
                "-v", "error",
                "-select_streams", "a:0",
                "-show_entries", "stream=channels",
                "-of", "csv=p=0",
                str(in_path),
            ],
            capture_output=True,
            text=True,
            timeout=30,
        )
        if probe.returncode != 0:
            raise ValueError("Unable to probe audio stream")
        lines = [line.strip() for line in probe.stdout.splitlines() if line.strip()]
        if not lines:
            raise ValueError("No audio stream found")
        try:
            channels = int(lines[0].split(",")[0])
        except ValueError as exc:
            raise ValueError("Invalid channel metadata") from exc
        if channels < 1:
            raise ValueError("Invalid channel count")

        decode = subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-loglevel", "error",
                "-y",
                "-i", str(in_path),
                "-vn", "-sn", "-dn",
                "-ar", str(SAMPLE_RATE),
                "-ac", str(min(channels, 2)),
                "-c:a", "pcm_s16le",
                str(out_path),
            ],
            capture_output=True,
            timeout=120,
        )
        if decode.returncode != 0 or not out_path.exists():
            raise ValueError("Failed to decode audio")

        samples, sr = sf.read(str(out_path), dtype="float32", always_2d=True)
        if sr != SAMPLE_RATE or len(samples) == 0:
            raise ValueError("Decoded audio is empty or wrong sample rate")
        dur_s = len(samples) / float(SAMPLE_RATE)
        if dur_s > MAX_DURATION_S:
            raise ValueError("Audio exceeds maximum supported duration")
        audio_ms = int(round(dur_s * 1000.0))
        return samples, samples.shape[1], audio_ms


def probe_stereo_split(
    samples_2d: np.ndarray,
    sr: int = SAMPLE_RATE,
    corr_threshold: float = CORR_THRESHOLD,
) -> dict:
    """Determine whether audio is an uncorrelated split-channel call recording."""
    if samples_2d.ndim != 2 or samples_2d.shape[1] < 2:
        return {"eligible": False, "reason": "mono_audio", "lr_corr": 1.0}

    L = samples_2d[:, 0]
    R = samples_2d[:, 1]
    n = len(L)
    if n == 0:
        return {"eligible": False, "reason": "silent_channel", "lr_corr": 0.0}

    l_rms_all = float(np.sqrt(np.mean(L ** 2)))
    r_rms_all = float(np.sqrt(np.mean(R ** 2)))
    if l_rms_all < SILENCE_RMS_MIN or r_rms_all < SILENCE_RMS_MIN:
        return {"eligible": False, "reason": "silent_channel", "lr_corr": 0.0}

    # Pick the most active 60s window (checking up to 3 positions so initial mute
    # doesn't cause a false silent-channel rejection).
    win_n = min(n, 60 * sr)
    if n <= win_n:
        candidates = [(0, n)]
    else:
        max_start = n - win_n
        candidates = [
            (min(max_start, int(n * 0.10)), min(n, min(max_start, int(n * 0.10)) + win_n)),
            (min(max_start, int(n * 0.50)), min(n, min(max_start, int(n * 0.50)) + win_n)),
            (min(max_start, int(n * 0.80)), min(n, min(max_start, int(n * 0.80)) + win_n)),
        ]

    best_slice = (0, win_n)
    best_score = -1.0
    for a, b in candidates:
        la = float(np.sqrt(np.mean(L[a:b] ** 2)))
        ra = float(np.sqrt(np.mean(R[a:b] ** 2)))
        score = min(la, ra)
        if score > best_score:
            best_score = score
            best_slice = (a, b)

    a, b = best_slice
    Lw, Rw = L[a:b], R[a:b]
    l_rms = float(np.sqrt(np.mean(Lw ** 2)))
    r_rms = float(np.sqrt(np.mean(Rw ** 2)))
    if l_rms < SILENCE_RMS_MIN or r_rms < SILENCE_RMS_MIN:
        # Fall back to full recording if no single 60s window had both channels active.
        Lw, Rw = L, R
        l_rms, r_rms = l_rms_all, r_rms_all

    l_std = float(np.std(Lw))
    r_std = float(np.std(Rw))
    if l_std < SILENCE_RMS_MIN or r_std < SILENCE_RMS_MIN:
        return {"eligible": False, "reason": "silent_channel", "lr_corr": 0.0}

    corr = float(np.corrcoef(Lw, Rw)[0, 1])
    if not np.isfinite(corr):
        return {"eligible": False, "reason": "correlated_audio", "lr_corr": 1.0}

    diff = float(np.sqrt(np.mean((Lw - Rw) ** 2)))
    is_split = (abs(corr) < corr_threshold) and (diff > DIFF_RATIO_MIN * max(l_rms, r_rms))
    if not is_split:
        return {"eligible": False, "reason": "correlated_audio", "lr_corr": round(corr, 4)}
    return {"eligible": True, "reason": None, "lr_corr": round(corr, 4)}


def extract_language_window(
    L: np.ndarray,
    R: np.ndarray,
    sr: int = SAMPLE_RATE,
    window_s: float = 20.0,
) -> np.ndarray:
    """Return a level-balanced mono speech window (~20s) for language detection."""
    l_rms = float(np.sqrt(np.mean(L ** 2)))
    r_rms = float(np.sqrt(np.mean(R ** 2)))
    l_norm = L / max(l_rms, 1e-4)
    r_norm = R / max(r_rms, 1e-4)
    mix = 0.5 * (l_norm + r_norm)
    peak = float(np.max(np.abs(mix))) if len(mix) else 0.0
    if peak > 0:
        mix = (mix * (0.9 / peak)).astype(np.float32)
    else:
        mix = mix.astype(np.float32)

    win_n = int(window_s * sr)
    if len(mix) <= win_n:
        return mix

    step = 5 * sr
    best_start = 0
    best_energy = -1.0
    for start in range(0, len(mix) - win_n + 1, step):
        seg = mix[start : start + win_n]
        energy = float(np.mean(seg ** 2))
        if energy > best_energy:
            best_energy = energy
            best_start = start
    return mix[best_start : best_start + win_n].copy()


def apply_loudspeaker_echo_gate(
    L: np.ndarray,
    R: np.ndarray,
    sr: int = SAMPLE_RATE,
    block_ms: int = 100,
    max_lag_ms: int = 80,
    corr_threshold: float = 0.35,
) -> np.ndarray:
    """Suppress Right-channel frames that are lagged loudspeaker echo of Left.

    When a laptop uses speakers instead of headphones, remote audio on Left
    bleeds into the local mic on Right with a 5-80ms acoustic delay. Checking
    the peak positive-lag normalized cross-correlation per 100ms block suppresses
    ghost echo frames while leaving independent local speech intact.
    """
    n = min(len(L), len(R))
    out = R.copy()
    blk = int(sr * block_ms / 1000)
    max_lag = int(sr * max_lag_ms / 1000)
    if blk <= 0 or n < blk + max_lag:
        return out

    fft_len = 1 << int(np.ceil(np.log2(blk + max_lag)))
    for pos in range(max_lag, n - blk + 1, blk):
        r_blk = R[pos : pos + blk]
        r_rms = float(np.sqrt(np.mean(r_blk ** 2)))
        if r_rms < 5e-4:
            continue
        l_win = L[pos - max_lag : pos + blk]
        l_rms = float(np.sqrt(np.mean(l_win ** 2)))
        if l_rms < 5e-3:
            continue

        r_zero = r_blk - float(np.mean(r_blk))
        r_norm = float(np.linalg.norm(r_zero))
        if r_norm < 1e-6:
            continue

        # Cross-correlate r_zero against l_win across lags 0..max_lag using FFT.
        # Index max_lag - lag in correlate(l_win, r_zero, mode='valid') gives
        # sum(l_win[max_lag - lag + t] * r_zero[t]) = sum(L[pos - lag + t] * r_zero[t]).
        l_zero = l_win - float(np.mean(l_win))
        F_l = np.fft.rfft(l_zero, n=fft_len)
        F_r = np.fft.rfft(r_zero, n=fft_len)
        cc = np.fft.irfft(F_l * np.conj(F_r), n=fft_len)[: max_lag + 1]

        # Local energy of each lagged L slice via cumulative sum of squares.
        l_sq = np.concatenate(([0.0], np.cumsum(l_zero.astype(np.float64) ** 2)))
        l_slice_norms = np.sqrt(np.maximum(l_sq[blk : blk + max_lag + 1] - l_sq[: max_lag + 1], 1e-12))
        norm_cc = np.abs(cc) / (l_slice_norms * r_norm)
        if float(np.max(norm_cc)) > corr_threshold:
            out[pos : pos + blk] = 0.0

    return out


def segment_local_channel(R: np.ndarray, sr: int = SAMPLE_RATE) -> list[tuple[float, float]]:
    """Energy-gated active speech segments on the isolated local mic channel."""
    blk = int(sr * 0.1)
    n_blk = len(R) // blk
    if n_blk == 0:
        return []
    rms_r = np.sqrt(np.mean(R[: n_blk * blk].reshape(n_blk, blk) ** 2, axis=1))
    noise_floor = float(np.percentile(rms_r, 30))
    active = rms_r > max(noise_floor * 2.5, 0.0008)

    dur_s = len(R) / float(sr)
    segs: list[list[float]] = []
    in_s: int | None = None
    for idx, act in enumerate(active):
        if act and in_s is None:
            in_s = idx
        elif not act and in_s is not None:
            s_sec = max(0.0, in_s * 0.1 - 0.35)
            e_sec = min(dur_s, idx * 0.1 + 0.35)
            if segs and s_sec - segs[-1][1] < 1.2:
                segs[-1][1] = e_sec
            else:
                segs.append([s_sec, e_sec])
            in_s = None
    if in_s is not None:
        s_sec = max(0.0, in_s * 0.1 - 0.35)
        if segs and s_sec - segs[-1][1] < 1.2:
            segs[-1][1] = dur_s
        else:
            segs.append([s_sec, dur_s])

    return [(s, e) for s, e in segs if (e - s) >= 0.25]


def merge_spans(spans: list[tuple[float, float] | list[float]], gap_s: float = 0.05) -> list[list[float]]:
    """Sort and coalesce overlapping or near-adjacent [start, end] spans (seconds)."""
    cleaned = sorted(
        (float(s), float(e))
        for s, e in spans
        if np.isfinite(s) and np.isfinite(e) and float(e) > float(s)
    )
    if not cleaned:
        return []
    merged: list[list[float]] = [[cleaned[0][0], cleaned[0][1]]]
    for s, e in cleaned[1:]:
        if s <= merged[-1][1] + gap_s:
            merged[-1][1] = max(merged[-1][1], e)
        else:
            merged.append([s, e])
    return [[round(s, 3), round(e, 3)] for s, e in merged]
