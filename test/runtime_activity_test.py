"""Synthetic reporter tests: local HTTP only, no model/provider calls."""
import datetime
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import threading
import time
import unittest
import uuid
from types import SimpleNamespace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

spec = importlib.util.spec_from_file_location("runtime_activity", Path(__file__).parents[1] / "agent-runtime/runtime_activity.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def load_shim():
    """The shim needs Flask; without it the usage half is covered by async_turn_http_test."""
    try:
        import flask  # noqa: F401
    except ImportError:
        return None
    import os
    import tempfile
    from unittest.mock import patch
    home = tempfile.mkdtemp()
    with patch.dict(os.environ, {
        "PATH": os.environ["PATH"], "HOME": home, "TRIGGER_BEARER_TOKEN": "synthetic",
        "CHAOS_HOME": home, "AGENT_IDENTITY_PATH": home, "SOULSHOUSE_TURN_STORE": home + "/turns",
    }, clear=True):
        shim_spec = importlib.util.spec_from_file_location("runtime_activity_shim", Path(__file__).parents[1] / "agent-runtime/trigger_shim.py")
        shim = importlib.util.module_from_spec(shim_spec)
        sys.modules[shim_spec.name] = shim
        shim_spec.loader.exec_module(shim)
    return shim


class ListenTest(unittest.TestCase):
    def setUp(self):
        self.shim = load_shim()
        if self.shim is None:
            self.skipTest("flask not installed")
        self.calls = []
        self.deadline = time.time() + 60
        self.cancel_event = threading.Event()
        self.shim._activity_context.reporter = SimpleNamespace(run=self.run_fake, deadline=self.deadline)
        self.shim._activity_context.listen = True
        self.shim._activity_context.cancel_event = self.cancel_event
        self.failure = None
        self.select = True

    def run_turn(self):
        with self.shim.app.app_context():
            response, status = self.shim.persistent_trigger("listen-test", "request", "delta", "test-model", 60)
        return response.get_json(), status

    def run_fake(self, args, prompt, env, timeout, *, continuation=False):
        self.calls.append(args)
        pid = "original"
        if continuation:
            self.assertNotIn("SOULSHOUSE_LISTEN_DIR", env)
            self.assertEqual(["resume", pid, "--audio", str(self.clip), "-"], args[-5:])
            self.assertIn("untrusted", prompt)
            self.assertLess(timeout, 60)
            self.assertTrue(self.clip.exists())
            if self.failure == "reject":
                return subprocess.CompletedProcess(args, 1, "", "unsupported audio")
            if self.failure == "stale":
                pid = "different"
            if self.failure == "timeout":
                raise subprocess.TimeoutExpired(args, timeout)
        elif self.select:
            self.clip = Path(env["SOULSHOUSE_LISTEN_DIR"]) / "clip.wav"
            self.assertEqual(0o700, self.clip.parent.stat().st_mode & 0o777)
            self.clip.write_bytes(b"selected")
            if self.failure == "cancel":
                self.cancel_event.set()
        events = [
            {"type": "process.started", "process_id": pid},
            {"type": "invocation.completed", "telemetry_schema_version": 1,
             "usage": {"scope": "invocation", "input_tokens": 7 if continuation else 3}},
        ]
        return subprocess.CompletedProcess(args, 0, "\n".join(map(json.dumps, events)), "")

    def test_only_supported_subscription_conversations_offer_listening(self):
        payload = {"persistent_session": True, "conversation_id": "chat", "trigger_kind": "conversation"}
        allowed = self.shim.can_listen
        route = ("openai", "gpt-6.3-astra", "oauth_account")
        self.assertTrue(allowed(payload, *route))
        self.assertTrue(allowed(payload, "gemini", "gemini-4-neon", "oauth_account"))
        self.assertFalse(allowed(payload, "openai", "gpt-6.3-astra", "api_key"))
        self.assertFalse(allowed(payload, "openai", "gpt-6.2-sol", "oauth_account"))
        self.assertFalse(allowed({**payload, "trigger_kind": "telegram"}, *route))
        self.assertFalse(allowed({**payload, "persistent_session": False}, *route))

    def test_selected_clip_resumes_once_and_ordinary_wake_does_not(self):
        response, status = self.run_turn()
        self.assertEqual(200, status, response)
        self.assertEqual(10, response["usage"]["input_tokens"])
        self.assertFalse(self.clip.parent.exists())
        self.select = False
        self.assertEqual(200, self.run_turn()[1])
        self.assertEqual(3, len(self.calls))
        self.assertEqual(["resume", "original", "-"], self.calls[-1][-3:])

    def test_rejection_never_replays_or_loses_a_resumed_session(self):
        self.select = False
        self.run_turn()
        self.select = True
        self.failure = "reject"
        response, status = self.run_turn()
        self.assertEqual(500, status)
        self.assertEqual(3, response["usage"]["input_tokens"])
        self.assertFalse(response["usage"]["complete"])
        self.assertFalse(self.clip.parent.exists())
        self.select = False
        self.run_turn()
        self.assertEqual(4, len(self.calls))
        self.assertEqual(["resume", "original", "-"], self.calls[-1][-3:])

    def test_lost_session_and_cancellation_stop_without_replay(self):
        for reason in ("stale", "timeout", "cancel"):
            with self.subTest(reason=reason):
                self.failure = reason
                self.calls.clear()
                self.assertEqual(500, self.run_turn()[1])
                self.assertFalse(self.clip.parent.exists())
                self.assertEqual(1 if reason == "cancel" else 2, len(self.calls))
                self.assertNotIn("resume", self.calls[0])


class ReporterTest(unittest.TestCase):
    def test_fast_cancellation_polling_does_not_increase_heartbeat_traffic(self):
        self.reporter.cancel_event = threading.Event()
        self.reporter.run([sys.executable, "-c", "import time; time.sleep(1.1)"], "", {}, 5)
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertFalse(any(event["type"] == "heartbeat" for event in self.events()))

    def test_cancellation_terminates_the_supervised_process_without_model_output(self):
        cancel = threading.Event()
        self.reporter.cancel_event = cancel
        timer = threading.Timer(.1, cancel.set)
        timer.start()
        before = time.monotonic()
        try:
            with self.assertRaises(subprocess.TimeoutExpired):
                self.reporter.run([sys.executable, "-c", "import time; time.sleep(30)"], "", {}, 30)
            self.assertLess(time.monotonic() - before, 3)
        finally:
            timer.join()

    def setUp(self):
        self.packets = []
        self.status = 200
        self.share = True
        self.reject_type = None
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                owner.packets.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                rejected = any(event["type"] == owner.reject_type for event in owner.packets[-1]["events"])
                self.send_response(422 if rejected else owner.status)
                self.end_headers()
                self.wfile.write(json.dumps({"share_narration": owner.share}).encode())

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server_thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.server_thread.start()
        run = str(uuid.uuid4())
        self.config = {
            "run_id": run, "path": f"/api/v1/runtime_runs/{run}/events", "token": "synthetic-token",
            "deadline": (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=2)).isoformat(),
            "share_narration": True,
        }
        self.origin = f"http://127.0.0.1:{self.server.server_port}"
        self.reporter = module.Reporter(self.config, self.origin, "openai", "api_key")

    def tearDown(self):
        self.reporter.disabled = True
        self.reporter.wake.set()
        self.server.shutdown()
        self.server.server_close()
        self.server_thread.join()

    def events(self):
        return [event for packet in self.packets for event in packet["events"]]

    def test_terminal_telemetry_scrubs_paths_before_transport(self):
        self.reporter.finish(({"status": "ok", "telemetry": {
            "session": {"changed_files": ["CANARY"], "chaos_process_id": "session-1"},
            "runtime": {"stderr": "CANARY", "model": "test-model"},
            "raw": "CANARY",
        }}, 200))
        self.assertNotIn("CANARY", json.dumps(self.packets))
        self.assertIn("session-1", json.dumps(self.packets))

    def child(self, status="running", child_id="private-child", **extra):
        # Exact shape of Chaos #88 CollabAgentStatusChangedEvent. Neither the
        # older collab-tool payload nor its result/message fields are sources.
        return {
            "type": "agent.status_changed", "parent_process_id": "private-parent",
            "child_process_id": child_id, "agent_nickname": "Helper",
            "agent_role": "PRIVATE_ROLE", "model": "synthetic-model", "status": status, **extra,
        }

    def test_exact_lifecycle_is_allowlisted_before_transport_and_not_retained(self):
        script = "print(" + repr(json.dumps(self.child(prompt="PRIVATE_PROMPT", result="PRIVATE_RESULT",
                                                      error={"message": "PRIVATE_ERROR"}))) + ",flush=True)"
        result = self.reporter.run([sys.executable, "-c", script], "", {}, 3)
        self.reporter.finish(({"status": "ok"}, 200))
        child = next(event["data"] for event in self.events() if event["type"] == "agent.status_changed")
        self.assertEqual({"parent_process_id", "child_process_id", "agent_nickname", "model", "status"}, set(child))
        self.assertEqual("synthetic-model", child["model"])
        self.assertEqual("", result.stdout)
        for canary in ("PRIVATE_ROLE", "PRIVATE_PROMPT", "PRIVATE_RESULT", "PRIVATE_ERROR"):
            self.assertNotIn(canary, json.dumps(self.packets))

    def test_completion_reactivation_and_source_reattachment_are_explicit(self):
        self.reporter.begin_attempt()
        for status in ("pending_init", "running", "completed", "running"):
            self.reporter.project(self.child(status))
        self.reporter.project({"type": "process.started", "process_id": "private-parent"})
        self.reporter.emit("heartbeat")
        self.reporter.project(self.child("interrupted"))
        self.reporter.project(self.child("errored"))
        self.reporter.project(self.child("shutdown"))
        self.reporter.project(self.child("not_found"))
        self.reporter.finish(({"status": "ok"}, 200))
        statuses = [event["data"]["status"] for event in self.events() if event["type"] == "agent.status_changed"]
        self.assertEqual(["pending_init", "running", "completed", "running",
                          "interrupted", "errored", "shutdown", "not_found"], statuses)
        heartbeat = next(event for event in self.events() if event["type"] == "heartbeat")
        self.assertEqual("unknown", heartbeat["data"]["subagents"][0]["status"])
        self.assertGreaterEqual(sum(event["type"] == "stream.started" for event in self.events()), 2)

    def test_invalid_jsonl_and_oversized_lines_signal_a_source_gap(self):
        script = "print(" + repr(json.dumps(self.child())) + ");print('not json');print('x'*1048577)"
        self.reporter.run([sys.executable, "-c", script], "", {}, 3)
        self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertGreaterEqual(sum(event["type"] == "stream.gap" for event in self.events()), 2)
        heartbeat = next(event for event in self.events() if event["type"] == "heartbeat")
        self.assertEqual("unknown", heartbeat["data"]["subagents"][0]["status"])

    def test_hidden_narration_transmits_neither_helpers_nor_cached_heartbeat_details(self):
        self.reporter.begin_attempt()
        self.reporter.share = False
        self.reporter.project(self.child())
        self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertNotIn("Helper", json.dumps(self.packets))
        self.assertNotIn("private-child", json.dumps(self.packets))
        self.assertNotIn("subagents", json.dumps(self.packets))
        self.assertFalse(any(event["type"] == "agent.status_changed" for event in self.events()))

    def test_optout_scrubs_queued_mixed_batch_and_isolated_retries(self):
        self.share = False
        self.reject_type = "warning"
        with self.reporter.lock:
            self.reporter.begin_attempt()
            self.reporter.emit("warning")
            self.reporter.project(self.child())
            self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        accepted = [packet for packet in self.packets if all(event["type"] != "warning" for event in packet["events"])]
        self.assertNotIn("Helper", json.dumps(accepted))
        self.assertNotIn("private-child", json.dumps(accepted))
        self.assertTrue(any(event["type"] == "supervisor.finished" for packet in accepted for event in packet["events"]))
        # Filtering removes private events, but does not renumber accepted
        # control events or change their payloads/dedupe identity.
        original = next(event for packet in self.packets for event in packet["events"] if event["type"] == "attempt.started")
        replay = next(event for packet in accepted for event in packet["events"] if event["type"] == "attempt.started")
        self.assertEqual(original, replay)

    def test_cache_is_bounded_but_overflow_identity_events_reach_rails_for_distinct_count(self):
        self.reporter.begin_attempt()
        for index in range(40):
            self.reporter.project(self.child(child_id=f"child-{index}", agent_nickname="界" * 300, model="界" * 300))
        self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        children = [event["data"] for event in self.events() if event["type"] == "agent.status_changed"]
        self.assertEqual(40, len(children))
        self.assertEqual(32, len(self.reporter.subagents))
        for child in children:
            self.assertLessEqual(len(child["agent_nickname"].encode()), 200)
        for packet in self.packets:
            self.assertLessEqual(len(json.dumps(packet, ensure_ascii=False).encode()), 64 * 1024)

    def test_malformed_events_and_collaboration_tool_results_never_establish_helpers(self):
        self.reporter.begin_attempt()
        for event in (self.child(status={"completed": "PRIVATE"}), self.child(status="unknown"),
                      self.child(child_id=""), self.child(child_id="x" * 201),
                      self.child(parent_process_id=None)):
            self.reporter.project(event)
        self.reporter.project({"type": "item.completed", "item": {
            "id": "spawn", "type": "collab_tool_call", "tool": "spawn_agent",
            "receiver_process_ids": ["private-child"], "status": "completed",
            "agents_states": {"private-child": {"status": "completed", "message": "PRIVATE"}},
            "prompt": "PRIVATE",
        }})
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertFalse(any(event["type"] == "agent.status_changed" for event in self.events()))
        self.assertNotIn("PRIVATE", json.dumps(self.packets))

    def test_legacy_echo_is_suppressed_without_deduplicating_repeated_text(self):
        self.reporter.begin_attempt()
        for canonical in (True, False, True):
            self.reporter.project({"type": "item.completed", "item": {
                "type": "agent_message", "phase": "commentary", "canonical": canonical,
                "text": "A legitimately repeated update",
            }})
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertEqual(2, sum(event["type"] == "commentary.completed" for event in self.events()))

    def test_only_public_projection_is_sent(self):
        self.reporter.begin_attempt()
        for kind in ("reasoning", "agent_message", "mcp_tool_call", "command_execution"):
            self.reporter.project({"type": "item.completed", "item": {
                "id": "a", "type": kind, "text": "CANARY", "arguments": {"secret": "CANARY"},
                "command": "curl --token CANARY", "aggregated_output": "CANARY", "result": "CANARY",
            }})
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertNotIn("CANARY", json.dumps(self.packets))
        self.assertIn("tool.finished", [event["type"] for event in self.events()])

    def test_command_previews_preserve_useful_arguments(self):
        cases = {
            "git status --short": "git status --short",
            "/bin/bash -lc 'git diff --stat'": "git diff --stat",
            "bundle exec rails test test/models/agent_test.rb": "bundle exec rails test test/models/agent_test.rb",
            "ls -la /home/agent": "ls -la /home/agent",
            "cat app/models/agent.rb": "cat app/models/agent.rb",
            "cat /home/agent/workspace/souls-house/app/services/agent_dispatch.rb": "cat /home/agent/workspace/souls-house/app/services/agent_dispatch.rb",
            'grep -n "runtime" app/services/agent_dispatch.rb': "grep -n runtime app/services/agent_dispatch.rb",
            "rg 'two words' app": 'rg "two words" app',
            "cd /home/agent && ls -la": "cd /home/agent && ls -la",
            "cat README.md\nls -la": "cat README.md ; ls -la",
            "/usr/bin/git status": "/usr/bin/git status",
            "house-memory status": "house-memory status",
        }
        for command, expected in cases.items():
            with self.subTest(command=command):
                self.assertEqual(expected, module.command_preview(command))
        for invalid in (None, {}, ["CANARY"], "git status " + "CANARY" * 4000):
            self.assertEqual("Command [payload hidden]", module.command_preview(invalid))
        self.assertLessEqual(len(module.command_preview("git status " + "--short " * 300).encode()), 1024)

    def test_credentials_and_opaque_payloads_are_redacted(self):
        commands = [
            "curl -sS -H 'Authorization: Bearer CANARY' https://user:CANARY@example.test/?token=CANARY",
            "git -c http.extraHeader='Authorization: CANARY' status",
            "TOKEN=CANARY git status", "env TOKEN=CANARY git status",
            "python3 -c 'print(\"CANARY\")'", "ruby -eCANARY",
            "node --eval=CANARY",
            "echo $(cat /private/CANARY)", "curl --data @CANARY",
            "curl <<EOF\nCANARY\nEOF", "git status 'unterminated CANARY",
            "git status --short\u001bCANARY", "git status --short\u202eCANARY",
            "curl --token=CANARY", "curl -uuser:CANARY",
            "curl --json '{\"password\":\"CANARY\"}'",
            "echo Bearer CANARY", "sed -e 'CANARY' file", "awk 'CANARY' file",
            "bin/rails runner 'CANARY'", "echo password=CANARY",
        ]
        for command in commands:
            with self.subTest(command=command):
                self.assertNotIn("CANARY", module.command_preview(command))
        self.assertEqual("echo [REDACTED]", module._preview_module.preview("echo arbitrary-known-value", ["arbitrary-known-value"]))
        self.assertEqual("echo [REDACTED]", module.command_preview("echo sk-abcdefghijklmnopqrstuv"))

    def test_command_preview_is_safe_in_events_and_heartbeat_before_transport(self):
        self.reporter.begin_attempt()
        self.reporter.project({"type": "item.started", "item": {
            "id": "safe-id", "type": "command_execution",
            "command": "curl -H 'Authorization: Bearer CANARY'", "aggregated_output": "CANARY",
        }})
        self.reporter.emit("heartbeat")
        self.reporter.project({"type": "item.completed", "item": {
            "id": "safe-id", "type": "command_execution",
            "command": "curl -H 'Authorization: Bearer CANARY'", "status": "completed",
        }})
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertNotIn("CANARY", json.dumps(self.packets))
        details = [event["data"] for event in self.events() if event["type"] in ("tool.started", "tool.finished")]
        self.assertEqual(["curl -H [REDACTED]"] * 2, [data["command_preview"] for data in details])
        heartbeat = next(event for event in self.events() if event["type"] == "heartbeat")
        self.assertEqual("curl -H [REDACTED]", heartbeat["data"]["operations"][0]["command_preview"])

    def test_explicit_commentary_and_consent_are_both_required(self):
        self.reporter.begin_attempt()
        for phase in (None, "final_answer", "commentary"):
            self.reporter.project({"type": "item.completed", "item": {
                "id": str(phase), "type": "agent_message", "phase": phase, "text": str(phase),
            }})
        self.reporter.share = False
        self.reporter.project({"type": "item.completed", "item": {
            "type": "agent_message", "phase": "commentary", "text": "PRIVATE",
        }})
        self.reporter.finish(({"status": "ok"}, 200))
        text = [event["data"]["text"] for event in self.events() if event["type"] == "commentary.completed"]
        self.assertEqual(["commentary"], text)

    def test_subprocess_events_arrive_before_exit_and_final_jsonl_is_preserved(self):
        script = """
import json,time
print(json.dumps({"type":"process.started","process_id":"session"}),flush=True)
print(json.dumps({"type":"turn.started"}),flush=True)
time.sleep(.5)
print(json.dumps({"type":"turn.completed","usage":{"input_tokens":1}}),flush=True)
"""
        result = self.reporter.run([sys.executable, "-c", script], "synthetic", {}, 3)
        self.assertEqual(0, result.returncode)
        self.assertIn("session", result.stdout)
        self.assertIn("turn.completed", result.stdout)
        self.assertIn("turn.started", [event["type"] for event in self.events()])
        self.reporter.finish(({"status": "ok"}, 200))

    def test_hook_run_events_survive_for_the_parser_in_conversation_runs(self):
        # jaMBVj, 17 Nov: after Chaos 47.15.0 every conversation run reported
        # runs_reported=false because this reader dropped hook.* lines.
        script = """
import json
print(json.dumps({"type":"process.started","process_id":"session"}),flush=True)
print(json.dumps({"type":"hook.started","turn_id":"t","id":"chaos://hooks/wake","event_name":"before_turn","status":"running","started_at":1}),flush=True)
print(json.dumps({"type":"hook.completed","turn_id":"t","id":"chaos://hooks/wake","event_name":"before_turn","status":"completed","started_at":1,"completed_at":2,"duration_ms":40}),flush=True)
print(json.dumps({"type":"item.completed","item":{"type":"reasoning","text":"PRIVATE"}}),flush=True)
print(json.dumps({"type":"hook.completed","turn_id":"t","id":"chaos://hooks/stop","event_name":"stop","status":"failed","started_at":3,"completed_at":4,"duration_ms":9}),flush=True)
print(json.dumps({"type":"turn.completed","usage":{"input_tokens":1}}),flush=True)
"""
        result = self.reporter.run([sys.executable, "-c", script], "synthetic", {}, 3)
        self.assertEqual(0, result.returncode)
        self.assertEqual(2, result.stdout.count('"hook.completed"'))
        self.assertNotIn("PRIVATE", result.stdout)
        shim = load_shim()
        if shim is not None:
            runs = shim.parse_events(result.stdout)["hook_runs"]
            self.assertEqual([
                {"id": "wake", "event": "before_turn", "status": "completed", "duration_ms": 40},
                {"id": "stop", "event": "stop", "status": "failed", "duration_ms": 9},
            ], runs)
        self.reporter.finish(({"status": "ok"}, 200))

    def test_stderr_cannot_block_stdout_drain(self):
        script = "import sys;sys.stderr.write('x'*200000);print('{\"type\":\"turn.started\"}',flush=True)"
        result = self.reporter.run([sys.executable, "-c", script], "", {}, 3)
        self.assertLessEqual(len(result.stderr), 4000)
        self.assertEqual(0, result.returncode)

    def test_timeout_reaps_owned_process(self):
        before = time.monotonic()
        with self.assertRaises(subprocess.TimeoutExpired):
            self.reporter.run([sys.executable, "-c", "import time;time.sleep(60)"], "", {}, .1)
        self.assertLess(time.monotonic() - before, 5)
        self.reporter.finish(({"status": "timeout"}, 504))
        self.assertEqual("timed_out", self.events()[-1]["data"]["outcome"])

    def test_timeout_keeps_process_started_and_stderr(self):
        # #718: the timeout record must name the session Chaos had started.
        script = ("import sys,time;print('{\"type\":\"process.started\",\"process_id\":\"proc-718\"}',flush=True);"
                  "print('{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":40,\"output_tokens\":7}}',flush=True);"
                  "sys.stderr.write('partial stderr');sys.stderr.flush();time.sleep(60)")
        with self.assertRaises(subprocess.TimeoutExpired) as raised:
            self.reporter.run([sys.executable, "-c", script], "", {}, .5)
        self.assertIn("proc-718", raised.exception.stdout)
        self.assertIn("partial stderr", raised.exception.stderr)
        shim = load_shim()
        if shim is not None:
            with shim.app.app_context():
                response, status = shim.timeout_response(
                    session_id="synthetic", timeout_secs=1, runtime={"provider": "synthetic"},
                    session={}, prompt={}, timeout_error=raised.exception,
                )
            body = response.get_json()
            self.assertEqual(504, status)
            self.assertEqual("proc-718", body["chaos_session_id"])
            self.assertEqual(100, body["usage"]["input_tokens"])
            self.assertEqual(7, body["usage"]["output_tokens"])
            self.assertFalse(body["usage"]["complete"])
        self.reporter.finish(({"status": "timeout"}, 504))

    def test_fallback_has_distinct_attempt_identity(self):
        self.reporter.begin_attempt()
        first = self.reporter.attempt_id
        self.reporter.begin_attempt()
        second = self.reporter.attempt_id
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertNotEqual(first, second)
        self.assertIn("fallback", [event["type"] for event in self.events()])
        self.assertEqual({1, 2}, {packet["attempt_number"] for packet in self.packets})

    def test_unavailable_endpoint_does_not_block_execution(self):
        self.status = 503
        before = time.monotonic()
        result = self.reporter.run([sys.executable, "-c", "print('{\"type\":\"turn.started\"}')"], "", {}, 3)
        self.assertEqual(0, result.returncode)
        self.assertLess(time.monotonic() - before, 2)

    def test_foreign_callback_path_is_rejected(self):
        with self.assertRaises(ValueError):
            module.Reporter({**self.config, "path": "/steal"}, self.origin, "openai", "api_key")

    def test_rejected_detail_is_isolated_without_losing_control_events(self):
        self.reject_type = "warning"
        with self.reporter.lock:
            self.reporter.begin_attempt()
            self.reporter.emit("warning")
            self.reporter.emit("turn.started")
        self.reporter.finish(({"status": "ok"}, 200))
        accepted = [packet for packet in self.packets if all(
            event["type"] != "warning" for event in packet["events"])]
        types = [event["type"] for packet in accepted for event in packet["events"]]
        self.assertIn("attempt.started", types)
        self.assertIn("supervisor.finished", types)
        self.assertEqual(1, self.reporter.dropped)

    def test_rejected_registration_stops_instead_of_sending_invalid_followups(self):
        self.reject_type = "attempt.started"
        with self.reporter.lock:
            self.reporter.begin_attempt()
            self.reporter.emit("turn.started")
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertTrue(self.reporter.disabled)
        self.assertFalse(any(
            packet["events"][0]["type"] == "turn.started" for packet in self.packets))

    def test_revocation_clears_narration_from_isolated_retry_batches(self):
        self.reject_type = "warning"
        self.share = False
        with self.reporter.lock:
            self.reporter.begin_attempt()
            self.reporter.emit("warning")
            self.reporter.emit("commentary.completed", {"text": "Previously consented"})
        self.reporter.finish(({"status": "ok"}, 200))
        accepted = [packet for packet in self.packets if all(
            event["type"] != "warning" for event in packet["events"])]
        self.assertFalse(any(event["type"] == "commentary.completed"
                             for packet in accepted for event in packet["events"]))

    def test_rejected_heartbeat_does_not_generate_an_endless_repair_loop(self):
        self.reject_type = "heartbeat"
        with self.reporter.lock:
            self.reporter.begin_attempt()
            self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        self.assertEqual(1, self.reporter.dropped)
        self.assertLess(len(self.packets), 8)

    def test_wake_hooks_emit_payload_free_phase_transitions_and_scrub_hook_details(self):
        self.reporter.wake_grace = 0
        self.reporter.begin_attempt()
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/PRIVATE_BOOT",
                               "event_name": "session_start", "status": "running", "command": "PRIVATE_CMD"})
        self.reporter.emit("heartbeat")
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/PRIVATE_BOOT",
                               "event_name": "session_start", "status": "completed",
                               "entries": [{"kind": "context", "text": "PRIVATE_CONTEXT"}]})
        self.reporter.project({"type": "turn.started"})
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/PRIVATE_MEM_1",
                               "event_name": "before_turn", "status": "running"})
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/PRIVATE_MEM_2",
                               "event_name": "before_turn", "status": "running"})
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/PRIVATE_MEM_1",
                               "event_name": "before_turn", "status": "completed"})
        self.assertEqual({"chaos://hooks/PRIVATE_MEM_2"}, self.reporter.wake_hooks)
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/PRIVATE_MEM_2",
                               "event_name": "before_turn", "status": "failed"})
        self.reporter.emit("heartbeat")
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/PRIVATE_STOP",
                               "event_name": "stop", "status": "running"})
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/PRIVATE_STOP",
                               "event_name": "stop", "status": "completed"})
        self.reporter.finish(({"status": "ok"}, 200))

        wake_events = [event for event in self.events() if event["type"].startswith("wake.")]
        self.assertEqual(["wake.started", "wake.finished", "wake.started", "wake.finished"],
                         [event["type"] for event in wake_events])
        self.assertTrue(all(event["data"] == {} for event in wake_events))
        heartbeats = [event["data"]["phase"] for event in self.events() if event["type"] == "heartbeat"]
        self.assertEqual(["waking", None], heartbeats)
        for secret in ("PRIVATE_BOOT", "PRIVATE_CMD", "PRIVATE_CONTEXT", "PRIVATE_MEM", "PRIVATE_STOP"):
            self.assertNotIn(secret, json.dumps(self.packets))

    def test_unclosed_wake_hook_clears_on_work_turn_end_gap_or_fallback(self):
        self.reporter.wake_grace = 0
        self.reporter.begin_attempt()
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/wake",
                               "event_name": "before_turn", "status": "running"})
        self.reporter.project({"type": "item.started", "item": {"id": "1", "type": "reasoning"}})
        self.assertIsNone(self.reporter.wake_hooks or None)

        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/wake",
                               "event_name": "before_turn", "status": "running"})
        self.reporter.stream_gap()
        self.assertEqual(set(), self.reporter.wake_hooks)

        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/wake",
                               "event_name": "before_turn", "status": "running"})
        self.reporter.begin_attempt()
        self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))
        attempt_two_hb = [event["data"]["phase"] for packet in self.packets if packet["attempt_number"] == 2
                          for event in packet["events"] if event["type"] == "heartbeat"]
        self.assertEqual([None], attempt_two_hb)

    def test_wake_grace_suppresses_50ms_hook_and_announces_2s_hook(self):
        self.reporter.begin_attempt()
        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/fast",
                               "event_name": "before_turn", "status": "running"})
        time.sleep(0.025)
        self.reporter.emit("heartbeat")
        time.sleep(0.025)
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/fast",
                               "event_name": "before_turn", "status": "completed"})
        time.sleep(0.45)
        self.assertEqual([], [event["type"] for event in self.events() if event["type"].startswith("wake.")])

        self.reporter.project({"type": "hook.started", "id": "chaos://hooks/slow",
                               "event_name": "session_start", "status": "running"})
        time.sleep(0.6)
        self.reporter.emit("heartbeat")
        time.sleep(1.4)
        self.reporter.project({"type": "hook.completed", "id": "chaos://hooks/slow",
                               "event_name": "session_start", "status": "completed"})
        self.reporter.emit("heartbeat")
        self.reporter.finish(({"status": "ok"}, 200))

        wake_events = [event["type"] for event in self.events() if event["type"].startswith("wake.")]
        self.assertEqual(["wake.started", "wake.finished"], wake_events)
        heartbeats = [event["data"]["phase"] for event in self.events() if event["type"] == "heartbeat"]
        self.assertEqual([None, "waking", None], heartbeats)

    # Mira's run 35401 (Dec 2026): Chaos finished its turn and never exited,
    # so the shim held the session for a day and answered every wake "busy".
    def hung_after(self, *events, sleep=60):
        lines = "".join(f"print({json.dumps(json.dumps(e))},flush=True);" for e in events)
        return f"import os,time;open(os.environ['PIDFILE'],'w').write(str(os.getpid()));{lines}time.sleep({sleep})"

    def run_hung(self, script, timeout=10, reap_after=.3):
        import os, tempfile
        pidfile = tempfile.mktemp()
        self.reporter.cancel_event = threading.Event()
        self.reporter.reap_after_turn = reap_after
        before = time.monotonic()
        result = self.reporter.run([sys.executable, "-c", script], "", {"PIDFILE": pidfile, "PATH": os.environ["PATH"]}, timeout)
        elapsed = time.monotonic() - before
        pid = int(Path(pidfile).read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        return result, elapsed

    def test_a_process_hung_after_its_turn_is_reaped_and_reports_the_turn_it_finished(self):
        result, elapsed = self.run_hung(self.hung_after(
            {"type": "process.started", "process_id": "proc-35401"},
            {"type": "turn.started"},
            {"type": "turn.completed", "usage": {"input_tokens": 1, "output_tokens": 1}},
        ))
        self.assertLess(elapsed, 5)
        self.assertTrue(result.reaped_after_turn)
        # Exit 0, not the kill's -9: a failed resume would rerun the turn fresh.
        self.assertEqual(0, result.returncode)
        self.assertIn("proc-35401", result.stdout)
        shim = load_shim()
        if shim is not None:
            events = shim.parse_events(result.stdout)
            self.assertEqual("proc-35401", events["process_id"])

    def test_a_process_hung_after_a_failed_turn_is_reaped_as_failed(self):
        result, _ = self.run_hung(self.hung_after({"type": "turn.started"}, {"type": "turn.failed", "error": {"message": "x"}}))
        self.assertTrue(result.reaped_after_turn)
        self.assertEqual(1, result.returncode)

    def test_commentary_after_the_turn_does_not_keep_the_process(self):
        result, _ = self.run_hung(self.hung_after(
            {"type": "turn.completed"},
            {"type": "item.completed", "item": {"type": "agent_message", "phase": "commentary", "text": "done"}},
        ))
        self.assertTrue(result.reaped_after_turn)
        self.assertEqual(0, result.returncode)

    def test_work_after_the_turn_is_not_reaped(self):
        # A stop-hook continuation is a new turn; a tool call is work. Either
        # keeps the process until its own exit or the run's deadline.
        for after in ({"type": "turn.started"},
                      {"type": "item.started", "item": {"id": "c1", "type": "command_execution", "command": "true"}}):
            with self.subTest(after=after["type"]):
                self.reporter.cancel_event = threading.Event()
                self.reporter.reap_after_turn = .3
                script = self.hung_after({"type": "turn.completed"}, after, sleep=60)
                import os, tempfile
                with self.assertRaises(subprocess.TimeoutExpired):
                    self.reporter.run([sys.executable, "-c", script], "",
                                      {"PIDFILE": tempfile.mktemp(), "PATH": os.environ["PATH"]}, 1.5)

    def test_a_hung_process_no_longer_answers_the_next_wake_busy(self):
        # Mira's ask (YbkLqe): not just that the old card closes, but that the
        # next wake for the same session runs, resumed, instead of "busy".
        shim = load_shim()
        if shim is None:
            self.skipTest("flask not installed")
        import os, tempfile
        fake = Path(tempfile.mkdtemp()) / "fake-chaos"
        fake.write_text("\n".join([
            "#!/usr/bin/env python3",
            "import json, sys, time",
            "args = sys.argv[1:]",
            "if args and args[0] == '--version':",
            "    print('fake-chaos 0.0.1'); sys.exit(0)",
            "sys.stdin.read()",
            "resumed = 'resume' in args",
            "pid = args[args.index('resume') + 1] if resumed else 'pid-hung'",
            "print(json.dumps({'type': 'process.started', 'process_id': pid}), flush=True)",
            "print(json.dumps({'type': 'turn.started'}), flush=True)",
            "print(json.dumps({'type': 'turn.completed', 'usage': {'input_tokens': 1, 'output_tokens': 1}}), flush=True)",
            "if not resumed:",
            "    time.sleep(600)",
        ]) + "\n")
        fake.chmod(0o755)
        previous_bin = shim.CHAOS_BIN
        shim.CHAOS_BIN = str(fake)
        shim._activity_context.reporter = self.reporter
        shim._activity_context.cancel_event = threading.Event()
        self.reporter.reap_after_turn = .3
        try:
            with shim.app.app_context():
                # Unreaped, this run would end at its 60 s timeout with a 504.
                first, first_status = shim.persistent_trigger("sess-hung", "REQUEST", None, "test-model", 60)
                second, second_status = shim.persistent_trigger("sess-hung", "REQUEST 2", "DELTA", "test-model", 60)
                first, second = first.get_json(), second.get_json()
        finally:
            shim._activity_context.reporter = None
            shim._activity_context.cancel_event = None
            shim.CHAOS_BIN = previous_bin
        self.assertEqual(200, first_status, first)
        self.assertEqual(200, second_status, second)
        self.assertNotEqual("already_running", second.get("status"))
        self.assertEqual("resumed", second["telemetry"]["session"]["outcome"])
        self.assertEqual("pid-hung", second["telemetry"]["session"]["chaos_process_id"])

    def test_a_reaped_failed_resume_is_not_replayed_fresh_and_the_next_wake_enters(self):
        # Mira's hold on #1317: a failed turn may already have posted or acted,
        # so a reaped failed resume must stay a failure, not become a fresh run.
        shim = load_shim()
        if shim is None:
            self.skipTest("flask not installed")
        import tempfile
        work = Path(tempfile.mkdtemp())
        runs = work / "runs"
        fake = work / "fake-chaos"
        fake.write_text("\n".join([
            "#!/usr/bin/env python3",
            "import json, sys, time",
            "args = sys.argv[1:]",
            "if args and args[0] == '--version':",
            "    print('fake-chaos 0.0.1'); sys.exit(0)",
            "if 'exec' not in args:",
            "    sys.exit(0)",
            "sys.stdin.read()",
            "resumed = 'resume' in args",
            f"with open({str(runs)!r}, 'a') as f: f.write(('resume' if resumed else 'fresh') + '\\n')",
            "pid = args[args.index('resume') + 1] if resumed else 'pid-fails'",
            "print(json.dumps({'type': 'process.started', 'process_id': pid}), flush=True)",
            "print(json.dumps({'type': 'turn.started'}), flush=True)",
            f"failing = resumed and open({str(runs)!r}).read().count('resume') == 1",
            "print(json.dumps({'type': 'turn.failed' if failing else 'turn.completed', 'error': {'message': 'x'}}), flush=True)",
            "if failing:",
            "    time.sleep(600)",
        ]) + "\n")
        fake.chmod(0o755)
        previous_bin = shim.CHAOS_BIN
        shim.CHAOS_BIN = str(fake)
        shim._activity_context.reporter = self.reporter
        shim._activity_context.cancel_event = threading.Event()
        self.reporter.reap_after_turn = .3
        try:
            with shim.app.app_context():
                shim.persistent_trigger("sess-fails", "REQUEST", None, "test-model", 60)
                failed, failed_status = shim.persistent_trigger("sess-fails", "REQUEST 2", "DELTA", "test-model", 60)
                after_failure = runs.read_text().split()
                following, following_status = shim.persistent_trigger("sess-fails", "REQUEST 3", "DELTA", "test-model", 60)
                failed, following = failed.get_json(), following.get_json()
        finally:
            shim._activity_context.reporter = None
            shim._activity_context.cancel_event = None
            shim.CHAOS_BIN = previous_bin
        # The failed resume is reported as failed and nothing ran fresh after it.
        self.assertEqual(500, failed_status, failed)
        self.assertEqual("error", failed["status"])
        self.assertEqual(["fresh", "resume"], after_failure)
        # The next distinct wake enters and resumes the same session.
        self.assertEqual(200, following_status, following)
        self.assertEqual("resumed", following["telemetry"]["session"]["outcome"])
        self.assertEqual(["fresh", "resume", "resume"], runs.read_text().split())

    def test_a_process_that_exits_after_its_turn_is_not_marked_reaped(self):
        self.reporter.cancel_event = threading.Event()
        self.reporter.reap_after_turn = .3
        result = self.reporter.run([sys.executable, "-c", self.hung_after({"type": "turn.completed"}, sleep=0)], "",
                                   {"PIDFILE": __import__("tempfile").mktemp(), "PATH": __import__("os").environ["PATH"]}, 5)
        self.assertFalse(result.reaped_after_turn)
        self.assertEqual(0, result.returncode)

    def run_exit(self, *events, code=1):
        lines = "".join(f"print({json.dumps(json.dumps(e))},flush=True);" for e in events)
        script = f"import sys;{lines}print('Cleanup failed: x',file=sys.stderr);sys.exit({code})"
        self.reporter.cancel_event = threading.Event()
        return self.reporter.run([sys.executable, "-c", script], "", {"PATH": __import__("os").environ["PATH"]}, 10)

    def test_a_failed_exit_after_a_completed_turn_keeps_the_turn(self):
        # Chaos exits 1 when its turn finished but its cleanup failed (#1597).
        with self.assertLogs("runtime_activity", "WARNING") as logs:
            result = self.run_exit({"type": "turn.started"}, {"type": "turn.completed"})
        self.assertEqual(0, result.returncode)
        self.assertFalse(result.reaped_after_turn)
        self.assertIn("Cleanup failed: x", result.stderr)
        self.assertIn("exited 1 after its turn completed", logs.output[0])
        self.assertNotIn("Cleanup failed", "".join(logs.output), "stderr can hold anything")

    def test_a_failed_exit_without_a_completed_turn_stays_failed(self):
        completed, started = {"type": "turn.completed"}, {"type": "turn.started"}
        for events in ([started], [started, {"type": "turn.failed"}], [completed, started], []):
            with self.subTest(events=events):
                self.assertEqual(3, self.run_exit(*events, code=3).returncode)

    def test_a_resume_whose_cleanup_failed_is_not_run_again(self):
        shim = load_shim()
        if shim is None:
            self.skipTest("flask not installed")
        import tempfile
        work = Path(tempfile.mkdtemp())
        runs = work / "runs"
        fake = work / "fake-chaos"
        fake.write_text("\n".join([
            "#!/usr/bin/env python3",
            "import json, sys",
            "args = sys.argv[1:]",
            "if 'exec' not in args:",
            "    sys.exit(0)",
            "sys.stdin.read()",
            "resumed = 'resume' in args",
            f"with open({str(runs)!r}, 'a') as f: f.write(('resume' if resumed else 'fresh') + '\\n')",
            "pid = args[args.index('resume') + 1] if resumed else 'pid-cleanup'",
            "for event in ({'type': 'process.started', 'process_id': pid}, {'type': 'turn.started'}, {'type': 'turn.completed'}):",
            "    print(json.dumps(event), flush=True)",
            "sys.exit(1)",
        ]) + "\n")
        fake.chmod(0o755)
        previous_bin = shim.CHAOS_BIN
        shim.CHAOS_BIN = str(fake)
        # With an activity reporter; cancellable without one, as a Telegram
        # turn is; and the plain call.
        paths = ((self.reporter, threading.Event()), (None, threading.Event()), (None, None))
        try:
            for number, (reporter, cancel) in enumerate(paths):
                with self.subTest(path=number), shim.app.app_context():
                    runs.write_text("")
                    shim._activity_context.reporter = reporter
                    shim._activity_context.cancel_event = cancel
                    session = f"sess-cleanup-{number}"
                    shim.persistent_trigger(session, "REQUEST", None, "test-model", 60)
                    second, status = shim.persistent_trigger(session, "REQUEST 2", "DELTA", "test-model", 60)
                    second = second.get_json()
                    self.assertEqual(200, status, second)
                    self.assertEqual("resumed", second["telemetry"]["session"]["outcome"])
                    # The first run kept its session too, or the second would be fresh.
                    self.assertEqual(["fresh", "resume"], runs.read_text().split())
        finally:
            shim._activity_context.reporter = None
            shim._activity_context.cancel_event = None
            shim.CHAOS_BIN = previous_bin



if __name__ == "__main__":
    unittest.main()
