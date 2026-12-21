"""Turn a meeting folder's audio into transcript.md / transcript.json.

A meeting folder holds either
  * mic + system tracks from `meeting record` (mic.caf/system.caf while fresh, .m4a once processed), or
  * audio.m4a alone, from `meeting import`.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import time
from dataclasses import asdict
from difflib import SequenceMatcher
from pathlib import Path

from . import events, speech
from .events import AUDIO, VOICES, WORDS
from .speech import Segment

FFMPEG = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"


def say(msg: str) -> None:
    events.human(msg)


def ffmpeg(*args: str) -> None:
    subprocess.run([FFMPEG, "-hide_banner", "-loglevel", "error", "-y", *args], check=True)


def read_meta(d: Path) -> dict:
    p = d / "meta.json"
    return json.loads(p.read_text()) if p.exists() else {}


def write_meta(d: Path, meta: dict) -> None:
    (d / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")


def stamp(sec: float) -> str:
    sec = int(sec)
    h, m, s = sec // 3600, sec % 3600 // 60, sec % 60
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def track_source(d: Path, name: str) -> Path | None:
    for ext in ("caf", "m4a"):
        p = d / f"{name}.{ext}"
        if p.exists():
            return p
    return None


# ---------------------------------------------------------------- echo


def _words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def drop_echo(mine: list[Segment], theirs: list[Segment], slack: float = 1.5) -> list[Segment]:
    """Without headphones the mic also hears the call through the speakers, so the other
    people's words show up a second time as "Me". Drop a "Me" segment when its words are
    mostly what someone on the call was saying at that moment."""
    kept = []
    for m in mine:
        near = [t for t in theirs if t.start - slack < m.end and t.end + slack > m.start]
        if near:
            mw = _words(m.text)
            tw = _words(" ".join(t.text for t in near))
            if mw:
                overlap = sum(1 for w in mw if w in set(tw)) / len(mw)
                similar = SequenceMatcher(None, " ".join(mw), " ".join(tw)).find_longest_match().size
                if overlap >= 0.7 or similar >= 0.8 * len(" ".join(mw)):
                    continue
        kept.append(m)
    return kept


# ---------------------------------------------------------------- transcript


def label_clusters(raw, start_at: int, single_name: str | None):
    """Name diarization clusters "Speaker N" in order of first appearance."""
    order: dict[int, str] = {}
    for _, _, _, spk in sorted(raw):
        if spk not in order:
            order[spk] = f"Speaker {start_at + len(order)}"
    if single_name and len(order) == 1:
        order = {k: single_name for k in order}
    return [Segment(s, e, t, order[spk]) for s, e, t, spk in raw], len(order)


def paragraphs(segs: list[Segment], max_gap: float = 3.0) -> list[Segment]:
    out: list[Segment] = []
    for s in sorted(segs, key=lambda s: s.start):
        if out and out[-1].speaker == s.speaker and s.start - out[-1].end <= max_gap:
            out[-1] = Segment(out[-1].start, max(out[-1].end, s.end), out[-1].text + " " + s.text, s.speaker)
        else:
            out.append(Segment(s.start, s.end, s.text, s.speaker))
    return out


def render_markdown(meta: dict, paras: list[Segment]) -> str:
    speakers = list(dict.fromkeys(p.speaker for p in paras))
    lines = [
        f"# {meta.get('title') or 'Meeting'} (transcript)",
        "",
        f"{meta.get('started_at', '')[:16].replace('T', ' ')} · {stamp(meta.get('duration', 0))} · "
        f"Speakers: {', '.join(speakers) or 'none'}",
        "",
    ]
    for p in paras:
        lines += [f"**{p.speaker}** [{stamp(p.start)}]", p.text, ""]
    return "\n".join(lines)


# ---------------------------------------------------------------- the whole thing


def process(d: Path, *, room: bool | None = None, speakers: int | None = None, separate: bool = True) -> Path:
    """Audio in `d` -> transcript.md. Returns the transcript path."""
    meta = read_meta(d)
    if room is not None:
        meta["room"] = room
    if speakers is not None:
        meta["speakers"] = speakers
    room = bool(meta.get("room"))
    speakers = meta.get("speakers")
    t0 = time.time()

    work = d / ".work"
    work.mkdir(exist_ok=True)

    # 1. Audio: 16 kHz mono WAVs for the models, small m4a copies to keep.
    tracks: dict[str, Path] = {}
    names = ["audio"] if meta.get("imported") else ["mic", "system"]
    for name in names:
        src = track_source(d, name)
        if not src:
            continue
        wav = work / f"{name}.wav"
        ffmpeg("-i", str(src), "-ac", "1", "-ar", str(speech.RATE), "-c:a", "pcm_s16le", str(wav))
        tracks[name] = wav
    if not tracks:
        raise SystemExit(f"No audio found in {d}")

    raw_cafs = [p for p in (d / "mic.caf", d / "system.caf") if p.exists()]
    if raw_cafs:
        events.step(AUDIO, "saving compressed audio")
        for p in raw_cafs:
            ffmpeg("-i", str(p), "-ac", "1", "-c:a", "aac", "-b:a", "48k", str(p.with_suffix(".m4a")))
        if len(raw_cafs) == 2:
            ffmpeg("-i", str(d / "mic.caf"), "-i", str(d / "system.caf"), "-filter_complex",
                   "amix=inputs=2:normalize=0", "-ac", "1", "-c:a", "aac", "-b:a", "64k", str(d / "audio.m4a"))
        else:
            shutil.copy(raw_cafs[0].with_suffix(".m4a"), d / "audio.m4a")

    samples = {name: speech.load_wav(wav) for name, wav in tracks.items()}
    meta["duration"] = max(s.size for s in samples.values()) / speech.RATE

    def progress(label):
        def cb(done, total):
            pct = 100 * done // max(total, 1)
            if pct - cb.last < 5 and done < total:
                return  # every 5% is plenty
            cb.last = pct
            if events.app_mode():
                events.update(VOICES, f"{pct}%")
            else:  # one line that updates in place
                events.human(f"\r• separating speakers ({label}) {pct}%", end="\n" if done >= total else "")
        cb.last = -100
        return cb

    # 2. Words and who said them.
    segs: list[Segment] = []
    next_speaker = 1
    mine: list[Segment] = []
    theirs: list[Segment] = []

    for name in names:
        if name not in samples:
            continue
        x = samples[name]
        if speech.is_silent(x):
            say(f"• {name} track is silent, skipping")
            continue
        diarize = separate and (name == "system" or room or name == "audio")
        if diarize:
            try:
                raw = speech.transcribe_by_speaker(x, speakers, progress(name))
                single = "Them" if name == "system" else None
                named, n = label_clusters(raw, next_speaker, single)
                next_speaker += n
            except Exception as e:  # never lose the transcript over speaker separation
                say(f"• speaker separation failed ({e}); transcribing {name} without it")
                named = [Segment(s, e, t, "Them") for s, e, t in speech.transcribe(x)]
        else:
            events.step(WORDS, f"transcribing ({name})")
            label = "Me" if name == "mic" else "Them"
            named = [Segment(s, e, t, label) for s, e, t in speech.transcribe(x)]
        if name == "mic" and not room:
            mine = named
        else:
            theirs += named

    if mine and theirs:
        before = len(mine)
        mine = drop_echo(mine, theirs)
        if before - len(mine):
            say(f"• removed {before - len(mine)} echoed line(s) from your mic")
    segs = mine + theirs

    # 3. Learned words: fix what the transcriber is known to mishear.
    from . import words

    learned = words.load()
    if learned:
        fixed = 0
        for sg in segs:
            sg.text, n = words.apply(sg.text, learned)
            fixed += n
        if fixed:
            say(f"• corrected {fixed} learned word(s)")

    # 4. Names the person gave speakers before ("Speaker 2" -> "Samantha") survive a redo.
    # Speaker separation numbers speakers in the order they first talk, so the labels repeat.
    given = meta.get("speaker_names") or {}
    if given:
        for sg in segs:
            sg.speaker = given.get(sg.speaker, sg.speaker)

    # 5. Write it out.
    paras = paragraphs(segs)
    meta["transcribed_at"] = time.strftime("%Y-%m-%dT%H:%M:%S")
    write_meta(d, meta)
    (d / "transcript.json").write_text(json.dumps([asdict(p) for p in paras], indent=1) + "\n")
    out = d / "transcript.md"
    out.write_text(render_markdown(meta, paras))

    # Transcript is safe on disk: drop the big uncompressed recordings and scratch files.
    for p in raw_cafs:
        if p.with_suffix(".m4a").exists():
            p.unlink()
    shutil.rmtree(work, ignore_errors=True)
    say(f"• transcript done in {time.time() - t0:.0f}s ({stamp(meta['duration'])} of audio)")
    return out


# ---------------------------------------------------------------- renaming a speaker


def rename_speaker(d: Path, old: str, new: str) -> int:
    """'Speaker 2' -> 'Samantha' in the transcript and the notes. Returns how many lines changed."""
    tj = d / "transcript.json"
    paras = [Segment(**p) for p in json.loads(tj.read_text())]
    if old not in {p.speaker for p in paras}:
        raise SystemExit(f"No speaker called {old!r} in this meeting.")
    changed = 0
    for p in paras:
        if p.speaker == old:
            p.speaker = new
            changed += 1
    meta = read_meta(d)
    names = meta.setdefault("speaker_names", {})
    names[old] = new
    write_meta(d, meta)
    tj.write_text(json.dumps([asdict(p) for p in paras], indent=1) + "\n")
    (d / "transcript.md").write_text(render_markdown(meta, paras))
    s = d / "summary.md"
    if s.exists():
        # "Speaker 2 (likely Samantha)" -> "Samantha"; then plain "Speaker 2" -> "Samantha".
        pat = re.escape(old) + r"(?!\d)"
        text = re.sub(pat + r" \((?:likely|probably|possibly)?\s*[^)]*\)", new, s.read_text())
        # "Daniel (Speaker 2)" -> "Daniel", not "Daniel (Daniel)".
        text = re.sub(re.escape(new) + r" \(" + pat + r"\)", new, text)
        text = re.sub(pat, new, text)
        s.write_text(text)
    return changed
