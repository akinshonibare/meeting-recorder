"""The live transcript while recording.

meetcap --live appends each track to <meeting>/<track>.live as raw 16 kHz mono 16-bit samples.
LiveTrack follows one of those files: every second it transcribes the speech that hasn't been
written down yet, and once a sentence has been followed by a short pause it becomes a finished
line. The sentence still being spoken is reported as a partial line, for captions.

This transcript is quick and rough (no speaker separation: the mic is "Me", the call is "Them").
The proper transcript is still made after the meeting, as before.
"""

from __future__ import annotations

import json
import threading
from collections.abc import Callable
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np

from . import engines

RATE = 16000
SETTLE = 0.9  # seconds of audio after a sentence before it counts as finished
LONGEST = 20.0  # never hold more than this many seconds of unfinished speech
QUIET = 0.002  # RMS below this is silence, not worth transcribing


@dataclass
class Line:
    speaker: str
    start: float
    end: float
    text: str
    final: bool = True


class LiveTrack:
    def __init__(self, path: Path, speaker: str):
        self.path = path
        self.speaker = speaker
        self.offset = 0  # bytes read so far
        self.pending = np.zeros(0, np.float32)
        self.t0 = 0.0  # where `pending` starts, in seconds
        self.partial: Line | None = None

    def read(self) -> None:
        try:
            with self.path.open("rb") as f:
                f.seek(self.offset)
                data = f.read()
        except FileNotFoundError:
            return
        data = data[: len(data) // 2 * 2]
        self.offset += len(data)
        if data:
            new = np.frombuffer(data, dtype="<i2").astype(np.float32) / 32768
            self.pending = np.concatenate([self.pending, new])

    def _drop_until(self, t: float) -> None:
        n = int(max(0.0, t - self.t0) * RATE)
        self.pending = self.pending[n:]
        self.t0 += n / RATE

    def cut(self, final: bool = False) -> list[Line]:
        """Finished lines since the last call. With final=True, everything left counts as finished."""
        duration = self.pending.size / RATE
        end = self.t0 + duration
        self.partial = None
        if duration < 0.5 and not final:
            return []
        if self.pending.size == 0 or float(np.sqrt(np.mean(self.pending**2))) < QUIET:
            self._drop_until(end - 0.5)  # nothing said: keep only the last half second
            return []
        chunks = engines.transcriber().transcribe(self.pending, offset=self.t0)
        if not chunks:
            if duration > 4:
                self._drop_until(end - 1.0)
            return []
        done = chunks if final else [c for c in chunks if c[1] <= end - SETTLE]
        if not done and duration > LONGEST:
            done = chunks[:-1] or chunks
        rest = chunks[len(done):]
        if rest:
            s, e, text = rest[0][0], rest[-1][1], " ".join(c[2] for c in rest)
            self.partial = Line(self.speaker, s, e, text, final=False)
        if done:
            self._drop_until(done[-1][1])
        return [Line(self.speaker, s, e, t) for s, e, t in done]


class LiveTranscript:
    """Follows both tracks on a background thread. on_line gets finished lines, then partials."""

    def __init__(self, folder: Path, on_line: Callable[[Line], None], *, room: bool = False,
                 interval: float = 1.0):
        self.folder = folder
        self.on_line = on_line
        self.interval = interval
        mic = "Speaker" if room else "Me"
        self.tracks = [LiveTrack(folder / "mic.live", mic)]
        if not room:
            self.tracks.append(LiveTrack(folder / "system.live", "Them"))
        self.lines: list[Line] = []
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        """Writes down whatever is left and waits for the thread."""
        self._stop.set()
        self._thread.join(timeout=30)
        self._tick(final=True)

    def _run(self) -> None:
        engines.transcriber().transcribe(np.zeros(RATE, np.float32))  # load the model now
        while not self._stop.wait(self.interval):
            self._tick()

    def _tick(self, final: bool = False) -> None:
        new: list[Line] = []
        for t in self.tracks:
            t.read()
            new += t.cut(final=final)
        new.sort(key=lambda l: l.start)
        if new:
            with (self.folder / "live.jsonl").open("a") as f:
                for line in new:
                    f.write(json.dumps(asdict(line)) + "\n")
        for line in new:
            self.lines.append(line)
            self.on_line(line)
        for t in self.tracks:
            if t.partial and not final:
                self.on_line(t.partial)
