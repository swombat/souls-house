"""Embedding server contract, and its gate under a wake burst (#804); synthetic model, no weights."""
import http.client
import importlib.util
import json
from pathlib import Path
import threading
import time
import unittest
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "mnemodyne_embeddings_server", ROOT / "services/mnemodyne-embeddings/server.py")
server_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server_module)

TOKEN = "synthetic-token-" + "x" * 16


class SlowModel:
    """Holds the inference slot for a fixed time per call, like a real embed."""

    def __init__(self, seconds):
        self.seconds = seconds
        self.lock = threading.Lock()
        self.active = 0
        self.max_active = 0

    def embed(self, texts):
        with self.lock:
            self.active += 1
            self.max_active = max(self.max_active, self.active)
        try:
            time.sleep(self.seconds)
            if texts == ["Synthetic failure"]:
                raise RuntimeError("model failed on private text")
            for _ in texts:
                yield _Vector()
        finally:
            with self.lock:
                self.active -= 1


class _Vector:
    def tolist(self):
        return [0.1, 0.2, 0.3]


class EmbeddingsServerTest(unittest.TestCase):
    def start(self, model, gate_wait=server_module.GATE_WAIT_SECONDS):
        server = server_module.build_server(model, TOKEN, "127.0.0.1", 0, gate_wait=gate_wait)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_port}/v1/embeddings"

    def post(self, url):
        body = json.dumps({"input": "Synthetic recall", "model": server_module.PROFILE}).encode()
        request = urllib.request.Request(url, data=body, method="POST", headers={
            "Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"})
        started = time.monotonic()
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                status = response.status
        except urllib.error.HTTPError as error:
            status = error.code
        return status, time.monotonic() - started

    def ask(self, url, method="POST", path="/v1/embeddings", body=None, headers=None):
        """One raw request; returns the status, headers and decoded body."""
        connection = http.client.HTTPConnection("127.0.0.1", int(url.split(":")[2].split("/")[0]), timeout=5)
        self.addCleanup(connection.close)
        body = {"input": "Synthetic recall", "model": server_module.PROFILE} if body is None else body
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        connection.request(method, path, body if method == "POST" else None,
                           {"Authorization": f"Bearer {TOKEN}", **(headers or {})})
        response = connection.getresponse()
        return response.status, response.headers, json.loads(response.read())

    def test_answers_with_the_vector_and_the_profile_it_was_made_by(self):
        url = self.start(SlowModel(0))
        status, headers, answer = self.ask(url)
        self.assertEqual((200, {"model": server_module.PROFILE, "data": [{"embedding": [0.1, 0.2, 0.3]}]}),
                         (status, answer))
        self.assertEqual("no-store", headers["Cache-Control"])
        # The house checks readiness, profile and size before it trusts vectors.
        self.assertEqual((200, {"ready": True, "profile": server_module.PROFILE, "dimensions": 384}),
                         self.ask(url, "GET", "/health")[::2])
        self.assertEqual(404, self.ask(url, "GET", "/v1/embeddings")[0])
        self.assertEqual(404, self.ask(url, path="/health")[0])

    def test_a_wrong_token_is_refused_without_waiting_for_the_slot(self):
        url = self.start(SlowModel(0.6))
        busy = threading.Thread(target=self.post, args=(url,))
        busy.start()
        time.sleep(0.1)
        started = time.monotonic()
        for token in ("Bearer wrong", TOKEN, ""):
            self.assertEqual(401, self.ask(url, headers={"Authorization": token})[0], token)
        self.assertLess(time.monotonic() - started, 0.4)
        busy.join()

    def test_a_bad_request_or_failed_model_is_a_400_that_frees_the_slot(self):
        url = self.start(SlowModel(0), gate_wait=0.2)
        good = {"input": "Synthetic recall", "model": server_module.PROFILE}
        for body in ({**good, "model": "another-profile"}, {**good, "input": ""}, {**good, "input": ["a"]},
                     {**good, "input": "x" * 6004}, {**good, "padding": "x" * 32768}, [good], b"{", b"",
                     {**good, "input": "Synthetic failure"}):
            status, _, answer = self.ask(url, body=body)
            self.assertEqual(400, status, str(body)[:80])
            self.assertNotIn("private", str(answer))
            self.assertEqual(200, self.ask(url)[0])
        self.assertEqual(400, self.ask(url, headers={
            "Transfer-Encoding": "chunked", "Content-Length": str(len(json.dumps(good)))})[0])
        self.assertEqual(200, self.ask(url, body={**good, "input": "x" * 6003})[0])

    def burst(self, url, count):
        results = [None] * count
        def run(index):
            results[index] = self.post(url)
        threads = [threading.Thread(target=run, args=(i,)) for i in range(count)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        return results

    def test_six_at_once_queue_one_at_a_time_and_report_elapsed(self):
        # 0.2 s per embed is a pessimistic stand-in; this measures the queue,
        # not bge-small's real speed on the box.
        model = SlowModel(0.2)
        url = self.start(model)
        results = self.burst(url, 6)
        self.assertEqual([200] * 6, [status for status, _ in results])
        self.assertEqual(1, model.max_active)
        self.assertLess(max(seconds for _, seconds in results), 2.0)

    def test_a_waiter_past_the_gate_wait_gets_503_not_a_dropped_connection(self):
        url = self.start(SlowModel(1.0), gate_wait=0.2)
        self.assertEqual([200, 503], sorted(status for status, _ in self.burst(url, 2)))


if __name__ == "__main__":
    unittest.main()
