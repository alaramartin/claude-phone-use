#!/bin/zsh
# While this runs on the Mac with the phone plugged in, the chat opens by
# itself: the app says when its banner is up, and this holds the banner open
# after a screenshot shows the banner is this app's. It also pinches the
# floating window to its smallest size when the app says it started large.
# With --dry it looks and reports without touching the phone.
# Needs pymobiledevice3 in build/tools/pmd3 (python3 -m venv build/tools/pmd3,
# then pip install pymobiledevice3) and the iOS 27 developer disk image
# mounted (pymobiledevice3 mounter auto-mount --replace). Stop it with Ctrl-C.
set -uo pipefail
cd "$(dirname "$0")/../tools/phone"
DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && !/unavailable/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-/) print $i}' | head -1)
trap 'kill 0' EXIT
../../build/tools/pmd3/bin/python tether.py "$@" &
while true; do
  script -q /dev/null xcrun devicectl device notification observe --device "$DEVICE" \
    --name dev.alara.phoneuse.chat.shown --name dev.alara.phoneuse.window.big \
    --session-timeout 250 --timeout 280 2>&1 |
    while read -r line; do
      case "$line" in
        *Observed*chat.shown*) echo open > trigger; echo "app says: banner is up" ;;
        *Observed*window.big*) echo shrink > trigger; echo "app says: window is large" ;;
      esac
    done
done
