"""Settings: an env var MEETING_<NAME> wins, then config.json in the data folder, then the default.

    ~/Library/Application Support/meeting-recorder/config.json
    {"transcriber": "parakeet", "diarizer": "sherpa", "ai": "claude-cli", "claude_model": "sonnet"}
"""

from __future__ import annotations

import json
import os
from functools import cache

from . import paths

CONFIG_FILE = paths.DATA_DIR / "config.json"


@cache
def _file() -> dict:
    try:
        return json.loads(CONFIG_FILE.read_text())
    except (OSError, ValueError):
        return {}


def get(name: str, default: str | None = None) -> str | None:
    env = os.environ.get("MEETING_" + name.upper().replace("-", "_"))
    if env:
        return env
    value = _file().get(name)
    return str(value) if value not in (None, "") else default
