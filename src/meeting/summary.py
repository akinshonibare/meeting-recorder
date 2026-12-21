"""Summaries and questions through the `claude` CLI, which runs on your Claude subscription (no API
key, no API credits). Claude gets the transcript text and, when there are any, the screen snapshots;
the audio never leaves the Mac."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import time
from pathlib import Path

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


def claude_bin() -> str | None:
    return shutil.which("claude") or next(
        (p for p in (Path.home() / ".local/bin/claude", Path("/opt/homebrew/bin/claude")) if p.exists()), None
    )


def summarize(d: Path, meta: dict, *, model: str | None = None, extra: str | None = None) -> Path:
    claude = claude_bin()
    if not claude:
        raise SystemExit("The `claude` command wasn't found. Install Claude Code, then run `meeting summarize` again.")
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
            "(shared slides, documents, dashboards) with the Read tool and use what they show: figures, titles, "
            "names. Skip ones that show unrelated apps. Screenshots: " + ", ".join(shots)
        )

    r = run_claude(claude, system, "Write the notes for this meeting transcript.", transcript, d,
                   model=model, read_files=bool(shots))
    if r.returncode != 0 or not r.stdout.strip():
        raise SystemExit(f"claude failed (exit {r.returncode}): {(r.stderr or r.stdout).strip()[:800]}")

    notes = r.stdout.strip()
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


def run_claude(claude, system: str, prompt: str, stdin: str, cwd: Path, *, model=None, read_files=False):
    # --tools and --allowedTools take a list, so a plain next argument would be read as another
    # tool name. Use the --flag=value form and end the options with "--" before the prompt.
    cmd = [str(claude), "-p", "--no-session-persistence", "--system-prompt", system]
    if read_files:
        cmd += ["--tools=Read", "--allowedTools=Read"]
    else:
        cmd += ["--tools="]
    model = model or os.environ.get("MEETING_CLAUDE_MODEL")
    if model:
        cmd += [f"--model={model}"]
    cmd += ["--", prompt]
    return subprocess.run(cmd, input=stdin, capture_output=True, text=True, cwd=cwd)


ASK_PROMPT = """You answer questions about one meeting, using its transcript (and its notes, when there are any).
The transcript comes from on-device speech recognition and speaker separation: words can be misheard and
speaker labels can be off at turn boundaries. "Me" is the person asking.

Answer directly and briefly in Markdown. Point to where things were said with [mm:ss] timestamps from the transcript.
If the meeting doesn't answer the question, say so plainly; never guess past what was said.
{shots}"""


def ask(d: Path, meta: dict, question: str, *, model: str | None = None) -> str:
    claude = claude_bin()
    if not claude:
        raise SystemExit("The `claude` command wasn't found.")
    context = (d / "transcript.md").read_text()
    if (d / "summary.md").exists():
        context = "NOTES\n\n" + (d / "summary.md").read_text() + "\n\nTRANSCRIPT\n\n" + context
    shots = pick_shots(d, limit=40)
    system = ASK_PROMPT.format(shots=(
        "Screenshots of the screen during the meeting are in this folder (the number is the second it was "
        "taken); read any that would help answer: " + ", ".join(shots)) if shots else "") + spelling_hint()
    r = run_claude(claude, system, question, context, d, model=model, read_files=bool(shots))
    if r.returncode != 0 or not r.stdout.strip():
        raise SystemExit(f"claude failed (exit {r.returncode}): {(r.stderr or r.stdout).strip()[:800]}")
    answer = r.stdout.strip()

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
