"""Speech to text (Parakeet) and who-spoke-when (pyannote segmentation + TitaNet embeddings).

Everything here runs on this Mac. Nothing in this module touches the network except the
one-time model downloads.
"""

from __future__ import annotations

import logging
import os
import sys
import tarfile
import urllib.request
import wave
from dataclasses import dataclass
from functools import cache

import numpy as np

from . import paths

os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
logging.getLogger("huggingface_hub").setLevel(logging.ERROR)

RATE = 16000

SEG_DIR = "sherpa-onnx-pyannote-segmentation-3-0"
SEG_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
)
EMB_FILE = "nemo_en_titanet_small.onnx"
EMB_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-recongition-models/nemo_en_titanet_small.onnx"
)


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


# ---------------------------------------------------------------- speech to text


@cache
def _asr():
    import onnx_asr

    local = paths.parakeet_dir()
    if not (local / "encoder-model.int8.onnx").exists():
        print("  downloading Parakeet (~620 MB, one time)…", file=sys.stderr)
    model = onnx_asr.load_model(paths.PARAKEET_MODEL, local, quantization="int8")
    vad = onnx_asr.load_vad("silero")
    return model.with_vad(vad)


def transcribe(samples: np.ndarray, offset: float = 0.0) -> list[tuple[float, float, str]]:
    """Sentence-ish chunks with timestamps (seconds, shifted by `offset`)."""
    if samples.size < RATE // 4:
        return []
    out = []
    for seg in _asr().recognize(samples, sample_rate=RATE):
        text = seg.text.strip()
        if text:
            out.append((offset + seg.start, offset + seg.end, text))
    return out


# ---------------------------------------------------------------- who spoke when


def _download(url: str, dest) -> None:
    print(f"  downloading {dest.name} (one time)…", file=sys.stderr)
    tmp = dest.with_suffix(dest.suffix + ".part")
    urllib.request.urlretrieve(url, tmp)
    tmp.rename(dest)


def ensure_speaker_models():
    models = paths.MODELS_DIR
    models.mkdir(parents=True, exist_ok=True)
    seg = models / SEG_DIR / "model.onnx"
    emb = models / EMB_FILE
    if not seg.exists():
        archive = models / "seg.tar.bz2"
        _download(SEG_URL, archive)
        with tarfile.open(archive) as t:
            t.extractall(models, filter="data")
        archive.unlink()
    if not emb.exists():
        _download(EMB_URL, emb)
    return seg, emb


def diarize(samples: np.ndarray, num_speakers: int | None = None, progress=None) -> list[tuple[float, float, int]]:
    """[(start, end, speaker_index)] sorted by time. Speaker indexes are arbitrary per call."""
    import sherpa_onnx

    seg, emb = ensure_speaker_models()
    cfg = sherpa_onnx.OfflineSpeakerDiarizationConfig(
        segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
            pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(model=str(seg)),
            num_threads=4,
        ),
        embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(emb), num_threads=4),
        clustering=sherpa_onnx.FastClusteringConfig(
            num_clusters=num_speakers or -1,
            threshold=float(os.environ.get("MEETING_SPEAKER_THRESHOLD", "0.6")),
        ),
        min_duration_on=0.3,
        min_duration_off=0.5,
    )
    if not cfg.validate():
        raise RuntimeError("speaker-separation config is invalid (are the models downloaded?)")
    sd = sherpa_onnx.OfflineSpeakerDiarization(cfg)

    def cb(done, total):
        if progress:
            progress(done, total)
        return 0

    result = sd.process(samples, callback=cb).sort_by_start_time()
    return [(s.start, s.end, s.speaker) for s in result]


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


def transcribe_by_speaker(samples, num_speakers=None, progress=None) -> list[tuple[float, float, str, int]]:
    """Separate speakers first, then transcribe each turn: [(start, end, text, speaker_index)]."""
    diar = diarize(samples, num_speakers, progress)
    out = []
    pad = int(0.25 * RATE)
    for start, end, spk in turns(diar):
        a = max(0, int(start * RATE) - pad)
        b = min(samples.size, int(end * RATE) + pad)
        for s, e, text in transcribe(samples[a:b], offset=a / RATE):
            out.append((s, e, text, spk))
    return out
