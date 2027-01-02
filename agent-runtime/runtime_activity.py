"""Bounded public activity projection. Never forward raw Chaos JSONL."""
import collections
import datetime
import json
import logging
import os
from pathlib import Path
import random
import re
import signal
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import importlib.util


_preview_spec = importlib.util.spec_from_file_location("command_preview", Path(__file__).with_name("command_preview.py"))
_preview_module = importlib.util.module_from_spec(_preview_spec)
_preview_spec.loader.exec_module(_preview_module)
_silence_spec = importlib.util.spec_from_file_location("silence_nudge", Path(__file__).with_name("silence_nudge.py"))
silence_nudge = importlib.util.module_from_spec(_silence_spec)
_silence_spec.loader.exec_module(silence_nudge)


# The ack carries up to ten room messages (see silence_nudge); Rails bounds
# each one, and this bounds what the shim will read.
ACK_MAX_BYTES = 262_144

# soulshouse-plan keeps its pointers here (under the run's CHAOS_HOME).
PLAN_POINTER_DIR = "house-plans"
PLAN_TASK_STATUSES = frozenset(("pending", "in_progress", "blocked", "completed", "cancelled"))
PLAN_READ_TIMEOUT = 5
# Chaos pages `plan read` at 50 tasks; the helper allows 100 steps, and
# nested tasks take page slots too.
PLAN_READ_PAGES = 10
# A Chaos plan id or reference; never an option-shaped argument.
PLAN_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_./-]{0,199}")


# A Chaos process whose turn ended this long ago, with no work since, is hung
# after its turn: it holds the conversation slot (every later wake is answered
# busy) and keeps the run reporting until its deadline, which can be a day
# away (Mira, run 35401, 10-11 Dec 2026). The shim knows the process is its
# own, so it ends it here. Rails's "exit not confirmed" (#1137) stays a
# diagnostic; this is the cleanup that it never did.
REAP_AFTER_TURN_SECS = 30 * 60


def is_work_event(event):
    """True for a Chaos event showing the model did something: any item other
    than an error, or a completed turn. Used to refuse a retry of a run that
    may already have acted (#816); read before events are filtered."""
    if not isinstance(event, dict):
        return False
    if event.get("type") == "turn.completed":
        return True
    item = event.get("item")
    return event.get("type") in ("item.started", "item.updated", "item.completed") \
        and isinstance(item, dict) and item.get("type") != "error"


def command_preview(command, extra_secrets=()):
    secrets = [value for key, value in os.environ.items() if _preview_module.SENSITIVE.search(key)]
    return _preview_module.preview(command, secrets + list(extra_secrets))


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


# JSONL event types the reporter hands back to trigger_shim.parse_events.
# Everything else (tool calls, reasoning, other items) is dropped after
# projection. The parser's hook.* handler only sees what is listed here.
RETAINED_EVENT_TYPES = (
    "process.started", "turn.completed", "invocation.completed", "error", "turn.failed",
    "hook.started", "hook.completed",
)


