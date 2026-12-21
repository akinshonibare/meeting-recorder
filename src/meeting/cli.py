"""meeting: record a meeting, transcribe it on this Mac, summarize it with Claude."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

from . import events, paths, pipeline
from .events import AUDIO, NOTES
from .pipeline import read_meta, say, stamp, write_meta

PIDFILE = paths.MEETINGS_DIR / ".recording.json"


# ---------------------------------------------------------------- helpers


def safe_name(s: str) -> str:
    s = re.sub(r'[/:\\"*?<>|]+', "-", s).strip(" .-")
    return s[:80]


def meter(level: float) -> str:
    """A five-step bar for a 0–1 sound level (speech sits around 0.02–0.2)."""
    import math

    steps = 0 if level < 0.002 else min(5, int((math.log10(level) + 2.7) / 0.45) + 1)
    return "▮" * steps + "▯" * (5 - steps)


def new_folder(title: str | None) -> Path:
    now = datetime.now()
    name = now.strftime("%Y-%m-%d %H%M")
    if title:
        name += f" - {safe_name(title)}"
    d = paths.MEETINGS_DIR / name
    n = 2
    while d.exists():
        d = paths.MEETINGS_DIR / f"{name} ({n})"
        n += 1
    d.mkdir(parents=True)
    write_meta(d, {"title": title, "started_at": now.isoformat(timespec="seconds")})
    return d


def all_meetings() -> list[Path]:
    if not paths.MEETINGS_DIR.exists():
        return []
    return sorted(p for p in paths.MEETINGS_DIR.iterdir() if p.is_dir() and (p / "meta.json").exists())


def find(arg: str | None) -> Path:
    if arg and Path(arg).expanduser().is_dir():
        return Path(arg).expanduser().resolve()
    meetings = all_meetings()
    if not meetings:
        raise SystemExit(f"No meetings in {paths.MEETINGS_DIR} yet.")
    if not arg or arg == "latest":
        return meetings[-1]
    hits = [m for m in meetings if arg.lower() in m.name.lower()]
    if not hits:
        raise SystemExit(f"No meeting matching {arg!r}. Try `meeting list`.")
    return hits[-1]


def finish(d: Path, *, summarize: bool, model: str | None = None, extra: str | None = None,
           **process_kw) -> Path:
    """Transcribe, then summarize, then name the folder after the meeting."""
    pipeline.process(d, **process_kw)
    if not summarize:
        events.saved(d)
        return d
    from . import summary

    meta = read_meta(d)
    events.step(NOTES, "writing the notes")
    try:
        out = summary.summarize(d, meta, model=model, extra=extra)
    except SystemExit as e:
        say(f"! Summary failed: {e}\nThe transcript is saved; retry with: meeting summarize \"{d.name}\"")
        events.saved(d)
        return d

    if not meta.get("title"):
        title = summary.title_from(out)
        if title:
            meta["title"] = title
            write_meta(d, meta)
            target = d.with_name(f"{d.name} - {safe_name(title)}")
            if not target.exists():
                d = d.rename(target)
    print()
    print((d / "summary.md").read_text())
    events.saved(d)
    return d


# ---------------------------------------------------------------- commands


def cmd_record(a) -> None:
    meetcap = paths.meetcap()
    if not meetcap:
        raise SystemExit("The capture helper isn't built. Run ./install.sh in the meeting-recorder folder.")
    if PIDFILE.exists():
        info = json.loads(PIDFILE.read_text())
        try:
            os.kill(info["pid"], 0)
            raise SystemExit(f"Already recording into {info['dir']} (stop it with `meeting stop`).")
        except ProcessLookupError:
            PIDFILE.unlink()

    d = new_folder(a.title)
    meta = read_meta(d)
    meta.update(room=a.room, speakers=a.speakers, shots=not a.no_shots, video=a.video)
    write_meta(d, meta)

    cmd = [str(meetcap), str(d)]
    if not a.no_shots:
        cmd.append("--shots")
    if a.video:
        cmd.append("--video")
    if a.assist:
        cmd.append("--live")
        if a.no_shots and a.screen_auto:
            cmd.append("--shots")  # looking at new screens needs the snapshots
    proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, bufsize=1)
    first = events.parse_capture(proc.stdout.readline())
    if not first or first[0] != "recording":
        proc.wait()
        err = proc.stderr.read().strip() or "Recording didn't start."
        shutil.rmtree(d, ignore_errors=True)
        # meetcap always adds a hint about permissions; judge by the error itself.
        cause = " ".join(l for l in err.splitlines() if not l.startswith("If this is a permission error")).lower()
        denied = any(k in cause for k in ("tcc", "declined", "not authorized", "permission denied", "not permitted"))
        events.error("permission" if denied else "failed", err)
        raise SystemExit(err)

    # meetcap keeps talking on stdout: sound levels and snapshots. Keep the latest.
    live = {"mic": 0.0, "call": 0.0, "shots": 0}
    screen = Screen(proc)

    def listen():
        for line in proc.stdout:
            msg = events.parse_capture(line)
            if not msg:
                continue
            kind, args = msg
            if kind == "level":
                live["mic"], live["call"] = float(args[0]), float(args[1])
            elif kind == "shot":
                live["shots"] += 1
                events.shot(args[0])
                screen.saw(args[0])

    app_mode = events.app_mode()
    threading.Thread(target=listen, daemon=True).start()

    # A process started in the background (by the menu bar app, or `&`) inherits SIGINT as
    # *ignored*, so Python never turns it into KeyboardInterrupt. Install the handlers ourselves.
    def stop_requested(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGINT, stop_requested)
    signal.signal(signal.SIGTERM, stop_requested)

    transcript = helper = None
    if a.assist:
        transcript, helper = start_assist(d, a, screen)

    PIDFILE.write_text(json.dumps({"pid": os.getpid(), "dir": str(d)}))
    started = time.time()
    where = "in the room" if a.room else "you + the call"
    events.recording(d)
    try:
        while proc.poll() is None:
            if app_mode:
                events.level(live["mic"], live["call"])
                time.sleep(0.25)
            else:
                shots = f"  {live['shots']} screens" if live["shots"] else ""
                print(f"\r\033[31m●\033[0m Recording {stamp(time.time() - started)}  ({where})  "
                      f"mic {meter(live['mic'])} call {meter(live['call'])}{shots}  "
                      f"Ctrl-C or `meeting stop` to finish ", end="", file=sys.stderr, flush=True)
                time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                proc.terminate()
        PIDFILE.unlink(missing_ok=True)
    if transcript:
        transcript.stop()
        helper.close()
        for f in d.glob("*.live"):
            f.unlink()
    if not app_mode:
        say("")
    events.step(AUDIO, f"stopped after {stamp(time.time() - started)}")
    if proc.returncode not in (0, None):
        say((proc.stderr.read() or "").strip())

    if not any((d / f).exists() for f in ("mic.caf", "system.caf")):
        raise SystemExit("Nothing was recorded.")
    try:
        finish(d, summarize=not a.no_summary, model=a.model, extra=a.prompt)
    except KeyboardInterrupt:
        say(f"\nInterrupted. The audio is saved; finish later with: meeting process \"{d.name}\"")


class Screen:
    """Pictures of the screen from meetcap: on request (SIGUSR1), and the ones it takes by itself."""

    def __init__(self, proc):
        self.proc = proc
        self.helper = None
        self._waiting = threading.Event()
        self._got: str | None = None

    def saw(self, name: str) -> None:
        if self._waiting.is_set():
            self._got = name
            self._waiting.clear()
        elif self.helper:
            self.helper.on_shot(f"shots/{name}")

    def grab(self, timeout: float = 5.0) -> str | None:
        """A picture of the screen now, as shots/NNNNN.jpg."""
        self._got = None
        self._waiting.set()
        self.proc.send_signal(signal.SIGUSR1)
        deadline = time.time() + timeout
        while self._waiting.is_set() and time.time() < deadline:
            time.sleep(0.05)
        self._waiting.clear()
        return f"shots/{self._got}" if self._got else None


def start_assist(d: Path, a, screen: Screen):
    """Live transcript + suggested answers while recording. Commands come on stdin from the app."""
    from . import assist, live

    helper = assist.Assistant(d, brief=a.brief or "", web=a.web, auto=not a.no_auto,
                              screen_auto=a.screen_auto, grab_screen=screen.grab)
    screen.helper = helper

    def on_line(line):
        events.line(line.__dict__)
        helper.on_line(line)

    transcript = live.LiveTranscript(d, on_line, room=a.room)
    transcript.start()

    if events.app_mode():
        def commands():
            for text in sys.stdin:
                cmd = events.parse_command(text)
                if cmd:
                    helper.command(cmd)

        threading.Thread(target=commands, daemon=True).start()
    else:
        say(f"Assist is on: answers appear here. Your notes for it: {assist.notes_folder()}")
    return transcript, helper


def cmd_stop(a) -> None:
    if not PIDFILE.exists():
        raise SystemExit("Not recording.")
    info = json.loads(PIDFILE.read_text())
    try:
        os.kill(info["pid"], signal.SIGINT)
        print(f"Stopping. Notes will appear in {info['dir']}")
    except ProcessLookupError:
        PIDFILE.unlink()
        raise SystemExit("Not recording (stale state cleared).")


def cmd_import(a) -> None:
    src = Path(a.file).expanduser()
    if not src.exists():
        raise SystemExit(f"{src} doesn't exist.")
    d = new_folder(a.title)
    meta = read_meta(d)
    meta.update(imported=str(src), room=True, speakers=a.speakers,
                started_at=datetime.fromtimestamp(src.stat().st_mtime).isoformat(timespec="seconds"))
    write_meta(d, meta)
    events.step(AUDIO, f"importing {src.name}")
    pipeline.ffmpeg("-i", str(src), "-vn", "-ac", "1", "-c:a", "aac", "-b:a", "64k", str(d / "audio.m4a"))
    finish(d, summarize=not a.no_summary, model=a.model, extra=a.prompt)


def cmd_process(a) -> None:
    d = find(a.meeting)
    room = True if a.room else False if a.call else None
    finish(d, summarize=not a.no_summary, model=a.model, extra=a.prompt, room=room, speakers=a.speakers,
           separate=not a.no_speakers)


def cmd_summarize(a) -> None:
    from . import summary

    d = find(a.meeting)
    if not (d / "transcript.md").exists():
        raise SystemExit("No transcript yet. Run `meeting process` first.")
    events.step(NOTES, "writing the notes")
    out = summary.summarize(d, read_meta(d), model=a.model, extra=a.prompt)
    print(out.read_text())
    events.saved(d)


def cmd_rename_speaker(a) -> None:
    d = find(a.meeting)
    new = a.new.strip()
    if not new:
        raise SystemExit("The new name is empty.")
    n = pipeline.rename_speaker(d, a.old, new)
    print(f"Renamed {a.old} to {new} in {n} place(s).")


def cmd_fix(a) -> None:
    from . import words

    heard, correct = a.heard.strip(), a.correct.strip()
    if not heard or not correct:
        raise SystemExit("Give both the word as heard and how it should be written.")
    fixes = {heard: correct}
    targets = all_meetings() if a.all else [find(a.meeting)]
    total = 0
    for d in targets:
        total += words.fix_meeting(d, fixes)
    where = f"{len(targets)} meeting(s)" if a.all else "this meeting"
    print(f"Fixed {total} place(s) in {where}.")
    if not a.once:
        words.learn(heard, correct)
        print(f"Learned: {heard!r} will be written {correct!r} in future transcripts.")


def cmd_words(a) -> None:
    from . import words

    if a.forget:
        print("Forgotten." if words.forget(a.forget) else f"No learned word {a.forget!r}.")
        return
    learned = words.load()
    if a.json:
        print(json.dumps(learned))
        return
    if not learned:
        print("No learned words yet. Fix one with: meeting fix MEETING 'heard as' 'should be'")
    for heard, correct in learned.items():
        print(f"{heard}  →  {correct}")


def cmd_ask(a) -> None:
    from . import summary

    d = find(a.meeting)
    if not (d / "transcript.md").exists():
        raise SystemExit("No transcript yet.")
    say("• asking Claude")
    print(summary.ask(d, read_meta(d), a.question, model=a.model))


def cmd_list(a) -> None:
    meetings = all_meetings()
    if not meetings:
        print(f"No meetings in {paths.MEETINGS_DIR} yet.")
        return
    for m in meetings[-a.n:]:
        meta = read_meta(m)
        state = "summary" if (m / "summary.md").exists() else "transcript" if (m / "transcript.md").exists() else "audio only"
        print(f"{m.name:70.70}  {stamp(meta.get('duration', 0)):>8}  {state}")


def cmd_open(a) -> None:
    d = find(a.meeting)
    for f in ("summary.md", "transcript.md"):
        if (d / f).exists():
            subprocess.run(["open", str(d / f)])
            return
    subprocess.run(["open", str(d)])


def cmd_doctor(a) -> None:
    from . import engines

    ok = True

    def line(good: bool, what: str, fix: str = "") -> None:
        nonlocal ok
        ok &= good
        print(f"{'✓' if good else '✗'} {what}" + (f"\n    → {fix}" if fix and not good else ""))

    line(bool(shutil.which("ffmpeg")), "ffmpeg", "brew install ffmpeg")
    mc = paths.meetcap()
    line(bool(mc), f"capture helper {mc or ''}", "run ./install.sh")
    if mc:
        r = subprocess.run([str(mc), "--check"], capture_output=True, text=True)
        line(r.returncode == 0, "permission to record system audio",
             "System Settings > Privacy & Security > Screen & System Audio Recording: allow your terminal app")
    for e in (engines.transcriber(), engines.diarizer()):
        line(True, e.status())
    ai = engines.notes_writer()
    line(ai.problem() is None, f"notes by {ai.name}", ai.problem() or "")
    print(f"  meetings folder: {paths.MEETINGS_DIR}")
    sys.exit(0 if ok else 1)


# ---------------------------------------------------------------- argparse


def main(argv=None) -> None:
    p = argparse.ArgumentParser(prog="meeting", description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)

    def summary_opts(sp):
        sp.add_argument("--no-summary", action="store_true", help="transcript only, skip Claude")
        sp.add_argument("--model", help="Claude model for the summary (e.g. sonnet, opus)")
        sp.add_argument("--prompt", help="extra instruction for the summary, e.g. 'focus on hiring'")

    r = sub.add_parser("record", help="record until Ctrl-C, then transcribe and summarize")
    r.add_argument("title", nargs="?", help="optional; Claude names it otherwise")
    r.add_argument("--room", action="store_true",
                   help="in-person meeting: tell apart the voices your mic hears (default: mic = Me)")
    r.add_argument("--speakers", type=int, help="how many voices to expect (other side of the call, or the room)")
    r.add_argument("--no-shots", action="store_true", help="don't save pictures of the screen when it changes")
    r.add_argument("--video", action="store_true", help="also record a video of the screen (large files)")
    r.add_argument("--assist", action="store_true",
                   help="live transcript and suggested answers to questions you're asked")
    r.add_argument("--brief", help="with --assist: what this meeting is about, e.g. 'intake call, I'm the nurse'")
    r.add_argument("--web", action="store_true", help="with --assist: let answers use web search (slower)")
    r.add_argument("--no-auto", action="store_true",
                   help="with --assist: answer only when asked, don't spot questions by itself")
    r.add_argument("--screen-auto", action="store_true",
                   help="with --assist: also look at each new screen for a question or task to answer")
    summary_opts(r)
    r.set_defaults(fn=cmd_record)

    sub.add_parser("stop", help="stop the recording that's running").set_defaults(fn=cmd_stop)

    i = sub.add_parser("import", help="transcribe and summarize an existing audio or video file")
    i.add_argument("file")
    i.add_argument("--title")
    i.add_argument("--speakers", type=int)
    summary_opts(i)
    i.set_defaults(fn=cmd_import)

    pr = sub.add_parser("process", help="redo the transcript (and summary) of a meeting")
    pr.add_argument("meeting", nargs="?", help="folder, part of its name, or 'latest' (default)")
    g = pr.add_mutually_exclusive_group()
    g.add_argument("--room", action="store_true", help="treat the mic as a room of several people")
    g.add_argument("--call", action="store_true", help="treat the mic as just you")
    pr.add_argument("--speakers", type=int)
    pr.add_argument("--no-speakers", action="store_true", help="don't separate voices")
    summary_opts(pr)
    pr.set_defaults(fn=cmd_process)

    s = sub.add_parser("summarize", help="redo the summary of a meeting")
    s.add_argument("meeting", nargs="?")
    s.add_argument("--model")
    s.add_argument("--prompt")
    s.set_defaults(fn=cmd_summarize)

    rn = sub.add_parser("rename-speaker", help="give a speaker label a name, e.g. 'Speaker 2' Samantha")
    rn.add_argument("meeting")
    rn.add_argument("old")
    rn.add_argument("new")
    rn.set_defaults(fn=cmd_rename_speaker)

    fx = sub.add_parser("fix", help="correct a misheard word in a meeting and remember it, e.g. Alori Olori")
    fx.add_argument("meeting")
    fx.add_argument("heard")
    fx.add_argument("correct")
    fx.add_argument("--once", action="store_true", help="fix it here only; don't remember it")
    fx.add_argument("--all", action="store_true", help="fix it in every meeting, not just this one")
    fx.set_defaults(fn=cmd_fix)

    wd = sub.add_parser("words", help="list learned words")
    wd.add_argument("--forget", metavar="HEARD", help="stop correcting this word")
    wd.add_argument("--json", action="store_true")
    wd.set_defaults(fn=cmd_words)

    ak = sub.add_parser("ask", help="ask Claude a question about a meeting")
    ak.add_argument("meeting")
    ak.add_argument("question")
    ak.add_argument("--model")
    ak.set_defaults(fn=cmd_ask)

    ls = sub.add_parser("list", help="recent meetings")
    ls.add_argument("-n", type=int, default=20)
    ls.set_defaults(fn=cmd_list)

    o = sub.add_parser("open", help="open a meeting's notes")
    o.add_argument("meeting", nargs="?")
    o.set_defaults(fn=cmd_open)

    sub.add_parser("doctor", help="check that everything is set up").set_defaults(fn=cmd_doctor)

    a = p.parse_args(argv)
    if events.app_mode():  # keep what the app saw, for troubleshooting
        events.keep_log(paths.DATA_DIR / "last-run.log", " ".join(sys.argv[1:2]))
    try:
        a.fn(a)
    except SystemExit as e:
        if isinstance(e.code, str):  # a message for the person, not an exit status
            events.error("failed", e.code)
        raise
