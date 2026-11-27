#!/bin/zsh
# Feeds the iOS simulator's own screen to the app running in it, in place of
# the screen broadcast. Usage: scripts/simfeed.sh <simulator id>
# Stop it with Ctrl-C.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE=$1
OUT=build/simfeed
mkdir -p "$OUT"

xcrun -sdk iphonesimulator swiftc -O -target arm64-apple-ios26.0-simulator \
  tools/simfeed/main.swift Broadcast/ScreenFeed.swift Broadcast/CharacterFinder.swift \
  Broadcast/CleanPlate.swift Shared/ScreenLink.swift -o "$OUT/simfeed"

FRAME="$PWD/$OUT/frame.png"
trap 'kill 0' EXIT
(
  while true; do
    xcrun simctl io "$DEVICE" screenshot --type=png "$OUT/next.png" >/dev/null 2>&1 && mv "$OUT/next.png" "$FRAME"
  done
) &
xcrun simctl spawn "$DEVICE" "$PWD/$OUT/simfeed" "$FRAME"
