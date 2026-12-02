#!/usr/bin/env python3
"""
Kepler iOS Bridge Server v2.1 for Mac.

Exposes a loopback-only (127.0.0.1:8788) JSON + Resumable SSE API over Tailscale
Serve so the native Kepler SwiftUI iOS app can browse Mac projects, resume
Antigravity (agy) sessions in the right workspace, run decoupled turns that survive
iPhone screen locks and cellular drops, and watch live tool activity.
"""

from __future__ import annotations

import atexit
import datetime
import hmac
import json
import mimetypes
import os
import pathlib
import re
import secrets
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import uuid
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

BRIDGE_VERSION = "2.1"
HOST = os.environ.get("KEPLER_BRIDGE_HOST", "127.0.0.1")
PORT = int(os.environ.get("KEPLER_BRIDGE_PORT", "8788"))
HOME_DIR = pathlib.Path(os.environ.get("KEPLER_HOME_DIR", str(pathlib.Path.home()))).resolve()
AGY_BIN = os.environ.get(
    "KEPLER_AGY_BIN",
    shutil.which("agy") or str(HOME_DIR / ".local" / "bin" / "agy"),
)
AGY_DATA_DIR = pathlib.Path(
    os.environ.get("KEPLER_AGY_DATA_DIR", str(HOME_DIR / ".gemini" / "antigravity-cli"))
)
CONFIG_DIR = pathlib.Path(
    os.environ.get("KEPLER_BRIDGE_CONFIG_DIR", str(HOME_DIR / ".config" / "kepler-bridge"))
)
TOKEN_FILE = pathlib.Path(
    os.environ.get("KEPLER_BRIDGE_TOKEN_FILE", str(CONFIG_DIR / "token"))
)
WORKSPACES_FILE = pathlib.Path(
    os.environ.get("KEPLER_BRIDGE_WORKSPACES_FILE", str(CONFIG_DIR / "session_workspaces.json"))
)
UPLOADS_DIR = pathlib.Path(
    os.environ.get("KEPLER_BRIDGE_UPLOADS_DIR", str(CONFIG_DIR / "uploads"))
)
MAX_UPLOAD_BYTES = 25 * 1024 * 1024
MAX_ATTACHMENTS_PER_RUN = 10
UPLOAD_RETENTION_SECONDS = 30 * 24 * 3600
SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9._-]+")
ATTACHMENT_BLOCK_RE = re.compile(
    r"\n*\[Kepler iOS Attachments\]\s*(.*?)\s*\[/Kepler iOS Attachments\]\s*$",
    re.DOTALL,
)
ATTACHMENT_LINE_RE = re.compile(r"^- (.+?) \(([^,]+),\s*([^)]+)\)\s*\|\s*(.+)$")

AVAILABLE_MODELS = [
    "Gemini 4 Neon (High)",
    "Gemini 4 Neon (Medium)",
    "Gemini 4 Neon (XHigh)",
    "Gemini 4 Carbon (High)",
    "Gemini 4 Carbon (Medium)",
    "Gemini 3.8 Flash (High)",
]

AVAILABLE_MODES = ["standard", "plan", "accept-edits"]

PROJECT_ROOTS = [
    ("Home", HOME_DIR, False),
    ("Projects", HOME_DIR / "Projects", True),
    ("Agents", HOME_DIR / "Agents", True),
    ("Code", HOME_DIR / "Code", True),
]

