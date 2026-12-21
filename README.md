# Meeting Recorder

A free, private meeting recorder for this Mac. It lives in the menu bar, records you and
everyone on the call, transcribes on the Mac, tells the voices apart, snapshots the screen when
it changes, and has Claude write the notes using your Claude subscription. No API key, no
per-minute fees.

## Using it

Click the **two-people icon in the menu bar**, or press **⌃⌥⌘R** anywhere.

- **Start recording.** Optionally name the meeting first; otherwise Claude names it.
  - *In person*: tick this when several people share your mic (a room). Otherwise your mic is "Me".
  - *Snapshot the screen when it changes*: saves a picture each time the screen settles on
    something new (a slide, a shared doc). Claude reads them when writing the notes.
  - *Record screen video*: a full video of the screen. Off by default because the files are big.
- **While recording** the panel shows live sound meters for you and the call, how many screens
  were captured, and a **Mark moment** button to flag what's being said now. The notes will cover it.
- **Stop.** Saving audio, telling voices apart, transcribing and writing notes take about a
  minute for a short call, a few minutes for an hour. The meeting opens when it's ready.

The **Meetings window** (from the panel, or open the app again from Spotlight) has:

- **Notes**: summary, decisions, action items you can tick off, discussion, what was on screen.
  Timestamps are links that play the recording from that moment.
- **Transcript**: who said what, with screen snapshots and your marks inline. Click a time to
  play from there; the line being played is highlighted and followed. Find in transcript.
