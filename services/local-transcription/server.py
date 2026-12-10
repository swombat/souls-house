"""Private CPU local transcription service for Field split-channel call recordings.

GET  /health     -> {"ready": true, "busy": false, "engine": "phonon-2.5-en", "version": "1"}
POST /transcribe -> multipart/form-data with `audio` file and optional `hotwords` JSON array,
                    `cos_threshold` float in [0.55, 0.68], `linkage` ("average" | "complete"),
                    and `min_cluster_total_s` float in [8.0, 60.0].

One job at a time (immediate 503 if busy). Logs nothing about requests, audio,
hotwords, transcripts or credentials.
"""
from __future__ import annotations

import argparse
from email.parser import BytesParser
from email.policy import default as default_email_policy
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import socket
import threading

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["DO_NOT_TRACK"] = "1"

from pipeline import (
    COS_THRESHOLD,
    ENGINE_ID,
    LINKAGE_METHOD,
    MIN_CLUSTER_TOTAL_S,
    SERVICE_VERSION,
    ClientDisconnected,
    LocalTranscriptionPipeline,
    validate_clustering_params,
)

MAX_BYTES = 512 * 1024 * 1024  # 512 MiB
READ_TIMEOUT_S = 60


def parse_multipart(content_type: str, body: bytes) -> tuple[bytes, list[str], float, str, float]:
    """Parse multipart/form-data extracting `audio`, `hotwords`, `cos_threshold`, `linkage`, and `min_cluster_total_s`."""
    if not content_type or not content_type.lower().startswith("multipart/form-data"):
        raise ValueError("Expected multipart/form-data")
    header = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("latin-1")
    msg = BytesParser(policy=default_email_policy).parsebytes(header + body)
    if not msg.is_multipart():
        raise ValueError("Malformed multipart body")

    audio_bytes: bytes | None = None
    hotwords: list[str] = []
    cos_threshold: float = COS_THRESHOLD
    linkage_method: str = LINKAGE_METHOD
    min_cluster_total_s: float = MIN_CLUSTER_TOTAL_S
    for part in msg.iter_parts():
        disp_name = part.get_param("name", header="content-disposition")
        if disp_name == "audio":
            payload = part.get_payload(decode=True)
            if payload:
                audio_bytes = payload
        elif disp_name == "hotwords":
            payload = part.get_payload(decode=True)
            if payload:
                try:
                    parsed = json.loads(payload.decode("utf-8"))
                except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                    raise ValueError("Invalid hotwords JSON") from exc
                if not isinstance(parsed, list) or not all(isinstance(x, str) for x in parsed):
                    raise ValueError("hotwords must be a JSON array of strings")
                hotwords = parsed
        elif disp_name == "cos_threshold":
            payload = part.get_payload(decode=True)
            if payload is not None:
                try:
                    raw_text = payload.decode("utf-8").strip()
                except UnicodeDecodeError as exc:
                    raise ValueError("Invalid cos_threshold") from exc
                if raw_text:
                    try:
                        cos_threshold = float(raw_text)
                    except ValueError as exc:
                        raise ValueError("Invalid cos_threshold") from exc
        elif disp_name == "linkage":
            payload = part.get_payload(decode=True)
            if payload is not None:
                try:
                    raw_text = payload.decode("utf-8").strip()
                except UnicodeDecodeError as exc:
                    raise ValueError("Invalid linkage") from exc
                if raw_text:
                    linkage_method = raw_text
        elif disp_name == "min_cluster_total_s":
            payload = part.get_payload(decode=True)
            if payload is not None:
                try:
                    raw_text = payload.decode("utf-8").strip()
                except UnicodeDecodeError as exc:
                    raise ValueError("Invalid min_cluster_total_s") from exc
                if raw_text:
                    try:
                        min_cluster_total_s = float(raw_text)
                    except ValueError as exc:
                        raise ValueError("Invalid min_cluster_total_s") from exc

    if not audio_bytes:
        raise ValueError("Missing audio part")
    cos_threshold, linkage_method, min_cluster_total_s = validate_clustering_params(
        cos_threshold, linkage_method, min_cluster_total_s
    )
    return audio_bytes, hotwords, cos_threshold, linkage_method, min_cluster_total_s


