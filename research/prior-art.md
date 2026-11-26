# Prior art, checked 2026-11-26

Searched the web and X for anyone controlling a stock iPhone with an agent, anyone floating UI over other iPhone apps, and anyone combining the two into a character you drag onto the screen.

## Controlling a real iPhone, no jailbreak

**Poki** (JosephZhou, @openmys). Open-source app that runs on the iPhone and taps, types and scrolls in real apps. AGPL-3.0, so none of its code goes into this repo.

- Install once over USB from a Mac or Windows PC with a free Apple Account. The signature lasts 7 days and their setup tool renews it.
- Needs Developer Mode, and a VPN app on the phone that routes `10.7.0.1` back to the phone (LocalDevVPN, Karing or Shadowrocket). The loopback lets the app reach the phone's own developer services and mount the developer disk image after a restart.
- On iOS 27 it asks for "Automation Mode" on first launch (passcode prompt) and controls the phone "through its native services". On iOS 18 to 26 it runs an XCTest session, which needs UI Automation switched on in Developer settings. Its repo has a "Poki Runner", described as a branded WebDriverAgent build, and a "PokiLauncher" that starts the runner on the phone.
- Summoned from its own chat screen, the Action Button, Siri or Shortcuts. Progress and approvals show in the Dynamic Island and on the Lock Screen. Its bear mascot stays inside the app.
- Tested only on iOS 27, Chinese interface, portrait.
- Repo: https://github.com/JosssphZhou/poki, guide: https://github.com/JosssphZhou/poki/blob/main/docs/iphone-guide.md
- Posts: https://x.com/openmys/status/2118031928352006420 (363K views), https://x.com/openmys/status/2123451657631736182

**StikDebug and LocalDevVPN.** The same loopback idea, used to enable JIT for sideloaded apps with no computer after a one-time pairing. https://github.com/StephenDev0/StikDebug, https://apps.apple.com/app/id6755608044

**iCTRL** (OpenMinis). A UI-test target that stays alive on the phone and serves a local HTTP API, WebDriverAgent-style, launched with StikDebug. https://raw.githubusercontent.com/OpenMinis/iCTRL/HEAD/README.md

**phoneuse** (@lxe). Nothing installed on the phone. A Linux machine watches the screen over AirPlay and acts as a Bluetooth mouse and keyboard. https://x.com/lxe/status/2118881765704319015 (222K views), https://github.com/lxe/phoneuse

**ESP32 boards** (@iamhenryyuan, and JosephZhou before Poki). A $5 to $7 board acts as a USB mouse and keyboard while a vision model watches AirPlay. https://digitaltrends.com/phones/a-7-board-lets-an-ai-control-an-iphone-without-jailbreaking-it/

**agent-phone** (@kirtandopamine) and **phone-harness**. Drive the phone from a Mac through iPhone Mirroring. https://x.com/kirtandopamine/status/2125651873541837237, https://alphasignal.ai/news/phone-harness-lets-ai-agents-control-real-iphones-without-jailbreaking

**Pinky** (DIYgod). A small Go app exposing phone tools to MCP agents for iPhone and Android.

**@wangzan101** tried iPhone through iPhone Mirroring from August 2026, called the restrictions too great and moved to Android (Mika). https://x.com/wangzan101/status/2121539702683845045

## Floating over other iPhone apps

Screen-translator apps on the App Store float a window or button over any app with Picture in Picture and read the screen through a ReplayKit screen broadcast that the user starts from Control Center.

- TapTranslate: "double-tap the floating button on any screen", and an interactive translation view from iOS 26. https://apps.apple.com/app/taptranslate-screen-translator/id6743629024
- HoverLingo: https://apps.apple.com/us/app/-/id6754700490
- A system broadcast includes the app's own Picture in Picture window in the captured frames (Apple forum thread 842905).
- Custom views inside the Picture in Picture window: https://dev.to/sylar/ios-picture-in-picture-pip-implementation-guide-3b56
- UIView-to-sample-buffer Picture in Picture: https://github.com/uakihir0/UIPiPView

## Nearest relatives of the interaction

- Tab (Alara's own, on this Mac): predicts the next action in any app and shows it as a ghost.
- Clicky (Farza, macOS): a buddy beside the cursor that flies to and points at UI elements. https://github.com/farzaa/clicky
- Gemini's floating bubble on Android: tap to expand, drag to move, not aimed at content.
- Circle to Search: selects a screen region, no character or agent.
- Andee (Android, open source): a floating ball over every app that you tap to talk to.

## What nobody was found doing

A character on a stock iPhone that idles in the corner over other apps, gets dropped onto a specific sentence or message, opens a pill at that spot, and either answers or acts on the phone. X search handles this kind of query poorly, so absence there is weak evidence.
