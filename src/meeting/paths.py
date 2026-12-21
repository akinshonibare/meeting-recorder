"""Where things live. Every path can be overridden with an environment variable.
Where each engine keeps its model is up to that engine (see engines/)."""

import os
import shutil
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

# Finished meetings: one folder each.
MEETINGS_DIR = Path(os.environ.get("MEETING_DIR", Path.home() / "Meetings")).expanduser()

# Settings (config.json), learned words, and the models the engines download.
DATA_DIR = Path(
    os.environ.get("MEETING_DATA_DIR", Path.home() / "Library/Application Support/meeting-recorder")
).expanduser()
MODELS_DIR = DATA_DIR / "models"

def meetcap() -> Path | None:
    built = REPO / "bin" / "meetcap"
    if built.exists():
        return built
    found = shutil.which("meetcap")
    return Path(found) if found else None
