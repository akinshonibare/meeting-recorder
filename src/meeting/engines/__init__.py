"""The swappable parts: speech to text, who-spoke-when, and the AI that writes notes.

Each is a small interface (below) with one or more implementations, picked by a setting:

    setting       env var                config.json key   default
    transcriber   MEETING_TRANSCRIBER    "transcriber"     parakeet     (on this Mac)
    diarizer      MEETING_DIARIZER       "diarizer"        sherpa       (on this Mac)
    ai            MEETING_AI             "ai"              claude-cli   (your Claude subscription)

config.json lives in ~/Library/Application Support/meeting-recorder/. An env var wins over it.

To add one: write a class with the methods of the interface, and register it in the matching
table at the bottom of this file. Nothing else in the app needs to change.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Protocol

import numpy as np

from .. import settings

# (start seconds, end seconds, text)
Chunk = tuple[float, float, str]
# (start seconds, end seconds, speaker index): indexes are arbitrary, only equal/unequal matters.
SpeakerTurn = tuple[float, float, int]
Progress = Callable[[int, int], None]


class Transcriber(Protocol):
    """Speech to text for 16 kHz mono float32 samples."""

    name: str

    def transcribe(self, samples: np.ndarray, offset: float = 0.0) -> list[Chunk]:
        """Sentence-ish chunks with timestamps, shifted by `offset` seconds."""
        ...

    def status(self) -> str:
        """One line for `meeting doctor`, e.g. "ready" or "will download on first use"."""
        ...


class Diarizer(Protocol):
    """Who spoke when, in one audio track."""

    name: str

    def diarize(self, samples: np.ndarray, num_speakers: int | None = None,
                progress: Progress | None = None) -> list[SpeakerTurn]:
        """Turns sorted by start time. `num_speakers` is a hint when the person knows it."""
        ...

    def status(self) -> str: ...


class NotesWriter(Protocol):
    """The AI that writes notes and answers questions about a meeting."""

    name: str

    def problem(self) -> str | None:
        """Why it can't run right now (e.g. a missing command), or None when it can."""
        ...

    def complete(self, *, system: str, prompt: str, context: str, folder: Path,
                 files: list[str], model: str | None = None) -> str:
        """Reply to `prompt`, given `context` (transcript, notes) and instructions in `system`.
        `files` are paths inside `folder` (screenshots) it may open. Raises EngineError."""
        ...

    def stream(self, *, system: str, prompt: str, context: str, folder: Path,
               tools: list[str], model: str | None = None, also: list[Path] = ()) -> Iterator[str]:
        """Like complete(), but yields the reply in pieces as it is written (for live answers).
        `tools` it may use, by Claude Code name: "Read", "WebSearch"… It works in `folder` and may
        also read files in the folders in `also`. Raises EngineError."""
        ...


class EngineError(RuntimeError):
    pass


# ---------------------------------------------------------------- the tables


def _parakeet() -> Transcriber:
    from .parakeet import ParakeetTranscriber
    return ParakeetTranscriber()


def _sherpa() -> Diarizer:
    from .sherpa import SherpaDiarizer
    return SherpaDiarizer()


def _claude_cli() -> NotesWriter:
    from .claude_cli import ClaudeCLI
    return ClaudeCLI()


TRANSCRIBERS: dict[str, Callable[[], Transcriber]] = {"parakeet": _parakeet}
DIARIZERS: dict[str, Callable[[], Diarizer]] = {"sherpa": _sherpa}
NOTES_WRITERS: dict[str, Callable[[], NotesWriter]] = {"claude-cli": _claude_cli}

_cache: dict[str, object] = {}


def _pick(kind: str, table: dict, default: str):
    if kind in _cache:
        return _cache[kind]
    name = settings.get(kind, default)
    if name not in table:
        raise SystemExit(f"Unknown {kind} {name!r}. Choose one of: {', '.join(table)}.")
    _cache[kind] = table[name]()
    return _cache[kind]


def transcriber() -> Transcriber:
    return _pick("transcriber", TRANSCRIBERS, "parakeet")


def diarizer() -> Diarizer:
    return _pick("diarizer", DIARIZERS, "sherpa")


def notes_writer() -> NotesWriter:
    return _pick("ai", NOTES_WRITERS, "claude-cli")


def use(*, transcriber: Transcriber | None = None, diarizer: Diarizer | None = None,
        ai: NotesWriter | None = None) -> None:
    """Put specific instances in place (tests use stand-ins). use() with nothing resets."""
    if not (transcriber or diarizer or ai):
        _cache.clear()
    for kind, inst in (("transcriber", transcriber), ("diarizer", diarizer), ("ai", ai)):
        if inst is not None:
            _cache[kind] = inst
