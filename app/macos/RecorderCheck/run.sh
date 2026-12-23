#!/bin/sh
# Checks the meeting recorder with made-up pictures and sound.
# Usage: macos/RecorderCheck/run.sh /some/folder
set -e
out="${1:?say where the video and the pictures should go}"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$out"
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx12.0" -suppress-warnings \
  "$here/main.swift" "$here/../Runner/CallPicture.swift" "$here/../Runner/CallSound.swift" \
  "$here/../Runner/CallRecorder.swift" "$here/../Runner/RecordingFiles.swift" "$here/../Runner/RecordingStream.swift" -o "$out/recorder-check"
"$out/recorder-check" "$out"
rm -f "$out/recorder-check"
