#!/opt/homebrew/bin/python3
"""Collect Antigravity quota snapshots for A1 and A2 via `agy acp` (/usage).

Stdlib-only. Runs both accounts in parallel with isolated HOME directories,
verifies account uniqueness via `agy login --status` without persisting PII,
parses fragmented `/usage` markdown responses, converts CET/CEST timestamps to
UTC ISO-8601, and atomically updates the normalized quota snapshot without
overwriting last-known-good data on errors.
"""

from __future__ import annotations

import concurrent.futures
import fcntl
import json
import os
import plistlib
import re
import select
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

AGY_BIN = str(Path.home() / ".local/bin/agy")
CODEXBAR_CLI_BIN = str(Path.home() / ".local/share/codexbar-acp/bin/CodexBarCLI")
STATE_DIR = Path.home() / ".local/share/codexbar-acp/state"
CWD_DIR = Path.home() / ".local/share/codexbar-acp/cwd"
LOG_DIR = Path.home() / ".local/share/codexbar-acp/logs"
SNAPSHOT_PATH = STATE_DIR / "snapshot.json"
LOCK_PATH = STATE_DIR / "collector.lock"
CODEXBAR_PLIST = Path.home() / "Library/Preferences/com.steipete.codexbar.plist"

REFRESH_SECONDS_MAP: dict[str, int | None] = {
    "manual": None,
    "oneMinute": 60,
    "twoMinutes": 120,
    "fiveMinutes": 300,
    "fifteenMinutes": 900,
    "thirtyMinutes": 1800,
    "adaptive": 120,
    "adaptiveAgentAware": 120,
}
DEFAULT_COOLDOWN_SEC = 60
JITTER_TOLERANCE_SEC = 5

AGY_ACCOUNTS: dict[str, dict[str, str]] = {
    "A1": {
        "home": str(Path.home()),
    },
    "A2": {
        "home": str(Path.home() / ".local/share/codexbar-acp/second-home"),
    },
}

CODEXBAR_PROVIDERS: dict[str, str] = {
    "codex": "codex",
    "opencodego": "opencodego",
}

ALL_ACCOUNT_IDS = ("codex", "opencodego", "A1", "A2")

STATUS_TIMEOUT_SEC = 15.0
ACP_TOTAL_TIMEOUT_SEC = 30.0
ACP_SETTLE_AFTER_QUOTA_SEC = 1.2

TZ_MAP = {
    "CET": timezone(timedelta(hours=1)),
    "CEST": timezone(timedelta(hours=2)),
    "UTC": timezone.utc,
    "GMT": timezone.utc,
}

EMAIL_RE = re.compile(r"Signed in as\s+([^\s]+)", re.IGNORECASE)
FAMILY_RE = re.compile(r"^\s*-\s*\*\*(.+?)\*\*\s*$")
LIMIT_RE = re.compile(
    r"^\s*-\s*(Weekly|Five Hour)\s+Limit\s+Remaining:\s*(\d+(?:\.\d+)?)%"
    r"(?:\s*\(resets\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+([A-Za-z_/+0-9-]+)\))?",
    re.IGNORECASE,
)


def build_agy_env(home_dir: str) -> dict[str, str]:
    """Build sanitized environment for isolated `agy` subprocesses."""
    env: dict[str, str] = {}
    for key in (
        "PATH",
        "TMPDIR",
        "USER",
        "LOGNAME",
        "SHELL",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "NO_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
        "no_proxy",
        "SSL_CERT_FILE",
        "SSL_CERT_DIR",
    ):
        val = os.environ.get(key)
        if val:
            env[key] = val

    default_path = f"{Path.home()}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    env["PATH"] = f"{default_path}:{env['PATH']}" if env.get("PATH") else default_path
    env["HOME"] = home_dir
    env["LANG"] = "en_US.UTF-8"
    env["LC_ALL"] = "en_US.UTF-8"
    env["TZ"] = "Europe/Berlin"
    env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
    env["AGY_ACP_FORCE_FILE_STORAGE"] = "1"
    env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
    return env


