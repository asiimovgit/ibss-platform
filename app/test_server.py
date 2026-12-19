import hashlib
import http.client
import json
import os
import tempfile
import threading
import unittest

from server import create_server


class TestDemoServer(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        os.environ["APP_VERSION"] = "v1-test"
        os.environ["APP_ENV"] = "test"
        os.environ["APP_SECRET"] = "super-secret-value"
        os.environ["SIMULATE_ERROR_RATE"] = "0"
        cls.httpd = create_server("127.0.0.1", 0)
        cls.port = cls.httpd.server_address[1]
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()

    def _get(self, path: str) -> tuple[int, str]:
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=2)
        try:
            conn.request("GET", path)
            resp = conn.getresponse()
            return resp.status, resp.read().decode("utf-8")
        finally:
            conn.close()

    def test_root_returns_metadata_and_hashed_secret(self):
        status, body = self._get("/")
        self.assertEqual(status, 200)
        data = json.loads(body)
        self.assertEqual(data["version"], "v1-test")
        self.assertEqual(data["env"], "test")
        expected_checksum = hashlib.sha256(b"super-secret-value").hexdigest()[:12]
        self.assertEqual(data["secret_checksum"], expected_checksum)
        self.assertNotIn("super-secret-value", body)
        self.assertIn("pod", data)

    def test_secret_file_overrides_env_and_reloads_without_restart(self):
        with tempfile.TemporaryDirectory() as d:
            os.environ["SECRETS_DIR"] = d
            try:
                path = os.path.join(d, "APP_SECRET")
                for value in ("from-file-v1", "from-file-v2"):
                    with open(path, "w") as f:
                        f.write(value)
                    _, body = self._get("/")
                    expected = hashlib.sha256(value.encode()).hexdigest()[:12]
                    self.assertEqual(json.loads(body)["secret_checksum"], expected)
            finally:
                del os.environ["SECRETS_DIR"]

    def test_healthz_returns_200(self):
        status, body = self._get("/healthz")
        self.assertEqual(status, 200)
        self.assertEqual(body, "ok")

    def test_error_endpoint_returns_500(self):
        status, _ = self._get("/error")
        self.assertEqual(status, 500)

    def test_metrics_exposes_prometheus_counters(self):
        self._get("/")
        self._get("/error")
        status, body = self._get("/metrics")
        self.assertEqual(status, 200)
        self.assertIn('http_requests_total{status="200"}', body)
        self.assertIn('http_requests_total{status="500"}', body)


if __name__ == "__main__":
    unittest.main()
