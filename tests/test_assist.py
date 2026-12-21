import json
import time

import pytest

from meeting import assist, engines, events, words
from meeting.live import Line
from tests.fakes import FakeWriter


@pytest.mark.parametrize("text,yes", [
    ("So what are your hours on Saturdays?", True),
    ("Can you walk me through how you'd reverse a linked list", True),
    ("Okay, tell me about a project you're proud of.", True),
    ("The weather has been lovely this week.", False),
    ("Right?", False),  # too short to be worth answering
])
def test_looks_like_question(text, yes):
    assert assist.looks_like_question(text) is yes


def run(helper, *lines, wait=3.0):
    for l in lines:
        helper.on_line(l)
    deadline = time.time() + wait
    while time.time() < deadline and (helper._timer and helper._timer.is_alive() or not helper._jobs.empty()):
        time.sleep(0.05)
    helper.close()


def collect(monkeypatch, capsys):
    monkeypatch.setenv("MEETING_APP", "1")
    def events_out():
        out = [json.loads(l[8:]) for l in capsys.readouterr().err.splitlines() if l.startswith("@assist ")]
        return out
    return events_out


def test_auto_answers_a_question_from_the_call_with_notes_and_brief(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    notes = tmp_path / "notes"
    notes.mkdir()
    (notes / "clinic.md").write_text("Saturday 9am to 1pm")
    (notes / "brochure.pdf").write_bytes(b"%PDF")
    words.learn("Northside", "Northside Physio")
    w = FakeWriter("Saturdays we're open 9 to 1.")
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=notes, brief="New patient call")

    run(helper, Line("Them", 6, 7.5, "Thanks for taking the call."),
        Line("Them", 7.7, 9.7, "So what are your hours on Saturdays?"))

    got = out()
    assert got[0] == {"kind": "question", "id": 1, "trigger": "auto",
                      "question": "So what are your hours on Saturdays?",
                      "shot": None, "parent": None}
    assert "".join(e["text"] for e in got if e["kind"] == "delta") == "Saturdays we're open 9 to 1."
    assert got[-1] == {"kind": "done", "id": 1}
    call = w.calls[0]
    assert "Saturday 9am to 1pm" in call["context"] and "New patient call" in call["context"]
    assert "Them: So what are your hours" in call["context"]
    assert call["tools"] == ["Read"] and str(notes / "brochure.pdf") in call["system"]  # read on demand
    assert "reply exactly SKIP" in call["system"] and "Northside Physio" in call["system"]
    assert call["folder"] == tmp_path and call["also"] == [notes]
    saved = json.loads((tmp_path / "assist.json").read_text())
    assert [(a["question"][-10:], a["text"]) for a in saved] == [("Saturdays?", "Saturdays we're open 9 to 1.")]


