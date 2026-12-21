"""Assist: suggested answers while the meeting is happening, from what is said or what is on screen.

Voice: it follows the live transcript. When someone on the call seems to ask Me something, the
AI first judges, from the whole conversation and the brief, whether Me is really expected to
answer (not small talk, not a rhetorical question, not one already answered). Only then does it
suggest an answer.

Screen: on request (the app's "answer what's on screen") it takes a picture of the screen right
now, without the app's own windows, and answers the question or task shown there: a coding
problem, a question in the chat, a form. It can also look at each new screen by itself.

Answers come from:
  - the conversation so far,
  - Me's notes: the files in the assist folder (~/Library/Application Support/meeting-recorder/
    assist/: a CV, product FAQs, prices, an intake sheet…) and a brief typed for this meeting,
  - the web, only when turned on (slower).
They fit the question: a sentence for a quick fact, a developed answer Me can talk through for an
open or technical one. Any answer can be expanded. Answers stream to the app (events.assist) as
they are written, and are kept in <meeting>/assist.json.
"""

from __future__ import annotations

import json
import queue
import re
import threading
import time
from collections.abc import Callable
from dataclasses import asdict, dataclass, field
from pathlib import Path

from . import engines, events, paths, settings, words
from .live import Line

NOTES_DIR = paths.DATA_DIR / "assist"
INLINE_LIMIT = 80_000  # characters of notes put straight into the prompt; past that, Claude reads files
TEXT_TYPES = {".md", ".txt", ".csv", ".json", ".yaml", ".yml", ".html", ".rtf"}
RECENT = 240.0  # seconds of conversation given as context
SETTLE = 0.8  # after a question, wait this long in case the speaker keeps going
SCREEN_GAP = 20.0  # looking at new screens by itself: at most once per this many seconds

NOTES_README = """Put anything here that Assist should know when it suggests answers during a meeting:
your CV, notes about your work or business, product FAQs, prices, an intake form with your answers,
code snippets. Plain text and Markdown work best; PDFs and other files are read when needed.
"""

SYSTEM = """You help "Me" (the person using this app) during a live meeting by suggesting what to say.
Me reads your answer mid-conversation, so make it easy to pick up at a glance and then talk through.

How to answer: Me only glances at it mid-sentence, so it must be readable in two seconds.
- First line: the answer itself in **bold**, at most 12 words, something Me can say straight away.
- Then at most 3 bullets ("- "), never more, at most 10 words each: talking points to speak from, key words first,
  not sentences to read out. A quick factual question gets the bold line only.
- No paragraphs, no preamble, no headings, nothing over 60 words in all.
- Technical or open questions (explain, design, compare, how would you): the bold line names the
  approach; the bullets give the key steps, the main trade-off or the complexity. Code only if Me is
  asked to write code: then at most 12 lines in a code block after the bullets.
- Write it the way Me would say it: first person where it fits, plain spoken English.
- Facts about Me, Me's work or business (background, prices, availability, policies): only from Me's
  notes and the conversation. If they don't say, write "Not in your notes" and suggest an honest way to
  answer. Never invent personal facts, numbers or promises.
- Markdown: only the bold first line, "- " bullets and code blocks. No "Great question".{web}{skip}"""

VOICE_SKIP = """

First decide whether to answer at all. Answer only if all of these hold:
1. Someone else in the call has just asked Me something, or given Me a task, that Me is now expected to
   respond to (look at the last few lines of the conversation).
2. It makes sense in this conversation and fits what the meeting is about (see the brief). Not small
   talk, a filler or rhetorical question ("right?", "you know?", "how are you?"), a question meant for
   someone else, or something read out or quoted.
3. Me hasn't already answered it, and it isn't one listed under ALREADY SUGGESTED.
4. A suggestion would help: it needs knowledge, facts from Me's notes, or a thought-through answer,
   not a yes/no Me obviously knows.
If any of these fails, reply exactly SKIP and nothing else."""

SCREEN_SKIP = """

First decide whether to answer at all. Answer only if the screen shows a question, task or form that
Me is working on and that fits this meeting (see the brief and the conversation). Other apps, this
assistant, the desktop, or anything unrelated to the meeting: reply exactly SKIP and nothing else."""

EXPAND_SKIP = """

If the earlier suggestion isn't about something in this meeting, or there is nothing useful to add,
reply exactly SKIP and nothing else."""

WEB_RULE = """
- You may search the web, but only when the question needs current or outside facts; keep it quick."""

