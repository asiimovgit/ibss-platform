import hashlib
import json
import os
import random
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Metrics:
    """Thread-safe HTTP status counter for Prometheus exposition."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._counts = {"200": 0, "500": 0}

    def inc(self, status: int) -> None:
        key = str(status)
        with self._lock:
            self._counts[key] = self._counts.get(key, 0) + 1

    def render(self) -> str:
        with self._lock:
            lines = [
                "# HELP http_requests_total Total HTTP requests by status code",
                "# TYPE http_requests_total counter",
            ]
            for code, val in sorted(self._counts.items()):
                lines.append(f'http_requests_total{{status="{code}"}} {val}')
            return "\n".join(lines) + "\n"


def read_secret(name: str) -> str:
    """Read a secret from the mounted volume on every call, so kubelet updates apply without a restart."""
    try:
        with open(os.path.join(os.getenv("SECRETS_DIR", "/etc/secrets"), name)) as f:
            return f.read()
    except OSError:
        return os.getenv(name, "unset")


def make_handler(metrics: Metrics):
    class DemoHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:
            return

        def _send(self, status: int, content_type: str, body: str) -> None:
            metrics.inc(status)
            encoded = body.encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(encoded)))
            self.end_headers()
            self.wfile.write(encoded)

        def do_GET(self) -> None:
            if self.path == "/healthz":
                self._send(200, "text/plain", "ok")
                return

            if self.path == "/metrics":
                body = metrics.render()
                encoded = body.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; version=0.0.4")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)
                return

            if self.path == "/error":
                self._send(500, "application/json", json.dumps({"error": "simulated error"}))
                return

            error_rate = float(os.getenv("SIMULATE_ERROR_RATE", "0"))
            if error_rate > 0 and random.random() < error_rate:
                self._send(500, "application/json", json.dumps({"error": "canary fault injection"}))
                return

            secret = read_secret("APP_SECRET")
            checksum = hashlib.sha256(secret.encode("utf-8")).hexdigest()[:12]
            payload = {
                "version": os.getenv("APP_VERSION", "v1"),
                "env": os.getenv("APP_ENV", "local"),
                "secret_checksum": checksum,
                "pod": os.getenv("HOSTNAME", socket.gethostname()),
            }
            self._send(200, "application/json", json.dumps(payload))

    return DemoHandler


def create_server(host: str = "0.0.0.0", port: int = 8080) -> ThreadingHTTPServer:
    """Create a threaded HTTP server with isolated metrics state."""
    return ThreadingHTTPServer((host, port), make_handler(Metrics()))


if __name__ == "__main__":
    port = int(os.getenv("PORT", "8080"))
    server = create_server("0.0.0.0", port)
    print(f"Listening on :{port}", flush=True)
    server.serve_forever()
