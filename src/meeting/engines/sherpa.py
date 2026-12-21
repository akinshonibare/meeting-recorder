"""Diarizer: pyannote segmentation 3.0 + NeMo TitaNet-small speaker embeddings through sherpa-onnx.
Runs on this Mac; downloads ~47 MB the first time."""

from __future__ import annotations

import sys
import tarfile
import urllib.request
from pathlib import Path

import numpy as np

from .. import paths, settings
from . import EngineError, Progress, SpeakerTurn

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


def _download(url: str, dest: Path) -> None:
    print(f"  downloading {dest.name} (one time)…", file=sys.stderr)
    tmp = dest.with_suffix(dest.suffix + ".part")
    urllib.request.urlretrieve(url, tmp)
    tmp.rename(dest)


def _models() -> tuple[Path, Path]:
    models = paths.MODELS_DIR
    return models / SEG_DIR / "model.onnx", models / EMB_FILE


def ensure_models() -> tuple[Path, Path]:
    seg, emb = _models()
    seg.parent.parent.mkdir(parents=True, exist_ok=True)
    if not seg.exists():
        archive = paths.MODELS_DIR / "seg.tar.bz2"
        _download(SEG_URL, archive)
        with tarfile.open(archive) as t:
            t.extractall(paths.MODELS_DIR, filter="data")
        archive.unlink()
    if not emb.exists():
        _download(EMB_URL, emb)
    return seg, emb


class SherpaDiarizer:
    name = "sherpa"

    def diarize(self, samples: np.ndarray, num_speakers: int | None = None,
                progress: Progress | None = None) -> list[SpeakerTurn]:
        import sherpa_onnx

        seg, emb = ensure_models()
        cfg = sherpa_onnx.OfflineSpeakerDiarizationConfig(
            segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
                pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(model=str(seg)),
                num_threads=4,
            ),
            embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(emb), num_threads=4),
            clustering=sherpa_onnx.FastClusteringConfig(
                num_clusters=num_speakers or -1,
                # Lower splits voices more eagerly.
                threshold=float(settings.get("speaker_threshold", "0.6")),
            ),
            min_duration_on=0.3,
            min_duration_off=0.5,
        )
        if not cfg.validate():
            raise EngineError("speaker-separation config is invalid (are the models downloaded?)")
        sd = sherpa_onnx.OfflineSpeakerDiarization(cfg)

        def cb(done, total):
            if progress:
                progress(done, total)
            return 0

        result = sd.process(samples, callback=cb).sort_by_start_time()
        return [(s.start, s.end, s.speaker) for s in result]

    def status(self) -> str:
        seg, emb = _models()
        ready = seg.exists() and emb.exists()
        return f"speaker models: {'ready' if ready else 'will download on first use (~47 MB)'}"
