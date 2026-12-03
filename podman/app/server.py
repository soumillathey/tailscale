"""Minimal HTTP server displaying the deployed GitHub version on the Raspberry Pi."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import socket
from datetime import datetime, timezone

STARTED_AT = datetime.now(timezone.utc).isoformat()


def read_version() -> str:
    env_ver = os.environ.get("APP_VERSION", "").strip()
    if env_ver and env_ver != "dev":
        return env_ver
    version_path = os.path.join(os.path.dirname(__file__), "VERSION")
    try:
        with open(version_path, "r", encoding="utf-8") as fh:
            return fh.read().strip() or "unknown"
    except OSError:
        return "unknown"


class AppHandler(BaseHTTPRequestHandler):
    def _send_json(self, status_code: int, payload: dict) -> None:
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send_json(200, {"ok": True, "version": read_version()})
            return

        self._send_json(
            200,
            {
                "service": "pi-podman-app",
                "version": read_version(),
                "hostname": socket.gethostname(),
                "started_at": STARTED_AT,
            },
        )

    def log_message(self, format: str, *args) -> None:
        return


def main() -> None:
    port = int(os.environ.get("PORT", "8080"))
    server = HTTPServer(("0.0.0.0", port), AppHandler)
    print(f"Serving pi-podman-app version {read_version()} on port {port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