def check_login_email(home_dir: str) -> str | None:
    """Return signed-in Google email in memory via `agy login --status`, or None."""
    env = build_agy_env(home_dir)
    proc = subprocess.Popen(
        [AGY_BIN, "login", "--status"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        cwd=str(CWD_DIR),
        start_new_session=True,
    )
    try:
        stdout, stderr = proc.communicate(timeout=STATUS_TIMEOUT_SEC)
    except subprocess.TimeoutExpired:
        terminate_process_group(proc)
        return None
    if proc.returncode != 0:
        return None
    combined = f"{stdout or ''}\n{stderr or ''}"
    match = EMAIL_RE.search(combined)
    if not match:
        return None
    return match.group(1).strip().lower()


def terminate_process_group(proc: subprocess.Popen[str]) -> None:
    """Gracefully terminate, then forcefully kill, a subprocess group."""
    if proc.poll() is not None:
        return
    try:
        pgid = os.getpgid(proc.pid)
    except ProcessLookupError:
        return
    try:
        os.killpg(pgid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        proc.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        pass


def fetch_usage_via_acp(home_dir: str) -> str:
    """Run `agy acp`, send initialize -> session/new -> /usage, return collected text."""
    env = build_agy_env(home_dir)
    gemini_dir = str(Path(home_dir) / ".gemini")
    cmd = [
        AGY_BIN,
        "acp",
        "--gemini-dir",
        gemini_dir,
        "--app-data-dir",
        "antigravity-cli",
    ]
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        env=env,
        cwd=str(CWD_DIR),
        start_new_session=True,
    )

    def send(payload: dict[str, Any]) -> None:
        if proc.stdin is None:
            raise RuntimeError("acp_stdin_closed")
        proc.stdin.write(json.dumps(payload, separators=(",", ":")) + "\n")
        proc.stdin.flush()

    chunks: list[str] = []
    stage = "init"
    session_id: str | None = None
    last_chunk_at: float | None = None
    deadline = time.monotonic() + ACP_TOTAL_TIMEOUT_SEC

    try:
        send(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"protocolVersion": 1, "clientCapabilities": {}},
            }
        )

        while True:
            now = time.monotonic()
            if now >= deadline:
                break
            if (
                stage == "prompt"
                and last_chunk_at is not None
                and chunks
                and (now - last_chunk_at) >= ACP_SETTLE_AFTER_QUOTA_SEC
            ):
                joined = "".join(chunks)
                if "### Quota" in joined or "Limit Remaining:" in joined:
                    break

            wait_sec = min(0.25, max(0.05, deadline - now))
            if proc.stdout is None:
                break
            ready, _, _ = select.select([proc.stdout], [], [], wait_sec)
            if not ready:
                continue

            raw_line = proc.stdout.readline()
            if not raw_line:
                break
            line = raw_line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except json.JSONDecodeError:
                continue

            msg_id = msg.get("id")
            if stage == "init" and msg_id == 1:
                if "error" in msg:
                    raise RuntimeError("acp_init_error")
                stage = "new_session"
                send(
                    {
                        "jsonrpc": "2.0",
                        "id": 2,
                        "method": "session/new",
                        "params": {"cwd": str(CWD_DIR), "mcpServers": []},
                    }
                )
            elif stage == "new_session" and msg_id == 2:
                if "error" in msg:
                    raise RuntimeError("acp_session_error")
                session_id = msg.get("result", {}).get("sessionId")
                if not session_id:
                    raise RuntimeError("acp_missing_session_id")
                stage = "prompt"
                send(
                    {
                        "jsonrpc": "2.0",
                        "id": 3,
                        "method": "session/prompt",
                        "params": {
                            "sessionId": session_id,
                            "prompt": [{"type": "text", "text": "/usage"}],
                        },
                    }
                )
            elif stage == "prompt" and msg.get("method") == "session/update":
                params = msg.get("params") or {}
                if session_id and params.get("sessionId") not in (None, session_id):
                    continue
                update = params.get("update") or {}
                if update.get("sessionUpdate") == "agent_message_chunk":
                    content = update.get("content")
                    extracted = extract_text_content(content)
                    if extracted:
                        chunks.append(extracted)
                        last_chunk_at = time.monotonic()
            elif stage == "prompt" and msg_id == 3:
                if "error" in msg:
                    raise RuntimeError("acp_prompt_error")
                break
    finally:
        terminate_process_group(proc)

    text = "".join(chunks).strip()
    if not text:
        raise RuntimeError("acp_empty_usage_response")
    return text


def extract_text_content(content: Any) -> str:
    """Extract text fragments from ACP `agent_message_chunk.content`."""
    if isinstance(content, dict):
        if content.get("type") == "text" and isinstance(content.get("text"), str):
            return content["text"]
        return ""
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text" and isinstance(item.get("text"), str):
                parts.append(item["text"])
        return "".join(parts)
    return ""


