from pathlib import Path

from meeting import events


def test_parse_capture():
    assert events.parse_capture("recording\n") == ("recording", [])
    assert events.parse_capture("level 0.120 0.030") == ("level", ["0.120", "0.030"])
    assert events.parse_capture("shot 00012.jpg") == ("shot", ["00012.jpg"])
    assert events.parse_capture("level loud quiet") is None
    assert events.parse_capture("meetcap: something on stderr") is None
    assert events.parse_capture("") is None


def test_app_events_only_in_app_mode(monkeypatch, capsys):
    events.step(events.WORDS, "transcribing (mic)")
    assert capsys.readouterr().err == "• transcribing (mic)\n"

    monkeypatch.setenv("MEETING_APP", "1")
    events.recording(Path("/m/x"))
    events.level(0.1234, 0.5)
    events.shot("00003.jpg")
    events.step(events.VOICES, "separating speakers", "")
    events.update(events.VOICES, "45%")
    events.saved(Path("/m/x"))
    err = capsys.readouterr().err.splitlines()
    assert err == ["@recording /m/x", "@level 0.123 0.500", "@shot 00003.jpg", "@step voices",
                   "• separating speakers", "@step voices 45%", "@saved /m/x", "Saved in: /m/x"]


def test_error_reported_once_with_message_on_one_line(monkeypatch, capsys):
    monkeypatch.setenv("MEETING_APP", "1")
    events.error("permission", "not allowed\nto record")
    events.error("failed", "a later, vaguer failure")
    assert capsys.readouterr().err == "@error permission not allowed to record\n"
