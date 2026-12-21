#!/bin/zsh
# Builds and installs Meeting Recorder:
#   - bin/meetcap                      the audio capture helper (Swift)
#   - ~/.local/bin/meeting             the transcribe + summarize engine (Python, via uv)
#   - ~/Applications/Meeting Recorder.app   the menu bar app
set -euo pipefail
cd "${0:A:h}"

for tool in swiftc uv ffmpeg; do
  command -v $tool >/dev/null || { echo "Missing $tool. Install it first (ffmpeg: brew install ffmpeg)."; exit 1; }
done

# Sign with your Apple Development certificate when you have one, so macOS keeps the recording
# permissions across rebuilds (a throwaway "ad-hoc" signature changes every build, and macOS then
# asks again). MEETING_SIGN_IDENTITY picks another identity; "-" forces ad-hoc.
SIGN="${MEETING_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
SIGN="${SIGN:--}"
[[ "$SIGN" == "-" ]] && echo "  (signing ad-hoc: macOS may ask for recording permission again after each update)"

echo "→ building the capture helper"
mkdir -p bin build
swiftc -O -swift-version 5 capture/meetcap.swift -o bin/meetcap \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker capture/Info.plist
codesign --force --sign "$SIGN" --identifier local.meeting-recorder.meetcap bin/meetcap >/dev/null

echo "→ installing the meeting command"
uv tool install --quiet --force --editable . --python 3.12

echo "→ building the menu bar app"
APP="build/Meeting Recorder.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp app/Info.plist "$APP/Contents/Info.plist"
# App icon: drawn by app/icon/make_icon.swift, turned into every size macOS wants.
ICONSET=build/AppIcon.iconset
rm -rf $ICONSET && mkdir -p $ICONSET
swift app/icon/make_icon.swift build/icon-1024.png >/dev/null
for px in 16 32 128 256 512; do
  sips -z $px $px build/icon-1024.png --out $ICONSET/icon_${px}x${px}.png >/dev/null
  sips -z $((px * 2)) $((px * 2)) build/icon-1024.png --out $ICONSET/icon_${px}x${px}@2x.png >/dev/null
done
iconutil -c icns $ICONSET -o "$APP/Contents/Resources/AppIcon.icns"
# Every Swift file under app/ except the icon script, which runs on its own.
APP_SOURCES=(${(f)"$(find app -name '*.swift' -not -path 'app/icon/*' | sort)"})
swiftc -parse-as-library -swift-version 5 -enable-bare-slash-regex -O $APP_SOURCES -o "$APP/Contents/MacOS/MeetingRecorder"
codesign --force --sign "$SIGN" "$APP" >/dev/null

DEST="$HOME/Applications/Meeting Recorder.app"
mkdir -p "$HOME/Applications"
pkill -x MeetingRecorder 2>/dev/null || true
rm -rf "$DEST"
cp -R "$APP" "$DEST"

echo "→ downloading the speaker models if needed"
~/.local/bin/meeting doctor || true

open "$DEST"
echo
echo "Done. Look for the two-people icon in the menu bar, next to the clock."
echo "The first recording asks for Screen & System Audio Recording and Microphone access: allow both."
