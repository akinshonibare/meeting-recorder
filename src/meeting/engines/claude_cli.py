"""NotesWriter: the `claude` command (Claude Code) in print mode, which runs on your Claude
subscription: no API key, no API credits. Claude gets text and, when asked, may open the listed
screenshots with its Read tool; nothing else."""

from __future__ import annotations

import shutil
import subprocess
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
