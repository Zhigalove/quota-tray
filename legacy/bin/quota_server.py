#!/opt/homebrew/bin/python3
"""Read-only localhost HTTP server serving normalized Antigravity quota snapshots.

Listens strictly on 127.0.0.1:48732, validates Host headers, disables permissive
CORS, exposes only GET/HEAD on /A1 and /A2, reads prepared snapshot.json without
running ACP, and returns HTTP 503 when quota data is missing or stale.
"""

from __future__ import annotations

import json
import os
import plistlib
import signal
import sys
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

HOST = "127.0.0.1"
PORT = 48732
SNAPSHOT_PATH = Path.home() / ".local/share/codexbar-acp/state/snapshot.json"
CODEXBAR_PLIST = Path.home() / "Library/Preferences/com.steipete.codexbar.plist"
BASE_STALE_SECONDS = 2700  # 45 minutes floor

REFRESH_STALE_MAP: dict[str, int] = {
    "manual": 86400,
    "oneMinute": 2700,
    "twoMinutes": 2700,
    "fiveMinutes": 2700,
    "fifteenMinutes": 3600,
    "thirtyMinutes": 7200,
    "adaptive": 2700,
    "adaptiveAgentAware": 2700,
}

ALLOWED_HOSTS = {
    f"127.0.0.1:{PORT}",
    f"localhost:{PORT}",
    "127.0.0.1",
    "localhost",
}

ROUTES = {
    "/A1": "A1",
    "/A2": "A2",
}


def parse_iso_utc(ts: str) -> datetime | None:
    if not isinstance(ts, str) or not ts:
        return None
    try:
        if ts.endswith("Z"):
            ts = ts[:-1] + "+00:00"
        dt = datetime.fromisoformat(ts)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except ValueError:
        return None


def current_max_stale_seconds() -> int:
    if CODEXBAR_PLIST.exists():
        try:
            prefs = plistlib.loads(CODEXBAR_PLIST.read_bytes())
            freq = prefs.get("refreshFrequency")
            if isinstance(freq, str) and freq in REFRESH_STALE_MAP:
                return REFRESH_STALE_MAP[freq]
        except Exception:
            pass
    return BASE_STALE_SECONDS


def read_account_snapshot(account_id: str) -> tuple[HTTPStatus, dict[str, Any]]:
    if not SNAPSHOT_PATH.exists():
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "snapshot_missing"}

    try:
        raw = json.loads(SNAPSHOT_PATH.read_text(encoding="utf-8"))
    except Exception:
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "snapshot_unreadable"}

    accounts = raw.get("accounts") if isinstance(raw, dict) else None
    if not isinstance(accounts, dict):
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "snapshot_invalid"}

    entry = accounts.get(account_id)
    if not isinstance(entry, dict):
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "account_unavailable"}

    payload = entry.get("payload")
    updated_at = parse_iso_utc(entry.get("updatedAt", ""))
    if not isinstance(payload, dict) or updated_at is None:
        return HTTPStatus.SERVICE_UNAVAILABLE, {"error": "quota_unavailable"}

    age_seconds = max(0, int((datetime.now(timezone.utc) - updated_at).total_seconds()))
    max_stale = current_max_stale_seconds()
    if age_seconds > max_stale:
        return HTTPStatus.SERVICE_UNAVAILABLE, {
            "error": "stale_quota",
            "ageSeconds": age_seconds,
        }

    # Return only sanitized quota fields
    safe_payload: dict[str, Any] = {}
    for key in ("primary", "secondary", "tertiary", "extraWindows", "dataConfidence"):
        if key in payload:
            safe_payload[key] = payload[key]
    return HTTPStatus.OK, safe_payload


class QuotaHandler(BaseHTTPRequestHandler):
    server_version = "CodexBarQuotaLocal/1.0"
    sys_version = ""

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress noisy per-request logs; errors still go to stderr if needed.
        pass

    def _send_json(self, status: HTTPStatus, body: dict[str, Any], head_only: bool = False) -> None:
        encoded = json.dumps(body, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        self.send_response(status.value)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if not head_only:
            self.wfile.write(encoded)

    def _handle_read(self, head_only: bool = False) -> None:
        host_header = (self.headers.get("Host") or "").strip().lower()
        if host_header not in ALLOWED_HOSTS:
            self._send_json(HTTPStatus.FORBIDDEN, {"error": "forbidden_host"}, head_only=head_only)
            return

        path = self.path.split("?", 1)[0]
        account_id = ROUTES.get(path)
        if not account_id:
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "not_found"}, head_only=head_only)
            return

        status, body = read_account_snapshot(account_id)
        self._send_json(status, body, head_only=head_only)

    def do_GET(self) -> None:
        self._handle_read(head_only=False)

    def do_HEAD(self) -> None:
        self._handle_read(head_only=True)

    def _method_not_allowed(self) -> None:
        self.send_response(HTTPStatus.METHOD_NOT_ALLOWED.value)
        self.send_header("Allow", "GET, HEAD")
        self.send_header("Content-Length", "0")
        self.end_headers()

    do_POST = _method_not_allowed
    do_PUT = _method_not_allowed
    do_DELETE = _method_not_allowed
    do_PATCH = _method_not_allowed
    do_OPTIONS = _method_not_allowed


class LocalHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> int:
    server = LocalHTTPServer((HOST, PORT), QuotaHandler)

    def handle_sig(signum: int, frame: Any) -> None:
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    try:
        server.serve_forever(poll_interval=0.5)
    except SystemExit:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