def parse_reset_utc(date_str: str, tz_str: str) -> str | None:
    """Convert `YYYY-MM-DD HH:MM` + `CET`/`CEST` (or IANA TZ) to UTC ISO-8601."""
    try:
        naive = datetime.strptime(date_str.strip(), "%Y-%m-%d %H:%M")
    except ValueError:
        return None
    tz_key = tz_str.strip()
    tzinfo = TZ_MAP.get(tz_key.upper())
    if tzinfo is None:
        try:
            tzinfo = ZoneInfo(tz_key)
        except Exception:
            return None
    aware = naive.replace(tzinfo=tzinfo)
    utc_dt = aware.astimezone(timezone.utc)
    return utc_dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def normalize_family(raw_name: str) -> tuple[str, str]:
    """Map raw markdown family heading to `(id_prefix, display_prefix)`."""
    low = raw_name.strip().lower()
    if "gemini" in low:
        return ("gemini", "Gemini")
    if "claude" in low or "gpt" in low:
        return ("cg", "Claude/GPT")
    slug = re.sub(r"[^a-z0-9]+", "-", low).strip("-") or "model"
    clean = re.sub(r"\s+models?$", "", raw_name.strip(), flags=re.IGNORECASE)
    return (slug, clean or raw_name.strip())


def format_used_percent(remaining: float) -> int | float:
    """Compute `100 - remaining`, clamped to [0, 100], integer when exact."""
    used = max(0.0, min(100.0, 100.0 - remaining))
    rounded = round(used, 2)
    if rounded.is_integer():
        return int(rounded)
    return rounded


def parse_usage_markdown(text: str) -> dict[str, Any]:
    """Parse `/usage` markdown into CodexBar plugin snapshot payload."""
    families: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None

    for line in text.splitlines():
        fam_match = FAMILY_RE.match(line)
        if fam_match:
            id_prefix, display_prefix = normalize_family(fam_match.group(1))
            current = {
                "id_prefix": id_prefix,
                "display_prefix": display_prefix,
                "five_hour": None,
                "weekly": None,
            }
            families.append(current)
            continue

        lim_match = LIMIT_RE.match(line)
        if lim_match and current is not None:
            kind_raw, pct_raw, dt_raw, tz_raw = lim_match.groups()
            remaining = float(pct_raw)
            used_pct = format_used_percent(remaining)
            resets_at = parse_reset_utc(dt_raw, tz_raw) if (dt_raw and tz_raw) else None
            is_weekly = kind_raw.strip().lower() == "weekly"
            window_obj: dict[str, Any] = {
                "title": f"{current['display_prefix']} {'weekly' if is_weekly else '5h'}",
                "usedPercent": used_pct,
                "windowMinutes": 10080 if is_weekly else 300,
                "_remaining": remaining,
            }
            if resets_at:
                window_obj["resetsAt"] = resets_at
            if is_weekly:
                current["weekly"] = window_obj
            else:
                current["five_hour"] = window_obj

    families = [f for f in families if f["five_hour"] is not None or f["weekly"] is not None]
    if not families:
        raise RuntimeError("usage_parse_empty")

    # Select primary family: 5h quota with smallest remaining (tie-breaker: existing order)
    with_5h = [f for f in families if f["five_hour"] is not None]
    if with_5h:
        primary_fam = min(with_5h, key=lambda f: f["five_hour"]["_remaining"])
    else:
        primary_fam = min(families, key=lambda f: f["weekly"]["_remaining"])

    def strip_internal(win: dict[str, Any]) -> dict[str, Any]:
        return {k: v for k, v in win.items() if not k.startswith("_")}

    payload: dict[str, Any] = {}
    if primary_fam["five_hour"] is not None:
        payload["primary"] = strip_internal(primary_fam["five_hour"])
        if primary_fam["weekly"] is not None:
            payload["secondary"] = strip_internal(primary_fam["weekly"])
    elif primary_fam["weekly"] is not None:
        payload["primary"] = strip_internal(primary_fam["weekly"])

    extra_windows: list[dict[str, Any]] = []
    for fam in families:
        if fam is primary_fam:
            continue
        for key, suffix in (("five_hour", "5h"), ("weekly", "weekly")):
            win = fam[key]
            if win is not None:
                clean_win = strip_internal(win)
                title = clean_win.pop("title")
                extra_windows.append(
                    {
                        "id": f"{fam['id_prefix']}-{suffix}",
                        "title": title,
                        "window": clean_win,
                    }
                )

    if extra_windows:
        payload["extraWindows"] = extra_windows
    payload["dataConfidence"] = "exact"
    return payload


