"""A stateless MCP client for the local server's Streamable HTTP endpoint."""

from __future__ import annotations

import json
import os
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

SECRET_VARIABLES = ("ANTHROPIC_API_KEY", "OPENAI_API_KEY")
PROTOCOL_VERSION = "2025-11-25"
STARTUP_SECONDS = 60


class LocalServer:
    """Runs the aviation-mcp binary against one database URL with one result presenter."""

    def __init__(self, binary: Path, database_url: str, presenter: str, port: int) -> None:
        self.url = f"http://127.0.0.1:{port}/mcp"
        self._ids = iter(range(1, 1_000_000))
        env = {
            **{
                k: v
                for k, v in os.environ.items()
                if k not in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY")
            },
            "APP_ROLE": "serve",
            "DATABASE_URL": database_url,
            "RESULT_PRESENTER": presenter,
            "AVIATION_GROUPS": "airports,navigation,airspace,procedures,obstacles,status",
            "PUBLIC_RATE_PER_MINUTE": "100000",
            "PUBLIC_RATE_BURST": "10000",
            "PUBLIC_CONCURRENCY": "100",
            "GLOBAL_RATE_PER_MINUTE": "100000",
            "GLOBAL_RATE_BURST": "10000",
            "MCP_TIMEOUT_SECONDS": "60",
        }
        self._process = subprocess.Popen(
            [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(port)],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self._wait_until_ready()

    def _wait_until_ready(self) -> None:
        deadline = time.monotonic() + STARTUP_SECONDS
        while time.monotonic() < deadline:
            if self._process.poll() is not None:
                raise RuntimeError("the local server exited during startup")
            try:
                self.rpc("tools/list")
                return
            except (urllib.error.URLError, ConnectionError, RuntimeError):
                time.sleep(0.5)
        raise RuntimeError("the local server did not become ready")

    def rpc(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        body = {"jsonrpc": "2.0", "id": next(self._ids), "method": method, "params": params or {}}
        request = urllib.request.Request(
            self.url,
            data=json.dumps(body).encode(),
            headers={
                "Content-Type": "application/json",
                "Accept": "application/json, text/event-stream",
                "MCP-Protocol-Version": PROTOCOL_VERSION,
            },
            method="POST",
        )
        with urllib.request.urlopen(request, timeout=90) as response:
            reply = _decode(response.read().decode(), response.headers.get("Content-Type", ""))
        if "error" in reply:
            raise RuntimeError(f"{method}: {reply['error'].get('message', 'error')}")
        return reply["result"]

    def tools(self) -> list[dict[str, Any]]:
        return self.rpc("tools/list")["tools"]

    def call(self, name: str, arguments: dict[str, Any]) -> str:
        """The text content a client would show the model for a tool call."""
        result = self.rpc("tools/call", {"name": name, "arguments": arguments})
        return "\n".join(c["text"] for c in result.get("content", []) if c.get("type") == "text")

    def close(self) -> None:
        self._process.terminate()
        try:
            self._process.wait(timeout=15)
        except subprocess.TimeoutExpired:
            self._process.kill()


def _decode(text: str, content_type: str) -> dict[str, Any]:
    if "text/event-stream" not in content_type:
        return json.loads(text)
    data = [line[5:].strip() for line in text.splitlines() if line.startswith("data:")]
    return json.loads(data[-1])