class Reporter:
    SUBAGENT_STATUSES = frozenset(("pending_init", "running", "interrupted", "completed",
                                  "errored", "shutdown", "not_found"))
    WAKE_HOOK_EVENTS = frozenset(("session_start", "before_turn"))
    WAKE_GRACE_SECONDS = 0.4
    CATEGORIES = {
        "command_execution": "command", "file_change": "files",
        "mcp_tool_call": "tool", "web_search": "search",
        "collab_tool_call": "delegation",
    }
    reap_after_turn = REAP_AFTER_TURN_SECS

    def __init__(self, config, app_url, provider, auth_mode):
        origin = urllib.parse.urlsplit(app_url or "")
        run_id = str(uuid.UUID(config["run_id"]))
        path = f"/api/v1/runtime_runs/{run_id}/events"
        if config.get("path") != path or origin.scheme not in ("http", "https") or not origin.netloc:
            raise ValueError("Invalid reporting destination")
        if origin.username or origin.password or origin.query or origin.fragment:
            raise ValueError("Invalid reporting origin")
        if origin.scheme == "http" and origin.hostname not in ("localhost", "127.0.0.1", "::1", "host.docker.internal"):
            raise ValueError("Reporting requires HTTPS outside local development")
        # The origin is trusted deployment configuration, never payload input.
        self.url = f"{origin.scheme}://{origin.netloc}{path}"
        self.token = config["token"]
        self.run_id = run_id
        self.deadline = datetime.datetime.fromisoformat(config["deadline"]).timestamp()
        self.share = config.get("share_narration") is True
        self.capability = "unknown" if provider in ("openai", "openai-codex") else "unsupported"
        self.operations = {}
        self.subagents = {}
        self.wake_hooks = set()
        self.wake_announced = False
        self.wake_timer = None
        self.wake_token = 0
        self.wake_grace = self.WAKE_GRACE_SECONDS
        self.attempt_id = None
        self.number = 0
        self.seq = 0
        self.queue = collections.deque()
        self.lock = threading.RLock()
        self.wake = threading.Event()
        self.closed = False
        self.disabled = False
        self.dropped = 0
        self.silence = None
        # Set by the trigger shim from the payload: the waking turn was spoken.
        self.voice_mode = False
        self.plan_offer = False
        # The resident's plan (#864): which Chaos session this run is, the env
        # its chaos ran with, and the last plan sent, so only changes are sent.
        self.process_id = None
        self.plan_env = None
        self.plan_bin = "chaos"
        self.last_plan = None
        self.plan_reading = threading.Lock()
        self.plans_seen_open = set()
        self.native_plan_id = None
        # Native nudges coalesce: one read in flight, one latest refresh pending.
        self.native_cond = threading.Condition()
        self.native_pending = None
        self.native_running = False
        self.thread = threading.Thread(target=self._send_loop, daemon=True)
        self.thread.start()

    def emit(self, kind, data=None):
        with self.lock:
            if self.disabled or not self.attempt_id:
                return
            self.seq += 1
            if kind == "heartbeat":
                data = {
                    "operations": list(self.operations.values()),
                    "phase": "waking" if self.wake_announced else None,
                    "detail_dropped": self.dropped,
                }
                if self.share:
                    data["subagents"] = list(self.subagents.values())
            event = {"seq": self.seq, "type": kind, "data": data or {}}
            packet = {
                "schema_version": 1, "batch_id": str(uuid.uuid4()),
                "run_id": self.run_id, "attempt_id": self.attempt_id,
                "attempt_number": self.number, "events": [event],
            }
            encoded = json.dumps(packet, ensure_ascii=False).encode()
            if len(encoded) > 64 * 1024:
                self.dropped += 1
                return
            # Keep control events; detail is allowed to be incomplete.
            while sum(len(item[0]) for item in self.queue) + len(encoded) > 1024 * 1024:
                removable = next((i for i, item in enumerate(self.queue)
                                  if item[1] not in ("attempt.started", "fallback", "supervisor.finished")), None)
                if removable is None:
                    self.dropped += 1
                    return
                del self.queue[removable]
                self.dropped += 1
            self.queue.append((encoded, kind))
        self.wake.set()

    def begin_attempt(self):
        with self.lock:
            if self.attempt_id:
                self.emit("fallback")
            self.attempt_id = str(uuid.uuid4())
            self.number += 1
            self.seq = 0
            self.operations = {}
            self.subagents = {}
            self._clear_wake_hooks(emit_finished=False)
            # Each attempt has its own snapshot; send the plan again.
            self.last_plan = None
            self.emit("attempt.started", {"narration_capability": self.capability})
            self.stream_gap("stream.started")

    def project(self, event):
        kind = event.get("type")
        if kind == "process.started":
            if isinstance(event.get("process_id"), str):
                self.process_id = event["process_id"]
            self.stream_gap("stream.started")
        elif kind == "plan.updated":
            # Chaos's own plan tool committed a change (non-clamped sessions).
            # The event carries one page of the plan, not the plan, so it is a
            # nudge to read the whole plan it names (#886 review).
            if self.plan_pointer():
                self.poll_plan()
            else:
                self.read_native(event.get("plan_id"))
        elif kind == "agent.status_changed":
            self.project_subagent(event)
        elif kind == "hook.started":
            hook_id = event.get("id")
            if event.get("event_name") in self.WAKE_HOOK_EVENTS and isinstance(hook_id, str) and 0 < len(hook_id) <= 512:
                with self.lock:
                    if not self.disabled and not self.closed and self.attempt_id and (
                            hook_id in self.wake_hooks or len(self.wake_hooks) < 64):
                        was_empty = not self.wake_hooks
                        self.wake_hooks.add(hook_id)
                        if was_empty and not self.wake_announced:
                            self._arm_wake_timer()
        elif kind == "hook.completed":
            hook_id = event.get("id")
            if event.get("event_name") in self.WAKE_HOOK_EVENTS and isinstance(hook_id, str):
                with self.lock:
                    if hook_id in self.wake_hooks:
                        self.wake_hooks.discard(hook_id)
                        if not self.wake_hooks:
                            self._clear_wake_hooks()
        elif kind == "turn.started":
            self.emit("turn.started")
            self.poll_plan()
        elif kind in ("turn.completed", "turn.failed"):
            self._clear_wake_hooks()
            self.emit("turn.finished")
            self.poll_plan()
        elif kind in ("item.started", "item.updated", "item.completed"):
            item = event.get("item") or {}
            if isinstance(item, dict) and item.get("type") != "error":
                self._clear_wake_hooks()
            category = self.CATEGORIES.get(item.get("type"))
            if category:
                operation = {
                    "operation_id": str(item.get("id", "unknown")).encode()[:200].decode(errors="ignore"),
                    "category": category,
                    "outcome": ("failed" if item.get("status") in ("failed", "declined") else "completed") if kind == "item.completed" else None,
                }
                if category == "command":
                    operation["command_preview"] = command_preview(item.get("command"), [self.token])
                with self.lock:
                    self.operations.pop(operation["operation_id"], None)
                    if kind != "item.completed" and len(self.operations) < 64:
                        self.operations[operation["operation_id"]] = operation
                self.emit("tool.finished" if kind == "item.completed" else "tool.started", operation)
            elif item.get("type") == "agent_message" and kind == "item.completed":
                if item.get("phase") == "commentary" and item.get("canonical") is not False:
                    self.capability = "supported"
                    if self.share:
                        self.emit("commentary.completed", {"text": self._text(item.get("text", ""))})
            elif item.get("type") == "todo_list" and self.share:
                self.emit("plan.updated", {"steps": [
                    {"text": self._text(step.get("text", "")),
                     "status": "completed" if step.get("completed") else "pending"}
                    for step in item.get("items", [])[:100] if isinstance(step, dict)
                ]})

    def plan_payload(self, plan):
        """Titles and states of a Chaos plan's top-level tasks, nothing else.
        Takes `chaos plan read` output or a Chaos plan.updated event."""
        if not isinstance(plan, dict):
            return None
        head = plan.get("plan") if isinstance(plan.get("plan"), dict) else plan
        tasks = plan.get("tasks")
        if not isinstance(tasks, list):
            return None
        tasks = [task for task in tasks if isinstance(task, dict) and task.get("depth", 0) == 0
                 and task.get("status") in PLAN_TASK_STATUSES]
        if all("position" in task for task in tasks):
            tasks.sort(key=lambda task: task["position"] if isinstance(task["position"], int) else 0)
        return {
            "title": self._text(head.get("title", ""))[:200],
            "status": head.get("status") if head.get("status") in ("active", "completed", "cancelled") else "active",
            "steps": [{"text": self._text(task.get("title", "")), "status": task["status"]} for task in tasks[:100]],
        }

    def send_plan(self, payload):
        if not payload or not self.share:
            return
        with self.lock:
            if payload == self.last_plan:
                return
            self.last_plan = payload
        self.emit("plan.updated", payload)

    def plan_pointer(self):
        """The plan soulshouse-plan left for this run, else for this session.
        A plan that ended is shown only on the run that ended it. Returns
        (plan_id, pointer path, pointer data) or None."""
        env = self.plan_env or {}
        home = Path(env.get("CHAOS_HOME") or Path.home() / ".chaos") / PLAN_POINTER_DIR
        names = [f"run-{self.run_id}.json"]
        if self.process_id and "/" not in self.process_id and not self.process_id.startswith("."):
            names.append(f"thread-{self.process_id}.json")
        for name in names:
            try:
                data = json.loads((home / name).read_text())
            except (OSError, ValueError):
                continue
            if not isinstance(data, dict) or not isinstance(data.get("plan_id"), str):
                continue
            if "ended_run_id" in data and data["ended_run_id"] != self.run_id:
                continue
            return data["plan_id"], home / name, data
        return None

    def read_plan(self, plan_id):
        """Every page of `chaos plan read` (50 tasks a page, nested ones
        included), or None if any page fails or the plan cannot be read whole
        within the bound. A partial plan would miscount the card."""
        deadline = time.monotonic() + PLAN_READ_TIMEOUT
        data, tasks, offset, previous = None, [], 0, 0
        for _ in range(PLAN_READ_PAGES):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            args = [self.plan_bin, "plan", "read"] + (["--offset", str(offset)] if offset else []) + [plan_id]
            proc = subprocess.run(args, capture_output=True, env=self.plan_env, timeout=remaining,
                                  stdin=subprocess.DEVNULL)
            if proc.returncode != 0 or len(proc.stdout) > 1024 * 1024:
                return None
            page = json.loads(proc.stdout)
            if not isinstance(page, dict) or not isinstance(page.get("tasks"), list):
                return None
            data = data or page
            tasks.extend(page["tasks"])
            offset = page.get("next_offset")
            if offset is None:
                return dict(data, tasks=tasks)
            if not isinstance(offset, int) or isinstance(offset, bool) or offset <= previous:
                return None
            previous = offset
        return None

    @staticmethod
    def settle_pointer(path, plan_id, ended_run_id):
        """Mark a pointer whose plan Chaos ended without the helper (its own
        plan tool, or `chaos plan change`), so later runs stop reading it."""
        try:
            current = json.loads(path.read_text())
            if not isinstance(current, dict) or current.get("plan_id") != plan_id or "ended_run_id" in current:
                return
            tmp = path.with_name(f"{path.name}.{os.getpid()}.{threading.get_ident()}.tmp")
            tmp.write_text(json.dumps(dict(current, ended_run_id=ended_run_id)))
            os.replace(tmp, path)
        except (OSError, ValueError):
            pass

    def read_native(self, plan_id, wait=False):
        """Read and send the whole plan a native plan.updated named. Nudges
        coalesce: at most one read runs and one refresh waits, and the waiting
        refresh is always for the latest plan named, so a burst of events costs
        two reads, not one each. With wait, return once a read that started
        after this call has finished, or after a bounded wait. Never raises."""
        if not self.share or self.plan_env is None or not isinstance(plan_id, str) \
                or not PLAN_ID.fullmatch(plan_id):
            return
        self.native_plan_id = plan_id
        with self.native_cond:
            self.native_pending = plan_id
            if self.native_running:
                if wait:
                    deadline = time.monotonic() + 2 * PLAN_READ_TIMEOUT + 1
                    while self.native_running and self.native_cond.wait(max(0, deadline - time.monotonic())):
                        pass
                return
            self.native_running = True
        if wait:
            self._native_worker()
        else:
            threading.Thread(target=self._native_worker, daemon=True).start()

    def _native_worker(self):
        while True:
            with self.native_cond:
                plan_id, self.native_pending = self.native_pending, None
                if plan_id is None:
                    self.native_running = False
                    self.native_cond.notify_all()
                    return
            try:
                self.send_plan(self.plan_payload(self.read_plan(plan_id)))
            except Exception:  # the worker must always reach its exit to clear native_running
                logging.getLogger(__name__).debug("native plan read failed", exc_info=True)

    def poll_plan(self, wait=False):
        """Read the pointed-to plan with `chaos plan read` and send it if it
        changed. Command-line changes emit nothing on the stream, so this is
        how a clamped resident's ticks reach the card. Never raises."""
        if not self.share or self.plan_env is None:
            return
        pointer = self.plan_pointer()
        if not pointer:
            return
        plan_id, path, data = pointer
        if not self.plan_reading.acquire(blocking=wait):
            return

        def read():
            try:
                payload = self.plan_payload(self.read_plan(plan_id))
                if not payload:
                    return
                if payload["status"] == "active":
                    self.plans_seen_open.add(plan_id)
                elif "ended_run_id" not in data:
                    # Ended outside the helper. It is this run's ending only if
                    # this run started the plan or saw it open; otherwise it
                    # ended before this run and must not follow onto it.
                    run_pointer = path.with_name(f"run-{self.run_id}.json")
                    mine = path == run_pointer or plan_id in self.plans_seen_open
                    for pointer_path in {path, run_pointer}:
                        self.settle_pointer(pointer_path, plan_id, self.run_id if mine else None)
                    if not mine:
                        return
                self.send_plan(payload)
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            finally:
                self.plan_reading.release()

        if wait:
            read()
        else:
            threading.Thread(target=read, daemon=True).start()

    def project_subagent(self, event):
        if not self.share:
            return
        if not isinstance(event.get("status"), str) or event["status"] not in self.SUBAGENT_STATUSES:
            self.stream_gap()
            return
        identity = [event.get(key) for key in ("parent_process_id", "child_process_id")]
        if any(not isinstance(value, str) or not value or len(value.encode()) > 200 or
               any(char.isspace() or ord(char) < 33 or ord(char) == 127 for char in value) for value in identity):
            self.stream_gap()
            return
        # IDs are ingestion-only. Rails maps them to run-local ordinals; no tool
        # results, roles, prompts or private error strings enter this projection.
        child = {key: event[key] for key in ("parent_process_id", "child_process_id", "status")}
        previous = self.subagents.get(identity[1], {})
        for key in ("agent_nickname", "model"):
            value = event.get(key, previous.get(key))
            child[key] = ("".join(char for char in value if ord(char) >= 32 and ord(char) != 127)
                          .encode()[:200].decode(errors="ignore")) if isinstance(value, str) else None
        with self.lock:
            if identity[1] in self.subagents or len(self.subagents) < 32:
                self.subagents[identity[1]] = child
            # Even beyond the display cap, ingress sees identity for distinct
            # overflow counting. Queue and server identity limits still apply.
            self.emit("agent.status_changed", child)

    def stream_gap(self, kind="stream.gap"):
        with self.lock:
            self._clear_wake_hooks(emit_finished=False)
            for child in self.subagents.values():
                if child["status"] in ("pending_init", "running"):
                    child["status"] = "unknown"
            self.emit(kind)

    def _arm_wake_timer(self):
        self._cancel_wake_timer()
        if self.wake_grace <= 0:
            self.wake_announced = True
            self.emit("wake.started")
            return
        token = self.wake_token
        attempt_id = self.attempt_id
        timer = threading.Timer(self.wake_grace, self._announce_wake, args=(attempt_id, token))
        timer.daemon = True
        self.wake_timer = timer
        timer.start()

    def _cancel_wake_timer(self):
        self.wake_token += 1
        if self.wake_timer is not None:
            self.wake_timer.cancel()
            self.wake_timer = None

    def _announce_wake(self, attempt_id, token):
        with self.lock:
            if (self.disabled or self.closed or self.attempt_id != attempt_id
                    or self.wake_token != token or not self.wake_hooks or self.wake_announced):
                return
            self.wake_timer = None
            self.wake_announced = True
            self.emit("wake.started")

    def _clear_wake_hooks(self, emit_finished=True):
        with self.lock:
            self._cancel_wake_timer()
            self.wake_hooks.clear()
            if self.wake_announced:
                self.wake_announced = False
                if emit_finished:
                    self.emit("wake.finished")

    @staticmethod
    def _text(value):
        return str(value).encode()[:4096].decode("utf-8", errors="ignore")

    def run(self, args, prompt, env, timeout, *, continuation=False):
        # A selected clip continues the same attempt, not a fallback.
        if not continuation:
            self.begin_attempt()
        reader_attempt_id = self.attempt_id
        env = env.copy()
        env["SOULSHOUSE_RUNTIME_RUN_ID"] = self.run_id
        env["SOULSHOUSE_RUNTIME_CHAT_ID"] = getattr(self, "conversation_id", "") or ""
        for key in list(env):
            if "ACTIVITY_TOKEN" in key:
                env.pop(key)
        timeout = max(0.1, min(timeout, self.deadline - time.time()))
        args = self._arm_silence_clock(args, env, timeout)
        self.plan_env = {key: value for key, value in env.items()
                         if key not in ("SOULSHOUSE_STEER_FILE",)}
        self.plan_bin = env.get("SOULSHOUSE_CHAOS_BIN") or (args[0] if args else "chaos")
        proc = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, env=env, start_new_session=True)
        retained = collections.deque()
        retained_size = 0
        process_started = b""
        stderr = bytearray()
        work_seen = False
        gap_seen = False
        # (monotonic time, "turn.completed" | "turn.failed") while the latest
        # turn has ended with no work since; None otherwise. The same events
        # that clear Rails's turn_ended_at clear it: a new turn, a wake hook,
        # a tool. Commentary and plan flushes after a turn do not.
        turn_ended = None
        reaped = None

        def source_gap():
            nonlocal gap_seen
            # Whatever was in a dropped line is unknown, so a retry is unsafe.
            gap_seen = True
            with self.lock:
                if self.attempt_id == reader_attempt_id:
                    self.stream_gap()

        def read_stdout():
            nonlocal retained_size, process_started, work_seen, turn_ended
            while True:
                line = proc.stdout.readline(1024 * 1024 + 1)
                if not line:
                    break
                if len(line) > 1024 * 1024:
                    while line and not line.endswith(b"\n"):
                        line = proc.stdout.readline(1024 * 1024)
                    with self.lock:
                        self.dropped += 1
                        source_gap()
                    continue
                try:
                    event = json.loads(line)
                    if not isinstance(event, dict):
                        source_gap()
                        continue
                    # Before any filtering: a run that acted must not be retried.
                    work_seen = work_seen or is_work_event(event)
                    turn_ended = turn_ended_after(event, turn_ended)
                    with self.lock:
                        if self.attempt_id == reader_attempt_id:
                            self.project(event)
                    if event.get("type") == "process.started":
                        process_started = line
                        continue
                    # Retain only what the existing terminal/session parser uses,
                    # bounded to 1MiB. Private tool/reasoning payloads are discarded.
                    # hook.* lines carry ids and status only (chaos#165); without
                    # them a conversation run can never report a hook firing.
                    if event.get("type") in RETAINED_EVENT_TYPES or (
                            event.get("type") == "item.completed" and (event.get("item") or {}).get("type") == "agent_message"):
                        while retained and retained_size + len(line) > 1024 * 1024:
                            retained_size -= len(retained.popleft())
                        retained.append(line)
                        retained_size += len(line)
                except (ValueError, TypeError, AttributeError):
                    source_gap()
                    continue

        def read_stderr():
            while chunk := proc.stderr.read(4096):
                stderr.extend(chunk)
                del stderr[:-4000]

        def write_prompt():
            try:
                proc.stdin.write(prompt.encode())
                proc.stdin.close()
            except (BrokenPipeError, OSError):
                pass

        readers = [threading.Thread(target=fn, daemon=True) for fn in (read_stdout, read_stderr, write_prompt)]
        for thread in readers:
            thread.start()
        expires = time.monotonic() + timeout
        last_heartbeat = time.monotonic()
        try:
            while proc.poll() is None:
                remaining = expires - time.monotonic()
                cancel = getattr(self, "cancel_event", None)
                if remaining <= 0 or (cancel is not None and cancel.is_set()):
                    raise subprocess.TimeoutExpired(args, timeout)
                if self.silence and self.silence.tick(time.time()):
                    logging.getLogger(__name__).info("silence notice written run_id=%s", self.run_id)
                ended = turn_ended
                if ended is not None and time.monotonic() - ended[0] >= self.reap_after_turn:
                    reaped = ended[1]
                    logging.getLogger(__name__).warning(
                        "reaping chaos process hung after %s run_id=%s idle=%.0fs",
                        reaped, self.run_id, time.monotonic() - ended[0])
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    proc.wait(timeout=5)
                    break
                try:
                    proc.wait(timeout=min(.5 if cancel is not None else 5, remaining))
                except subprocess.TimeoutExpired:
                    if time.monotonic() - last_heartbeat >= 10:
                        self.emit("heartbeat")
                        self.poll_plan()
                        last_heartbeat = time.monotonic()
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait(timeout=5)
            # Keep what Chaos wrote before the deadline (process.started and
            # any turn events) so the timeout record names its session and
            # usage instead of looking like a run that never started (#718).
            for thread in readers[:2]:
                thread.join(timeout=1)
            raise subprocess.TimeoutExpired(
                args, timeout,
                output=(process_started + b"".join(retained)).decode(errors="replace"),
                stderr=stderr.decode(errors="replace"),
            ) from None
        finally:
            # Also prevent background descendants retaining pipes after the
            # supervised root exits. Only this invocation's process group.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            for thread in readers:
                thread.join(timeout=1)
            with self.lock:
                self._cancel_wake_timer()
                if not self.wake_announced:
                    self.wake_hooks.clear()
            for pipe in (proc.stdin, proc.stdout, proc.stderr):
                pipe.close()
        # The run's last word on its plan, so the card settles where it ended.
        self.poll_plan(wait=True)
        if self.native_plan_id and not self.plan_pointer():
            self.read_native(self.native_plan_id, wait=True)
        # A reaped process exits by our signal, not by its own choice. Report
        # the exit its finished turn implies: a nonzero code on a resume would
        # send the shim to a fresh fallback that runs the turn again.
        returncode = proc.returncode
        if reaped is not None:
            returncode = 0 if reaped == "turn.completed" else 1
        else:
            returncode = exit_for_turn(returncode, turn_ended, self.run_id)
        completed = subprocess.CompletedProcess(args, returncode,
                                                (process_started + b"".join(retained)).decode(errors="replace"),
                                                stderr.decode(errors="replace"))
        completed.work_seen = work_seen
        completed.source_gap = gap_seen
        completed.reaped_after_turn = reaped is not None
        return completed

    def finish(self, response):
        body_response, status = response if isinstance(response, tuple) else (response, 200)
        body = body_response.get_json() if hasattr(body_response, "get_json") else body_response
        body = body if isinstance(body, dict) else {}
        outcome = "timed_out" if status == 504 else ("failed" if status >= 400 else "completed")
        if not self.attempt_id:
            self.begin_attempt()
        if self.silence:
            logging.getLogger(__name__).info("silence clock run_id=%s %s", self.run_id,
                                             self.silence.finish(time.time()))
        with self.lock:
            self.operations = {}
            self._clear_wake_hooks(emit_finished=False)
        self.emit("supervisor.finished", {
            "outcome": outcome, "telemetry": self._safe_telemetry(body.get("telemetry")),
            "runtime_status": body.get("status"), "returncode": body.get("returncode"),
            "detail_dropped": self.dropped,
        })
        self.closed = True
        self.wake.set()
        self.thread.join(timeout=2)
        self.disabled = True

    @staticmethod
    def _effective_timeout_secs(timeout_secs, env):
        """Use the tighter subprocess timeout (e.g. Antigravity's agy limit) when set."""
        if timeout_secs is None or not isinstance(env, dict):
            return timeout_secs
        raw = env.get("CHAOS_AGY_PRINT_TIMEOUT_SECONDS")
        if raw is None:
            return timeout_secs
        try:
            agy_timeout = float(raw)
        except (TypeError, ValueError):
            return timeout_secs
        if 0 < agy_timeout < timeout_secs:
            return agy_timeout
        return timeout_secs

    def _arm_silence_clock(self, args, env, timeout_secs=None):
        """Start the silence clock on the first attempt and hand chaos its steer file.

        Only conversation wakes have someone waiting to hear from the resident.
        An older chaos without `--steer-file` still gets the clock (for the
        measurement) but no flag it would reject."""
        conversation_id = getattr(self, "conversation_id", None)
        if not conversation_id:
            return args
        if self.silence is None:
            effective_timeout = self._effective_timeout_secs(timeout_secs, env)
            if self.voice_mode:
                self.silence = silence_nudge.SilenceClock(
                    self.run_id, conversation_id, time.time(),
                    first_after=silence_nudge.VOICE_FIRST_AFTER_SECS,
                    repeat=silence_nudge.VOICE_REPEAT_SECS,
                    ttl=silence_nudge.VOICE_NOTICE_TTL_SECS, voice=True,
                    timeout_secs=effective_timeout)
            else:
                self.silence = silence_nudge.SilenceClock(
                    self.run_id, conversation_id, time.time(),
                    first_after=silence_nudge.FIRST_AFTER_SECS, repeat=silence_nudge.REPEAT_SECS,
                    plan_offer=self.plan_offer, timeout_secs=effective_timeout)
        if not silence_nudge.supports_steer_file(args[0]):
            return args
        env["SOULSHOUSE_STEER_FILE"] = str(self.silence.path)
        return silence_nudge.with_steer_file(args, self.silence.path)

    @staticmethod
    def _safe_telemetry(source):
        if not isinstance(source, dict):
            return {}
        keys = {
            "runtime": ("chaos_version", "provider", "model", "cache_ttl"),
            "session": ("chaos_process_id", "prior_chaos_process_id", "outcome",
                        "persistent_requested", "mapping_found", "resume_attempted",
                        "trigger_sequence", "session_age_seconds"),
            "prompt": ("mode", "full_prompt_bytes", "delta_prompt_bytes", "selected_prompt_bytes"),
            "usage": ("input_tokens", "uncached_input_tokens", "cache_creation_input_tokens",
                      "cache_read_input_tokens", "cached_input_tokens", "output_tokens",
                      "reasoning_output_tokens", "provider_request_count", "scope", "complete"),
        }
        safe = {"schema_version": 1}
        for section, names in keys.items():
            values = source.get(section)
            if isinstance(values, dict):
                safe[section] = {key: value for key, value in values.items() if key in names and (
                    isinstance(value, (bool, int)) or isinstance(value, str) and len(value.encode()) <= 200)}
        return safe

    def _send_loop(self):
        opener = urllib.request.build_opener(NoRedirect)
        backoff = 0.5
        pending = None
        retry_batches = collections.deque()
        while not self.disabled:
            with self.lock:
                if pending is None and retry_batches:
                    pending = retry_batches.popleft()
                if pending is None and self.queue:
                    first = json.loads(self.queue[0][0])
                    entries = []
                    events = []
                    encoded = None
                    for entry in self.queue:
                        candidate = json.loads(entry[0])
                        if candidate["attempt_id"] != first["attempt_id"] or len(events) >= 50:
                            break
                        combined = {**first, "events": events + candidate["events"]}
                        proposed = json.dumps(combined, ensure_ascii=False).encode()
                        if len(proposed) > 64 * 1024:
                            break
                        encoded = proposed
                        events = combined["events"]
                        entries.append(entry)
                    pending = (encoded, entries)
            if pending is None:
                if self.closed:
                    return
                self.wake.wait(0.5)
                self.wake.clear()
                continue
            try:
                encoded = pending[0] if self.share else self._without_subagents(pending[0])
                if encoded is None:
                    with self.lock:
                        acknowledged = {id(entry) for entry in pending[1]}
                        self.queue = collections.deque(entry for entry in self.queue if id(entry) not in acknowledged)
                    pending = None
                    continue
                req = urllib.request.Request(self.url, data=encoded, method="POST",
                    headers={"Content-Type": "application/json", "Authorization": f"Bearer {self.token}"})
                with opener.open(req, timeout=5) as response:
                    ack = json.loads(response.read(ACK_MAX_BYTES))
                if self.silence and isinstance(ack, dict):
                    self.silence.observe_ack(ack, time.time())
                if ack.get("share_narration") is False:
                    self.share = False
                    with self.lock:
                        self.subagents = {}
                        self.queue = collections.deque(item for item in self.queue
                            if item[1] not in ("commentary.completed", "plan.updated", "agent.status_changed"))
                        retry_batches = collections.deque(batch for batch in retry_batches
                            if batch[1][0][1] not in ("commentary.completed", "plan.updated", "agent.status_changed"))
                with self.lock:
                    acknowledged = {id(entry) for entry in pending[1]}
                    self.queue = collections.deque(entry for entry in self.queue if id(entry) not in acknowledged)
                pending = None
                backoff = 0.5
            except urllib.error.HTTPError as error:
                if error.code == 422:
                    if len(pending[1]) > 1:
                        # Isolate bad detail without losing registration or a
                        # valid terminal outcome in the same atomic batch.
                        retry_batches.extend((entry[0], [entry]) for entry in pending[1])
                    elif pending[1][0][1] in ("attempt.started", "fallback", "supervisor.finished"):
                        logging.getLogger(__name__).warning("Activity control event rejected; reporting stopped")
                        self.disabled = True
                        return
                    else:
                        with self.lock:
                            rejected = {id(entry) for entry in pending[1]}
                            self.queue = collections.deque(entry for entry in self.queue if id(entry) not in rejected)
                            self.dropped += 1
                        if pending[1][0][1] != "heartbeat":
                            self.emit("heartbeat")
                    pending = None
                    continue
                if error.code != 429 and error.code < 500:
                    logging.getLogger(__name__).warning("Activity reporting stopped (HTTP %s)", error.code)
                    self.disabled = True
                    return
                retry_after = error.headers.get("Retry-After", "")
                delay = min(30, float(retry_after)) if retry_after.isdigit() else backoff
                time.sleep(delay + random.uniform(0, 0.25))
                backoff = min(30, backoff * 2)
            except (OSError, ValueError):
                time.sleep(backoff + random.uniform(0, 0.25))
                backoff = min(30, backoff * 2)

    @staticmethod
    def _without_subagents(encoded):
        packet = json.loads(encoded)
        packet["events"] = [event for event in packet["events"]
                            if event["type"] != "agent.status_changed"]
        if not packet["events"]:
            return None
        for event in packet["events"]:
            event["data"].pop("subagents", None)
        return json.dumps(packet, ensure_ascii=False).encode()