def load_existing_snapshot() -> dict[str, Any]:
    """Load existing snapshot JSON if present and valid."""
    if not SNAPSHOT_PATH.exists():
        return {"version": 1, "accounts": {}}
    try:
        data = json.loads(SNAPSHOT_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("accounts"), dict):
            return data
    except Exception:
        pass
    return {"version": 1, "accounts": {}}


def atomic_write_json(path: Path, data: dict[str, Any]) -> None:
    """Atomically write JSON with 0600 permissions."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".snapshot-", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            os.fchmod(fh.fileno(), 0o600)
            json.dump(data, fh, indent=2, ensure_ascii=False)
            fh.write("\n")
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def collect_account(account_id: str, home_dir: str) -> dict[str, Any]:
    """Collect quota payload for an Antigravity account without returning PII."""
    try:
        text = fetch_usage_via_acp(home_dir)
        payload = parse_usage_markdown(text)
        return {"ok": True, "payload": payload, "error": None}
    except Exception as exc:
        err_code = re.sub(r"[^a-zA-Z0-9_.:-]+", "_", str(exc))[:80] or "collect_failed"
        return {"ok": False, "payload": None, "error": err_code}


def collect_codexbar_provider(provider_name: str) -> dict[str, Any]:
    """Collect 5h + weekly quota payload via CodexBarCLI without storing PII."""
    try:
        env = dict(os.environ)
        env["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] = "1"
        proc = subprocess.Popen(
            [CODEXBAR_CLI_BIN, "usage", "--provider", provider_name, "--json"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
            cwd=str(CWD_DIR),
            start_new_session=True,
        )
        try:
            stdout, _ = proc.communicate(timeout=20.0)
        except subprocess.TimeoutExpired:
            terminate_process_group(proc)
            return {"ok": False, "payload": None, "error": "cli_timeout"}
        if proc.returncode != 0 or not stdout:
            return {"ok": False, "payload": None, "error": f"cli_exit_{proc.returncode}"}
        parsed = json.loads(stdout)
        entry = parsed[0] if isinstance(parsed, list) and parsed else parsed
        if not isinstance(entry, dict):
            return {"ok": False, "payload": None, "error": "cli_bad_json"}
        usage = entry.get("usage")
        if not isinstance(usage, dict):
            return {"ok": False, "payload": None, "error": "cli_missing_usage"}

        def clean_window(raw_win: Any, title: str, default_minutes: int) -> dict[str, Any] | None:
            if not isinstance(raw_win, dict) or raw_win.get("usedPercent") is None:
                return None
            used = max(0.0, min(100.0, float(raw_win["usedPercent"])))
            out: dict[str, Any] = {
                "title": title,
                "usedPercent": round(used, 2),
                "windowMinutes": int(raw_win.get("windowMinutes") or default_minutes),
            }
            resets_at = raw_win.get("resetsAt")
            if isinstance(resets_at, str) and resets_at:
                out["resetsAt"] = resets_at
            return out

        primary = clean_window(usage.get("primary"), "5h", 300)
        secondary = clean_window(usage.get("secondary"), "Weekly", 10080)
        if primary is None and secondary is None:
            return {"ok": False, "payload": None, "error": "cli_empty_windows"}

        payload: dict[str, Any] = {"dataConfidence": "exact"}
        if primary is not None:
            payload["primary"] = primary
        if secondary is not None:
            payload["secondary"] = secondary
        return {"ok": True, "payload": payload, "error": None}
    except Exception as exc:
        err_code = re.sub(r"[^a-zA-Z0-9_.:-]+", "_", str(exc))[:80] or "cli_failed"
        return {"ok": False, "payload": None, "error": err_code}


def read_codexbar_cooldown() -> tuple[str, int | None]:
    """Read CodexBar's `refreshFrequency` preference and map to cooldown seconds."""
    freq: str | None = None
    if CODEXBAR_PLIST.exists():
        try:
            prefs = plistlib.loads(CODEXBAR_PLIST.read_bytes())
            val = prefs.get("refreshFrequency")
            if isinstance(val, str):
                freq = val
        except Exception:
            pass
    if freq is None:
        try:
            res = subprocess.run(
                ["defaults", "read", "com.steipete.codexbar", "refreshFrequency"],
                capture_output=True,
                text=True,
                timeout=2.0,
            )
            if res.returncode == 0:
                freq = res.stdout.strip()
        except Exception:
            pass
    if freq and freq in REFRESH_SECONDS_MAP:
        return freq, REFRESH_SECONDS_MAP[freq]
    return freq or "default", DEFAULT_COOLDOWN_SEC


