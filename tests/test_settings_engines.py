import json

import pytest

from meeting import engines, settings


def test_env_beats_config_file_beats_default(monkeypatch):
    settings.CONFIG_FILE.write_text(json.dumps({"claude_model": "opus", "transcriber": "parakeet"}))
    settings._file.cache_clear()
    assert settings.get("claude_model") == "opus"
    monkeypatch.setenv("MEETING_CLAUDE_MODEL", "sonnet")
    assert settings.get("claude_model") == "sonnet"
    assert settings.get("missing", "fallback") == "fallback"


def test_engines_are_picked_by_setting(monkeypatch):
    assert engines.transcriber().name == "parakeet"  # the default; nothing is loaded until used
    assert engines.diarizer().name == "sherpa"
    assert engines.notes_writer().name == "claude-cli"
    engines.use()
    monkeypatch.setenv("MEETING_TRANSCRIBER", "nope")
    with pytest.raises(SystemExit, match="Unknown transcriber 'nope'"):
        engines.transcriber()
