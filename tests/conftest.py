"""Tests run with stand-in engines and a temporary words file: no models, no Claude, nothing in
~/Meetings or the real data folder is touched."""

import pytest

from meeting import engines, events, settings, words


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setattr(words, "WORDS_FILE", tmp_path / "words.json")
    monkeypatch.setattr(settings, "CONFIG_FILE", tmp_path / "config.json")
    settings._file.cache_clear()
    monkeypatch.delenv("MEETING_APP", raising=False)
    events._errored = False
    engines.use()
    yield
    engines.use()
    settings._file.cache_clear()