def is_socket_closed(sock: socket.socket) -> bool:
    """Return True if the remote peer has closed the TCP connection."""
    try:
        readable, _, _ = select.select([sock], [], [], 0.0)
        if not readable:
            return False
        peek = sock.recv(1, socket.MSG_PEEK | socket.MSG_DONTWAIT)
        return peek == b""
    except BlockingIOError:
        return False
    except OSError:
        return True


def make_server(
    pipeline,
    token: str,
    host: str = "127.0.0.1",
    port: int = 8080,
    tmp_dir: str | Path | None = None,
) -> ThreadingHTTPServer:
    gate = threading.BoundedSemaphore(1)
    busy_lock = threading.Lock()
    state = {"busy": False}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass  # No paths, audio, credentials, hotwords or transcripts in logs.

        def setup(self):
            super().setup()
            self.connection.settimeout(READ_TIMEOUT_S)

        def reply(self, status: int, payload: dict):
            body = json.dumps(payload).encode("utf-8")
            try:
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except OSError:
                pass

        def _check_cancelled(self):
            if is_socket_closed(self.connection):
                raise ClientDisconnected()

        def do_GET(self):
            if self.path == "/health":
                with busy_lock:
                    is_busy = state["busy"]
                self.reply(
                    200,
                    {
                        "ready": True,
                        "busy": is_busy,
                        "engine": ENGINE_ID,
                        "version": SERVICE_VERSION,
                    },
                )
            else:
                self.reply(404, {"error": "Not found"})

        def do_POST(self):
            if self.path != "/transcribe":
                return self.reply(404, {"error": "Not found"})
            if not hmac.compare_digest(self.headers.get("Authorization", ""), f"Bearer {token}"):
                return self.reply(401, {"error": "Unauthorized"})
            try:
                size = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                return self.reply(400, {"error": "Invalid request"})
            if not 0 < size <= MAX_BYTES or self.headers.get("Transfer-Encoding"):
                return self.reply(400, {"error": "Invalid request"})

            # Fail fast with 503 when another transcription is in flight so Rails
            # retries later rather than timing out into a paid Scribe fallback.
            if not gate.acquire(blocking=False):
                return self.reply(503, {"error": "Busy"})
            with busy_lock:
                state["busy"] = True

            try:
                raw = self.rfile.read(size)
                if len(raw) != size:
                    return self.reply(400, {"error": "Invalid request"})
                try:
                    audio_bytes, hotwords, cos_threshold, linkage_method, min_cluster_total_s = parse_multipart(
                        self.headers.get("Content-Type", ""), raw
                    )
                except ValueError:
                    return self.reply(400, {"error": "Invalid request"})
                # Clear body reference early to keep RSS low during inference.
                del raw

                self.connection.settimeout(None)
                result = pipeline.transcribe_bytes(
                    audio_bytes,
                    hotwords=hotwords,
                    tmp_dir=tmp_dir,
                    check_cancelled=self._check_cancelled,
                    cos_threshold=cos_threshold,
                    linkage_method=linkage_method,
                    min_cluster_total_s=min_cluster_total_s,
                )
                self.reply(200, result)
            except ClientDisconnected:
                return
            except ValueError:
                self.reply(400, {"error": "Invalid audio"})
            except Exception:
                self.reply(500, {"error": "Transcription failed"})
            finally:
                with busy_lock:
                    state["busy"] = False
                gate.release()

    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    return server


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-dir", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--threads", type=int, default=int(os.environ.get("FERMION_CPU_THREADS", "4")))
    parser.add_argument("--tmp-dir", default="/tmp")
    parser.add_argument("--ready-file")
    args = parser.parse_args()

    token = os.environ.get("LOCAL_TRANSCRIPTION_TOKEN", "")
    if len(token) < 24:
        raise SystemExit("A private LOCAL_TRANSCRIPTION_TOKEN of at least 24 characters is required")

    pipeline = LocalTranscriptionPipeline(args.model_dir, num_threads=args.threads, verify=True)
    pipeline.warmup()

    server = make_server(pipeline, token, host=args.host, port=args.port, tmp_dir=args.tmp_dir)
    if args.ready_file:
        path = Path(args.ready_file)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as file:
            json.dump(
                {
                    "url": f"http://127.0.0.1:{server.server_port}",
                    "engine": ENGINE_ID,
                    "version": SERVICE_VERSION,
                    "pid": os.getpid(),
                },
                file,
            )
    server.serve_forever()


if __name__ == "__main__":
    main()
