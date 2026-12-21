import json

from meeting import words
from meeting.pipeline import Segment


def test_apply_matches_whole_words_in_any_case():
    text, n = words.apply("Alori and alori-wellness, but not Aloris", {"Alori": "Olori"})
    assert text == "Olori and Olori-wellness, but not Aloris"
    assert n == 2


def test_apply_multi_word_and_longest_first():
    fixes = {"I V": "IV", "Alori": "Olori", "Alori Wellness": "Olori Wellness Inc"}
    text, _ = words.apply("The I-V drip at Alori Wellness, Alori", fixes)
    assert text == "The IV drip at Olori Wellness Inc, Olori"


def test_learn_forget_and_spellings():
    words.learn("Alori", "Olori")
    words.learn("alori", "Olori")  # same word, other case: replaces, doesn't duplicate
    words.learn("Rishie", "Rishi")
    assert words.load() == {"alori": "Olori", "Rishie": "Rishi"}
    assert words.spellings() == ["Olori", "Rishi"]
    assert words.forget("ALORI")
    assert not words.forget("nothing")
    assert words.load() == {"Rishie": "Rishi"}


def test_fix_meeting_rewrites_transcript_notes_answers_and_title(tmp_path):
    d = tmp_path / "m"
    d.mkdir()
    (d / "meta.json").write_text(json.dumps({"title": "Alori sync", "duration": 10}))
    (d / "transcript.json").write_text(json.dumps([Segment(0, 2, "Welcome to Alori.", "Them").__dict__]))
    (d / "summary.md").write_text("# Alori sync\nAlori launches soon.\n")
    (d / "questions.json").write_text(json.dumps([{"question": "When does Alori launch?", "answer": "Alori: soon"}]))

    assert words.fix_meeting(d, {"Alori": "Olori"}) == 6
    assert "Olori" in (d / "transcript.md").read_text()
    assert json.loads((d / "transcript.json").read_text())[0]["text"] == "Welcome to Olori."
    assert (d / "summary.md").read_text() == "# Olori sync\nOlori launches soon.\n"
    assert json.loads((d / "questions.json").read_text())[0] == {"question": "When does Olori launch?", "answer": "Olori: soon"}
    assert json.loads((d / "meta.json").read_text())["title"] == "Olori sync"
