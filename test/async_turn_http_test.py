"""Synthetic shim HTTP protocol and subprocess cancellation; no provider calls."""
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import uuid

try:
    import flask
except ImportError:
    flask = None


@unittest.skipUnless(flask, "Flask required for HTTP integration")
class AsyncTurnHTTPTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.environment = patch.dict(os.environ, {
            "PATH": os.environ["PATH"], "HOME": self.directory.name,
            "TRIGGER_BEARER_TOKEN": "synthetic",
            "CHAOS_HOME": self.directory.name,
            "AGENT_IDENTITY_PATH": self.directory.name,
            "SOULSHOUSE_TURN_STORE": self.directory.name + "/turns",
        }, clear=True)
        self.environment.start()
        runtime = Path(__file__).parents[1] / "agent-runtime"
        spec = importlib.util.spec_from_file_location("async_http_shim", runtime / "trigger_shim.py")
        self.shim = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = self.shim
        spec.loader.exec_module(self.shim)
        self.client = self.shim.app.test_client()
        self.headers = {"Authorization": "Bearer synthetic"}
        self.turn_id = str(uuid.uuid4())
        self.url = "/turns/" + self.turn_id
        self.payload = {"session_id": "synthetic", "request": "synthetic prompt"}
        self.release = threading.Event()
        self.started = threading.Event()
        self.executions = []

        def run(payload, cancel):
            self.executions.append(payload)
            self.started.set()
            self.release.wait(3)
            return {"status": 200, "body": {"status": "ok"}}

        self.shim.turn_store().execute = run
        self.headers["X-Resident-Ledger-ID"] = self.shim.turn_store().ledger_id

    def tearDown(self):
        self.release.set()
        for _ in range(200):
            if not self.shim.turn_store().cancellations:
                break
            time.sleep(.01)
        self.shim.turn_store().owner.close()
        self.environment.stop()
        self.directory.cleanup()

    def test_auth_is_required_for_all_operations(self):
        for method in ("get", "post", "delete"):
            self.assertEqual(401, getattr(self.client, method)(self.url, json=self.payload).status_code)
        self.assertEqual([], self.executions)

    def test_acceptance_does_not_wait_and_duplicate_post_does_not_execute_again(self):
        before = time.monotonic()
        response = self.client.post(self.url, json=self.payload, headers=self.headers)
        self.assertEqual(202, response.status_code)
        self.assertLess(time.monotonic() - before, 1)
        self.assertEqual(202, self.client.post(self.url, json=self.payload, headers=self.headers).status_code)
        # Execution runs on a background thread after the 202; wait for it to
        # start instead of racing it (failed CI on 404eec44, 2026-11-11).
        self.assertTrue(self.started.wait(2))
        self.assertEqual(1, len(self.executions))
        self.assertEqual(200, self.client.get(self.url, headers=self.headers).status_code)

    def test_ledger_change_between_probe_and_submit_rejects_execution(self):
        headers = {**self.headers, "X-Resident-Ledger-ID": str(uuid.uuid4())}
        self.assertEqual(409, self.client.post(self.url, json=self.payload, headers=headers).status_code)
        self.assertEqual([], self.executions)

    def test_missing_record_includes_ledger_identity(self):
        response = self.client.get(self.url, headers=self.headers)
        self.assertEqual(404, response.status_code)
        self.assertEqual(self.shim.turn_store().ledger_id, response.json["ledger_id"])

    def test_worker_runs_the_existing_trigger_under_its_own_request_context(self):
        self.shim.turn_store().execute = self.shim.execute_async_turn
        with patch.object(self.shim, "legacy_trigger",
                          side_effect=lambda *args, **kwargs: self.shim.jsonify({"status": "ok", "returncode": 0})):
            response = self.client.post(self.url, json=self.payload, headers=self.headers)
            self.assertEqual(202, response.status_code)
            for _ in range(100):
                response = self.client.get(self.url, headers=self.headers)
                if response.json["state"] == "finished":
                    break
                time.sleep(.01)
            self.assertEqual("finished", response.json["state"])
            self.assertEqual("ok", response.json["result"]["body"]["status"])

    def test_session_is_free_before_the_run_is_announced_finished(self):
        # The house marks a run finished when it ingests supervisor.finished;
        # a person tapping then must not be answered 409 already_running.
        observed = {}
        shim = self.shim

        class FakeReporter:
            def __init__(self, *args, **kwargs):
                self.disabled = False

            def finish(self, response):
                lock = shim._lock_for("synthetic")
                observed["free"] = lock.acquire(blocking=False)
                if observed["free"]:
                    lock.release()
                with shim._session_locks_guard:
                    observed["registered"] = "synthetic" in shim._running_sessions

        fake = type(sys)("runtime_activity")
        fake.Reporter = FakeReporter
        self.shim.turn_store().execute = self.shim.execute_async_turn
        payload = {**self.payload, "activity": {"run_id": "synthetic"}}
        with patch.dict(sys.modules, {"runtime_activity": fake}), \
                patch.object(self.shim, "legacy_trigger",
                             side_effect=lambda *args, **kwargs: self.shim.jsonify({"status": "ok", "returncode": 0})):
            self.assertEqual(202, self.client.post(self.url, json=payload, headers=self.headers).status_code)
            for _ in range(100):
                if self.client.get(self.url, headers=self.headers).json["state"] == "finished":
                    break
                time.sleep(.01)
        self.assertEqual({"free": True, "registered": False}, observed)

    def test_cancel_acknowledges_only_after_execution_returns(self):
        self.client.post(self.url, json=self.payload, headers=self.headers)
        response = self.client.delete(self.url, headers=self.headers)
        self.assertIn(response.json["state"], ("accepted", "running"))
        self.release.set()
        for _ in range(100):
            response = self.client.get(self.url, headers=self.headers)
            if response.json["state"] == "cancelled":
                break
            time.sleep(.01)
        self.assertEqual("cancelled", response.json["state"])

    def test_cancel_before_submission_is_a_durable_tombstone(self):
        response = self.client.delete(self.url, json=self.payload, headers=self.headers)
        self.assertEqual("cancelled", response.json["state"])
        response = self.client.post(self.url, json=self.payload, headers=self.headers)
        self.assertEqual("cancelled", response.json["state"])
        self.assertEqual([], self.executions)

    def test_real_subprocess_can_be_cancelled_without_an_activity_reporter(self):
        executable = Path(self.directory.name) / "synthetic-chaos"
        executable.write_text("#!/bin/sh\nsleep 30\n")
        executable.chmod(0o700)
        cancel = threading.Event()
        timer = threading.Timer(.1, cancel.set)
        self.shim._activity_context.cancel_event = cancel
        timer.start()
        before = time.monotonic()
        try:
            with patch.object(self.shim, "CHAOS_BIN", str(executable)):
                with self.assertRaises(self.shim.subprocess.TimeoutExpired):
                    self.shim.run_chaos("synthetic", 30, "hello", True)
            self.assertLess(time.monotonic() - before, 3)
        finally:
            timer.join()
            self.shim._activity_context.cancel_event = None

    STARTED_EVENT = '{"type":"process.started","process_id":"proc-718"}'
    USAGE_EVENT = '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":7}}'

    def timeout_record(self, error):
        with self.shim.app.app_context():
            response, status = self.shim.timeout_response(
                session_id="synthetic", timeout_secs=30,
                runtime={"provider": "synthetic"}, session={}, prompt={},
                timeout_error=error,
            )
            return response.get_json(), status

    def assert_record_keeps_session_and_usage(self, error):
        body, status = self.timeout_record(error)
        self.assertEqual(504, status)
        self.assertEqual("proc-718", body["chaos_session_id"])
        self.assertEqual(100, body["usage"]["input_tokens"])
        self.assertEqual(7, body["usage"]["output_tokens"])
        self.assertFalse(body["usage"]["complete"])
        self.assertIn("partial stderr", body["stderr"])

    def run_synthetic_chaos(self, script_body):
        executable = Path(self.directory.name) / "synthetic-chaos"
        executable.write_text(
            "#!/bin/sh\n"
            "cat > /dev/null\n"
            f"echo '{self.STARTED_EVENT}'\n"
            f"echo '{self.USAGE_EVENT}'\n"
            "echo 'partial stderr' >&2\n"
            + script_body
        )
        executable.chmod(0o700)
        cancel = threading.Event()
        timer = threading.Timer(.5, cancel.set)
        self.shim._activity_context.cancel_event = cancel
        timer.start()
        try:
            with patch.object(self.shim, "CHAOS_BIN", str(executable)):
                with self.assertRaises(self.shim.subprocess.TimeoutExpired) as raised:
                    self.shim.run_chaos("synthetic", 30, "hello", True)
            return raised.exception
        finally:
            timer.join()
            self.shim._activity_context.cancel_event = None

    def test_timed_out_subprocess_keeps_what_chaos_already_wrote(self):
        # #718: a run that hangs after starting must still record its session
        # and usage, not look like a run that never started.
        error = self.run_synthetic_chaos("sleep 30\n")
        self.assertEqual("proc-718", self.shim.parse_events(error.stdout)["process_id"])
        self.assert_record_keeps_session_and_usage(error)

    def test_detached_descendant_holding_pipes_does_not_erase_output(self):
        # #720 review: a setsid() descendant survives the group kill and keeps
        # the pipes open, so the bounded final drain itself expires. What was
        # already read must still reach the timeout record.
        pidfile = Path(self.directory.name) / "descendant.pid"
        script = (
            f"python3 -c 'import os,time\n"
            f"if os.fork()==0:\n"
            f"    os.setsid(); open(\"{pidfile}\",\"w\").write(str(os.getpid())); time.sleep(30)\n' &\n"
            "sleep 30\n"
        )
        before = time.monotonic()
        try:
            error = self.run_synthetic_chaos(script)
            self.assertLess(time.monotonic() - before, 15)
            self.assert_record_keeps_session_and_usage(error)
        finally:
            for _ in range(50):
                if pidfile.exists() and pidfile.read_text():
                    break
                time.sleep(.1)
            if pidfile.exists() and pidfile.read_text():
                try:
                    os.kill(int(pidfile.read_text()), 9)
                except ProcessLookupError:
                    pass


    def _await_turn(self, turn_id):
        for _ in range(200):
            body = self.client.get("/turns/" + turn_id, headers=self.headers).json
            if body["state"] not in ("accepted", "running"):
                return body
            time.sleep(.01)
        self.fail(f"turn {turn_id} did not settle")

    def _prepare_imported_home(self):
        import json
        root = Path(self.directory.name).resolve() / "imported-home"
        root.mkdir(exist_ok=True)
        manifest = {
            "format": "souls-home/v1",
            "profile": "mira_v1",
            "identity_id": "test-janis",
            "graph": "external",
            "hooks": "hooks.json",
        }
        for key in ("instructions", "soul", "narrative", "journal_reader"):
            manifest[key] = key + ".md"
            (root / manifest[key]).write_text("PRIVATE HOME TEXT")
        (root / "hooks.json").write_text(
            json.dumps({"hooks": {k: [{}] for k in ("SessionStart", "BeforeTurn", "Stop")}})
        )
        (root / "resident-home.json").write_text(json.dumps(manifest))
        return root, manifest

    def test_untrusted_imported_home_finishes_with_runtime_failure_and_unblocks_session(self):
        # #744: when an imported home fails require_runtime_trust before Chaos
        # starts, the async turn must finish as a 500 runtime_failure rather
        # than wedging TurnStore in `unknown`.
        import sqlite3
        root, _ = self._prepare_imported_home()
        self.shim.turn_store().execute = self.shim.execute_async_turn
        env = {
            "MIRA_ROOT": str(root),
            "SOULSHOUSE_HOME_PROFILE": "mira_v1",
            "SOULSHOUSE_PORTABLE_HOME_ID": "test-janis",
        }
        canary = Path(self.directory.name) / "chaos-ran.sentinel"
        executable = Path(self.directory.name) / "canary-chaos"
        executable.write_text(f"#!/bin/sh\nif [ \"$1\" = \"exec\" ]; then touch {canary}; fi\nexit 0\n")
        executable.chmod(0o700)
        with patch.dict(os.environ, env), \
                patch.object(self.shim, "_auth_home_supported", True), \
                patch.object(self.shim, "CHAOS_BIN", str(executable)), \
                patch.object(self.shim, "subscription_usage", return_value={"status": "available", "windows": []}):
            payload = {
                "session_id": "janis-sub-chat",
                "request": "hello",
                "provider": "openai",
                "auth_mode": "oauth_account",
            }
            resp = self.client.post(self.url, json=payload, headers=self.headers)
            self.assertEqual(202, resp.status_code)
            settled = self._await_turn(self.turn_id)
            self.assertFalse(canary.exists(), "Chaos subprocess must not start when imported home is untrusted")

        self.assertEqual("finished", settled["state"])
        self.assertEqual(500, settled["result"]["status"])
        body = settled["result"]["body"]
        self.assertEqual("error", body["status"])
        self.assertEqual(1, body["returncode"])
        self.assertEqual("imported_home_untrusted", body["runtime_failure"]["code"])
        self.assertIn("trust the imported root", body["runtime_failure"]["message"])

        # Once project_trust is granted, the same session_id accepts the next turn.
        with sqlite3.connect(Path(self.directory.name) / "chaos.sqlite") as db:
            db.execute("CREATE TABLE project_trust(project_path TEXT, trust_level TEXT)")
            db.execute("INSERT INTO project_trust VALUES(?, ?)", (str(root), "trusted"))

        next_id = str(uuid.uuid4())
        with patch.dict(os.environ, env), \
                patch.object(self.shim, "legacy_trigger",
                             side_effect=lambda *args, **kwargs: self.shim.jsonify({"status": "ok", "returncode": 0})):
            resp2 = self.client.post("/turns/" + next_id, json=payload, headers=self.headers)
            self.assertEqual(202, resp2.status_code)
            settled2 = self._await_turn(next_id)
        self.assertEqual("finished", settled2["state"])
        self.assertEqual("ok", settled2["result"]["body"]["status"])

    def test_invalid_imported_home_finishes_on_fresh_and_resumed_turns_without_retiring_session(self):
        import json
        root, _ = self._prepare_imported_home()
        # Break Stop hook in hooks.json (#1033/#744 pre-exec validation failure).
        (root / "hooks.json").write_text(json.dumps({"hooks": {"SessionStart": [{}], "BeforeTurn": [{}]}}))
        self.shim.turn_store().execute = self.shim.execute_async_turn
        session_id = "janis-persistent-chat"
        self.shim.save_session_record(
            session_id, "gpt-5", {"process_id": "proc-keep", "telemetry_status": "missing"},
            provider="openai", auth_mode="api_key",
        )
        sidecar = self.shim.session_record_path(session_id)
        self.assertTrue(sidecar.exists())

        env = {
            "MIRA_ROOT": str(root),
            "SOULSHOUSE_HOME_PROFILE": "mira_v1",
            "SOULSHOUSE_PORTABLE_HOME_ID": "test-janis",
        }
        with patch.dict(os.environ, env):
            # 1) Resumed turn refuses pre-exec without retiring the saved session mapping.
            resumed_id = str(uuid.uuid4())
            r1 = self.client.post(
                "/turns/" + resumed_id,
                json={"session_id": session_id, "request": "hi", "persistent_session": True, "provider": "openai"},
                headers=self.headers,
            )
            self.assertEqual(202, r1.status_code)
            s1 = self._await_turn(resumed_id)
            self.assertEqual("finished", s1["state"])
            self.assertEqual(500, s1["result"]["status"])
            self.assertEqual("imported_home_invalid", s1["result"]["body"]["runtime_failure"]["code"])
            self.assertIn("wake and memory hooks", s1["result"]["body"]["runtime_failure"]["message"])
            self.assertTrue(sidecar.exists(), "pre-exec refusal must not retire a valid session sidecar")

            # 2) Fresh turn (build_prompt_with_components path) also finishes cleanly.
            fresh_id = str(uuid.uuid4())
            r2 = self.client.post(
                "/turns/" + fresh_id,
                json={"session_id": "janis-fresh-chat", "request": "hi", "persistent_session": True, "provider": "openai"},
                headers=self.headers,
            )
            self.assertEqual(202, r2.status_code)
            s2 = self._await_turn(fresh_id)
            self.assertEqual("finished", s2["state"])
            self.assertEqual(500, s2["result"]["status"])
            self.assertEqual("imported_home_invalid", s2["result"]["body"]["runtime_failure"]["code"])

    def test_unexpected_exception_before_vs_after_subprocess_start(self):
        self.shim.turn_store().execute = self.shim.execute_async_turn

        # 1) Unexpected exception BEFORE any subprocess starts -> finished 500, class logged, secret stripped, session free.
        pre_id = str(uuid.uuid4())
        with patch.object(self.shim, "aggregation_request", side_effect=RuntimeError("secret-prompt-material")), \
                self.assertLogs(self.shim.log.name, level="ERROR") as pre_logs:
            r1 = self.client.post("/turns/" + pre_id, json=self.payload, headers=self.headers)
            self.assertEqual(202, r1.status_code)
            s1 = self._await_turn(pre_id)
        self.assertEqual("finished", s1["state"])
        self.assertEqual(500, s1["result"]["status"])
        self.assertEqual("pre_exec_error", s1["result"]["body"]["runtime_failure"]["code"])
        self.assertIn("RuntimeError", s1["result"]["body"]["runtime_failure"]["message"])
        self.assertNotIn("secret-prompt-material", str(s1))
        self.assertIn("RuntimeError", "\n".join(pre_logs.output))
        self.assertNotIn("secret-prompt-material", "\n".join(pre_logs.output))

        # 2) Unexpected exception AFTER subprocess starts -> unknown, class logged, secret stripped, session stays reserved.
        executable = Path(self.directory.name) / "synthetic-ok-chaos"
        executable.write_text("#!/bin/sh\ncat > /dev/null\necho '{}'\n")
        executable.chmod(0o700)
        post_id = str(uuid.uuid4())
        with patch.object(self.shim, "CHAOS_BIN", str(executable)), \
                patch.object(self.shim, "parse_events", side_effect=RuntimeError("secret-post-exec")), \
                self.assertLogs(self.shim.log.name, level="ERROR") as post_logs:
            r2 = self.client.post("/turns/" + post_id, json=self.payload, headers=self.headers)
            self.assertEqual(202, r2.status_code)
            s2 = self._await_turn(post_id)
        self.assertEqual("unknown", s2["state"])
        self.assertIsNone(s2["result"])
        self.assertIn("RuntimeError", "\n".join(post_logs.output))
        self.assertNotIn("secret-post-exec", "\n".join(post_logs.output))
        # Reservation holds while unknown.
        self.assertEqual(409, self.client.post("/turns/" + str(uuid.uuid4()), json=self.payload, headers=self.headers).status_code)


if __name__ == "__main__":
    unittest.main()
