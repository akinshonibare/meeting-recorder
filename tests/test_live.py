import numpy as np

from meeting import engines, live


class WordsWhereLoud:
    """Says "word" for every loud second of audio, like a transcriber with a VAD would."""

    name = "fake"

    def transcribe(self, samples, offset=0.0):
        out, rate = [], live.RATE
        for i in range(samples.size // rate):
            if np.abs(samples[i * rate:(i + 1) * rate]).mean() > 0.05:
                word = f"word{round(offset + i)}"
                if out and out[-1][1] == offset + i:  # speech without a pause is one piece
                    out[-1] = (out[-1][0], offset + i + 1, out[-1][2] + " " + word)
                else:
                    out.append((offset + i, offset + i + 1, word))
        return out

    def status(self):
        return "ready"


def write(path, *seconds_loud):
    x = np.concatenate([np.full(live.RATE, 0.3 if loud else 0.0, np.float32) for loud in seconds_loud])
    with path.open("ab") as f:
        f.write((x * 32767).astype("<i2").tobytes())


def test_lines_are_finished_after_a_pause_and_partials_shown_until_then(tmp_path):
    engines.use(transcriber=WordsWhereLoud())
    track = live.LiveTrack(tmp_path / "system.live", "Them")

    write(track.path, 1, 1)  # still talking at the end of what's been read
    track.read()
    assert track.cut() == []
    assert track.partial.text == "word0 word1" and not track.partial.final

    write(track.path, 0, 0)  # a pause: the first two seconds are now finished
    track.read()
    lines = track.cut()
    assert [(l.text, l.start, l.end) for l in lines] == [("word0 word1", 0, 2)]
    assert track.partial is None

    write(track.path, 1)
    track.read()
    assert [l.text for l in track.cut(final=True)] == ["word4"]  # time keeps counting from the file


def test_silence_is_dropped_without_transcribing(tmp_path):
    class Fails(WordsWhereLoud):
        def transcribe(self, samples, offset=0.0):
            raise AssertionError("silence shouldn't be transcribed")

    engines.use(transcriber=Fails())
    track = live.LiveTrack(tmp_path / "mic.live", "Me")
    write(track.path, 0, 0, 0)
    track.read()
    assert track.cut() == []
    assert track.pending.size == live.RATE // 2  # only the last half second is kept


def test_live_transcript_writes_lines_in_time_order(tmp_path):
    engines.use(transcriber=WordsWhereLoud())
    write(tmp_path / "mic.live", 0, 0, 1, 0, 0)
    write(tmp_path / "system.live", 1, 0, 0, 0, 0)
    got = []
    t = live.LiveTranscript(tmp_path, got.append)
    t._tick(final=True)
    assert [(l.speaker, l.text) for l in got] == [("Them", "word0"), ("Me", "word2")]
    assert len((tmp_path / "live.jsonl").read_text().splitlines()) == 2
