# Claude phone use

Read `PLAN.md` first. It has the steps, where step 1 stands, what the system's Picture in Picture framework exposes, and the ordered next actions. `research/prior-art.md` covers who has done what and how.

## How to work on this

Alara's instruction, 2026-11-26, in her words:

> don't let the current upper bound of iOS or engineering stop you from making a feature. don't use comments in code to explain your way out of things, don't use responses in this chat to explain your way out of things. push things in novel ways. this isn't something that has been done to this capacity yet, and we may be the first to do this, which makes it seem difficult because since no one has done this before you may be inclined to believe that it's not possible. but i know it is possible, you just have to figure out how

In practice:

- When a limit appears, research prior art, then run experiments (private APIs, runtime introspection, disassembly, unusual combinations of system features) until there is a working route.
- Don't swap the feature for a weaker one, a mockup or another platform.
- Report experiment results as they are. A failed experiment is reported as failed, followed by the next attempt.

- Commit regularly as work progresses, and push whenever it makes sense. Alara gave this as a standing instruction on 2026-11-26.

## Decisions

- Target is Alara's real iPhone (16 Pro, iOS 27), no jailbreak. She has no Android phone.
- Claude character with scripted replies first. The model is chosen at step 5; a small local model is an option, and the Claude branding would be dropped with it. Nothing with the Claude branding gets posted.
- Own code only. Poki proved the on-device control route but is AGPL, so none of its code is copied.

## Building

- `xcodegen generate` creates `PhoneUse.xcodeproj` from `project.yml` (`brew install xcodegen`). The project file and `build/` are not tracked.
- The iPhone simulator reports Picture in Picture as unsupported. The floating window needs the iPad simulator or the phone.
- `scripts/phone.sh` builds a signed build, installs it on the iPhone, launches it and copies `lab.log` to `build/phone/lab.log` (`install`, `log` or `all`). The phone has to be plugged in, unlocked and paired (`xcrun devicectl manage pair --device <id>`), and the developer profile trusted in Settings, General, VPN & Device Management. The free-account profile lasts 7 days.
- The simulator can't run a screen broadcast. `scripts/simfeed.sh <simulator id>` stands in for it: it screenshots the simulator in a loop and runs the same frame code (`Broadcast/ScreenFeed.swift`) inside the simulator, at about 7 frames a second. The latest frame is `build/simfeed/frame.png`. Run anything that depends on the screen this way and look at it before it goes to the phone.
- A script can drive the app in the simulator: `xcrun simctl spawn <id> notifyutil -s dev.alara.phoneuse.lab <n> -p dev.alara.phoneuse.lab` (10, 11, 12 set the window's controls to all, minimal, none; 20 clears the system's dimming; 30 opens or closes the pill). `-labFakeSpeech "<sentence>"` on launch plays a sentence in place of the microphone.
- The lab writes `Documents/lab.log` and `Documents/classdump.txt` in the app's container. In a simulator, find the container with `xcrun simctl get_app_container <device> dev.alara.phoneuse data`.
- Full disassembly of the simulator runtime's `Pegasus` binary is allowed. The laptop has run low on memory and disk, so check free memory and disk before starting it and watch them while it runs.
