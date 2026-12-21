import json

from meeting import engines, summary, words
from tests.fakes import FakeWriter


def make_meeting(tmp_path):
    d = tmp_path / "m"
    (d / "shots").mkdir(parents=True)
    (d / "shots" / "00012.jpg").write_bytes(b"")
    (d / "transcript.md").write_text("**Them** [00:09]\nJanuary fifteenth works.\n")
    (d / "marks.json").write_text(json.dumps([{"t": 16.0}]))
    return d, {"started_at": "2026-12-21T11:25:00", "duration": 141}


def test_summarize_gives_the_writer_transcript_marks_shots_and_spellings(tmp_path):
    w = FakeWriter("```markdown\n# Launch plan\n\nNotes.\n```")
    engines.use(ai=w)
    words.learn("Alori", "Olori")
    d, meta = make_meeting(tmp_path)

    out = summary.summarize(d, meta, model="sonnet")

    call = w.calls[0]
    assert call["context"].startswith("**Them** [00:09]")
    assert call["files"] == ["shots/00012.jpg"] and call["folder"] == d and call["model"] == "sonnet"
    assert "[00:16]" in call["system"] and "Olori" in call["system"] and "02:21" in call["system"]
    assert out.read_text().startswith("# Launch plan\n\nNotes.")  # code fence stripped
    assert summary.title_from(out) == "Launch plan"


def test_ask_includes_notes_and_keeps_history(tmp_path):
    w = FakeWriter("Jan 15 [00:09].")
    engines.use(ai=w)
    d, meta = make_meeting(tmp_path)
    (d / "summary.md").write_text("# Launch plan\n")

    assert summary.ask(d, meta, "When is the launch?") == "Jan 15 [00:09]."
    assert w.calls[0]["context"].startswith("NOTES\n\n# Launch plan")
    history = json.loads((d / "questions.json").read_text())
    assert [(h["question"], h["answer"]) for h in history] == [("When is the launch?", "Jan 15 [00:09].")]