SCREEN_PROMPT = (
    "Look at {shot}: Me's screen right now (this app's own windows are left out). Find the question, "
    "task or form Me is dealing with there (a coding problem, a question in a chat or document, an "
    "intake form…); if there are several, the one the conversation is about, else the most prominent. "
    "Start with one line: On screen: what is being asked, in at most 8 words (not bold). Then "
    "answer it as above. "
    "Answer only what is on the screen: questions spoken on the call are answered separately, so never "
    "fall back to one of those."
)

# Said last, where it's followed best.
SHORT = (" Format: the bold answer line (12 words at most), then at most 3 bullets of at most 10 words. "
         "Nothing else.")

QUESTION_START = re.compile(
    r"^(so,? |and |okay,? |ok,? |alright,? |now,? |then,? )*"
    r"(who|what|when|where|why|how|which|whose|is|are|was|were|do|does|did|can|could|would|will|"
    r"should|have|has|may|tell me|walk me|explain|describe|talk me|give me|show me|write|implement|"
    r"design|define|name|let's say|suppose|imagine)\b",
    re.I,
)
FILLER = re.compile(r"^(right|you know|okay|ok|yeah|yes|no|really|isn't it|don't you think|how are you)\W*$", re.I)


# Small talk nobody needs help answering: dropped without asking the AI.
SMALL_TALK = re.compile(
    r"\b(how (was|were) (your|the) (weekend|week|day|holiday|holidays|trip|break|morning)|how are you|"
    r"how('s| is) it going|how have you been|how('s| is) (your|the) (day|week|weekend) (been|going)|"
    r"what('s| is) up|you know what i mean|can you (hear|see) me|am i (on )?mute|is my (audio|screen))\b", re.I)


def looks_like_question(text: str) -> bool:
    """A cheap first look: could this be worth asking the AI about? The AI makes the real call."""
    t = text.strip()
    if len(t.split()) < 3 or FILLER.match(t) or SMALL_TALK.search(t):
        return False
    return "?" in t or bool(QUESTION_START.match(t))


def notes_folder() -> Path:
    folder = Path(settings.get("assist_dir") or NOTES_DIR).expanduser()
    if not folder.exists():
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "README.txt").write_text(NOTES_README)
    return folder


def load_notes(folder: Path) -> tuple[str, list[str]]:
    """(text put straight into the prompt, other files Claude may open, as absolute paths)."""
    inline, others, used = [], [], 0
    for p in sorted(folder.rglob("*")):
        if not p.is_file() or p.name.startswith(".") or p.name == "README.txt":
            continue
        if p.suffix.lower() in TEXT_TYPES:
            text = p.read_text(errors="replace").strip()
            if used + len(text) <= INLINE_LIMIT:
                inline.append(f"=== {p.relative_to(folder)} ===\n{text}")
                used += len(text)
                continue
        others.append(str(p))
    return "\n\n".join(inline), others


@dataclass
class Answer:
    id: int
    trigger: str  # auto | answer | ask | screen | screen-auto | expand
    question: str
    text: str = ""
    status: str = "thinking"  # thinking | answering | done | skipped | error
    shot: str | None = None  # the screen picture it answered, for screen answers
    parent: int | None = None  # for expand: the answer it expands
    at: str = field(default_factory=lambda: time.strftime("%Y-%m-%dT%H:%M:%S"))


