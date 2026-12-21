"""Audio helpers, and words-by-speaker: split a track into speaker turns, then transcribe each turn.

Which models do the work is up to the engines (see engines/): by default Parakeet and sherpa-onnx,
both on this Mac.
"""

from __future__ import annotations

import wave
from dataclasses import dataclass

import numpy as np

from . import engines

RATE = 16000  # every engine gets 16 kHz mono float32


@dataclass
class Segment:
    start: float
    end: float
    text: str
    speaker: str


def load_wav(path) -> np.ndarray:
    """16 kHz mono 16-bit WAV -> float32 samples in [-1, 1]."""
    with wave.open(str(path)) as w:
        assert w.getframerate() == RATE and w.getnchannels() == 1, f"{path}: expected 16 kHz mono"
        return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768


def is_silent(samples: np.ndarray) -> bool:
    """True when a track never gets above a whisper (e.g. no call audio in an in-person meeting)."""
    if samples.size == 0:
        return True
    frame = RATE // 2
    n = samples.size // frame
    if n == 0:
        return float(np.sqrt(np.mean(samples**2))) < 0.003
    rms = np.sqrt(np.mean(samples[: n * frame].reshape(n, frame) ** 2, axis=1))
    return float(np.percentile(rms, 98)) < 0.003


# ---------------------------------------------------------------- words, by speaker


def turns(diar: list[tuple[float, float, int]], max_gap: float = 1.0, max_len: float = 120.0):
    """Join back-to-back pieces from the same speaker into turns, so each turn is transcribed
    with enough context. Long monologues are left as several turns of at most `max_len`."""
    out: list[list] = []
    for start, end, spk in diar:
        if out and out[-1][2] == spk and start - out[-1][1] <= max_gap and end - out[-1][0] <= max_len:
            out[-1][1] = max(out[-1][1], end)
        else:
            out.append([start, end, spk])
    return [tuple(t) for t in out]


def transcribe(samples: np.ndarray, offset: float = 0.0):
    """[(start, end, text)] from the configured transcriber."""
    return engines.transcriber().transcribe(samples, offset)


def transcribe_by_speaker(samples, num_speakers=None, progress=None) -> list[tuple[float, float, str, int]]:
    """Separate speakers first, then transcribe each turn: [(start, end, text, speaker_index)]."""
    diar = engines.diarizer().diarize(samples, num_speakers, progress)
    out = []
    pad = int(0.25 * RATE)
    for start, end, spk in turns(diar):
        a = max(0, int(start * RATE) - pad)
        b = min(samples.size, int(end * RATE) + pad)
        for s, e, text in transcribe(samples[a:b], offset=a / RATE):
            out.append((s, e, text, spk))
    return out
