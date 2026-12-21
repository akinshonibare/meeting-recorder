"""The two line protocols around the engine, defined in one place.

1. Capture helper -> engine (bin/meetcap's stdout; see the top of capture/meetcap.swift):

       recording                 capture has started
       level <mic> <call>        sound levels 0–1, four times a second
       shot <file>               a screen snapshot was saved as shots/<file>

2. Engine -> menu bar app (stderr, only when MEETING_APP=1; parsed by app/EngineEvents.swift):

       @recording <folder>       recording has started into <folder>
       @level <mic> <call>       sound levels 0–1
       @shot <file>              a snapshot was saved as <folder>/shots/<file>
       @step <step> [detail]     processing reached <step>: audio | voices | words | notes
                                 (detail: e.g. "45%" while separating voices)
       @saved <folder>           finished; the meeting is in <folder> (it may have been renamed)
       @error <kind> <message>   kind: permission | failed

   Anything else on stderr is human-readable progress, shown only when something fails.
   Change a line here and in app/EngineEvents.swift together.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

# Processing steps, in order.
AUDIO, VOICES, WORDS, NOTES = "audio", "voices", "words", "notes"


def app_mode() -> bool:
    return os.environ.get("MEETING_APP") == "1"


def _emit(line: str) -> None:
    if app_mode():
        print(line, file=sys.stderr, flush=True)


def human(text: str, end: str = "\n") -> None:
    """Progress for a person reading the terminal."""
    print(text, end=end, file=sys.stderr, flush=True)


# ---------------------------------------------------------------- engine -> app


def recording(folder: Path) -> None:
    _emit(f"@recording {folder}")


def level(mic: float, call: float) -> None:
    _emit(f"@level {mic:.3f} {call:.3f}")


def shot(file: str) -> None:
    _emit(f"@shot {file}")


def step(name: str, text: str, detail: str = "") -> None:
    """Reached a processing step: tells the app, and prints `• text` for people."""
    assert name in (AUDIO, VOICES, WORDS, NOTES), name
    _emit(f"@step {name} {detail}".rstrip())
    human(f"• {text}")


def update(name: str, detail: str) -> None:
    """New detail for the current step (e.g. a percentage); only the app shows it."""
    _emit(f"@step {name} {detail}".rstrip())


def saved(folder: Path) -> None:
    _emit(f"@saved {folder}")
    human(f"Saved in: {folder}")


_errored = False


def error(kind: str, message: str) -> None:
    """Reports a failure once: the first, most specific report wins."""
    global _errored
    assert kind in ("permission", "failed"), kind
    if not _errored:
        _errored = True
        _emit(f"@error {kind} {' '.join(message.split())}")


# ---------------------------------------------------------------- capture helper -> engine


def parse_capture(line: str) -> tuple[str, list[str]] | None:
    """("recording" | "level" | "shot", args), or None for anything else."""
    parts = line.split()
    if not parts:
        return None
    kind, args = parts[0], parts[1:]
    if kind == "recording" and not args:
        return kind, args
    if kind == "level" and len(args) == 2:
        try:
            float(args[0]), float(args[1])
        except ValueError:
            return None
        return kind, args
    if kind == "shot" and len(args) == 1:
        return kind, args
    return None