- **Screens**: every snapshot, with what was being said at the time.
- **Ask Claude**: ask anything about the meeting ("What did I commit to?", "Draft a follow-up
  email"). Answers link back to the moment they come from.
- **Video** when screen video was on.
- **Fix a word** (toolbar, or search the transcript for the misheard word and click *Fix "…"*):
  "Alori" → "Olori" changes the transcript, the notes and past answers at once, and is
  **learned**: every future transcript is corrected automatically, and Claude is told the right
  spellings so it fixes near-misses in the notes too. The same sheet lists learned words; click ✕
  to forget one. Tick *Also fix it in all my past meetings* to clean up older meetings too.
- Speaker chips show each person's share of the talking. **Click one to name them**: "Speaker 2"
  becomes "Samantha" in the transcript and the notes. Click the pencil to rename the meeting.
- The bar at the bottom plays the audio: the timeline shows who spoke when, screen changes
  (ticks) and your marks (yellow dots). Drag to scrub, ±15 s, speed 0.75×–2×.
- **Import…** in the panel transcribes and summarizes an existing recording (audio or video).

Everything is saved in `~/Meetings/<date time - title>/`: `summary.md`, `transcript.md`,
`audio.m4a`, `shots/`, `screen.mov`. Plain files you can open, search or move anywhere.

## Assist: suggested answers during a meeting (off unless you turn it on)

Tick **Assist** in the menu bar panel before you start. While you record, a see-through panel
floats over your screen with answers you could give:

- **To what you're asked.** The call is transcribed as it happens. When someone asks you
  something, Claude first decides from the conversation and your brief whether you're really
  expected to answer (small talk, rhetorical questions, questions for someone else and ones
  already answered are skipped), then suggests an answer: a sentence for a quick fact, a
  developed answer you can talk through for an open or technical question.
- **To what's on your screen.** A coding problem, a question in the chat, a form: press ⌃⌥⌘S
  (or the screen button) and it reads a fresh picture of your screen. It can also check each new
  screen by itself (settings in the panel).
- **When you ask.** ⌃⌥⌘A answers what was just asked; or type a question in the panel.
  **Expand** on any answer gives a fuller version with an example and likely follow-ups.

Answers come from the conversation, a brief you type ("intake call, I'm the nurse"), and your
notes: put files in `~/Library/Application Support/meeting-recorder/assist/` (CV, FAQs, prices,
an intake sheet; "My notes for Assist…" opens it). Turn on web search in the panel if you want it
(slower). Facts about you come only from your notes; it says "Not in your notes" otherwise.

Answers are made to be read at a glance: the answer in one bold line, then up to three short
talking points (code only when you're asked to write some). Older answers fold to their first line.

The panel never takes focus from the app or page you're in (some sites notice when they lose it):
its buttons, scrolling and dragging all work without it, and so do the hotkeys. Typing questions into
it is the one thing that needs the keyboard, so it's off unless you turn it on in the panel's
settings. It fades when the mouse isn't over it (you pick how much), can let clicks pass through
(⌃⌥⌘H brings it back), and hides with ⌃⌥⌘H. Screens with nothing to do with the meeting get a short
note instead of an answer, and nothing is expanded twice, so calls aren't wasted. It is left out
of this app's own screen pictures, and macOS is asked to leave it out of screen sharing, though
not every sharing app honours that, so check before relying on it. Answers are saved with the
meeting in `assist.json`. From the command line: `meeting record --assist [--brief …] [--web]`.

## Privacy

- Audio is transcribed on this Mac (Parakeet), and voices are told apart on this Mac (pyannote +
  TitaNet). Audio never leaves it.
- Claude gets the transcript text and, if snapshots are on, the screenshots, through the
  `claude` command, the same way Claude Code runs.
- The recorder's own windows are kept out of snapshots and video. Other apps on screen are not,
  so turn snapshots off for meetings where your screen shows something private.
- Recording other people can need their consent where you are. Tell people you're recording.

## First run: permissions

The first recording needs two things allowed in **System Settings › Privacy & Security**:
**Screen & System Audio Recording** (to hear the call) and **Microphone**. If the panel says
recording isn't allowed, use its buttons to jump to those settings, switch Meeting Recorder on,
then start again.

Re-running `install.sh` makes a new build, which macOS treats as a new app. You may need to
switch it on again afterwards.

## Install / update

```bash
./install.sh
```

Builds the capture helper (`bin/meetcap`), installs the `meeting` command (`~/.local/bin`), and
puts **Meeting Recorder.app** in `~/Applications`. Needs Xcode's Swift, `uv` and `ffmpeg`.
Tick **Open at login** in the panel to keep it in the menu bar.

## The `meeting` command

The app is a front end for this; it works on its own in a terminal too.

```text
meeting record ["title"] [--room] [--speakers N] [--no-shots] [--video]   Ctrl-C to stop
meeting stop                                stop a recording from another terminal
meeting import FILE [--title T]             transcribe + summarize an existing recording
meeting process [MEETING] [--room|--call]   redo transcript and notes
meeting summarize [MEETING] [--prompt "…"]  redo the notes, optionally with extra instructions
meeting ask MEETING "question"
meeting rename-speaker MEETING "Speaker 2" Samantha
meeting fix MEETING Alori Olori [--all] [--once]   correct a misheard word and learn it
meeting words [--forget Alori]              list (or forget) learned words
meeting list | open [MEETING] | doctor
```

`MEETING` is a folder, part of its name, or `latest`. Use `--model sonnet|opus` to pick the Claude model.

## Settings

Put settings in `~/Library/Application Support/meeting-recorder/config.json`, or set them as
`MEETING_<NAME>` environment variables, which win over the file:

```json
{ "claude_model": "sonnet", "speaker_threshold": 0.6 }
```

| Setting | Default | |
| --- | --- | --- |
| `transcriber` | `parakeet` | speech to text |
| `diarizer` | `sherpa` | telling voices apart |
| `ai` | `claude-cli` | writes notes, answers questions |
| `claude_model` | your Claude Code default | e.g. `sonnet`, `opus` |
| `speaker_threshold` | `0.6` | lower splits voices more eagerly |
| `parakeet_dir` | in the models folder | use a Parakeet copy you already have |

`MEETING_DIR` keeps meetings somewhere other than `~/Meetings`.

## How it works

| Piece | What it does |
| --- | --- |
| `capture/meetcap.swift` | ScreenCaptureKit system audio + echo-cancelled mic (AVAudioEngine voice processing) as two time-aligned tracks, screen snapshots when the picture settles on something new, optional HEVC screen video, live levels on stdout. |
| `src/meeting/engines/` | The swappable parts, each behind a small interface: `parakeet.py` (Parakeet TDT 0.6B v2, NVIDIA's English-only model, int8 ONNX, ~620 MB, downloaded once, with Silero VAD), `sherpa.py` (speaker separation), `claude_cli.py` (`claude -p` on your subscription). Adding another means one file plus a line in `engines/__init__.py`. |
| `src/meeting/speech.py` | Splits a track into speaker turns and transcribes each turn. |
| `src/meeting/pipeline.py` | Mic = "Me", call = everyone else separated by voice; drops any echoed lines echo cancellation missed; applies learned words; writes the transcript. |
| `src/meeting/words.py` | Learned words (`words.json` next to `config.json`): applied to every new transcript, sent to Claude as correct spellings. |
| `src/meeting/summary.py` | The notes template and Q&A prompts; adds screenshots and marked moments. |
| `src/meeting/live.py`, `assist.py` | Assist: the live transcript (from meetcap `--live`), question judging, streamed answers from your notes, the screen and the web. `app/Assist/` is the floating panel. |
| `src/meeting/events.py` | The messages between the capture helper, the engine and the app, defined once (mirrored in `app/Model/EngineEvents.swift`). |
| `app/` | SwiftUI menu bar app: `Model/` (running the engine, the meeting library), `MenuBar/`, `Viewer/` (one file per screen). |
| `tests/` | `uv run pytest`: the pipeline, notes, learned words and messages, run with stand-in engines (no models, no Claude). |

Your mic is recorded through Apple's voice processing (the echo cancellation FaceTime uses), so
the call playing through your speakers is taken out of your track: no headphones needed. If that
can't start, the plain mic is recorded and a text-matching pass removes echoed lines instead.
`MEETING_RAW_MIC=1` forces the plain mic.
