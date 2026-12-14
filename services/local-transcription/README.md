# local-transcription

Private CPU transcription and diarization for Field split-channel English call
recordings. Audio never leaves the house network. Non-call recordings (mono,
correlated stereo, silent channel) and non-English calls return `eligible: false`
in ~1s so Rails routes them to ElevenLabs Scribe instead.

## Models and integrity

All model weights are downloaded at Docker build time by `download.py`, baked
into `/model`, and verified against `model-sha256.json` on every startup
(failing closed on any missing or modified file). Runtime sets
`HF_HUB_OFFLINE=1` and inference requires no runtime network access. (Private
Docker networking and having no published port do not by themselves enforce
outbound firewalling; host/network egress policy is configured separately, and
Scribe fallback on the Rails side uses ElevenLabs as before.)

- **ASR:** `FermionResearch/Phonon-2.5-English` (`fermion-research` 0.2.15,
  packed-int8 AVX2 CPU engine; code Apache-2.0, weights CC-BY-4.0).
- **Diarization (remote channel):** `pyannote/segmentation-3.0` INT8 ONNX (MIT)
  + `wespeaker_en_voxceleb_resnet34_LM.onnx` (Apache-2.0 / CC-BY-4.0), default
  cosine clustering threshold `0.65` and minimum cluster size floor `30.0` s.
- **Language check:** `Systran/faster-whisper-tiny` (MIT, CTranslate2 INT8) on
  a 20s level-balanced active speech window.

See `NOTICE` for full upstream attributions and training-data notes.

## HTTP contract

- `GET /health` (unauthenticated):
  `200 {"ready": true, "busy": false, "engine": "phonon-2.5-en", "version": "1"}`
  Only served after SHA256 verification, model load, and synthetic warmup pass.
  Rails can check `busy` before uploading a large recording so a concurrent run
  retries cleanly instead of hitting an upload-phase socket reset.
- `POST /transcribe` (`Authorization: Bearer <LOCAL_TRANSCRIPTION_TOKEN>`,
  `multipart/form-data` with `audio` file and optional `hotwords` JSON array of
  up to 25 strings, optional `cos_threshold` float in `[0.55, 0.68]` defaulting to
  `0.65`, optional `linkage` (`"average"` or `"complete"`, defaulting to
  `"average"`), and optional `min_cluster_total_s` float in `[8.0, 60.0]`
  defaulting to `30.0` summed overlapping anchor-window seconds):
  - `401 {"error": "Unauthorized"}`
  - `400 {"error": "Invalid request"}` or `400 {"error": "Invalid audio"}`
  - `503 {"error": "Busy"}` — immediate fail-fast when another job is in flight
    (1 job at a time). Rails treats `503` as retry-later, never Scribe fallback.
  - `200` not eligible:
    ```json
    {
      "eligible": false,
      "reason": "too_long | mono_audio | correlated_audio | silent_channel | non_english | diarization_budget_exceeded",
      "metrics": { "audio_ms": 1752000, "processing_ms": 420, "lr_corr": 0.9998 }
    }
    ```
  - `200` eligible:
    ```json
    {
      "eligible": true,
      "engine": "phonon-2.5-en",
      "words": [
        {"type": "word", "text": "Hello", "start": 1.24, "end": 1.56, "speaker_id": "speaker_0"},
        {"type": "spacing", "text": " ", "start": 1.56, "end": 1.56, "speaker_id": "speaker_0"}
      ],
      "overlap_spans": [[12.4, 13.85]],
      "metrics": {
        "audio_ms": 1752000,
        "processing_ms": 142300,
        "lr_corr": -0.006,
        "language": "en",
        "language_prob": 0.98,
        "speaker_count": 2,
        "local_speaker_id": "speaker_0"
      }
    }
    ```

### Channel and overlap conventions

- On split-channel calls, Right is assigned `speaker_0` (local microphone,
  echo-gated against lagged Left bleed and RMS-normalized per speech segment)
  and Left is diarized into `speaker_1`, `speaker_2`, …
- `overlap_spans` combines simultaneous remote speakers on Left (pyannote
  posterior > 0.55 on >=2 speakers) and cross-channel overlap computed from
  **acoustic speech activity on both channels** (pyannote posterior > 0.35 on
  Left intersected with conservative RMS energy activity on echo-gated Right,
  plus recognized word spans), so quiet local interjections missed by ASR are
  still marked.

## Resource and privacy envelope

- Deployed as a Kamal accessory (`local-transcription`) with `cpus: 4`,
  `memory: 3g`, `read-only: true`, `tmpfs: /tmp`, `ulimit: core=0`, non-root
  uid `10001`, no public port.
- Logs nothing about requests, filenames, audio, hotwords, transcripts or
  credentials. All JSON responses carry `Cache-Control: no-store`.
- Checks for client disconnect between pipeline stages and aborts early.
