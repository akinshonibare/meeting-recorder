"""Where things live. Every path can be overridden with an environment variable."""

import os
import shutil
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

# Finished meetings: one folder each.
MEETINGS_DIR = Path(os.environ.get("MEETING_DIR", Path.home() / "Meetings")).expanduser()

# Models this tool downloads itself: Parakeet (~620 MB) and speaker separation (~47 MB).
DATA_DIR = Path(
    os.environ.get("MEETING_DATA_DIR", Path.home() / "Library/Application Support/meeting-recorder")
).expanduser()
MODELS_DIR = DATA_DIR / "models"

# Parakeet TDT 0.6B v2 (int8 ONNX): NVIDIA's English-only model, a little more accurate on English
# than the multilingual v3. Downloaded from Hugging Face (~620 MB) the first time it's needed.
PARAKEET_MODEL = "nemo-parakeet-tdt-0.6b-v2"


def parakeet_dir() -> Path:
    override = os.environ.get("MEETING_PARAKEET_DIR")
    if override:
        return Path(override).expanduser()
    return MODELS_DIR / "parakeet-tdt-0.6b-v2-int8"


def meetcap() -> Path | None:
    built = REPO / "bin" / "meetcap"
    if built.exists():
        return built
    found = shutil.which("meetcap")
    return Path(found) if found else None
