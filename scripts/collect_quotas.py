#!/usr/bin/env python3
"""Config-driven quota collector for QuotaTray.

Reads ~/.config/quotatray/config.json and writes ~/.local/share/quotatray/state/snapshot.json.
Stdlib-only (Python 3.9+). Supports any number of Antigravity accounts via `agy acp`
and any CodexBarCLI-supported providers (codex, opencodego, claude, cursor, etc.).
"""

from __future__ import annotations

import concurrent.futures
import fcntl
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

CONFIG_PATH = Path.home() / ".config/quotatray/config.json"
BASE_DIR = Path.home() / ".local/share/quotatray"
STATE_DIR = BASE_DIR / "state"
CWD_DIR = BASE_DIR / "cwd"
LOG_DIR = BASE_DIR / "logs"
SNAPSHOT_PATH = STATE_DIR / "snapshot.json"
LOCK_PATH = STATE_DIR / "collector.lock"

DEFAULT_CONFIG: dict[str, Any] = {
    "refreshIntervalSeconds": 60,
    "displayMode": "t3Widget",
    "targetApps": ["com.t3tools.t3code"],
    "accounts": [
        {"id": "codex", "type": "codex", "title": "Codex"},
        {"id": "opencodego", "type": "opencodego", "title": "OpenCode Go"},
        {"id": "agy-1", "type": "antigravity", "title": "Antigravity 1", "badge": "1", "profileDir": "~"},
    ],
}

JITTER_TOLERANCE_SEC = 5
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


def find_binary(name: str, extra_paths: list[Path]) -> str | None:
    found = shutil.which(name)
    if found:
        return found
    for candidate in extra_paths:
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return None


def resolve_agy_bin() -> str | None:
    home = Path.home()
    return find_binary(
        "agy",
        [
            home / ".local/bin/agy",
            Path("/opt/homebrew/bin/agy"),
            Path("/usr/local/bin/agy"),
        ],
    )


def resolve_codexbar_bin() -> str | None:
    home = Path.home()
    return find_binary(
        "codexbar",
        [
            home / ".local/bin/codexbar",
            BASE_DIR / "bin/CodexBarCLI",
            home / ".local/share/codexbar-acp/bin/CodexBarCLI",
            Path("/opt/homebrew/bin/codexbar"),
            Path("/usr/local/bin/codexbar"),
        ],
    )


def load_config() -> dict[str, Any]:
    if CONFIG_PATH.exists():
        try:
            data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except Exception:
            pass
    return DEFAULT_CONFIG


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


