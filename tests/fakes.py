"""Stand-in engines that follow the real interfaces, so the pipeline runs without models."""

from pathlib import Path

import numpy as np


def loudness(samples: np.ndarray) -> float:
    return float(np.sqrt(np.mean(samples**2))) if samples.size else 0.0


class FakeTranscriber:
    """The call track is loud, the mic quiet (see test_pipeline): answer differently for each."""

    name = "fake"

    def transcribe(self, samples, offset=0.0):
        if loudness(samples) > 0.08:  # a turn cut from the call track
            return [(offset + 0.3, offset + 1.5, f"call words at {round(offset)}")]
        return [
            (1.0, 1.8, "hello from me"),
            (3.2, 4.0, "call words at 3"),  # the call, heard again by the mic: an echo
        ]

    def status(self):
        return "fake: ready"


class FakeDiarizer:
    name = "fake"

    def diarize(self, samples, num_speakers=None, progress=None):
        if progress:
            progress(1, 1)
        return [(0.0, 2.0, 7), (3.0, 5.0, 4), (6.0, 8.0, 7)]

    def status(self):
        return "fake: ready"


class FakeWriter:
    name = "fake"

    def __init__(self, reply="# Launch plan\n\nNotes."):
        self.reply = reply
        self.calls = []

    def problem(self):
        return None

    def complete(self, *, system, prompt, context, folder: Path, files, model=None):
        self.calls.append(dict(system=system, prompt=prompt, context=context, folder=folder, files=files, model=model))
        return self.reply

    def stream(self, *, system, prompt, context, folder: Path, tools, model=None, also=()):
        self.calls.append(dict(system=system, prompt=prompt, context=context, folder=folder, tools=tools,
                               model=model, also=list(also)))
        reply = self.reply(prompt) if callable(self.reply) else self.reply
        for i in range(0, len(reply), 3):  # in small pieces, like the real thing
            yield reply[i:i + 3]