def turn_ended_after(event, turn_ended):
    kind = event.get("type")
    if kind in ("turn.completed", "turn.failed"):
        return (time.monotonic(), kind)
    if kind == "turn.started":
        return None
    if kind == "hook.started" and event.get("event_name") in Reporter.WAKE_HOOK_EVENTS:
        return None
    item = event.get("item")
    if kind in ("item.started", "item.updated", "item.completed") and isinstance(item, dict) \
            and item.get("type") in Reporter.CATEGORIES:
        return None
    return turn_ended


def exit_for_turn(returncode, turn_ended, run_id=None):
    """A failed exit after a completed turn does not undo the turn: only what
    Chaos does afterwards failed, such as stopping its native process
    (seuros/chaos#213). Reported as a failure it would run the turn again
    (#1597). stderr stays out of the log: it can hold anything."""
    if returncode == 0 or turn_ended is None or turn_ended[1] != "turn.completed":
        return returncode
    logging.getLogger(__name__).warning(
        "chaos exited %s after its turn completed; keeping the turn run_id=%s", returncode, run_id)
    return 0


def settle_finished_turn(result):
    """`exit_for_turn` for a run without a Reporter, read from its output."""
    turn_ended = None
    for line in (result.stdout or "").splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            turn_ended = turn_ended_after(event, turn_ended)
    result.returncode = exit_for_turn(result.returncode, turn_ended)
    return result