def parse_iso_utc(ts: Any) -> datetime | None:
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


def stabilize_zero_bounce(
    prev_payload: dict[str, Any] | None, new_payload: dict[str, Any]
) -> dict[str, Any]:
    """Treat <= 1% remaining (usedPercent >= 99) as 0% remaining (100% used)."""
    for key in ("primary", "secondary"):
        new_win = new_payload.get(key)
        if isinstance(new_win, dict) and (new_win.get("usedPercent") or 0) >= 99:
            new_win["usedPercent"] = 100
    return new_payload


def main() -> int:
    force = "--force" in sys.argv[1:]
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    CWD_DIR.mkdir(parents=True, exist_ok=True)
    LOG_DIR.mkdir(parents=True, exist_ok=True)

    lock_fh = open(LOCK_PATH, "w", encoding="utf-8")
    try:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("collector already running; skipping")
        return 0

    try:
        freq_name, cooldown_sec = read_codexbar_cooldown()
        existing = load_existing_snapshot()

        if not force:
            if cooldown_sec is None:
                return 0
            last_dt = parse_iso_utc(existing.get("generatedAt"))
            if last_dt is not None:
                age = (datetime.now(timezone.utc) - last_dt).total_seconds()
                if age < max(0, cooldown_sec - JITTER_TOLERANCE_SEC):
                    return 0

        now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        accounts_out: dict[str, Any] = dict(existing.get("accounts", {}))

        # Step 1: Verify both Antigravity accounts are signed in and distinct (emails stay in memory only)
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            email_futures = {
                aid: pool.submit(check_login_email, cfg["home"])
                for aid, cfg in AGY_ACCOUNTS.items()
            }
            emails = {aid: fut.result() for aid, fut in email_futures.items()}

        duplicate_a2 = False
        if emails.get("A1") and emails.get("A2") and emails["A1"] == emails["A2"]:
            duplicate_a2 = True

        agy_targets: dict[str, str] = {}
        for aid, cfg in AGY_ACCOUNTS.items():
            if not emails.get(aid):
                prev = accounts_out.get(aid) or {}
                prev["lastAttemptAt"] = now_iso
                prev["lastError"] = "not_signed_in"
                accounts_out[aid] = prev
                continue
            if aid == "A2" and duplicate_a2:
                prev = accounts_out.get(aid) or {}
                prev["lastAttemptAt"] = now_iso
                prev["lastError"] = "duplicate_account"
                accounts_out[aid] = prev
                continue
            agy_targets[aid] = cfg["home"]

        # Step 2: Poll all valid accounts (Antigravity + Codex + OpenCode Go) in parallel
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            futs: dict[str, concurrent.futures.Future[dict[str, Any]]] = {}
            for aid, home in agy_targets.items():
                futs[aid] = pool.submit(collect_account, aid, home)
            for aid, provider_name in CODEXBAR_PROVIDERS.items():
                futs[aid] = pool.submit(collect_codexbar_provider, provider_name)

            for aid, fut in futs.items():
                res = fut.result()
                prev = accounts_out.get(aid) or {}
                if res["ok"] and res["payload"]:
                    payload = res["payload"]
                    if aid in agy_targets:
                        payload = stabilize_zero_bounce(prev.get("payload"), payload)
                    accounts_out[aid] = {
                        "updatedAt": now_iso,
                        "lastAttemptAt": now_iso,
                        "lastError": None,
                        "payload": payload,
                    }
                else:
                    # Preserve last successful payload!
                    prev["lastAttemptAt"] = now_iso
                    prev["lastError"] = res["error"] or "unknown_error"
                    accounts_out[aid] = prev

        snapshot = {
            "version": 1,
            "generatedAt": now_iso,
            "refreshFrequency": freq_name,
            "accounts": accounts_out,
        }
        atomic_write_json(SNAPSHOT_PATH, snapshot)

        ok_count = sum(
            1 for aid in ALL_ACCOUNT_IDS if (accounts_out.get(aid) or {}).get("lastError") is None
        )
        print(f"[{now_iso}] collected ok={ok_count}/{len(ALL_ACCOUNT_IDS)} (freq={freq_name})")
        return 0 if ok_count == len(ALL_ACCOUNT_IDS) else 1
    finally:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
        lock_fh.close()


if __name__ == "__main__":
    sys.exit(main())