def test_skip_sends_no_text_and_isnt_kept(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    engines.use(ai=FakeWriter("SKIP"))
    helper = assist.Assistant(tmp_path, notes=tmp_path)
    run(helper, Line("Them", 0, 2, "Should we take a five minute break?"))
    assert [e["kind"] for e in out()] == ["question", "skip"]
    assert json.loads((tmp_path / "assist.json").read_text() if (tmp_path / "assist.json").exists() else "[]") == []


def test_no_auto_answer_for_statements_or_my_own_questions(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    w = FakeWriter("x")
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=tmp_path)
    run(helper, Line("Them", 0, 2, "The weather has been lovely this week."),
        Line("Me", 3, 5, "What brings you in today?"), wait=1.5)
    assert out() == [] and w.calls == []


def test_commands_ask_answer_brief_and_web(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    w = FakeWriter(lambda prompt: "Answer to: " + prompt)
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=tmp_path, auto=False)
    helper.on_line(Line("Them", 0, 2, "We'd like to start in March, is that doable"))
    for c in ('{"cmd": "brief", "text": "Sales call"}', '{"cmd": "web", "on": true}',
              '{"cmd": "answer"}', '{"cmd": "ask", "text": "What is our refund policy?"}'):
        helper.command(events.parse_command(c))
    run(helper)
    questions = [e for e in out() if e["kind"] == "question"]
    assert [(q["trigger"], q["question"]) for q in questions] == [
        ("answer", "We'd like to start in March, is that doable"), ("ask", "What is our refund policy?")]
    assert w.calls[0]["tools"] == ["WebSearch", "WebFetch"] and "Sales call" in w.calls[0]["context"]
    assert "SKIP" not in w.calls[0]["system"]  # asked for: always answer


def test_screen_answer_uses_a_fresh_picture_and_can_be_expanded(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    w = FakeWriter(lambda prompt: "Expanded." if "fuller version" in prompt else "**On screen:** two-sum. Use a dict.")
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=tmp_path / "n", auto=False, grab_screen=lambda: "shots/00042.jpg")
    helper.command({"cmd": "screen"})
    time.sleep(0.3)
    helper.command({"cmd": "expand", "id": 1})
    run(helper)
    got = [e for e in out() if e["kind"] == "question"]
    assert got == [
        {"kind": "question", "id": 1, "trigger": "screen", "question": "What's on your screen",
         "shot": "shots/00042.jpg", "parent": None},
        {"kind": "question", "id": 2, "trigger": "expand", "question": "What's on your screen",
         "shot": "shots/00042.jpg", "parent": 1}]
    assert "shots/00042.jpg" in w.calls[0]["prompt"] and w.calls[0]["tools"] == ["Read"]
    assert "Use a dict." in w.calls[1]["prompt"]  # the expansion builds on the first answer


def test_new_screens_are_checked_only_when_turned_on_and_not_too_often(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    engines.use(ai=FakeWriter("SKIP"))
    helper = assist.Assistant(tmp_path, notes=tmp_path / "n", auto=False)
    helper.on_shot("shots/00001.jpg")  # off by default
    helper.command({"cmd": "screen_auto", "on": True})
    helper.on_shot("shots/00010.jpg")
    helper.on_shot("shots/00011.jpg")  # too soon after the last one
    run(helper)
    assert [(e["kind"], e.get("shot")) for e in out()] == [("question", "shots/00010.jpg"), ("skip", None)]


def test_nothing_is_spent_on_screens_or_expansions_that_have_nothing_to_do_with_the_meeting(
        tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    w = FakeWriter(lambda prompt: "SKIP" if "Look at" in prompt else "**Use a dict.**")
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=tmp_path / "n", auto=False, grab_screen=lambda: "shots/00007.jpg")
    helper.command({"cmd": "screen"})  # an unrelated screen: a note, no card
    time.sleep(0.3)
    helper.command({"cmd": "expand", "id": 1})  # it was skipped: nothing to expand, no call
    helper.command({"cmd": "ask", "text": "Fastest lookup structure?"})
    time.sleep(0.3)
    helper.command({"cmd": "expand", "id": 2})
    time.sleep(0.3)
    helper.command({"cmd": "expand", "id": 2})  # a second time: no call
    run(helper)
    kinds = [(e["kind"], e.get("trigger") or e.get("text")) for e in out() if e["kind"] in ("question", "skip", "notice")]
    assert kinds == [("question", "screen"), ("skip", None),
                     ("notice", "Nothing on your screen to answer for this meeting."),
                     ("question", "ask"), ("question", "expand"), ("notice", "Already expanded.")]
    assert len(w.calls) == 3
    assert "SKIP" in w.calls[0]["system"] and "SKIP" in w.calls[2]["system"]  # screen and expand may skip


def test_each_question_is_judged_once_and_small_talk_costs_nothing(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    w = FakeWriter("SKIP")
    engines.use(ai=w)
    helper = assist.Assistant(tmp_path, notes=tmp_path)
    for l in (Line("Them", 0, 2, "Hi everyone, how was your weekend?"),  # small talk: no call
              Line("Them", 2.5, 4, "Pretty good, thanks."),
              Line("Them", 6, 8, "Daniel, can you send the timeline by Wednesday?"),
              Line("Them", 8.3, 9, "Yes."),  # answers that follow don't ask again
              Line("Them", 9.2, 11, "I'll send it Wednesday morning.")):
        helper.on_line(l)
        time.sleep(0.1)
    run(helper)
    assert [e["question"] for e in out() if e["kind"] == "question"] == [
        "Daniel, can you send the timeline by Wednesday?"]
    assert len(w.calls) == 1


def test_answer_key_finds_the_question_behind_my_own_talking(tmp_path, monkeypatch, capsys):
    out = collect(monkeypatch, capsys)
    engines.use(ai=FakeWriter("**Token bucket.**"))
    helper = assist.Assistant(tmp_path, notes=tmp_path, auto=False)
    helper.on_line(Line("Them", 40, 42, "And a question for you."))
    helper.on_line(Line("Them", 42.2, 45, "How would you design a rate limiter?"))
    helper.on_line(Line("Them", 46, 48, "Take your time."))
    for i in range(12):
        helper.on_line(Line("Me", 50 + i * 3, 52 + i * 3, "So I think the first thing is this part"))
    helper.command({"cmd": "answer"})
    run(helper)
    assert [e["question"] for e in out() if e["kind"] == "question"] == ["How would you design a rate limiter?"]
