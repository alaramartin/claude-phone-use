#!/bin/zsh
# Drives the iPhone from the Mac. Points are in the phone's own 402x874 space.
# Take a screenshot and look at it before sending a touch: the screen may not
# show what you expect, and the phone may be in use.
#   ph.sh tap X Y | hold X Y [seconds] | drag X1 Y1 X2 Y2 [seconds] | home | shot NAME | type TEXT | key NAME
cd "$(dirname "$0")"
export PYMOBILEDEVICE3_USERSPACE=1
P=../../build/tools/pmd3/bin/pymobiledevice3
SHOTS=../../build/tools/shots
mkdir -p $SHOTS
n() { python3 -c "print(int(round($1/$2*65535)))"; }
case "$1" in
  tap) $P developer core-device universal-hid-service tap $(n $2 402) $(n $3 874) 2>&1 | grep -i "error" ;;
  hold) $P developer core-device universal-hid-service drag --duration ${4:-1.0} --steps 20 $(n $2 402) $(n $3 874) $(n $2 402) $(n $3 874) 2>&1 | grep -i "error" ;;
  drag) $P developer core-device universal-hid-service drag --duration ${6:-0.6} $(n $2 402) $(n $3 874) $(n $4 402) $(n $5 874) 2>&1 | grep -i "error" ;;
  home) $P developer core-device hid button home 2>&1 | grep -i "error" ;;
  type) $P developer core-device universal-hid-service type "$2" 2>&1 | grep -i "error" ;;
  key) $P developer core-device universal-hid-service key "$2" 2>&1 | grep -i "error" ;;
  shot) $P developer dvt screenshot $SHOTS/$2.png 2>&1 | grep -i "error"; python3 -c "
from PIL import Image
im=Image.open('$SHOTS/$2.png'); im.resize((im.width//3, im.height//3)).save('$SHOTS/$2_s.png')" ;;
esac
