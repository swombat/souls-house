"""Audio decoding, split-channel stereo probe, echo gating and span utilities."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
from typing import Callable
import numpy as np

SAMPLE_RATE = 16000
MAX_ELIGIBLE_DURATION_S = 2 * 3600  # 2 hours
CORR_THRESHOLD = 0.05
DIFF_RATIO_MIN = 0.20
SILENCE_RMS_MIN = 1e-6


def probe_audio_file(in_path: str | Path) -> tuple[int, float]:
    """Probe native channel count and duration (seconds) via ffprobe without decoding."""
    probe = subprocess.run(
        [
            "ffprobe",
            "-v", "error",
            "-select_streams", "a:0",
            "-show_entries", "stream=channels,duration:format=duration",
            "-of", "json",
            str(in_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if probe.returncode != 0:
        raise ValueError("Unable to probe audio stream")
    import json
    try:
        info = json.loads(probe.stdout)
    except json.JSONDecodeError as exc:
        raise ValueError("Invalid ffprobe output") from exc
    streams = info.get("streams") or []
    if not streams:
        raise ValueError("No audio stream found")
    channels = int(streams[0].get("channels") or 0)
    if channels < 1:
        raise ValueError("Invalid channel count")
    dur_raw = streams[0].get("duration") or (info.get("format") or {}).get("duration")
    try:
        duration_s = float(dur_raw) if dur_raw is not None else 0.0
    except ValueError:
        duration_s = 0.0
    if not np.isfinite(duration_s) or duration_s < 0:
        duration_s = 0.0
    return channels, duration_s


def decode_slice_16k(
    in_path: str | Path,
    *,
    channels: int,
    start_s: float = 0.0,
    duration_s: float | None = None,
) -> np.ndarray:
    """Decode a bounded slice of audio directly from ffmpeg pipe to 16 kHz float32 (N, ch)."""
    out_ch = min(max(channels, 1), 2)
    cmd = ["ffmpeg", "-nostdin", "-loglevel", "error"]
    if start_s > 0:
        cmd += ["-ss", f"{start_s:.3f}"]
    cmd += ["-i", str(in_path)]
    if duration_s is not None:
        cmd += ["-t", f"{duration_s:.3f}"]
    cmd += ["-vn", "-sn", "-dn", "-ar", str(SAMPLE_RATE), "-ac", str(out_ch), "-f", "s16le", "pipe:1"]
    proc = subprocess.run(cmd, capture_output=True, timeout=60)
    if proc.returncode != 0:
        raise ValueError("Failed to decode audio slice")
    raw = proc.stdout
    frame_bytes = 2 * out_ch
    n_frames = len(raw) // frame_bytes
    if n_frames == 0:
        return np.zeros((0, out_ch), dtype=np.float32)
    arr = np.frombuffer(raw[: n_frames * frame_bytes], dtype="<i2").reshape(n_frames, out_ch)
    return arr.astype(np.float32) / 32768.0


def decode_channel_f32_16k(in_path: str | Path, channel_index: int) -> np.ndarray:
    """Decode a single channel (0=Left, 1=Right) directly via ffmpeg pipe to 16 kHz float32.

    Streams into a single bytearray and wraps it without copying so peak RAM is 1x
    the channel size instead of 3x (subprocess buffer + bytes + numpy copy).
    """
    cmd = [
        "ffmpeg", "-nostdin", "-loglevel", "error",
        "-i", str(in_path),
        "-vn", "-sn", "-dn",
        "-af", f"pan=mono|c0=c{channel_index}",
        "-ar", str(SAMPLE_RATE),
        "-f", "f32le",
        "pipe:1",
    ]
    buf = bytearray()
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        assert proc.stdout is not None
        while True:
            chunk = proc.stdout.read(1024 * 1024)
            if not chunk:
                break
            buf.extend(chunk)
    finally:
        proc.stdout.close()
        proc.wait(timeout=120)
    if proc.returncode != 0:
        raise ValueError("Failed to decode audio channel")
    n = len(buf) // 4
    if n == 0:
        raise ValueError("Decoded audio channel is empty")
    if len(buf) != n * 4:
        del buf[n * 4 :]
    return np.frombuffer(buf, dtype="<f4")


def probe_stereo_split_file(
    in_path: str | Path,
    *,
    channels: int,
    duration_s: float,
    corr_threshold: float = CORR_THRESHOLD,
) -> dict:
    """Probe up to three 60s slices via ffmpeg pipe without decoding the whole file."""
    if channels < 2:
        return {"eligible": False, "reason": "mono_audio", "lr_corr": 1.0}

    if duration_s <= 0 or duration_s <= 60.0:
        starts = [0.0]
    else:
        max_start = max(0.0, duration_s - 60.0)
        starts = sorted({min(max_start, duration_s * p) for p in (0.10, 0.50, 0.80)})

    best_slice: np.ndarray | None = None
    best_score = -1.0
    any_l = False
    any_r = False
    for s in starts:
        sl = decode_slice_16k(in_path, channels=2, start_s=s, duration_s=60.0)
        if len(sl) == 0:
            continue
        L, R = sl[:, 0], sl[:, 1]
        la = float(np.sqrt(np.dot(L, L) / len(L)))
        ra = float(np.sqrt(np.dot(R, R) / len(R)))
        if la >= SILENCE_RMS_MIN:
            any_l = True
        if ra >= SILENCE_RMS_MIN:
            any_r = True
        score = min(la, ra)
        if score > best_score:
            best_score = score
            best_slice = sl

    if best_slice is None or not any_l or not any_r:
        return {"eligible": False, "reason": "silent_channel", "lr_corr": 0.0}
    return probe_stereo_split(best_slice, sr=SAMPLE_RATE, corr_threshold=corr_threshold)


def decode_audio_16k(audio_bytes: bytes, tmp_dir: str | Path | None = None) -> tuple[np.ndarray, int, int]:
    """Decode raw uploaded audio bytes to 16 kHz float32, preserving native channels.

    Returns (samples_2d, channels, audio_ms). Raises ValueError on invalid or
    unreadable audio.
    """
    if not audio_bytes:
        raise ValueError("Empty audio payload")

    with tempfile.TemporaryDirectory(dir=tmp_dir, prefix="lt-") as work:
        in_path = Path(work) / "input.bin"
        in_path.write_bytes(audio_bytes)
        channels, _ = probe_audio_file(in_path)
        samples = decode_slice_16k(in_path, channels=channels)
        if len(samples) == 0:
            raise ValueError("Decoded audio is empty")
        dur_s = len(samples) / float(SAMPLE_RATE)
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

    l_rms_all = float(np.sqrt(np.dot(L, L) / n))
    r_rms_all = float(np.sqrt(np.dot(R, R) / n))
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
        seg_l = L[a:b]
        seg_r = R[a:b]
        la = float(np.sqrt(np.dot(seg_l, seg_l) / len(seg_l)))
        ra = float(np.sqrt(np.dot(seg_r, seg_r) / len(seg_r)))
        score = min(la, ra)
        if score > best_score:
            best_score = score
            best_slice = (a, b)

    a, b = best_slice
    Lw, Rw = L[a:b], R[a:b]
    l_rms = float(np.sqrt(np.dot(Lw, Lw) / len(Lw)))
    r_rms = float(np.sqrt(np.dot(Rw, Rw) / len(Rw)))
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

    d = Lw - Rw
    diff = float(np.sqrt(np.dot(d, d) / len(d)))
    is_split = (abs(corr) < corr_threshold) and (diff > DIFF_RATIO_MIN * max(l_rms, r_rms))
    if not is_split:
        return {"eligible": False, "reason": "correlated_audio", "lr_corr": round(corr, 4)}
    return {"eligible": True, "reason": None, "lr_corr": round(corr, 4)}


def extract_language_window_file(
    in_path: str | Path,
    *,
    duration_s: float,
    window_s: float = 20.0,
) -> np.ndarray:
    """Pick the most active 20s level-balanced window by decoding only bounded slices."""
    if duration_s <= 0 or duration_s <= 60.0:
        sl = decode_slice_16k(in_path, channels=2, start_s=0.0, duration_s=60.0)
        if len(sl) == 0:
            return np.zeros(int(window_s * SAMPLE_RATE), dtype=np.float32)
        return extract_language_window(sl[:, 0], sl[:, 1], sr=SAMPLE_RATE, window_s=window_s)

    best_win: np.ndarray | None = None
    best_energy = -1.0
    max_start = max(0.0, duration_s - window_s)
    for p in (0.10, 0.35, 0.65):
        s = min(max_start, duration_s * p)
        sl = decode_slice_16k(in_path, channels=2, start_s=s, duration_s=window_s)
        if len(sl) == 0:
            continue
        win = extract_language_window(sl[:, 0], sl[:, 1], sr=SAMPLE_RATE, window_s=window_s)
        energy = float(np.dot(win, win) / max(len(win), 1))
        if energy > best_energy:
            best_energy = energy
            best_win = win
    if best_win is None:
        return np.zeros(int(window_s * SAMPLE_RATE), dtype=np.float32)
    return best_win


def extract_language_window(
    L: np.ndarray,
    R: np.ndarray,
    sr: int = SAMPLE_RATE,
    window_s: float = 20.0,
) -> np.ndarray:
    """Return a level-balanced mono speech window (~20s) for language detection."""
    l_rms = float(np.sqrt(np.dot(L, L) / max(len(L), 1)))
    r_rms = float(np.sqrt(np.dot(R, R) / max(len(R), 1)))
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
        energy = float(np.dot(seg, seg) / len(seg))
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
def detect_local_acoustic_activity(
    R: np.ndarray,
    sr: int = SAMPLE_RATE,
    block_ms: int = 100,
    margin_s: float = 0.10,
) -> list[tuple[float, float]]:
    """Conservative acoustic speech-activity spans on Right (independent of ASR words).

    Uses a lower energy threshold than ASR segmentation so quiet local
    interjections that ASR misses are still flagged for overlap protection.
    """
    blk = int(sr * block_ms / 1000)
    n_blk = len(R) // blk
    if n_blk == 0:
        return []
    rms_r = np.sqrt(np.mean(R[: n_blk * blk].reshape(n_blk, blk) ** 2, axis=1))
    noise_floor = float(np.percentile(rms_r, 30))
    active = rms_r > max(noise_floor * 2.0, 0.0005)
    idx = np.flatnonzero(active)
    if len(idx) == 0:
        return []
    dur_s = len(R) / float(sr)
    step_s = block_ms / 1000.0
    splits = np.where(np.diff(idx) > 1)[0] + 1
    runs = np.split(idx, splits)
    spans: list[tuple[float, float]] = []
    for r in runs:
        s = max(0.0, float(r[0]) * step_s - margin_s)
        e = min(dur_s, float(r[-1] + 1) * step_s + margin_s)
        if e > s:
            spans.append((s, e))
    return spans


def stream_echo_gated_right_16k(
    in_path: str | Path,
    *,
    chunk_s: float = 60.0,
    check_cancelled: Callable[[], None] | None = None,
) -> np.ndarray:
    """Stream stereo int16 from ffmpeg in bounded chunks, returning echo-gated Right float32.

    Avoids holding both Left and Right full-length float32 arrays in RAM at once.
    """
    cmd = [
        "ffmpeg", "-nostdin", "-loglevel", "error",
        "-i", str(in_path),
        "-vn", "-sn", "-dn",
        "-ar", str(SAMPLE_RATE),
        "-ac", "2",
        "-f", "s16le",
        "pipe:1",
    ]
    chunk_frames = int(chunk_s * SAMPLE_RATE)
    chunk_bytes = chunk_frames * 4  # 2 channels * 2 bytes
    out_buf = bytearray()
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        assert proc.stdout is not None
        buf = bytearray()
        while True:
            if check_cancelled:
                check_cancelled()
            piece = proc.stdout.read(min(chunk_bytes, 1024 * 1024))
            if not piece:
                break
            buf.extend(piece)
            if len(buf) >= chunk_bytes:
                n_frames = len(buf) // 4
                take = n_frames * 4
                arr = np.frombuffer(buf[:take], dtype="<i2").reshape(n_frames, 2)
                L_c = arr[:, 0].astype(np.float32) / 32768.0
                R_c = arr[:, 1].astype(np.float32) / 32768.0
                gated = apply_loudspeaker_echo_gate(L_c, R_c, sr=SAMPLE_RATE).astype("<f4", copy=False)
                out_buf.extend(gated.tobytes())
                del buf[:take]
        if len(buf) >= 4:
            n_frames = len(buf) // 4
            arr = np.frombuffer(buf[: n_frames * 4], dtype="<i2").reshape(n_frames, 2)
            L_c = arr[:, 0].astype(np.float32) / 32768.0
            R_c = arr[:, 1].astype(np.float32) / 32768.0
            gated = apply_loudspeaker_echo_gate(L_c, R_c, sr=SAMPLE_RATE).astype("<f4", copy=False)
            out_buf.extend(gated.tobytes())
    finally:
        proc.stdout.close()
        proc.wait(timeout=30)
    if proc.returncode != 0:
        raise ValueError("Failed to stream stereo audio for echo gate")
    if not out_buf:
        return np.zeros(0, dtype=np.float32)
    return np.frombuffer(out_buf, dtype="<f4")
