#!/bin/zsh
# While this runs on the Mac with the phone plugged in, the chat opens by
# itself: the app says when its banner is up and this holds the banner open.
# Needs pymobiledevice3 in build/tools/pmd3 and the iOS 27 developer disk
# image mounted. Stop it with Ctrl-C.
set -uo pipefail
cd "$(dirname "$0")/../build/tools"
DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && !/unavailable/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-/) print $i}' | head -1)
trap 'kill 0' EXIT
./pmd3/bin/python tether.py &
while true; do
  script -q /dev/null xcrun devicectl device notification observe --device "$DEVICE" \
    --name dev.alara.phoneuse.chat.shown --session-timeout 250 --timeout 280 2>&1 |
    while read -r line; do
      case "$line" in *Observed*chat.shown*) touch trigger; echo "banner is up" ;; esac
    done
done