def check_login_email(agy_bin: str, home_dir: str) -> str | None:
    """Return signed-in Google email in memory via `agy login --status`, or None."""
    env = build_agy_env(home_dir)
    proc = subprocess.Popen(
        [agy_bin, "login", "--status"],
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


def extract_text_content(content: Any) -> str:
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


def fetch_usage_via_acp(agy_bin: str, home_dir: str) -> str:
    """Run `agy acp`, send initialize -> session/new -> /usage, return collected text."""
    env = build_agy_env(home_dir)
    gemini_dir = str(Path(home_dir) / ".gemini")
    cmd = [
        agy_bin,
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
                    extracted = extract_text_content(update.get("content"))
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


def parse_reset_utc(date_str: str, tz_str: str) -> str | None:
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
    low = raw_name.strip().lower()
    if "gemini" in low:
        return ("gemini", "Gemini")
    if "claude" in low or "gpt" in low:
        return ("cg", "Claude/GPT")
    slug = re.sub(r"[^a-z0-9]+", "-", low).strip("-") or "model"
    clean = re.sub(r"\s+models?$", "", raw_name.strip(), flags=re.IGNORECASE)
    return (slug, clean or raw_name.strip())


def format_used_percent(remaining: float) -> int | float:
    used = max(0.0, min(100.0, 100.0 - remaining))
    rounded = round(used, 2)
    if rounded.is_integer():
        return int(rounded)
    return rounded


def parse_usage_markdown(text: str) -> dict[str, Any]:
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


def stabilize_zero_bounce(new_payload: dict[str, Any]) -> dict[str, Any]:
    for key in ("primary", "secondary"):
        new_win = new_payload.get(key)
        if isinstance(new_win, dict) and (new_win.get("usedPercent") or 0) >= 99:
            new_win["usedPercent"] = 100
    return new_payload


def compute_local_pace(payload: dict[str, Any], now: datetime | None = None) -> None:
    """Derive pace-like forecast for windows lacking provider-supplied pace (e.g. Antigravity)."""
    now = now or datetime.now(timezone.utc)
    pace: dict[str, Any] = {}
    for key in ("primary", "secondary"):
        win = payload.get(key)
        if not isinstance(win, dict):
            continue
        resets = parse_iso_utc(win.get("resetsAt"))
        window_minutes = win.get("windowMinutes")
        used = win.get("usedPercent")
        if resets is None or not isinstance(window_minutes, (int, float)) or window_minutes <= 0:
            continue
        if not isinstance(used, (int, float)):
            continue
        used = max(0.0, min(100.0, float(used)))
        if used <= 0 or used >= 100:
            continue
        total_sec = float(window_minutes) * 60.0
        start = resets - timedelta(seconds=total_sec)
        elapsed = (now - start).total_seconds()
        if elapsed <= 0 or elapsed > total_sec:
            continue
        expected = max(0.0, min(100.0, elapsed / total_sec * 100.0))
        delta = used - expected
        item: dict[str, Any] = {
            "expectedUsedPercent": round(expected),
            "deltaPercent": round(delta),
            "willLastToReset": delta <= 0.5,
        }
        if delta > 0.5 and used > 0:
            remaining_sec = (100.0 - used) / used * elapsed
            item["etaSeconds"] = max(0.0, remaining_sec)
            item["stage"] = "ahead"
        elif delta < -0.5:
            item["stage"] = "behind"
        else:
            item["stage"] = "onTrack"
        pace[key] = item
    if pace:
        payload["pace"] = pace


def collect_antigravity_account(agy_bin: str, home_dir: str) -> dict[str, Any]:
    try:
        text = fetch_usage_via_acp(agy_bin, home_dir)
        payload = stabilize_zero_bounce(parse_usage_markdown(text))
        compute_local_pace(payload)
        return {"ok": True, "payload": payload, "error": None}
    except Exception as exc:
        err_code = re.sub(r"[^a-zA-Z0-9_.:-]+", "_", str(exc))[:80] or "collect_failed"
        return {"ok": False, "payload": None, "error": err_code}


def collect_codexbar_provider(codexbar_bin: str | None, provider_name: str) -> dict[str, Any]:
    if not codexbar_bin:
        return {"ok": False, "payload": None, "error": "codexbar_cli_not_found"}
    try:
        env = dict(os.environ)
        env["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] = "1"
        proc = subprocess.Popen(
            [codexbar_bin, "usage", "--provider", provider_name, "--json"],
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

        labels = entry.get("rateWindowLabels") if isinstance(entry.get("rateWindowLabels"), dict) else {}

        def label_for(key: str, fallback: str) -> str:
            val = labels.get(key)
            return val if isinstance(val, str) and val.strip() else fallback

        primary = clean_window(usage.get("primary"), label_for("primary", "5h"), 300)
        secondary = clean_window(usage.get("secondary"), label_for("secondary", "Weekly"), 10080)
        tertiary = clean_window(usage.get("tertiary"), label_for("tertiary", "Monthly"), 43200)
        if primary is None and secondary is None and tertiary is None:
            return {"ok": False, "payload": None, "error": "cli_empty_windows"}

        payload: dict[str, Any] = {"dataConfidence": "exact"}
        if primary is not None:
            payload["primary"] = primary
        if secondary is not None:
            payload["secondary"] = secondary
        if tertiary is not None:
            payload["tertiary"] = tertiary

        pace = entry.get("pace") if isinstance(entry.get("pace"), dict) else None
        if pace:
            clean_pace: dict[str, Any] = {}
            for key in ("primary", "secondary", "tertiary"):
                item = pace.get(key)
                if not isinstance(item, dict):
                    continue
                raw_win = usage.get(key)
                if isinstance(raw_win, dict) and isinstance(raw_win.get("usedPercent"), (int, float)):
                    raw_used = float(raw_win["usedPercent"])
                    if raw_used <= 0 or raw_used >= 100:
                        continue
                out_pace: dict[str, Any] = {}
                for field in ("expectedUsedPercent", "deltaPercent", "etaSeconds"):
                    val = item.get(field)
                    if isinstance(val, (int, float)) and not isinstance(val, bool):
                        out_pace[field] = float(val)
                if isinstance(item.get("willLastToReset"), bool):
                    out_pace["willLastToReset"] = item["willLastToReset"]
                if isinstance(item.get("stage"), str) and item["stage"]:
                    out_pace["stage"] = item["stage"]
                if isinstance(item.get("summary"), str) and item["summary"]:
                    out_pace["summary"] = item["summary"]
                if out_pace:
                    clean_pace[key] = out_pace
            if clean_pace:
                payload["pace"] = clean_pace
        identity = usage.get("identity") if isinstance(usage.get("identity"), dict) else {}
        email = usage.get("accountEmail") or identity.get("accountEmail")
        if isinstance(email, str) and email.strip():
            payload["accountEmail"] = email.strip().lower()
        return {"ok": True, "payload": payload, "error": None}
    except Exception as exc:
        err_code = re.sub(r"[^a-zA-Z0-9_.:-]+", "_", str(exc))[:80] or "cli_failed"
        return {"ok": False, "payload": None, "error": err_code}


def load_existing_snapshot() -> dict[str, Any]:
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


def format_freq_label(seconds: int) -> str:
    if seconds <= 0:
        return "manual"
    if seconds % 60 == 0:
        return f"{seconds // 60}m"
    return f"{seconds}s"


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
        cfg = load_config()
        cooldown_sec = int(cfg.get("refreshIntervalSeconds") or 60)
        freq_label = format_freq_label(cooldown_sec)
        existing = load_existing_snapshot()

        if not force:
            if cooldown_sec <= 0:
                return 0
            last_dt = parse_iso_utc(existing.get("generatedAt"))
            if last_dt is not None:
                age = (datetime.now(timezone.utc) - last_dt).total_seconds()
                if age < max(0, cooldown_sec - JITTER_TOLERANCE_SEC):
                    return 0

        now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        accounts_cfg = cfg.get("accounts") if isinstance(cfg.get("accounts"), list) else []
        accounts_out: dict[str, Any] = dict(existing.get("accounts", {}))

        agy_bin = resolve_agy_bin()
        codexbar_bin = resolve_codexbar_bin()

        agy_entries: list[tuple[str, str]] = []
        cli_entries: list[tuple[str, str]] = []
        for item in accounts_cfg:
            if not isinstance(item, dict) or not item.get("id"):
                continue
            aid = str(item["id"])
            atype = str(item.get("type") or "").lower()
            if atype in ("antigravity", "agy"):
                raw_dir = str(item.get("profileDir") or "~")
                agy_entries.append((aid, os.path.expanduser(raw_dir)))
            else:
                provider = str(item.get("provider") or atype)
                cli_entries.append((aid, provider))

        # Step 1: Verify Antigravity logins and detect duplicates (emails stay in memory only)
        agy_targets: dict[str, str] = {}
        if agy_entries:
            if not agy_bin:
                for aid, _ in agy_entries:
                    prev = accounts_out.get(aid) or {}
                    prev["lastAttemptAt"] = now_iso
                    prev["lastError"] = "agy_not_found"
                    accounts_out[aid] = prev
            else:
                with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(agy_entries))) as pool:
                    email_futs = {aid: pool.submit(check_login_email, agy_bin, home) for aid, home in agy_entries}
                    emails = {aid: fut.result() for aid, fut in email_futs.items()}

                seen_emails: set[str] = set()
                for aid, home in agy_entries:
                    email = emails.get(aid)
                    if not email:
                        prev = accounts_out.get(aid) or {}
                        prev["lastAttemptAt"] = now_iso
                        prev["lastError"] = "not_signed_in"
                        accounts_out[aid] = prev
                        continue
                    if email in seen_emails:
                        prev = accounts_out.get(aid) or {}
                        prev["lastAttemptAt"] = now_iso
                        prev["lastError"] = "duplicate_account"
                        accounts_out[aid] = prev
                        continue
                    seen_emails.add(email)
                    agy_targets[aid] = home

        # Step 2: Poll all valid accounts in parallel
        total_workers = max(1, len(agy_targets) + len(cli_entries))
        with concurrent.futures.ThreadPoolExecutor(max_workers=total_workers) as pool:
            futs: dict[str, concurrent.futures.Future[dict[str, Any]]] = {}
            for aid, home in agy_targets.items():
                assert agy_bin is not None
                futs[aid] = pool.submit(collect_antigravity_account, agy_bin, home)
            for aid, provider in cli_entries:
                futs[aid] = pool.submit(collect_codexbar_provider, codexbar_bin, provider)

            for aid, fut in futs.items():
                res = fut.result()
                prev = accounts_out.get(aid) or {}
                if res["ok"] and res["payload"]:
                    accounts_out[aid] = {
                        "updatedAt": now_iso,
                        "lastAttemptAt": now_iso,
                        "lastError": None,
                        "payload": res["payload"],
                    }
                else:
                    prev["lastAttemptAt"] = now_iso
                    prev["lastError"] = res["error"] or "unknown_error"
                    accounts_out[aid] = prev

        # Keep only configured account IDs in snapshot
        configured_ids = [str(item["id"]) for item in accounts_cfg if isinstance(item, dict) and item.get("id")]
        pruned_accounts = {aid: accounts_out[aid] for aid in configured_ids if aid in accounts_out}

        snapshot = {
            "version": 1,
            "generatedAt": now_iso,
            "refreshFrequency": freq_label,
            "accounts": pruned_accounts,
        }
        atomic_write_json(SNAPSHOT_PATH, snapshot)

        ok_count = sum(
            1 for aid in configured_ids if (pruned_accounts.get(aid) or {}).get("lastError") is None
        )
        print(f"[{now_iso}] collected ok={ok_count}/{len(configured_ids)} (freq={freq_label})")
        return 0 if ok_count == len(configured_ids) else 1
    finally:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
        lock_fh.close()


if __name__ == "__main__":
    sys.exit(main())
