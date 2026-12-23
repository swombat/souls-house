import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

HELPER = Path(__file__).resolve().parents[2] / "agent-runtime" / "soulshouse-browser"


class FakeHouse(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, content_type="application/json"):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.posts.append((self.path, payload))
        self.reply(202, {"id": "op1", "state": "dispatched"})

    def do_GET(self):
        if self.path == "/api/v1/companion_devices":
            self.reply(200, {"computers": self.server.computers, "phones": []})
        elif self.path.endswith("/body"):
            self.reply(200, *self.server.result)
        else:
            self.reply(200, {"id": "op1", "body_available": self.server.state["state"] == "completed", **self.server.state})


class SoulshouseBrowserTest(unittest.TestCase):
    def setUp(self):
        self.server = HTTPServer(("127.0.0.1", 0), FakeHouse)
        self.server.posts = []
        self.server.computers = [{"id": "MacOne", "name": "Mac", "browser": True}, {"id": "Files", "name": "Dell", "browser": False}]
        self.server.state = {"state": "completed", "outcome": "ok"}
        self.answer({"ok": True, "data": {}})
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def answer(self, value, content_type="application/json"):
        self.server.result = (value, content_type)

    def run_helper(self, *args, stdin=""):
        env = dict(os.environ, SOULSHOUSE_APP_URL=f"http://127.0.0.1:{self.server.server_port}",
                   SOULSHOUSE_BEARER_TOKEN="synthetic-token", TMPDIR=self.tmp.name)
        return subprocess.run(["python3", str(HELPER), *args], env=env, input=stdin, capture_output=True, text=True, timeout=30)

    def sent(self):
        path, payload = self.server.posts[-1]
        self.assertEqual(path, "/api/v1/companion_devices/MacOne/operations")
        self.assertEqual(payload["operation"], "browser")
        self.assertEqual(payload["arguments"].pop("timeout_seconds"), 30)
        return payload["arguments"]

    def test_each_command_sends_the_verb_and_only_what_was_given(self):
        for args, expected in [
            (["tabs"], {"command": "tabs"}),
            (["open", "https://example.com"], {"command": "open", "url": "https://example.com"}),
            (["navigate", "4", "back"], {"command": "navigate", "tab_id": 4, "action": "back"}),
            (["navigate", "4", "https://a.test"], {"command": "navigate", "tab_id": 4, "url": "https://a.test"}),
            (["read", "4", "--root", "e2"], {"command": "read_page", "tab_id": 4, "mode": "interactive", "root_ref": "e2"}),
            (["find", "4", "send button"], {"command": "find", "tab_id": 4, "query": "send button"}),
            (["click", "4", "--at", "10,20.5", "--count", "2"], {"command": "click", "tab_id": 4, "x": 10, "y": 20.5, "count": 2}),
            (["press", "4", "Meta+a"], {"command": "press", "tab_id": 4, "key": "Meta+a"}),
            (["scroll", "4", "--down", "300"], {"command": "scroll", "tab_id": 4, "delta_x": 0, "delta_y": 300}),
            (["dialog", "4", "accept", "--text", "yes"], {"command": "dialog", "tab_id": 4, "action": "accept", "prompt_text": "yes"}),
            (["--profile", "p1", "console", "4", "--clear"], {"command": "console", "tab_id": 4, "clear": True, "profile_id": "p1"}),
        ]:
            result = self.run_helper(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.sent(), expected)

    def test_text_scripts_and_steps_can_come_from_stdin(self):
        self.run_helper("type", "4", "-", "--ref", "e1", stdin='a "quoted" $line\n')
        self.assertEqual(self.sent(), {"command": "type", "tab_id": 4, "text": 'a "quoted" $line\n', "ref": "e1"})
        self.run_helper("eval", "4", "-", stdin="document.title")
        self.assertEqual(self.sent()["expression"], "document.title")
        steps = [{"command": "open", "url": "https://a.test"}, {"command": "read_page"}]
        self.run_helper("batch", "-", stdin=json.dumps(steps))
        self.assertEqual(self.sent(), {"command": "batch", "steps": steps})

    def test_a_malformed_batch_is_refused_before_anything_is_sent(self):
        for steps in ({"command": "tabs"}, ["tabs"], 3):
            done = self.run_helper("batch", "-", stdin=json.dumps(steps))
            self.assertEqual(done.returncode, 1)
            self.assertIn("a batch is a JSON list of steps", done.stderr)
            self.assertNotIn("Traceback", done.stderr)

    def test_a_page_reads_as_text_and_elements_one_per_line(self):
        self.answer({"ok": True, "data": {"title": "Hello", "truncated": False, "text": "line one\nline two"}})
        self.assertIn("\nline one\nline two\n", self.run_helper("read", "4", "--mode", "text").stdout)
        self.answer({"ok": True, "data": {"truncated": True, "elements": [{"ref": "e1"}, {"ref": "e2"}]}})
        self.assertEqual(self.run_helper("read", "4").stdout, '{"truncated": true}\n{"ref": "e1"}\n{"ref": "e2"}\n')

    def test_a_screenshot_is_saved_and_a_refused_one_writes_no_file(self):
        out = os.path.join(self.tmp.name, "page.png")
        self.answer({"ok": False, "error": "js_dialog_open", "message": "blocked", "open_dialog": {"message": "Leave site?"}})
        result = self.run_helper("screenshot", "4", "--out", out)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Leave site?", result.stderr)
        self.assertFalse(os.path.exists(out))
        self.answer(b"\x89PNG", "application/octet-stream")
        self.assertEqual(self.run_helper("screenshot", "4", "--out", out).returncode, 0)
        self.assertEqual(Path(out).read_bytes(), b"\x89PNG")
        saved = json.loads(self.run_helper("screenshot", "4").stdout)["out"]
        self.assertEqual(Path(saved).read_bytes(), b"\x89PNG")

    def test_a_lost_answer_is_unknown_and_a_denial_names_the_switches(self):
        self.server.state = {"state": "lost", "outcome": "changed"}
        self.assertIn("It may have happened", self.run_helper("click", "4", "--ref", "e1").stderr)
        self.server.state = {"state": "failed", "outcome": "denied"}
        self.assertIn("two switches", self.run_helper("tabs").stderr)

    def test_it_never_guesses_between_computers(self):
        self.server.computers.append({"id": "MacTwo", "name": "Studio", "browser": True})
        result = self.run_helper("tabs")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Studio (MacTwo)", result.stderr)
        self.assertEqual(self.server.posts, [])
        self.assertEqual(self.run_helper("--computer", "Mac", "tabs").returncode, 0)
        self.assertEqual(self.sent(), {"command": "tabs"})
        self.server.computers = []
        self.assertIn("Computers page", self.run_helper("tabs").stderr)


if __name__ == "__main__":
    unittest.main()
