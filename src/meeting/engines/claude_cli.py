"""NotesWriter: the `claude` command (Claude Code) in print mode, which runs on your Claude
subscription: no API key, no API credits. Claude gets text and, when asked, may open the listed
screenshots with its Read tool; nothing else."""

from __future__ import annotations

import json
import shutil
import subprocess
from collections.abc import Iterator
from pathlib import Path

from .. import settings
from . import EngineError


def claude_bin() -> str | None:
    for p in (shutil.which("claude"), str(Path.home() / ".local/bin/claude"), "/opt/homebrew/bin/claude"):
        if p and Path(p).exists():
            return p
    return None


class ClaudeCLI:
    name = "claude-cli"

    def problem(self) -> str | None:
        return None if claude_bin() else "The `claude` command wasn't found. Install Claude Code."

    def complete(self, *, system: str, prompt: str, context: str, folder: Path,
                 files: list[str], model: str | None = None) -> str:
        claude = claude_bin()
        if not claude:
            raise EngineError(self.problem())
        # --tools and --allowedTools take a list, so a plain next argument would be read as another
        # tool name. Use the --flag=value form and end the options with "--" before the prompt.
        cmd = [claude, "-p", "--no-session-persistence", "--system-prompt", system]
        cmd += ["--tools=Read", "--allowedTools=Read"] if files else ["--tools="]
        model = model or settings.get("claude_model")
        if model:
            cmd += [f"--model={model}"]
        cmd += ["--", prompt]
        r = subprocess.run(cmd, input=context, capture_output=True, text=True, cwd=folder)
        if r.returncode != 0 or not r.stdout.strip():
            raise EngineError(f"claude failed (exit {r.returncode}): {(r.stderr or r.stdout).strip()[:800]}")
        return r.stdout.strip()

    def stream(self, *, system: str, prompt: str, context: str, folder: Path,
               tools: list[str], model: str | None = None, also: list[Path] = ()) -> Iterator[str]:
        claude = claude_bin()
        if not claude:
            raise EngineError(self.problem())
        names = ",".join(tools)
        cmd = [claude, "-p", "--no-session-persistence", "--system-prompt", system,
               "--output-format=stream-json", "--verbose", "--include-partial-messages",
               f"--tools={names}"]
        if names:
            cmd.append(f"--allowedTools={names}")
        cmd += [f"--add-dir={p}" for p in also]
        model = model or settings.get("claude_model")
        if model:
            cmd.append(f"--model={model}")
        cmd += ["--", prompt]
        p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, cwd=folder, bufsize=1)
        p.stdin.write(context)
        p.stdin.close()
        error = None
        wrote = False
        try:
            for line in p.stdout:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if event.get("type") == "stream_event":
                    e = event.get("event", {})
                    delta = e.get("delta", {})
                    if e.get("type") == "content_block_delta" and delta.get("type") == "text_delta":
                        wrote = True
                        yield delta.get("text", "")
                    elif e.get("type") == "message_start" and wrote:
                        yield "\n\n"  # a new turn after a tool call: keep its text apart
                elif event.get("type") == "result" and event.get("is_error"):
                    error = str(event.get("result") or "claude reported an error")
        finally:
            if p.poll() is None:
                p.terminate()  # the reader stopped early
            p.wait()
        if error or p.returncode not in (0, -15):
            raise EngineError(error or f"claude failed (exit {p.returncode}): {p.stderr.read().strip()[:800]}")