USER_REQUEST_RE = re.compile(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", re.DOTALL)
AGY_CONV_LINE_RE = re.compile(
    r"^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\s+"
    r"(\S+\s+\S+)\s+"
    r"(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+"
    r"(\S+)\s+"
    r"(.*)$"
)
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

WORKSPACE_LOCK = threading.Lock()


def ensure_token(token_path: pathlib.Path | None = None) -> str:
    path = token_path or TOKEN_FILE
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        val = path.read_text(encoding="utf-8").strip()
        if val:
            return val
    token = secrets.token_urlsafe(32)
    path.write_text(token + "\n", encoding="utf-8")
    os.chmod(path, 0o600)
    return token


def load_session_workspaces() -> dict[str, str]:
    with WORKSPACE_LOCK:
        try:
            if WORKSPACES_FILE.exists():
                data = json.loads(WORKSPACES_FILE.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    return {str(k): str(v) for k, v in data.items()}
        except (OSError, json.JSONDecodeError):
            pass
    return {}


def save_session_workspace(conv_id: str, cwd: str) -> None:
    if not conv_id or not cwd:
        return
    with WORKSPACE_LOCK:
        data: dict[str, str] = {}
        try:
            if WORKSPACES_FILE.exists():
                loaded = json.loads(WORKSPACES_FILE.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    data = {str(k): str(v) for k, v in loaded.items()}
        except (OSError, json.JSONDecodeError):
            data = {}
        if data.get(conv_id) == cwd:
            return
        data[conv_id] = cwd
        try:
            WORKSPACES_FILE.parent.mkdir(parents=True, exist_ok=True)
            tmp = WORKSPACES_FILE.with_suffix(".tmp")
            tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
            tmp.replace(WORKSPACES_FILE)
        except OSError:
            pass


def validate_workspace_path(raw_path: str | None) -> pathlib.Path:
    if not raw_path or not raw_path.strip():
        return HOME_DIR
    candidate = pathlib.Path(raw_path).expanduser().resolve()
    try:
        candidate.relative_to(HOME_DIR)
    except ValueError as exc:
        raise ValueError("Workspace path must stay inside the home directory.") from exc
    if not candidate.exists() or not candidate.is_dir():
        raise ValueError(f"Directory does not exist: {candidate}")
    return candidate


def clean_user_content(raw: str) -> str:
    if not raw:
        return ""
    match = USER_REQUEST_RE.search(raw)
    if match:
        return match.group(1).strip()
    return raw.strip()


def classify_mime(mime_type: str, filename: str = "") -> str:
    mt = (mime_type or "").split(";")[0].strip().lower()
    ext = pathlib.Path(filename).suffix.lower()
    if mt.startswith("image/") or ext in (".png", ".jpg", ".jpeg", ".heic", ".webp", ".gif"):
        return "image"
    if mt == "application/pdf" or ext == ".pdf":
        return "pdf"
    if mt.startswith("audio/") or ext in (".m4a", ".mp3", ".wav", ".aac"):
        return "audio"
    if mt.startswith("video/") or ext in (".mp4", ".mov", ".m4v"):
        return "video"
    return "file"


def format_size(num_bytes: int) -> str:
    if num_bytes < 1024:
        return f"{num_bytes} B"
    if num_bytes < 1024 * 1024:
        return f"{max(1, round(num_bytes / 1024))} KB"
    return f"{num_bytes / (1024 * 1024):.1f} MB"


def sanitize_filename(raw_name: str, mime_type: str = "") -> str:
    base = pathlib.Path(urllib.parse.unquote(raw_name or "")).name.strip()
    cleaned = SAFE_FILENAME_RE.sub("_", base).strip("._")
    if not cleaned:
        cleaned = "attachment"
    stem = pathlib.Path(cleaned).stem[:64] or "attachment"
    ext = pathlib.Path(cleaned).suffix.lower()[:12]
    if not ext:
        mt = (mime_type or "").split(";")[0].strip().lower()
        ext_map = {
            "image/jpeg": ".jpg",
            "image/jpg": ".jpg",
            "image/png": ".png",
            "image/heic": ".heic",
            "image/webp": ".webp",
            "image/gif": ".gif",
            "application/pdf": ".pdf",
            "text/plain": ".txt",
            "text/markdown": ".md",
            "text/csv": ".csv",
            "application/json": ".json",
        }
        ext = ext_map.get(mt) or (mimetypes.guess_extension(mt) or "")
    return f"{stem}{ext}"


def _prune_old_uploads(uploads_dir: pathlib.Path) -> None:
    cutoff = time.time() - UPLOAD_RETENTION_SECONDS
    try:
        for child in uploads_dir.iterdir():
            if not child.is_file():
                continue
            try:
                if child.stat().st_mtime < cutoff:
                    child.unlink(missing_ok=True)
            except OSError:
                pass
    except OSError:
        pass


def save_upload(raw_bytes: bytes, raw_filename: str, mime_type: str) -> dict[str, Any]:
    size = len(raw_bytes)
    if size <= 0:
        raise ValueError("Empty upload body.")
    if size > MAX_UPLOAD_BYTES:
        raise ValueError(f"Upload exceeds limit of {MAX_UPLOAD_BYTES // (1024 * 1024)} MB.")

    uploads_root = UPLOADS_DIR.resolve()
    uploads_root.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(uploads_root, 0o700)
    except OSError:
        pass

    mt = (mime_type or "application/octet-stream").split(";")[0].strip().lower()
    if not mt:
        mt = "application/octet-stream"
    display_name = sanitize_filename(raw_filename, mt)
    if mt == "application/octet-stream":
        guessed, _ = mimetypes.guess_type(display_name)
        if guessed:
            mt = guessed

    upload_id = secrets.token_hex(6)
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d-%H%M%S")
    stored_name = f"{ts}-{upload_id}-{display_name}"
    dest = (uploads_root / stored_name).resolve()
    try:
        dest.relative_to(uploads_root)
    except ValueError as exc:
        raise ValueError("Invalid upload filename.") from exc

    dest.write_bytes(raw_bytes)
    try:
        os.chmod(dest, 0o600)
    except OSError:
        pass

    _prune_old_uploads(uploads_root)

    return {
        "id": upload_id,
        "filename": display_name,
        "stored_name": stored_name,
        "path": str(dest),
        "mime_type": mt,
        "size_bytes": size,
        "kind": classify_mime(mt, display_name),
    }


def validate_upload_path(raw_path: str) -> pathlib.Path:
    uploads_root = UPLOADS_DIR.resolve()
    if not raw_path or not raw_path.strip():
        raise ValueError("Attachment path is required.")
    candidate = pathlib.Path(raw_path).expanduser().resolve()
    try:
        candidate.relative_to(uploads_root)
    except ValueError as exc:
        raise ValueError("Attachment path must stay inside Kepler uploads directory.") from exc
    if not candidate.exists() or not candidate.is_file():
        raise ValueError(f"Attachment not found: {candidate.name}")
    return candidate


def validate_attachment_items(raw_items: Any) -> list[dict[str, Any]]:
    if raw_items is None:
        return []
    if not isinstance(raw_items, list):
        raise ValueError("attachments must be a list.")
    if len(raw_items) > MAX_ATTACHMENTS_PER_RUN:
        raise ValueError(f"At most {MAX_ATTACHMENTS_PER_RUN} attachments allowed per message.")

    uploads_root = UPLOADS_DIR.resolve()
    result: list[dict[str, Any]] = []
    seen: set[str] = set()
    for item in raw_items:
        if isinstance(item, str):
            raw_path = item
            provided_name = ""
            provided_mime = ""
            provided_id = ""
        elif isinstance(item, dict):
            raw_path = str(item.get("path") or "")
            if not raw_path and item.get("stored_name"):
                raw_path = str(uploads_root / pathlib.Path(str(item["stored_name"])).name)
            provided_name = str(item.get("filename") or "")
            provided_mime = str(item.get("mime_type") or "")
            provided_id = str(item.get("id") or "")
        else:
            raise ValueError("Invalid attachment entry.")

        resolved = validate_upload_path(raw_path)
        resolved_str = str(resolved)
        if resolved_str in seen:
            continue
        seen.add(resolved_str)

        size_bytes = resolved.stat().st_size
        stored_name = resolved.name
        display_name = sanitize_filename(provided_name, provided_mime) if provided_name else stored_name
        mt = provided_mime.split(";")[0].strip().lower()
        if not mt:
            guessed, _ = mimetypes.guess_type(display_name)
            mt = guessed or "application/octet-stream"
        att_id = provided_id or secrets.token_hex(6)
        result.append(
            {
                "id": att_id,
                "filename": display_name,
                "stored_name": stored_name,
                "path": resolved_str,
                "mime_type": mt,
                "size_bytes": size_bytes,
                "kind": classify_mime(mt, display_name),
            }
        )
    return result


def compose_prompt_with_attachments(prompt: str, attachments: list[dict[str, Any]]) -> str:
    if not attachments:
        return prompt
    lines = [
        prompt.strip(),
        "",
        "[Kepler iOS Attachments]",
        "The user attached the following local files on this Mac. Use read_file on these exact paths to inspect images, PDFs, or documents before answering:",
    ]
    for att in attachments:
        size_label = format_size(int(att.get("size_bytes") or 0))
        lines.append(
            f"- {att['filename']} ({att['mime_type']}, {size_label}) | {att['path']}"
        )
    lines.append("[/Kepler iOS Attachments]")
    return "\n".join(lines)


def split_prompt_and_attachments(text: str) -> tuple[str, list[dict[str, Any]]]:
    match = ATTACHMENT_BLOCK_RE.search(text)
    if not match:
        return text.strip(), []
    clean_text = text[: match.start()].strip()
    block = match.group(1)
    attachments: list[dict[str, Any]] = []
    for raw_line in block.splitlines():
        m = ATTACHMENT_LINE_RE.match(raw_line.strip())
        if not m:
            continue
        filename, mime_type, _size_label, path_str = (g.strip() for g in m.groups())
        p = pathlib.Path(path_str)
        size_bytes = 0
        try:
            if p.exists() and p.is_file():
                size_bytes = p.stat().st_size
        except OSError:
            pass
        attachments.append(
            {
                "id": p.name[:24] or filename,
                "filename": filename,
                "stored_name": p.name,
                "path": path_str,
                "mime_type": mime_type,
                "size_bytes": size_bytes,
                "kind": classify_mime(mime_type, filename),
            }
        )
    return clean_text, attachments


def describe_tool_step(tool_name: str, tool_info: dict[str, Any] | None) -> str:
    params = (tool_info or {}).get("parameters") or {}
    if not isinstance(params, dict):
        params = {}
    name = (tool_name or "").strip()

    def short_file(val: Any) -> str:
        s = str(val or "").strip()
        return pathlib.Path(s).name if s else "file"

    if name in ("read_file", "view_file"):
        return f"Reading {short_file(params.get('Path') or params.get('AbsolutePath'))}"
    if name in ("write_file", "write_to_file"):
        return f"Writing {short_file(params.get('Path') or params.get('TargetFile'))}"
    if name in ("edit_file", "replace_file_content", "multi_replace_file_content", "sed_file"):
        return f"Editing {short_file(params.get('Path') or params.get('TargetFile'))}"
    if name == "run_command":
        summary = str(params.get("toolSummary") or "").strip()
        if summary:
            return summary
        cmd = str(params.get("CommandLine") or "").strip().replace("\n", " ")
        if cmd:
            return f"Running: {cmd[:48]}" + ("..." if len(cmd) > 48 else "")
        return "Running terminal command"
    if name == "grep_search":
        q = str(params.get("Query") or "").strip()
        return f"Searching code for '{q[:32]}'" if q else "Searching codebase"
    if name in ("find_by_name", "list_dir"):
        return "Browsing project files"
    if name == "search_web":
        q = str(params.get("query") or "").strip()
        return f"Searching web: {q[:36]}" if q else "Searching web"
    if name == "invoke_subagent":
        role = str(params.get("Role") or "").strip()
        return f"Helper agent: {role}" if role else "Running helper agent"
    if name:
        return name.replace("_", " ").capitalize()
    return "Working on Mac"


def list_projects() -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    seen: set[str] = set()

    def add_item(name: str, path: pathlib.Path, group: str) -> None:
        resolved = str(path.resolve())
        if resolved in seen:
            return
        seen.add(resolved)
        is_git = (path / ".git").exists()
        try:
            mtime = datetime.datetime.fromtimestamp(
                path.stat().st_mtime, tz=datetime.timezone.utc
            ).isoformat()
        except OSError:
            mtime = ""
        items.append(
            {
                "id": resolved,
                "name": name,
                "path": resolved,
                "group": group,
                "is_git": is_git,
                "updated_at": mtime,
            }
        )

    for group, root, expand_children in PROJECT_ROOTS:
        if not root.exists() or not root.is_dir():
            continue
        if not expand_children:
            add_item("Home (~)", root, group)
            continue
        try:
            children = sorted(
                (p for p in root.iterdir() if p.is_dir() and not p.name.startswith(".")),
                key=lambda p: p.stat().st_mtime,
                reverse=True,
            )
        except OSError:
            children = []
        for child in children:
            add_item(child.name, child, group)

    return items


def _parse_transcript_summary(conv_id: str) -> dict[str, Any]:
    transcript = AGY_DATA_DIR / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
    if not transcript.exists():
        return {"message_count": 0, "preview": "", "updated_at": "", "model": ""}
    count = 0
    preview = ""
    updated_at = ""
    model = ""
    try:
        with transcript.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                etype = entry.get("type")
                if etype in ("USER_INPUT", "PLANNER_RESPONSE"):
                    content = entry.get("content") or ""
                    if etype == "USER_INPUT":
                        content, atts = split_prompt_and_attachments(clean_user_content(content))
                        if not content and atts:
                            content = f"[{len(atts)} attachment{'s' if len(atts) != 1 else ''}]"
                    if content:
                        count += 1
                        preview = content.replace("\n", " ")[:140]
                    if entry.get("created_at"):
                        updated_at = entry["created_at"]
                    if entry.get("model"):
                        model = entry["model"]
    except OSError:
        pass
    return {
        "message_count": count,
        "preview": preview,
        "updated_at": updated_at,
        "model": model,
    }


class RunRecord:
    """Decoupled background agy turn with replayable SSE event log."""

    def __init__(
        self,
        run_id: str,
        prompt: str,
        cwd: str,
        model: str,
        mode: str,
        sandbox: bool,
        conversation_id: str = "",
        attachments: list[dict[str, Any]] | None = None,
    ) -> None:
        self.run_id = run_id
        self.display_prompt = prompt
        self.attachments: list[dict[str, Any]] = list(attachments or [])
        self.prompt = compose_prompt_with_attachments(prompt, self.attachments)
        self.cwd = cwd
        self.model = model
        self.mode = mode
        self.sandbox = sandbox
        self.conversation_id = conversation_id

        self.status = "running"  # running | completed | failed | cancelled
        self.started_monotonic = time.monotonic()
        self.created_at = datetime.datetime.now(datetime.timezone.utc).isoformat()
        self.finished_at: str | None = None
        self.duration_seconds: float = 0.0

        self.text = ""
        self.current_activity = "Starting on Mac..."
        self.steps: list[dict[str, Any]] = []
        self.error: str | None = None

        self.events: list[tuple[int, str, dict[str, Any]]] = []
        self.next_seq = 1
        self.cond = threading.Condition()
        self.proc: subprocess.Popen[str] | None = None
        self.cancel_requested = False

        if conversation_id:
            save_session_workspace(conversation_id, cwd)

    def push_event(self, event_name: str, payload: dict[str, Any]) -> int:
        with self.cond:
            seq = self.next_seq
            self.next_seq += 1
            enriched = dict(payload)
            enriched["seq"] = seq
            enriched["run_id"] = self.run_id
            enriched.setdefault("conversation_id", self.conversation_id)
            self.events.append((seq, event_name, enriched))
            self.cond.notify_all()
            return seq

    def upsert_step(
        self,
        step_index: int,
        kind: str,
        label: str,
        state: str,
        duration_seconds: float | None = None,
    ) -> dict[str, Any]:
        with self.cond:
            for step in self.steps:
                if step["index"] == step_index and step["kind"] == kind:
                    step["label"] = label or step["label"]
                    step["state"] = state
                    if duration_seconds is not None:
                        step["duration_seconds"] = round(duration_seconds, 2)
                    return dict(step)
            entry = {
                "index": step_index,
                "kind": kind,
                "label": label,
                "state": state,
                "duration_seconds": round(duration_seconds, 2) if duration_seconds is not None else None,
            }
            self.steps.append(entry)
            if len(self.steps) > 80:
                self.steps = self.steps[-80:]
            return dict(entry)

    def snapshot(self) -> dict[str, Any]:
        with self.cond:
            elapsed = (
                self.duration_seconds
                if self.status != "running" and self.duration_seconds > 0
                else round(time.monotonic() - self.started_monotonic, 2)
            )
            return {
                "run_id": self.run_id,
                "conversation_id": self.conversation_id,
                "prompt": self.display_prompt,
                "attachments": list(self.attachments),
                "status": self.status,
                "cwd": self.cwd,
                "model": self.model,
                "mode": self.mode,
                "sandbox": self.sandbox,
                "created_at": self.created_at,
                "finished_at": self.finished_at,
                "elapsed_seconds": elapsed,
                "duration_seconds": self.duration_seconds,
                "text": self.text,
                "current_activity": self.current_activity,
                "step_count": len(self.steps),
                "steps": list(self.steps[-25:]),
                "error": self.error,
                "last_seq": self.next_seq - 1,
            }

    def cancel(self) -> bool:
        with self.cond:
            if self.status != "running":
                return False
            self.cancel_requested = True
            self.current_activity = "Stopping..."
            proc = self.proc
        if proc is not None and proc.poll() is None:
            try:
                os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
            except OSError:
                try:
                    proc.terminate()
                except OSError:
                    pass
        return True


class RunManager:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._runs: dict[str, RunRecord] = {}

    def start_run(
        self,
        prompt: str,
        cwd: str,
        model: str,
        mode: str,
        sandbox: bool,
        conversation_id: str = "",
        attachments: list[dict[str, Any]] | None = None,
    ) -> RunRecord:
        run_id = str(uuid.uuid4())
        rec = RunRecord(
            run_id=run_id,
            prompt=prompt,
            cwd=cwd,
            model=model,
            mode=mode,
            sandbox=sandbox,
            conversation_id=conversation_id,
            attachments=attachments,
        )
        with self._lock:
            self._prune_locked()
            self._runs[run_id] = rec

        rec.push_event(
            "run",
            {
                "cwd": cwd,
                "model": model,
                "mode": mode,
                "sandbox": sandbox,
                "conversation_id": conversation_id,
                "activity": rec.current_activity,
            },
        )
        worker = threading.Thread(target=self._run_worker, args=(rec,), daemon=True)
        worker.start()
        return rec

    def get(self, run_id: str) -> RunRecord | None:
        with self._lock:
            return self._runs.get(run_id)

    def list_runs(self, limit: int = 30) -> list[dict[str, Any]]:
        with self._lock:
            self._prune_locked()
            ordered = sorted(
                self._runs.values(),
                key=lambda r: r.created_at,
                reverse=True,
            )
            return [r.snapshot() for r in ordered[:limit]]

    def active_count(self) -> int:
        with self._lock:
            return sum(1 for r in self._runs.values() if r.status == "running")

    def active_run_by_conversation(self) -> dict[str, str]:
        mapping: dict[str, str] = {}
        with self._lock:
            for r in self._runs.values():
                if r.status == "running" and r.conversation_id:
                    mapping[r.conversation_id] = r.run_id
        return mapping

    def shutdown_all(self) -> None:
        with self._lock:
            runs = list(self._runs.values())
        for r in runs:
            if r.status == "running":
                r.cancel()

    def _prune_locked(self) -> None:
        if len(self._runs) <= 50:
            return
        finished = sorted(
            (r for r in self._runs.values() if r.status != "running"),
            key=lambda r: r.created_at,
        )
        while len(self._runs) > 50 and finished:
            old = finished.pop(0)
            self._runs.pop(old.run_id, None)

    def _build_command(self, rec: RunRecord) -> list[str]:
        cmd = [
            AGY_BIN,
            "-p",
            rec.prompt,
            "--model",
            rec.model,
            "--output-format",
            "stream-json",
            "--print-timeout",
            "15m",
        ]
        if rec.mode in ("plan", "accept-edits"):
            cmd.extend(["--mode", rec.mode])
        if rec.sandbox:
            cmd.append("--sandbox")
        if rec.attachments:
            cmd.extend(["--add-dir", str(UPLOADS_DIR.resolve())])
        if rec.conversation_id:
            cmd.extend(["-r", rec.conversation_id])
        return cmd

    def _run_worker(self, rec: RunRecord) -> None:
        cmd = self._build_command(rec)
        env = os.environ.copy()
        env["PATH"] = f"/opt/homebrew/bin:/usr/local/bin:{HOME_DIR}/.local/bin:" + env.get(
            "PATH", "/usr/bin:/bin"
        )

        stderr_chunks: list[str] = []
        saw_result = False

        try:
            proc = subprocess.Popen(
                cmd,
                cwd=rec.cwd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
                env=env,
                start_new_session=True,
            )
            with rec.cond:
                rec.proc = proc

            def drain_stderr() -> None:
                if proc.stderr is None:
                    return
                for err_line in proc.stderr:
                    stderr_chunks.append(err_line)

            err_thread = threading.Thread(target=drain_stderr, daemon=True)
            err_thread.start()

            assert proc.stdout is not None
            for raw_line in proc.stdout:
                line = raw_line.strip()
                if not line:
                    continue
                try:
                    evt = json.loads(line)
                except json.JSONDecodeError:
                    continue

                etype = evt.get("event")
                cid = evt.get("conversation_id")
                if cid:
                    with rec.cond:
                        rec.conversation_id = cid
                    save_session_workspace(cid, rec.cwd)

                if etype == "init":
                    init_obj = evt.get("init") or {}
                    init_cwd = init_obj.get("cwd") or rec.cwd
                    if rec.conversation_id and init_cwd:
                        save_session_workspace(rec.conversation_id, init_cwd)
                    with rec.cond:
                        rec.current_activity = "Connected to Kepler"
                    rec.push_event(
                        "init",
                        {
                            "conversation_id": rec.conversation_id,
                            "model": init_obj.get("model", rec.model),
                            "cwd": init_cwd,
                        },
                    )

                elif etype == "step_update":
                    su = evt.get("step_update") or {}
                    if su.get("conversation_id"):
                        with rec.cond:
                            rec.conversation_id = su["conversation_id"]
                        save_session_workspace(rec.conversation_id, rec.cwd)

                    step_index = int(su.get("step_index") or 0)
                    step_type = str(su.get("step_type") or "")
                    step_type_lower = step_type.lower()
                    state = str(su.get("state") or "")
                    delta = str(su.get("text_delta") or "")
                    tool_name = str(su.get("tool_name") or "")
                    tool_info = su.get("tool_info") if isinstance(su.get("tool_info"), dict) else None
                    dur = su.get("duration_seconds")

                    if delta and step_type_lower not in (
                        "user_input",
                        "thinking",
                        "thought",
                        "reasoning",
                    ):
                        with rec.cond:
                            rec.text += delta
                            rec.current_activity = "Streaming reply..."
                        rec.push_event(
                            "delta",
                            {
                                "conversation_id": rec.conversation_id,
                                "text": delta,
                                "step_type": step_type,
                                "state": state,
                            },
                        )
                    elif step_type_lower == "tool" or tool_name:
                        label = describe_tool_step(tool_name, tool_info)
                        step_entry = rec.upsert_step(
                            step_index=step_index,
                            kind="tool",
                            label=label,
                            state=state or "ACTIVE",
                            duration_seconds=float(dur) if dur is not None else None,
                        )
                        with rec.cond:
                            rec.current_activity = label if state != "DONE" else f"Done: {label}"
                        rec.push_event(
                            "activity",
                            {
                                "conversation_id": rec.conversation_id,
                                "step": step_entry,
                                "activity": rec.current_activity,
                            },
                        )
                    elif step_type_lower in ("thinking", "thought", "reasoning"):
                        with rec.cond:
                            rec.current_activity = "Reasoning..."
                        rec.push_event(
                            "status",
                            {
                                "conversation_id": rec.conversation_id,
                                "step_type": "thinking",
                                "state": state,
                                "activity": "Reasoning...",
                            },
                        )
                    elif step_type and step_type_lower != "user_input":
                        activity_label = (
                            "Drafting response..."
                            if step_type_lower == "agent_response"
                            else step_type.replace("_", " ").capitalize() + "..."
                        )
                        with rec.cond:
                            rec.current_activity = activity_label
                        rec.push_event(
                            "status",
                            {
                                "conversation_id": rec.conversation_id,
                                "step_type": step_type,
                                "state": state,
                                "activity": activity_label,
                            },
                        )

                elif etype == "result":
                    saw_result = True
                    res = evt.get("result") or {}
                    if res.get("conversation_id"):
                        with rec.cond:
                            rec.conversation_id = res["conversation_id"]
                        save_session_workspace(rec.conversation_id, rec.cwd)
                    final_text = str(res.get("response") or "")
                    turn_elapsed = round(time.monotonic() - rec.started_monotonic, 2)
                    with rec.cond:
                        if final_text:
                            rec.text = final_text
                        rec.duration_seconds = turn_elapsed
                        rec.current_activity = "Completed"
                    rec.push_event(
                        "result",
                        {
                            "conversation_id": rec.conversation_id,
                            "status": res.get("status", "SUCCESS"),
                            "response": final_text,
                            "duration_seconds": rec.duration_seconds,
                        },
                    )

            proc.wait(timeout=15)
            err_thread.join(timeout=2)

            with rec.cond:
                rec.finished_at = datetime.datetime.now(datetime.timezone.utc).isoformat()
                if rec.duration_seconds <= 0:
                    rec.duration_seconds = round(time.monotonic() - rec.started_monotonic, 2)
                if rec.cancel_requested:
                    rec.status = "cancelled"
                    rec.current_activity = "Cancelled"
                elif proc.returncode != 0 and not saw_result:
                    rec.status = "failed"
                    raw_err = "".join(stderr_chunks).strip()
                    # Strip benign CLI warnings if there's more detail
                    err_lines = [
                        l for l in raw_err.splitlines()
                        if not l.startswith("warning:")
                    ]
                    rec.error = ("\n".join(err_lines).strip() or raw_err or f"agy exited with code {proc.returncode}")[:800]
                    rec.current_activity = "Failed"
                else:
                    rec.status = "completed"
                    rec.current_activity = "Completed"

            if rec.status == "failed" and rec.error:
                rec.push_event("error", {"error": rec.error})
            elif rec.status == "cancelled":
                rec.push_event("error", {"error": "Run cancelled."})

        except Exception as exc:
            with rec.cond:
                rec.status = "failed"
                rec.error = str(exc)
                rec.finished_at = datetime.datetime.now(datetime.timezone.utc).isoformat()
                rec.duration_seconds = round(time.monotonic() - rec.started_monotonic, 2)
                rec.current_activity = "Failed"
            rec.push_event("error", {"error": str(exc)})
        finally:
            proc = rec.proc
            if proc is not None:
                if proc.poll() is None:
                    try:
                        os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
                    except OSError:
                        try:
                            proc.terminate()
                        except OSError:
                            pass
                for pipe in (proc.stdout, proc.stderr):
                    if pipe is not None:
                        try:
                            pipe.close()
                        except OSError:
                            pass
            rec.push_event("done", {"status": rec.status})


RUN_MANAGER = RunManager()
atexit.register(RUN_MANAGER.shutdown_all)


def list_sessions() -> list[dict[str, Any]]:
    sessions_by_id: dict[str, dict[str, Any]] = {}
    saved_workspaces = load_session_workspaces()
    active_by_conv = RUN_MANAGER.active_run_by_conversation()

    # 1. Query `agy conversations list` for authoritative titles and statuses
    try:
        proc = subprocess.run(
            [AGY_BIN, "conversations", "list"],
            capture_output=True,
            text=True,
            timeout=10,
            cwd=str(HOME_DIR),
        )
        if proc.returncode == 0:
            for raw_line in proc.stdout.splitlines():
                m = AGY_CONV_LINE_RE.match(raw_line.strip())
                if not m:
                    continue
                cid, size_str, modified_str, status, title = m.groups()
                sessions_by_id[cid] = {
                    "id": cid,
                    "title": title.strip() or f"Session {cid[:8]}",
                    "status": status.strip(),
                    "size": size_str.strip(),
                    "modified": modified_str.strip(),
                }
    except (OSError, subprocess.SubprocessError):
        pass

    # 2. Enrich with transcript metadata and pick up any brain dirs not listed
    brain_dir = AGY_DATA_DIR / "brain"
    if brain_dir.exists():
        for child in brain_dir.iterdir():
            if not child.is_dir():
                continue
            cid = child.name
            if not UUID_RE.match(cid):
                continue
            summary = _parse_transcript_summary(cid)
            if cid not in sessions_by_id:
                try:
                    mtime = datetime.datetime.fromtimestamp(child.stat().st_mtime).strftime(
                        "%Y-%m-%d %H:%M"
                    )
                except OSError:
                    mtime = ""
                sessions_by_id[cid] = {
                    "id": cid,
                    "title": summary["preview"][:64] or f"Session {cid[:8]}",
                    "status": "idle",
                    "size": "",
                    "modified": mtime,
                }
            sessions_by_id[cid].update(summary)

    for cid, item in sessions_by_id.items():
        item["workspace"] = saved_workspaces.get(cid, str(HOME_DIR))
        if cid in active_by_conv:
            item["active_run_id"] = active_by_conv[cid]
            item["status"] = "running"

    sessions = list(sessions_by_id.values())
    sessions.sort(key=lambda s: (s.get("updated_at") or s.get("modified") or ""), reverse=True)
    return sessions


def read_session_messages(conv_id: str, limit: int = 200) -> list[dict[str, Any]]:
    if not UUID_RE.match(conv_id):
        raise ValueError("Invalid conversation ID.")
    logs_dir = AGY_DATA_DIR / "brain" / conv_id / ".system_generated" / "logs"
    full_transcript = logs_dir / "transcript_full.jsonl"
    compact_transcript = logs_dir / "transcript.jsonl"
    transcript = full_transcript if full_transcript.exists() else compact_transcript
    if not transcript.exists():
        return []

    messages: list[dict[str, Any]] = []
    with transcript.open("r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue
            etype = entry.get("type")
            step_index = entry.get("step_index", len(messages))
            created_at = entry.get("created_at") or ""

            if etype == "USER_INPUT":
                raw_text = clean_user_content(entry.get("content") or "")
                text, attachments = split_prompt_and_attachments(raw_text)
                if not text and not attachments:
                    continue
                msg_obj: dict[str, Any] = {
                    "id": f"{conv_id}-{step_index}-u",
                    "role": "user",
                    "content": text,
                    "created_at": created_at,
                    "model": "",
                }
                if attachments:
                    msg_obj["attachments"] = attachments
                messages.append(msg_obj)
            elif etype == "PLANNER_RESPONSE":
                text = (entry.get("content") or "").strip()
                if not text:
                    continue
                messages.append(
                    {
                        "id": f"{conv_id}-{step_index}-a",
                        "role": "assistant",
                        "content": text,
                        "created_at": created_at,
                        "model": entry.get("model") or "",
                    }
                )

    if limit > 0 and len(messages) > limit:
        return messages[-limit:]
    return messages


def format_sse(event_name: str, payload: dict[str, Any]) -> bytes:
    data = json.dumps(payload, ensure_ascii=False)
    return f"event: {event_name}\ndata: {data}\n\n".encode("utf-8")


class KeplerBridgeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    expected_token: str = ""

    def log_message(self, fmt: str, *args: Any) -> None:
        ts = datetime.datetime.now().strftime("%H:%M:%S")
        sys.stderr.write(f"[{ts}] {self.address_string()} {fmt % args}\n")

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _check_auth(self) -> bool:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "Missing Bearer token"})
            return False
        provided = header[7:].strip()
        if not provided or not hmac.compare_digest(provided, self.expected_token):
            self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "Invalid Bearer token"})
            return False
        return True

    def _read_json_body(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0 or length > 2_000_000:
            raise ValueError("Invalid request body size.")
        raw = self.rfile.read(length)
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("Expected JSON object.")
        return data

    def _parse_run_params(
        self, body: dict[str, Any]
    ) -> tuple[str, pathlib.Path, str, str, str, bool, list[dict[str, Any]]]:
        attachments = validate_attachment_items(body.get("attachments"))
        prompt = str(body.get("prompt") or "").strip()
        if not prompt:
            if attachments:
                prompt = (
                    "Please inspect the attached file."
                    if len(attachments) == 1
                    else "Please inspect the attached files."
                )
            else:
                raise ValueError("Prompt or at least one attachment is required")
        workspace = validate_workspace_path(body.get("cwd") or body.get("workspace"))
        conv_id = body.get("conversation_id")
        resolved_conv = ""
        if conv_id is not None:
            resolved_conv = str(conv_id).strip()
            if resolved_conv and not UUID_RE.match(resolved_conv):
                raise ValueError("Invalid conversation_id")
        model = str(body.get("model") or AVAILABLE_MODELS[0]).strip()
        if model not in AVAILABLE_MODELS:
            model = AVAILABLE_MODELS[0]
        mode = str(body.get("mode") or "standard").strip().lower()
        if mode not in AVAILABLE_MODES:
            mode = "standard"
        use_sandbox = bool(body.get("sandbox", True))
        return prompt, workspace, resolved_conv, model, mode, use_sandbox, attachments

    def _stream_run_events(self, rec: RunRecord, after_seq: int = 0) -> None:
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()

        def write_raw(chunk: bytes) -> bool:
            try:
                self.wfile.write(chunk)
                self.wfile.flush()
                return True
            except (BrokenPipeError, ConnectionResetError, OSError):
                return False

        cursor = after_seq
        while True:
            pending: list[tuple[int, str, dict[str, Any]]] = []
            is_running = True
            with rec.cond:
                pending = [e for e in rec.events if e[0] > cursor]
                is_running = rec.status == "running"
                if not pending and is_running:
                    rec.cond.wait(timeout=8.0)
                    pending = [e for e in rec.events if e[0] > cursor]
                    is_running = rec.status == "running"

            if pending:
                for seq, ev_name, payload in pending:
                    if not write_raw(format_sse(ev_name, payload)):
                        return
                    cursor = seq
                    if ev_name == "done":
                        return
            elif not is_running:
                return
            else:
                if not write_raw(b": keepalive\n\n"):
                    return

    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        qs = urllib.parse.parse_qs(parsed.query)

        if path == "/healthz":
            self._send_json(
                HTTPStatus.OK,
                {
                    "ok": True,
                    "service": "kepler-ios-bridge",
                    "version": BRIDGE_VERSION,
                    "host": os.uname().nodename,
                    "home_dir": str(HOME_DIR),
                    "models": AVAILABLE_MODELS,
                    "default_model": AVAILABLE_MODELS[0],
                    "modes": AVAILABLE_MODES,
                    "default_mode": "standard",
                    "active_runs": RUN_MANAGER.active_count(),
                    "uploads": True,
                    "max_upload_bytes": MAX_UPLOAD_BYTES,
                    "time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                },
            )
            return

        if not self._check_auth():
            return

        if path == "/api/projects":
            self._send_json(HTTPStatus.OK, {"projects": list_projects()})
            return

        if path == "/api/sessions":
            self._send_json(HTTPStatus.OK, {"sessions": list_sessions()})
            return

        m_msgs = re.fullmatch(r"/api/sessions/([0-9a-f-]{36})/messages", path)
        if m_msgs:
            conv_id = m_msgs.group(1)
            try:
                limit = int((qs.get("limit") or ["200"])[0])
            except ValueError:
                limit = 200
            try:
                msgs = read_session_messages(conv_id, limit=limit)
                active_map = RUN_MANAGER.active_run_by_conversation()
                active_run_id = active_map.get(conv_id)
                if active_run_id:
                    rec = RUN_MANAGER.get(active_run_id)
                    if rec is not None and (rec.display_prompt or rec.attachments):
                        last_user = next((m for m in reversed(msgs) if m.get("role") == "user"), None)
                        if last_user is None or last_user.get("content") != rec.display_prompt:
                            active_msg: dict[str, Any] = {
                                "id": f"{active_run_id}-u",
                                "role": "user",
                                "content": rec.display_prompt,
                                "created_at": rec.created_at,
                                "model": "",
                            }
                            if rec.attachments:
                                active_msg["attachments"] = list(rec.attachments)
                            msgs.append(active_msg)
                saved_ws = load_session_workspaces().get(conv_id, str(HOME_DIR))
                self._send_json(
                    HTTPStatus.OK,
                    {
                        "conversation_id": conv_id,
                        "workspace": saved_ws,
                        "active_run_id": active_run_id,
                        "messages": msgs,
                    },
                )
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            return

        if path == "/api/runs":
            self._send_json(HTTPStatus.OK, {"runs": RUN_MANAGER.list_runs()})
            return

        m_run = re.fullmatch(r"/api/runs/([0-9a-f-]{36})", path)
        if m_run:
            rec = RUN_MANAGER.get(m_run.group(1))
            if rec is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Run not found"})
                return
            self._send_json(HTTPStatus.OK, rec.snapshot())
            return

        m_events = re.fullmatch(r"/api/runs/([0-9a-f-]{36})/events", path)
        if m_events:
            rec = RUN_MANAGER.get(m_events.group(1))
            if rec is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Run not found"})
                return
            try:
                after = int((qs.get("after") or ["0"])[0])
            except ValueError:
                after = 0
            self._stream_run_events(rec, after_seq=after)
            return

        m_upload = re.fullmatch(r"/api/uploads/([^/]+)", path)
        if m_upload:
            stored_name = urllib.parse.unquote(m_upload.group(1))
            try:
                uploads_root = UPLOADS_DIR.resolve()
                target = validate_upload_path(str(uploads_root / stored_name))
                raw = target.read_bytes()
            except ValueError:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Upload not found"})
                return
            except OSError as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})
                return
            guessed_mime, _ = mimetypes.guess_type(target.name)
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", guessed_mime or "application/octet-stream")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "private, max-age=3600")
            self.end_headers()
            self.wfile.write(raw)
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"

        if not self._check_auth():
            return

        if path == "/api/uploads":
            try:
                length = int(self.headers.get("Content-Length") or "0")
            except ValueError:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid Content-Length."})
                return
            if length <= 0:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Empty upload body."})
                return
            if length > MAX_UPLOAD_BYTES:
                self._send_json(
                    HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                    {"error": f"File exceeds {MAX_UPLOAD_BYTES // (1024 * 1024)} MB upload limit."},
                )
                return
            raw = self.rfile.read(length)
            raw_filename = self.headers.get("X-Filename") or "attachment"
            content_type = self.headers.get("Content-Type") or "application/octet-stream"
            try:
                meta = save_upload(raw, raw_filename, content_type)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
                return
            except OSError as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})
                return
            self._send_json(HTTPStatus.CREATED, meta)
            return

        if path == "/api/runs":
            try:
                body = self._read_json_body()
                prompt, workspace, conv_id, model, mode, use_sandbox, attachments = self._parse_run_params(body)
            except (ValueError, json.JSONDecodeError) as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
                return
            rec = RUN_MANAGER.start_run(
                prompt=prompt,
                cwd=str(workspace),
                model=model,
                mode=mode,
                sandbox=use_sandbox,
                conversation_id=conv_id,
                attachments=attachments,
            )
            self._send_json(HTTPStatus.CREATED, rec.snapshot())
            return

        if path == "/api/chat/stream":
            try:
                body = self._read_json_body()
                prompt, workspace, conv_id, model, mode, use_sandbox, attachments = self._parse_run_params(body)
            except (ValueError, json.JSONDecodeError) as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
                return
            rec = RUN_MANAGER.start_run(
                prompt=prompt,
                cwd=str(workspace),
                model=model,
                mode=mode,
                sandbox=use_sandbox,
                conversation_id=conv_id,
                attachments=attachments,
            )
            self._stream_run_events(rec, after_seq=0)
            return

        m_cancel = re.fullmatch(r"/api/(?:runs|chat/cancel)/([0-9a-f-]{36})(?:/cancel)?", path)
        if m_cancel and ("cancel" in path):
            run_id = m_cancel.group(1)
            rec = RUN_MANAGER.get(run_id)
            if rec is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Run not found"})
                return
            cancelled = rec.cancel()
            self._send_json(HTTPStatus.OK, {"ok": True, "cancelled": cancelled, "run_id": run_id})
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})


def run_server() -> None:
    token = ensure_token()
    KeplerBridgeHandler.expected_token = token
    server = ThreadingHTTPServer((HOST, PORT), KeplerBridgeHandler)

    def handle_signal(signum: int, _frame: Any) -> None:
        RUN_MANAGER.shutdown_all()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    sys.stderr.write(
        f"Kepler iOS Bridge v{BRIDGE_VERSION} listening on http://{HOST}:{PORT} (token file: {TOKEN_FILE})\n"
    )
    try:
        server.serve_forever()
    finally:
        RUN_MANAGER.shutdown_all()
        server.server_close()


if __name__ == "__main__":
    run_server()
