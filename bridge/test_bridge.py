#!/usr/bin/env python3
"""Unit and integration tests for the Kepler iOS Bridge v2.0."""

from __future__ import annotations

import json
import os
import pathlib
import stat
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

import server


class BridgeTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmpdir.name)
        (self.root / "Projects" / "demo-app").mkdir(parents=True)
        (self.root / "Projects" / "demo-app" / ".git").mkdir()
        (self.root / "Agents" / "kepler").mkdir(parents=True)

        self.conv_id = "11111111-2222-3333-4444-555555555555"
        log_dir = self.root / ".gemini" / "antigravity-cli" / "brain" / self.conv_id / ".system_generated" / "logs"
        log_dir.mkdir(parents=True)
        transcript = log_dir / "transcript.jsonl"
        transcript.write_text(
            json.dumps(
                {
                    "step_index": 0,
                    "type": "USER_INPUT",
                    "created_at": "2026-11-28T20:00:00Z",
                    "content": "<USER_REQUEST>\nHello Kepler!\n</USER_REQUEST>\n<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>",
                }
            )
            + "\n"
            + json.dumps(
                {
                    "step_index": 1,
                    "type": "PLANNER_RESPONSE",
                    "created_at": "2026-11-28T20:00:02Z",
                    "model": "gemini-4-neon-high",
                    "content": "Hi there, ready to build.",
                }
            )
            + "\n",
            encoding="utf-8",
        )

        # Create a fake `agy` script for decoupled run engine tests
        self.fake_agy = self.root / "fake_agy.py"
        self.fake_agy.write_text(
            f"""#!{sys.executable}
import json, sys, time
if len(sys.argv) >= 3 and sys.argv[1] == "conversations" and sys.argv[2] == "list":
    sys.exit(0)
conv = "{self.conv_id}"
events = [
    {{"event": "init", "conversation_id": conv, "init": {{"model": "Gemini 4 Neon (High)", "cwd": "{str(self.root / 'Projects' / 'demo-app')}"}}}},
    {{"event": "step_update", "step_update": {{"conversation_id": conv, "step_index": 1, "state": "ACTIVE", "step_type": "tool", "tool_name": "read_file", "tool_info": {{"parameters": {{"Path": "/tmp/ChatView.swift"}}}}}}}},
    {{"event": "step_update", "step_update": {{"conversation_id": conv, "step_index": 1, "state": "DONE", "step_type": "tool", "tool_name": "read_file", "duration_seconds": 0.12, "tool_info": {{"parameters": {{"Path": "/tmp/ChatView.swift"}}}}}}}},
    {{"event": "step_update", "step_update": {{"conversation_id": conv, "step_index": 2, "state": "ACTIVE", "step_type": "thinking", "text_delta": "internal thought should not leak"}}}},
    {{"event": "step_update", "step_update": {{"conversation_id": conv, "step_index": 3, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "Hello "}}}},
    {{"event": "step_update", "step_update": {{"conversation_id": conv, "step_index": 3, "state": "DONE", "step_type": "agent_response", "text_delta": "world!"}}}},
    {{"event": "result", "result": {{"conversation_id": conv, "status": "SUCCESS", "response": "Hello world!", "duration_seconds": 0.42}}}},
]
for e in events:
    print(json.dumps(e), flush=True)
    time.sleep(0.02)
""",
            encoding="utf-8",
        )
        os.chmod(self.fake_agy, os.stat(self.fake_agy).st_mode | stat.S_IXUSR)

        self.orig_home = server.HOME_DIR
        self.orig_data = server.AGY_DATA_DIR
        self.orig_roots = server.PROJECT_ROOTS
        self.orig_bin = server.AGY_BIN
        self.orig_ws = server.WORKSPACES_FILE
        self.orig_uploads = server.UPLOADS_DIR
        self.orig_mgr = server.RUN_MANAGER

        server.HOME_DIR = self.root.resolve()
        server.AGY_DATA_DIR = self.root / ".gemini" / "antigravity-cli"
        server.WORKSPACES_FILE = self.root / "session_workspaces.json"
        server.UPLOADS_DIR = self.root / "uploads"
        server.PROJECT_ROOTS = [
            ("Home", server.HOME_DIR, False),
            ("Projects", server.HOME_DIR / "Projects", True),
            ("Agents", server.HOME_DIR / "Agents", True),
        ]
        server.AGY_BIN = str(self.fake_agy)
        server.RUN_MANAGER = server.RunManager()
        server.KeplerBridgeHandler.expected_token = "test-secret-token"

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.KeplerBridgeHandler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        server.RUN_MANAGER.shutdown_all()
        self.httpd.shutdown()
        self.httpd.server_close()
        server.HOME_DIR = self.orig_home
        server.AGY_DATA_DIR = self.orig_data
        server.PROJECT_ROOTS = self.orig_roots
        server.AGY_BIN = self.orig_bin
        server.WORKSPACES_FILE = self.orig_ws
        server.UPLOADS_DIR = self.orig_uploads
        server.RUN_MANAGER = self.orig_mgr
        self.tmpdir.cleanup()

    def _opener(self) -> urllib.request.OpenerDirector:
        return urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def _get(self, path: str, token: str | None = "test-secret-token") -> dict:
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}")
        if token is not None:
            req.add_header("Authorization", f"Bearer {token}")
        with self._opener().open(req, timeout=5) as resp:
            return json.loads(resp.read().decode("utf-8"))

    def _post(self, path: str, payload: dict, token: str | None = "test-secret-token") -> dict:
        body = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=body,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        if token is not None:
            req.add_header("Authorization", f"Bearer {token}")
        with self._opener().open(req, timeout=5) as resp:
            return json.loads(resp.read().decode("utf-8"))

    def test_healthz_open(self) -> None:
        data = self._get("/healthz", token=None)
        self.assertTrue(data["ok"])
        self.assertEqual(data["service"], "kepler-ios-bridge")
        self.assertEqual(data["version"], "2.1")
        self.assertTrue(data["uploads"])
        self.assertIn("standard", data["modes"])

    def test_auth_required(self) -> None:
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self._get("/api/projects", token=None)
        self.assertEqual(ctx.exception.code, 401)

    def test_projects_list_and_traversal_block(self) -> None:
        data = self._get("/api/projects")
        names = [p["name"] for p in data["projects"]]
        self.assertIn("demo-app", names)
        self.assertIn("kepler", names)
        with self.assertRaises(ValueError):
            server.validate_workspace_path("/etc")

    def test_sessions_and_clean_transcript(self) -> None:
        sessions = self._get("/api/sessions")["sessions"]
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0]["id"], self.conv_id)

        msgs = self._get(f"/api/sessions/{self.conv_id}/messages")["messages"]
        self.assertEqual(len(msgs), 2)
        self.assertEqual(msgs[0]["role"], "user")
        self.assertEqual(msgs[0]["content"], "Hello Kepler!")
        self.assertEqual(msgs[1]["role"], "assistant")
        self.assertEqual(msgs[1]["content"], "Hi there, ready to build.")

    def test_decoupled_run_and_resumable_sse_replay(self) -> None:
        demo_cwd = str((self.root / "Projects" / "demo-app").resolve())
        created = self._post(
            "/api/runs",
            {
                "prompt": "Check ChatView",
                "cwd": demo_cwd,
                "model": "Gemini 4 Neon (High)",
                "mode": "standard",
                "sandbox": True,
            },
        )
        run_id = created["run_id"]
        self.assertTrue(run_id)

        # Wait for fake agy to finish in background
        deadline = time.time() + 5
        snap = created
        while time.time() < deadline and snap["status"] == "running":
            time.sleep(0.05)
            snap = self._get(f"/api/runs/{run_id}")

        self.assertEqual(snap["status"], "completed")
        self.assertEqual(snap["prompt"], "Check ChatView")
        self.assertEqual(snap["text"], "Hello world!")
        self.assertNotIn("internal thought", snap["text"])
        self.assertEqual(snap["conversation_id"], self.conv_id)
        self.assertEqual(len(snap["steps"]), 1)
        self.assertEqual(snap["steps"][0]["label"], "Reading ChatView.swift")

        # Verify resumable SSE replay from after=2 returns only later events
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/api/runs/{run_id}/events?after=2",
            headers={"Authorization": "Bearer test-secret-token"},
        )
        replayed = []
        with self._opener().open(req, timeout=5) as resp:
            cur_ev = None
            for raw in resp:
                line = raw.decode("utf-8").rstrip("\r\n")
                if line.startswith("event: "):
                    cur_ev = line[7:]
                elif line.startswith("data: "):
                    obj = json.loads(line[6:])
                    replayed.append((cur_ev, obj["seq"], obj))
        self.assertTrue(all(seq > 2 for _, seq, _ in replayed))
        ev_names = [ev for ev, _, _ in replayed]
        self.assertIn("delta", ev_names)
        self.assertIn("result", ev_names)
        self.assertIn("done", ev_names)

        # Verify workspace was persisted for the conversation
        ws_map = server.load_session_workspaces()
        self.assertEqual(ws_map.get(self.conv_id), demo_cwd)

    def test_upload_and_attachment_run_flow(self) -> None:
        sample_png = b"\x89PNG\r\n\x1a\n" + b"\x00" * 64
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/api/uploads",
            data=sample_png,
            headers={
                "Authorization": "Bearer test-secret-token",
                "Content-Type": "image/png",
                "X-Filename": "../Sample Receipt.png",
            },
            method="POST",
        )
        with self._opener().open(req, timeout=5) as resp:
            self.assertEqual(resp.status, 201)
            meta = json.loads(resp.read().decode("utf-8"))

        self.assertEqual(meta["kind"], "image")
        self.assertEqual(meta["mime_type"], "image/png")
        self.assertEqual(meta["size_bytes"], len(sample_png))
        self.assertEqual(meta["filename"], "Sample_Receipt.png")
        self.assertTrue(pathlib.Path(meta["path"]).is_file())

        # Verify GET /api/uploads/<stored_name> returns exact bytes with auth
        get_req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/api/uploads/{meta['stored_name']}",
            headers={"Authorization": "Bearer test-secret-token"},
        )
        with self._opener().open(get_req, timeout=5) as resp:
            self.assertEqual(resp.read(), sample_png)

        # Verify traversal outside uploads dir is blocked in /api/runs
        demo_cwd = str((self.root / "Projects" / "demo-app").resolve())
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self._post(
                "/api/runs",
                {
                    "prompt": "Read secret",
                    "cwd": demo_cwd,
                    "attachments": [{"path": "/etc/hosts"}],
                },
            )
        self.assertEqual(ctx.exception.code, 400)

        # Verify attachment-only run (blank prompt) succeeds and passes --add-dir
        created = self._post(
            "/api/runs",
            {
                "prompt": "",
                "cwd": demo_cwd,
                "model": "Gemini 4 Neon (High)",
                "mode": "standard",
                "sandbox": True,
                "attachments": [meta],
            },
        )
        self.assertEqual(created["prompt"], "Please inspect the attached file.")
        self.assertEqual(len(created["attachments"]), 1)
        rec = server.RUN_MANAGER.get(created["run_id"])
        assert rec is not None
        cmd = server.RUN_MANAGER._build_command(rec)
        self.assertIn("--add-dir", cmd)
        self.assertIn(str(server.UPLOADS_DIR.resolve()), cmd)
        self.assertIn("[Kepler iOS Attachments]", rec.prompt)

        # Verify split_prompt_and_attachments round-trips cleanly for transcript display
        clean_text, parsed_atts = server.split_prompt_and_attachments(rec.prompt)
        self.assertEqual(clean_text, "Please inspect the attached file.")
        self.assertEqual(len(parsed_atts), 1)
        self.assertEqual(parsed_atts[0]["filename"], "Sample_Receipt.png")
        self.assertEqual(parsed_atts[0]["kind"], "image")

        # Wait briefly for fake agy thread to finish cleanly before tearDown
        deadline = time.time() + 5
        while time.time() < deadline and rec.status == "running":
            time.sleep(0.05)


if __name__ == "__main__":
    unittest.main()
