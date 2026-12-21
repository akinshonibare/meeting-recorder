"""Learned words: what the transcriber mishears, and what it should be.

Fixing a word in a meeting ("Alori" -> "Olori") rewrites that meeting's transcript, notes and
answers, and is remembered in words.json so every later transcript is corrected as it's written.
Claude is also told the right spellings, so it fixes near-misses in the notes too.
"""

from __future__ import annotations

import json
import re
from dataclasses import asdict
from pathlib import Path

from . import paths

WORDS_FILE = paths.DATA_DIR / "words.json"  # {"heard as": "should be", ...}


def load() -> dict[str, str]:
    try:
        return json.loads(WORDS_FILE.read_text())
    except (OSError, ValueError):
        return {}


def _save(words: dict[str, str]) -> None:
    WORDS_FILE.parent.mkdir(parents=True, exist_ok=True)
    WORDS_FILE.write_text(json.dumps(dict(sorted(words.items(), key=lambda kv: kv[0].lower())), indent=1) + "\n")


def learn(heard: str, correct: str) -> None:
    words = load()
    words = {h: c for h, c in words.items() if h.lower() != heard.lower()}
    words[heard] = correct
    _save(words)


def forget(heard: str) -> bool:
    words = load()
    kept = {h: c for h, c in words.items() if h.lower() != heard.lower()}
    _save(kept)
    return len(kept) != len(words)


def spellings() -> list[str]:
    """The right spellings, for telling Claude."""
    return sorted(set(load().values()), key=str.lower)


def _pattern(heard: str) -> re.Pattern:
    # Whole words only, any case; "I V" also matches "I-V" and "I  V".
    parts = [re.escape(w) for w in heard.split()]
    return re.compile(r"(?<!\w)" + r"[\s-]+".join(parts) + r"(?!\w)", re.IGNORECASE)


def apply(text: str, fixes: dict[str, str]) -> tuple[str, int]:
    total = 0
    # Longest first, so "Alori Wellness" wins over "Alori".
    for heard in sorted(fixes, key=len, reverse=True):
        if heard.strip():
            text, n = _pattern(heard).subn(fixes[heard], text)
            total += n
    return text, total


def fix_meeting(d: Path, fixes: dict[str, str]) -> int:
    """Rewrites the transcript, notes, past answers and title of the meeting in `d`. Returns how many
    places changed."""
    from .pipeline import Segment, read_meta, render_markdown, write_meta

    changed = 0
    meta = read_meta(d)
    tj = d / "transcript.json"
    if tj.exists():
        paras = [Segment(**p) for p in json.loads(tj.read_text())]
        for p in paras:
            p.text, n = apply(p.text, fixes)
            p.speaker, m = apply(p.speaker, fixes)
            changed += n + m
        if meta.get("title"):
            meta["title"], n = apply(meta["title"], fixes)
            changed += n
        names = meta.get("speaker_names") or {}
        for k in names:
            names[k], _ = apply(names[k], fixes)
        write_meta(d, meta)
        tj.write_text(json.dumps([asdict(p) for p in paras], indent=1) + "\n")
        (d / "transcript.md").write_text(render_markdown(meta, paras))

    s = d / "summary.md"
    if s.exists():
        text, n = apply(s.read_text(), fixes)
        if n:
            s.write_text(text)
            changed += n

    q = d / "questions.json"
    if q.exists():
        history = json.loads(q.read_text())
        n_total = 0
        for item in history:
            for key in ("question", "answer"):
                item[key], n = apply(item.get(key, ""), fixes)
                n_total += n
        if n_total:
            q.write_text(json.dumps(history, indent=1) + "\n")
            changed += n_total
    return changed
