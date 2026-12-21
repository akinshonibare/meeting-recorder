"""The two line protocols around the engine, defined in one place.

1. Capture helper -> engine (bin/meetcap's stdout; see the top of capture/meetcap.swift):

       recording                 capture has started
       level <mic> <call>        sound levels 0–1, four times a second
       shot <file>               a screen snapshot was saved as shots/<file>

2. Engine -> menu bar app (stderr, only when MEETING_APP=1; parsed by app/EngineEvents.swift):

       @recording <folder>       recording has started into <folder>
       @level <mic> <call>       sound levels 0–1
       @shot <file>              a snapshot was saved as <folder>/shots/<file>
       @step <step> [detail]     processing reached <step>: audio | voices | words | notes
                                 (detail: e.g. "45%" while separating voices)
       @saved <folder>           finished; the meeting is in <folder> (it may have been renamed)
       @error <kind> <message>   kind: permission | failed
       @line <json>              live transcript (recording with --assist):
                                 {"speaker", "start", "end", "text", "final"}; final=false is the
                                 sentence still being spoken, replaced by the next line
       @assist <json>            suggested answers (see assist.py), by "kind":
                                 question {id, trigger, question, shot, parent} · delta {id, text}
                                 (append) · done {id} · skip {id} (drop it) · error {id, message} ·
                                 notice {text}. trigger: auto | answer | ask | screen | screen-auto |
                                 expand; shot: the screen picture it answers (shots/NNNNN.jpg);
                                 parent: for expand, the answer it expands

   Anything else on stderr is human-readable progress, shown only when something fails.
   Change a line here and in app/EngineEvents.swift together.

3. App -> engine (stdin of `meeting record --assist`, one JSON object per line):

       {"cmd": "answer"}                 answer what was just asked
       {"cmd": "screen"}                 answer what's on the screen now
       {"cmd": "expand", "id": 3}        a fuller version of answer 3
       {"cmd": "ask", "text": "..."}     answer a typed question
       {"cmd": "brief", "text": "..."}   what this meeting is about, used in every answer
       {"cmd": "auto", "on": true}       spot questions and answer them without being asked
       {"cmd": "web", "on": false}       allow web search
       {"cmd": "screen_auto", "on": true}  also look at each new screen by itself
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

# Processing steps, in order.
AUDIO, VOICES, WORDS, NOTES = "audio", "voices", "words", "notes"


class _Tee:
    def __init__(self, *streams):
        self.streams = streams

    def write(self, s):
        for st in self.streams:
            st.write(s)
            st.flush()
        return len(s)

    def flush(self):
        for st in self.streams:
            st.flush()


def keep_log(path: Path, what: str) -> None:
    """Also write everything printed to stderr to `path` (one run's worth; @level lines left out)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    f = open(path, "w")
    f.write(f"meeting {what}\n")

    class NoLevels:
        def write(self, s):
            if not s.startswith("@level"):
                f.write(s)

        def flush(self):
            f.flush()

    sys.stderr = _Tee(sys.__stderr__, NoLevels())


def app_mode() -> bool:
    return os.environ.get("MEETING_APP") == "1"


def _emit(line: str) -> None:
    if app_mode():
        print(line, file=sys.stderr, flush=True)


def human(text: str, end: str = "\n") -> None:
    """Progress for a person reading the terminal."""
    print(text, end=end, file=sys.stderr, flush=True)


# ---------------------------------------------------------------- engine -> app


def recording(folder: Path) -> None:
    _emit(f"@recording {folder}")


def level(mic: float, call: float) -> None:
    _emit(f"@level {mic:.3f} {call:.3f}")


def shot(file: str) -> None:
    _emit(f"@shot {file}")


def step(name: str, text: str, detail: str = "") -> None:
    """Reached a processing step: tells the app, and prints `• text` for people."""
    assert name in (AUDIO, VOICES, WORDS, NOTES), name
    _emit(f"@step {name} {detail}".rstrip())
    human(f"• {text}")


def update(name: str, detail: str) -> None:
    """New detail for the current step (e.g. a percentage); only the app shows it."""
    _emit(f"@step {name} {detail}".rstrip())


def line(data: dict) -> None:
    _emit("@line " + json.dumps(data, ensure_ascii=False))


def assist(data: dict) -> None:
    _emit("@assist " + json.dumps(data, ensure_ascii=False))


def parse_command(text: str) -> dict | None:
    """One app -> engine command line, or None if it isn't one."""
    try:
        cmd = json.loads(text)
    except ValueError:
        return None
    return cmd if isinstance(cmd, dict) and isinstance(cmd.get("cmd"), str) else None


def saved(folder: Path) -> None:
    _emit(f"@saved {folder}")
    human(f"Saved in: {folder}")


_errored = False


def error(kind: str, message: str) -> None:
    """Reports a failure once: the first, most specific report wins."""
    global _errored
    assert kind in ("permission", "failed"), kind
    if not _errored:
        _errored = True
        _emit(f"@error {kind} {' '.join(message.split())}")


# ---------------------------------------------------------------- capture helper -> engine


def parse_capture(line: str) -> tuple[str, list[str]] | None:
    """("recording" | "level" | "shot", args), or None for anything else."""
    parts = line.split()
    if not parts:
        return None
    kind, args = parts[0], parts[1:]
    if kind == "recording" and not args:
        return kind, args
    if kind == "level" and len(args) == 2:
        try:
            float(args[0]), float(args[1])
        except ValueError:
            return None
        return kind, args
    if kind == "shot" and len(args) == 1:
        return kind, args
    return None