class Assistant:
    def __init__(self, meeting: Path, *, notes: Path | None = None, brief: str = "", auto: bool = True,
                 web: bool = False, screen_auto: bool = False, model: str | None = None,
                 grab_screen: Callable[[], str | None] | None = None):
        self.meeting = meeting  # assist.json goes here; screen pictures are in its shots/
        self.notes = notes or notes_folder()
        self.brief = brief
        self.auto = auto
        self.web = web
        self.screen_auto = screen_auto
        self.model = model or settings.get("assist_model", "sonnet")
        self.grab_screen = grab_screen
        self.lines: list[Line] = []
        self.answers: list[Answer] = []
        self._jobs: queue.Queue = queue.Queue()
        self._timer: threading.Timer | None = None
        self._lock = threading.Lock()
        self._busy = False
        self._last_screen = 0.0
        self._ids = 0
        self._pending: Line | None = None  # a question waiting for its speaker to finish
        self._judged: set[float] = set()  # questions already sent to the AI (by start time): never twice
        self._thread = threading.Thread(target=self._work, daemon=True)
        self._thread.start()

    # ---------------------------------------------------------------- input

    def on_line(self, line: Line) -> None:
        if not line.final:
            return
        with self._lock:
            self.lines.append(line)
            # Lines from Me don't cancel a pending answer: the mic often catches a stray word, and
            # the AI is told to skip a question Me has already answered.
            if not self.auto or line.speaker == "Me":
                return
            if looks_like_question(line.text):
                self._pending = line
            elif not (self._pending and line.start - self._pending.end < 4):
                return  # not a question, and none waiting
            # Wait until the speaker has finished; then the question is judged once.
            if self._timer:
                self._timer.cancel()
            self._timer = threading.Timer(SETTLE, self._settled)
            self._timer.daemon = True
            self._timer.start()

    def _settled(self) -> None:
        with self._lock:
            line, self._pending, self._timer = self._pending, None, None
            if not line or line.start in self._judged:
                return
            self._judged.add(line.start)
        self._jobs.put(("auto", line))

    def on_shot(self, shot: str) -> None:
        """The screen settled on something new (shots/NNNNN.jpg)."""
        if self.screen_auto and not self._busy and time.time() - self._last_screen >= SCREEN_GAP:
            self._last_screen = time.time()
            self._jobs.put(("screen-auto", shot))

    def command(self, cmd: dict) -> None:
        """A command from the app (see events.py)."""
        kind = cmd.get("cmd")
        if kind == "answer":
            self._jobs.put(("answer", None))
        elif kind == "screen":
            self._jobs.put(("screen", None))
        elif kind == "ask" and str(cmd.get("text", "")).strip():
            self._jobs.put(("ask", str(cmd["text"]).strip()))
        elif kind == "expand" and isinstance(cmd.get("id"), int):
            self._jobs.put(("expand", cmd["id"]))
        elif kind == "brief":
            self.brief = str(cmd.get("text", ""))
        elif kind == "auto":
            self.auto = bool(cmd.get("on"))
        elif kind == "web":
            self.web = bool(cmd.get("on"))
        elif kind == "screen_auto":
            self.screen_auto = bool(cmd.get("on"))

    def close(self, wait: float = 60) -> None:
        """Lets the answer in progress finish (up to `wait` seconds), then stops."""
        if self._timer:
            self._timer.cancel()
        self._jobs.put(None)
        self._thread.join(timeout=wait)

    # ---------------------------------------------------------------- answering

    def _work(self) -> None:
        while True:
            job = self._jobs.get()
            if job is None:
                return
            # Automatic triggers that piled up while busy: only the newest of each kind matters.
            if job[0] in ("auto", "screen-auto") and any(j and j[0] == job[0] for j in list(self._jobs.queue)):
                continue
            self._busy = True
            try:
                self._answer(*job)
            except Exception as e:  # never take the recording down
                events.human(f"! assist: {e}")
            finally:
                self._busy = False

    def _conversation(self) -> str:
        with self._lock:
            lines = list(self.lines)
        if not lines:
            return "(nothing said yet)"
        last = lines[-1].end
        recent = [l for l in lines if l.end >= last - RECENT] or lines[-6:]
        from .pipeline import stamp

        return "\n".join(f"[{stamp(l.start)}] {l.speaker}: {l.text}" for l in recent)

    def _latest_question(self) -> Line | None:
        """The last thing someone else asked in the last few minutes (Me's own lines don't count),
        or failing that the last thing they said."""
        with self._lock:
            lines = [l for l in self.lines if l.speaker != "Me"]
        if not lines:
            return None
        lines = [l for l in lines if l.end >= lines[-1].end - RECENT]
        return next((l for l in reversed(lines) if looks_like_question(l.text)), lines[-1])

    def _question_text(self, line: Line) -> str:
        """The question as asked: the line, with a short lead-in just before it ("Daniel," "So,")."""
        with self._lock:
            before = [l for l in self.lines if l.speaker == line.speaker and l.end <= line.start]
        if before and line.start - before[-1].end < 1.0 and len(before[-1].text.split()) <= 3:
            return f"{before[-1].text} {line.text}"
        return line.text

    def _answer(self, trigger: str, arg) -> None:
        shot = parent = None
        if trigger in ("auto", "answer"):
            line = arg if trigger == "auto" else self._latest_question()
            question = self._question_text(line) if line else ""
            if not question:
                events.assist({"kind": "notice", "text": "Nothing has been asked yet."})
                return
        elif trigger == "ask":
            question = arg
        elif trigger == "expand":
            parent = next((a for a in self.answers if a.id == arg and a.status == "done"), None)
            if not parent:
                return
            if any(a.parent == parent.id for a in self.answers):
                events.assist({"kind": "notice", "text": "Already expanded."})
                return  # no second call for the same thing
            question, shot = parent.question, parent.shot
        else:  # screen, screen-auto
            shot = arg or (self.grab_screen() if self.grab_screen else None)
            if not shot:
                events.assist({"kind": "notice", "text": "Couldn't take a picture of the screen."})
                return
            question = "What's on your screen"

        self._ids += 1
        answer = Answer(id=self._ids, trigger=trigger, question=question, shot=shot,
                        parent=parent.id if parent else None)
        self.answers.append(answer)
        events.assist({"kind": "question", "id": answer.id, "trigger": trigger, "question": question,
                       "shot": shot, "parent": answer.parent})

        notes, files = load_notes(self.notes)
        skip = {"auto": VOICE_SKIP, "screen": SCREEN_SKIP, "screen-auto": SCREEN_SKIP,
                "expand": EXPAND_SKIP}.get(trigger, "")
        system = SYSTEM.format(web=WEB_RULE if self.web else "", skip=skip)
        spellings = words.spellings()
        if spellings:
            system += "\n\nCorrect spellings of names and terms: " + ", ".join(spellings) + "."
        if files:
            system += ("\n\nMore of Me's notes are files you can open with the Read tool when they may "
                       "help: " + ", ".join(files))
        done = [a for a in self.answers if a.status == "done"][-6:]
        context = (
            "ME'S NOTES\n\n" + (notes or "(none)")
            + ("\n\nBRIEF FOR THIS MEETING\n\n" + self.brief if self.brief.strip() else "")
            + "\n\nTHE CONVERSATION SO FAR (live transcript, may have mistakes)\n\n" + self._conversation()
            + ("\n\nALREADY SUGGESTED\n\n" + "\n".join(f"- {a.question}" for a in done) if done else "")
        )
        if trigger == "ask":
            prompt = f"Me asks you: {question}" + SHORT
        elif trigger == "answer":
            prompt = f"Suggest what Me could say to the latest question: {question}" + SHORT
        elif trigger == "auto":
            prompt = "Suggest what Me could say now, or SKIP." + SHORT
        elif trigger == "expand":
            prompt = (f"Me wants more on this. The question: {question}\n\nYour earlier suggestion:\n"
                      f"{parent.text}\n\nGive a fuller version, still glanceable: the bold first line, then "
                      "up to 6 short bullets (the reasoning, a concrete example), then a line "
                      "**Likely follow-ups** and up to 2 bullets of the form 'question? short answer'. "
                      "At most 150 words; code only if it helps, at most 20 lines.")
            if shot:
                prompt += f" The screen it was about is {shot}."
        else:
            prompt = SCREEN_PROMPT.format(shot=shot) + (" Or SKIP." if trigger == "screen-auto" else "") + SHORT

        tools = (["Read"] if files or shot else []) + (["WebSearch", "WebFetch"] if self.web else [])
        try:
            for piece in engines.notes_writer().stream(system=system, prompt=prompt, context=context,
                                                       folder=self.meeting, also=[self.notes],
                                                       tools=tools, model=self.model):
                answer.text += piece
                if answer.status == "thinking":
                    start = answer.text.lstrip()
                    if not start or (skip and len(start) < 5 and "SKIP".startswith(start)):
                        continue  # may be the start of SKIP: hold it back until it can't be
                    answer.status = "answering"
                    piece = start  # everything held back so far
                events.assist({"kind": "delta", "id": answer.id, "text": piece})
        except engines.EngineError as e:
            answer.status = "error"
            events.assist({"kind": "error", "id": answer.id, "message": str(e)[:300]})
            self._save()
            return

        if skip and answer.text.strip().rstrip(".").upper() == "SKIP":
            answer.status = "skipped"
            self.answers.remove(answer)
            events.assist({"kind": "skip", "id": answer.id})
            why = {"screen": "Nothing on your screen to answer for this meeting.",
                   "expand": "Nothing more to add to that one."}.get(trigger)
            if why:
                events.assist({"kind": "notice", "text": why})
            return
        answer.text = answer.text.strip()
        answer.status = "done"
        events.assist({"kind": "done", "id": answer.id})
        if not events.app_mode():
            events.human(f"\n💬 {question}\n{answer.text}\n")
        self._save()

    def _save(self) -> None:
        kept = [asdict(a) for a in self.answers if a.status in ("done", "error")]
        (self.meeting / "assist.json").write_text(json.dumps(kept, indent=1) + "\n")
