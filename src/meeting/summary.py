"""Notes and answers about a meeting: the prompts, and what the AI is given.

Which AI writes them is the `ai` setting (see engines/); by default the `claude` command on your
Claude subscription. It gets the transcript text and, when there are any, the screen snapshots;
the audio never leaves the Mac."""

from __future__ import annotations

import json
import time
from pathlib import Path

from . import engines

SYSTEM_PROMPT = """You turn meeting transcripts into notes. Reply with Markdown only: no preamble, no closing remarks.

The transcript comes from on-device speech recognition and speaker separation, so:
- Words can be misheard. Fix an obvious mishearing when context makes it clear (a product, company or person named correctly elsewhere); never invent content.
- "Me" is the person who recorded the meeting. Refer to them as "Me".
- Other labels ("Them", "Speaker 1", …) were assigned by voice and can be wrong at turn boundaries. Where the conversation reveals who a label is (someone is greeted or addressed by name, introduces themselves), use the name, and say how you know in the Speakers section.

Use exactly this structure, leaving out any section that would be empty:

# <short specific title for the meeting, no date>

**When:** {when} · **Length:** {length} · **Who:** <labels, with likely names in brackets>

## Summary
<3–6 sentences: what the meeting was for, what was settled, what's next.>

## Decisions
- <decision, with who made it if clear>

## Action items
- [ ] **<owner>**: <task> <(due date if one was said)>

## Discussion
### <topic>
- <the points that matter, with numbers, dates and names kept exact>

## Open questions
- <unresolved questions or disagreements>

## On screen
- [<mm:ss>] <what was shown and what matters in it> (only when screenshots were provided and showed something relevant)

## Speakers
- <label>: <who they probably are and the clue, with its [timestamp]; or "unknown">
"""


def spelling_hint() -> str:
    from . import words

    terms = words.spellings()
    if not terms:
        return ""
    return (
        "\n\nNames and terms that come up in these meetings, spelled correctly: " + ", ".join(terms)
        + ". Speech recognition often mishears them; when the transcript has something that sounds like one "
        "of them, write it this way."
    )


def _writer() -> engines.NotesWriter:
    w = engines.notes_writer()
    problem = w.problem()
    if problem:
        raise SystemExit(problem)
    return w


def _complete(w: engines.NotesWriter, **kw) -> str:
    try:
        return w.complete(**kw)
    except engines.EngineError as e:
        raise SystemExit(str(e)) from None


def summarize(d: Path, meta: dict, *, model: str | None = None, extra: str | None = None) -> Path:
    w = _writer()
    transcript = (d / "transcript.md").read_text()

    from .pipeline import stamp

    system = SYSTEM_PROMPT.format(
        when=meta.get("started_at", "")[:16].replace("T", " ") or "unknown",
        length=stamp(meta.get("duration", 0)),
    )
    if meta.get("title"):
        system += f"\nThe person who recorded it called this meeting: {meta['title']!r}. Use that as the title."
    if extra:
        system += f"\nAlso: {extra}"

    system += spelling_hint()

    marks = d / "marks.json"
    if marks.exists():
        times = sorted(m["t"] for m in json.loads(marks.read_text()))
        if times:
            system += (
                "\n\nDuring the meeting Me pressed 'mark this moment' at "
                + ", ".join(f"[{stamp(t)}]" for t in times)
                + ". Make sure the notes cover what was being said or shown just before each mark, and add a "
                "'## Marked moments' section (one bullet per mark, with its timestamp) just after the Summary."
            )

    shots = pick_shots(d)
    if shots:
        system += (
            "\n\nScreenshots were taken whenever the screen changed during the meeting. They are files in this "
            "folder; the number in each name is the second it was taken. Open the ones likely to matter "
            "(shared slides, documents, dashboards) and use what they show: figures, titles, "
            "names. Skip ones that show unrelated apps. Screenshots: " + ", ".join(shots)
        )

    notes = _complete(w, system=system, prompt="Write the notes for this meeting transcript.",
                      context=transcript, folder=d, files=shots, model=model)
    if notes.startswith("```"):
        notes = notes.strip("`").removeprefix("markdown").strip()
    out = d / "summary.md"
    out.write_text(notes + "\n\n---\nFull transcript: [transcript.md](transcript.md) · audio: [audio.m4a](audio.m4a)\n")
    return out


def pick_shots(d: Path, limit: int = 16) -> list[str]:
    """Up to `limit` screenshots spread across the meeting, as paths relative to the folder."""
    shots = sorted((d / "shots").glob("*.jpg")) if (d / "shots").is_dir() else []
    if len(shots) > limit:
        step = len(shots) / limit
        shots = [shots[int(i * step)] for i in range(limit)]
    return [f"shots/{p.name}" for p in shots]


ASK_PROMPT = """You answer questions about one meeting, using its transcript (and its notes, when there are any).
The transcript comes from on-device speech recognition and speaker separation: words can be misheard and
speaker labels can be off at turn boundaries. "Me" is the person asking.

Answer directly and briefly in Markdown. Point to where things were said with [mm:ss] timestamps from the transcript.
If the meeting doesn't answer the question, say so plainly; never guess past what was said.
{shots}"""


def ask(d: Path, meta: dict, question: str, *, model: str | None = None) -> str:
    w = _writer()
    context = (d / "transcript.md").read_text()
    if (d / "summary.md").exists():
        context = "NOTES\n\n" + (d / "summary.md").read_text() + "\n\nTRANSCRIPT\n\n" + context
    shots = pick_shots(d, limit=40)
    system = ASK_PROMPT.format(shots=(
        "Screenshots of the screen during the meeting are in this folder (the number is the second it was "
        "taken); read any that would help answer: " + ", ".join(shots)) if shots else "") + spelling_hint()
    answer = _complete(w, system=system, prompt=question, context=context, folder=d, files=shots, model=model)

    log = d / "questions.json"
    history = json.loads(log.read_text()) if log.exists() else []
    history.append({"question": question, "answer": answer, "at": time.strftime("%Y-%m-%dT%H:%M:%S")})
    log.write_text(json.dumps(history, indent=1) + "\n")
    return answer


def title_from(summary_path: Path) -> str | None:
    for line in summary_path.read_text().splitlines():
        if line.startswith("# "):
            return line[2:].strip()
    return None
