import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest


CLI = Path(__file__).resolve().parents[2] / "agent-runtime/soulshouse-download"
ATTACHMENT = "/api/v1/conversations/c1/messages/m1/attachments/42"
FIELD_FILE = "/api/v1/field/files/f1/download"
TOKEN = "dummy-soulshouse-bearer"
BINARY = b"\x00\xff\x80\r\npayload"
SIGNED = "/blob?signature=private-signature"
ERROR_BODY = b"private-upstream-error-body"


class DownloadTest(unittest.TestCase):
    def setUp(self):
        self.requests = []
        self.routes = {}
        self.app = self.start_server("app")
        self.storage = self.start_server("storage")
        self.output = Path(self.enterContext(tempfile.TemporaryDirectory())) / "file"

    def start_server(self, name):
        requests, routes = self.requests, self.routes

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                requests.append((name, self.command, self.path, self.headers.get("Authorization")))
                status, headers, body = routes.get((name, self.path), (404, {}, ERROR_BODY))
                self.send_response(status)
                for key, value in headers.items():
                    self.send_header(key, value)
                self.end_headers()
                self.wfile.write(body)

            do_HEAD = do_POST = do_GET

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02})
        thread.start()

        def stop():
            server.shutdown()
            server.server_close()
            thread.join()

        self.addCleanup(stop)
        return f"http://127.0.0.1:{server.server_port}"

    def download(self, path, *, legacy=False):
        env = {"PATH": os.environ["PATH"],
               "HELIXKIT_APP_URL": self.app if legacy else self.storage,
               "HELIXKIT_BEARER_TOKEN": TOKEN if legacy else "wrong-token"}
        if not legacy:
            env.update(SOULSHOUSE_APP_URL=self.app, SOULSHOUSE_BEARER_TOKEN=TOKEN)
        return subprocess.run(
            [str(CLI), path, "-o", str(self.output)],
            env=env,
            capture_output=True,
            timeout=10,
        )

    def assert_failure(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")
        for secret in (TOKEN.encode(), b"private-signature", ERROR_BODY):
            self.assertNotIn(secret, result.stderr)

    def test_direct_conversation_attachment(self):
        self.routes["app", ATTACHMENT] = (200, {"Content-Length": str(len(BINARY))}, BINARY)
        result = self.download(ATTACHMENT)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.output.read_bytes(), BINARY)
        self.assertEqual(self.requests, [("app", "GET", ATTACHMENT, f"Bearer {TOKEN}")])

    def test_field_file_redirect_drops_authorization_even_on_same_origin(self):
        for name, origin in (("app", self.app), ("storage", self.storage)):
            with self.subTest(origin=name):
                self.requests.clear()
                self.routes["app", FIELD_FILE] = (302, {"Location": origin + SIGNED}, b"")
                self.routes[name, SIGNED] = (200, {}, BINARY)
                result = self.download(FIELD_FILE)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.output.read_bytes(), BINARY)
                self.assertEqual(self.requests, [
                    ("app", "GET", FIELD_FILE, f"Bearer {TOKEN}"),
                    (name, "GET", SIGNED, None),
                ])

    def test_field_audio_with_legacy_environment(self):
        for kind in ("recordings", "songs"):
            with self.subTest(kind=kind):
                self.requests.clear()
                path = f"/api/v1/field/{kind}/abc123/audio"
                self.routes["app", path] = (302, {"Location": self.storage + SIGNED}, b"")
                self.routes["storage", SIGNED] = (200, {}, BINARY)
                result = self.download(path, legacy=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.output.read_bytes(), BINARY)
                self.assertEqual(self.requests, [
                    ("app", "GET", path, f"Bearer {TOKEN}"),
                    ("storage", "GET", SIGNED, None),
                ])

    def test_second_redirect_is_not_followed_and_errors_do_not_leak(self):
        for status, headers in ((302, {"Location": self.app + "/third?signature=private-signature"}),
                                (403, {})):
            with self.subTest(status=status):
                self.requests.clear()
                self.routes["app", FIELD_FILE] = (302, {"Location": self.storage + SIGNED}, b"")
                self.routes["storage", SIGNED] = (status, headers, ERROR_BODY)
                self.assert_failure(self.download(FIELD_FILE))
                self.assertFalse(self.output.exists())
                self.assertEqual(self.requests, [
                    ("app", "GET", FIELD_FILE, f"Bearer {TOKEN}"),
                    ("storage", "GET", SIGNED, None),
                ])

    def test_malformed_path_is_rejected_before_request(self):
        for path in (self.storage + ATTACHMENT, "//127.0.0.1" + FIELD_FILE, ATTACHMENT + "/extra"):
            with self.subTest(path=path):
                self.assert_failure(self.download(path))
                self.assertEqual(self.requests, [])
                self.assertFalse(self.output.exists())

    def test_truncated_content_length_preserves_existing_file(self):
        self.output.write_bytes(b"existing")
        self.routes["app", ATTACHMENT] = (200, {"Content-Length": "999"}, BINARY)
        self.assert_failure(self.download(ATTACHMENT))
        self.assertEqual(self.requests, [("app", "GET", ATTACHMENT, f"Bearer {TOKEN}")])
        self.assertEqual(self.output.read_bytes(), b"existing")


if __name__ == "__main__":
    unittest.main()
