"""Zero-dependency stdio JSON-RPC 2.0 MCP client for the native EvalLoop binary."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path
from typing import Any


class EvalLoopError(RuntimeError):
    """Base error raised by the EvalLoop Python SDK."""


class EvalLoopProtocolError(EvalLoopError):
    """Raised when the EvalLoop engine rejects a protocol/contract violation."""


class EvalLoopStateError(EvalLoopError):
    """Raised when a session phase blocks the requested action (e.g. Halted or PendingHoldout)."""


def find_evalloop_binary(explicit: str | Path | None = None) -> str:
    """Locate the compiled native `evalloop` binary.

    Search order:
      1. Explicit `binary` argument
      2. `EVALLOOP_BIN` environment variable
      3. `~/.moon/bin/evalloop` (installed via `moon install HLyyy056/evalloop/cmd/evalloop`)
      4. `evalloop` on `PATH`
      5. Repo local build `_build/native/release/build/cmd/evalloop/evalloop.exe`
    """
    candidates: list[Path] = []
    if explicit is not None:
        candidates.append(Path(explicit))
    env_bin = os.environ.get("EVALLOOP_BIN")
    if env_bin:
        candidates.append(Path(env_bin))
    candidates.append(Path.home() / ".moon" / "bin" / "evalloop")
    which_bin = shutil.which("evalloop")
    if which_bin:
        candidates.append(Path(which_bin))
    # Relative to cwd or SDK parent repo
    for base in (Path.cwd(), Path(__file__).resolve().parents[3]):
        candidates.append(base / "_build/native/release/build/cmd/evalloop/evalloop.exe")
        candidates.append(base / "_build/native/debug/build/cmd/evalloop/evalloop.exe")

    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path.resolve())
    raise FileNotFoundError(
        "Could not locate native `evalloop` executable. Install it via "
        "`moon install HLyyy056/evalloop/cmd/evalloop`, build with "
        "`moon build --target native --release cmd/evalloop`, or pass `binary=` / `EVALLOOP_BIN`."
    )


class EvalLoopMcpClient:
    """Persistent stdio JSON-RPC 2.0 client driving `evalloop mcp --run-dir <dir>`."""

    def __init__(
        self,
        binary: str | Path | None = None,
        *,
        run_dir: str | Path,
        client_name: str = "evalloop-python-sdk",
        client_version: str = "0.9.0",
    ) -> None:
        self.binary = find_evalloop_binary(binary)
        self.run_dir = Path(run_dir)
        self.run_dir.mkdir(parents=True, exist_ok=True)
        self._proc = subprocess.Popen(
            [self.binary, "mcp", "--run-dir", str(self.run_dir)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._next_id = 1
        init = self.send(
            "initialize",
            {"clientInfo": {"name": client_name, "version": client_version}},
        )
        if "result" not in init:
            self.close()
            raise EvalLoopProtocolError(f"MCP initialize failed: {init}")
        self.server_info = init["result"].get("serverInfo", {})

    def send(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        if self._proc.stdin is None or self._proc.stdout is None:
            raise EvalLoopError("MCP client is closed")
        rid = self._next_id
        self._next_id += 1
        msg: dict[str, Any] = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self._proc.stdin.write(json.dumps(msg) + "\n")
        self._proc.stdin.flush()
        line = self._proc.stdout.readline()
        if not line:
            err = self._proc.stderr.read() if self._proc.stderr else ""
            raise EvalLoopError(f"EvalLoop MCP server exited unexpectedly: {err.strip()}")
        return json.loads(line)

    def call_tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        if "error" in resp:
            raise EvalLoopProtocolError(f"MCP JSON-RPC error on {name}: {resp['error']}")
        res = resp["result"]
        if res.get("isError", False):
            text = res["content"][0]["text"] if res.get("content") else str(res)
            raise EvalLoopProtocolError(text)
        return res["structuredContent"]

    def close(self) -> None:
        if self._proc.stdin is not None and not self._proc.stdin.closed:
            try:
                self._proc.stdin.close()
            except OSError:
                pass
        if self._proc.poll() is None:
            try:
                self._proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self._proc.kill()
                self._proc.wait(timeout=5)
        for stream in (self._proc.stdout, self._proc.stderr):
            if stream is not None and not stream.closed:
                try:
                    stream.close()
                except OSError:
                    pass

    def __enter__(self) -> "EvalLoopMcpClient":
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()
