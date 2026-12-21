"""Transcriber: NVIDIA Parakeet TDT 0.6B v2 (English), int8 ONNX through onnx-asr, with Silero VAD
to cut long audio into speech pieces. Runs on this Mac; downloads ~620 MB the first time."""

from __future__ import annotations

import logging
import os
import sys
from pathlib import Path

import numpy as np

from .. import paths, settings
from . import Chunk

os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
logging.getLogger("huggingface_hub").setLevel(logging.ERROR)

RATE = 16000
MODEL = "nemo-parakeet-tdt-0.6b-v2"


def model_dir() -> Path:
    override = settings.get("parakeet_dir")
    return Path(override).expanduser() if override else paths.MODELS_DIR / "parakeet-tdt-0.6b-v2-int8"


class ParakeetTranscriber:
    name = "parakeet"

    def __init__(self) -> None:
        self._model = None

    def _load(self):
        if self._model is None:
            import onnx_asr

            local = model_dir()
            if not (local / "encoder-model.int8.onnx").exists():
                print("  downloading Parakeet (~620 MB, one time)…", file=sys.stderr)
            model = onnx_asr.load_model(MODEL, local, quantization="int8")
            self._model = model.with_vad(onnx_asr.load_vad("silero"))
        return self._model

    def transcribe(self, samples: np.ndarray, offset: float = 0.0) -> list[Chunk]:
        if samples.size < RATE // 4:
            return []
        out = []
        for seg in self._load().recognize(samples, sample_rate=RATE):
            text = seg.text.strip()
            if text:
                out.append((offset + seg.start, offset + seg.end, text))
        return out

    def status(self) -> str:
        ready = (model_dir() / "encoder-model.int8.onnx").exists()
        return f"Parakeet v2 (English): {'ready' if ready else 'will download on first use (~620 MB)'}"
