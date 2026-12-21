import json
import wave

import numpy as np

from meeting import engines, pipeline, words
from tests.fakes import FakeDiarizer, FakeTranscriber


def write_track(path, amplitude, seconds=10, rate=48000):
    rng = np.random.default_rng(0)
    x = (rng.uniform(-1, 1, seconds * rate) * amplitude * 32767).astype(np.int16)
    wav = path.with_suffix(".wav")
    with wave.open(str(wav), "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(rate)
        w.writeframes(x.tobytes())
    pipeline.ffmpeg("-i", str(wav), str(path))
    wav.unlink()


def test_process_labels_speakers_drops_echo_and_applies_learned_words(tmp_path):
    engines.use(transcriber=FakeTranscriber(), diarizer=FakeDiarizer())
    words.learn("hello", "Hullo")
    d = tmp_path / "2026-12-21 1000"
    d.mkdir()
    (d / "meta.json").write_text(json.dumps({"started_at": "2026-12-21T10:00:00"}))
    write_track(d / "mic.caf", 0.05)
    write_track(d / "system.caf", 0.6)  # loud enough to tell apart after resampling to 16 kHz

    pipeline.process(d)

    lines = [(p["speaker"], p["text"]) for p in json.loads((d / "transcript.json").read_text())]
    assert lines == [
        ("Speaker 1", "call words at 0"),  # first cluster to speak is Speaker 1
        ("Me", "Hullo from me"),  # learned word applied; the echoed "call words at 3" is gone
        ("Speaker 2", "call words at 3"),
        ("Speaker 1", "call words at 6"),
    ]
    assert round(json.loads((d / "meta.json").read_text())["duration"]) == 10
    # Raw recordings replaced by compressed copies; scratch files gone.
    assert sorted(p.name for p in d.iterdir()) == [
        "audio.m4a", "meta.json", "mic.m4a", "system.m4a", "transcript.json", "transcript.md"]


def test_single_voice_on_the_call_is_them():
    segs, n = pipeline.label_clusters([(0, 1, "hi", 3), (2, 3, "bye", 3)], 1, "Them")
    assert n == 1 and {s.speaker for s in segs} == {"Them"}


def test_drop_echo_keeps_my_own_words():
    them = [pipeline.Segment(0, 3, "the launch is on January fifteenth", "Them")]
    me = [pipeline.Segment(0.5, 2.5, "the launch is on January fifteenth", "Me"),
          pipeline.Segment(1.0, 2.0, "sounds good to me", "Me")]
    assert [m.text for m in pipeline.drop_echo(me, them)] == ["sounds good to me"]
