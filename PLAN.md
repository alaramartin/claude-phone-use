# Claude phone use

A Claude character that lives on a real iPhone (iOS 27, no jailbreak). It is off until you switch it on in Control Center. Once on, it idles in the bottom-right corner over whatever app you're in. Tap it, or drag it onto a sentence or a message, and a small pill opens at that spot where you type a request. Claude answers in a bubble under the pill or carries the request out on the phone. The x closes the pill and the character glides back to its corner. Switching it off in Control Center removes it.

## Steps

1. **Floating character and drop detection.** The character floats over other apps in a Picture in Picture window that the app draws itself. A lab inside the app records every signal the phone gives while the window is dragged, and the build keeps the signal that reports the exact drop point.
2. **Pill and scripted replies.** Tap or drop opens the pill at that spot, the keyboard comes up, and scripted replies appear as a bubble. The x sends the character back to its corner.
3. **Control Center switch.** A Control Center button turns the character on and off.
4. **Hands.** The app taps, types and scrolls in other apps through the phone's own automation services, in our own code.
5. **Brain.** Replace the scripted replies with a model. Which model, and whether it runs on the phone, is decided at this step.

## Where step 1 stands

The floating window runs. On the iPad simulator the character floats over the home screen in a 160x160 Picture in Picture window, follows a drag the system drives, and lands back when stopped. The app, the animated character drawn into a video layer, the floating-window controller, and the lab (window watcher, touch tap, instance-variable differ, class dumper, hardware-event reader) are all in place.

The app reaches the system's own objects for the floating window through the controller: `controller.platformAdapter.pegasusProxy` is the `PGPictureInPictureProxy`, and from it `_contentWindow` is the live floating `UIWindow` (160x160), `_viewController` the `AVPictureInPictureViewController`, `_requestedWindowScene` a separate `UIWindowScene` with role `PGPictureInPictureSceneSessionRole`. The lab watches `_contentWindow` and dumps its scene settings each frame.

How the system shares the drop point, from the disassembly of `-[PGLayerHostView _manageSharingOfTouchesBetweenClientAndHostContext]`:

- It runs on its own from `setHostedWindowHostingHandle:` and `didMoveToWindow`, with no flag for the app to set. It builds a `BKSTouchDeliveryPolicyAssertion` from `+[BKSTouchDeliveryPolicy policyRequiringSharingOfTouchesDeliveredToChildContextId:withHostContextId:]` (child is the hosting handle's `contextID`, host is the window's `_contextId`), takes the assertion's `endpoint`, and registers it with the BackBoard touch-delivery server over IPC (`ipc_addPolicy:`). This is the path that can deliver a touch on the floating window to the app process, where the hardware event behind it carries the finger's display position.
- `-[PGPictureInPictureViewController setSceneView:]` calls `setAllowsHitTesting:` with 0 on the hosted content layer, so the system's own content does not swallow touches ahead of that sharing path.

What the simulator showed: the floating window works, the object graph is confirmed, but no touch reached the app (zero `sendEvent`, `probe`, `hardware`, or `DROP` lines), and `_contentWindow` kept its own 160x160 frame the whole drag. The BackBoard touch-delivery server that `ipc_addPolicy:` talks to does not route to the app process on the simulator. This needs the phone to exercise.

The floating window's content window is an ordinary `UIWindow` in the app's process, so any view added to it is drawn there. `CharacterView` draws the character in it with Core Animation. The video layer alone showed black in the simulator. With every app-side layer cleared (lab button "Clear"), the system still draws a dark rounded backing behind the content; the system side has `PGCABackdropLayerView.customBackgroundColor` and `PGMaterialView.backgroundColor`.

On the phone (iPhone 16 Pro, iOS 27.2.1), with `scripts/phone.sh` doing the build, install, launch and log copy:

- The floating window runs. It starts at 260 points square and sits at 124 points square over the home screen.
- No touch on the floating window reaches the app, and no value the app can read follows the window while it is dragged. The content lives in a scene, and the system switches hit testing off on that scene's layer.
- A tap on the floating window arrives as the `restoreUserInterface` delegate call, and the system then stops the floating window.
- Screen tracking works. The broadcast extension receives 884x1920 frames (`420f`), finds the character's body colour in each one and sends its bounding box to the app, which logged 661 positions over a 30-second drag test with 4 short losses. The window rests with its centre at x 72.8 or 331.1 and y 125.5 or 682.1 on the home screen.
- After the finger lifts, the system springs the window to the nearest corner. The drop point is taken as the slowest moment before that final spring. Replayed on the recorded path, this gives mid-screen points for the drags that paused and marks the ones thrown without a pause as flicks. It has not been checked against a known target.

## Where step 2 stands

Built, and checked in the iPad simulator:

- **The floating window changes shape on demand.** The app changes the size of the frames it feeds the window and the system follows: a 3:1 frame turns the square into a wide pill (400x133 points on the iPad). `FloatingContentView` draws the character at the right end and a reply bubble beside it. `FloatingCharacter.say(_:)` shows a reply for 12 seconds and returns to the square.
- **A text prompt over any app.** `AskPrompt` posts a notification with a text field action when a drop is detected while another app is in front. Holding the banner opens the field and the keyboard over that app, and the typed text comes back to the app in the background. The scripted reply goes to the floating window and to a second notification. In the simulator the banner appears; typing into it has not been run yet.

Tried and failed:

- Setting `_isInViewService` on the system proxy before the window starts. The window still uses a scene and still delivers no touches.

Confirmed on the phone:

- **Typing over another app works.** Dropping the character on the home screen raised the banner; holding it, typing "explain this please" and sending delivered the text to the app while it was in the background, and the scripted reply appeared in the floating window, which widened to 288x96 points.
- **The system's middle button on the floating window calls the app.** With controls set to All, tapping the window shows the system's buttons, and the middle one calls `setPlaying` while the window stays open. The app treats that call as a tap on the character and raises the prompt. The skip buttons made no call.
- **The window comes back smaller after being a pill.** A square window that was 124 points returned at 96 points after a 3:1 pill, so the frame shape steers the window's size. The lab's Shrink button feeds a 6:1 frame for a second to see how small the square gets.
- System-driven moves (the window sliding when the app closes, or reshaping) looked like drops. A drop now counts only when the release point is more than 30 points from where the path began.

- **A second phone run repeated both.** A drop at (207, 460) raised the prompt, "explain this" came back with the app in the background, and nine taps on the middle button each called the app. Taps are now limited to one every two seconds.
- **The window's size is the user's.** After the 6:1 shrink test the square went to 63 points for a moment and then back to 279, the size it had before. The system returns to the size the user last pinched it to.
- **Banners are hidden while the screen is shared.** With the broadcast running, prompts went straight to Notification Center. Settings, Notifications, Screen Sharing, Allow Notifications lets them show. The Mac also mirrors the phone's notifications unless Show on Mac is off for the app.

- **Banners show during the broadcast** once Allow Notifications is on under Settings, Notifications, Screen Sharing.
- **Drop points match the screen.** Eight drops were saved with the frame from the release moment, and the logged point sits on the character in every one (`build/phone/drops/sheet-release.png` after `scripts/phone.sh log`).
- **A double tap on the window toggles its size.** After many taps the square sat at 279 points, most of the screen's width, and covered whatever it was dropped on. A pinch or another double tap brings it back.

- **The picture under the window is readable.** The extension keeps a full-size copy of the display that each frame refreshes everywhere except the area the floating window covers, so that area holds what was last visible there. On a drop it sends the app the piece of it around the drop point, saved as `Documents/drops/<n>-under.ppm` beside `<n>-release.ppm`. Two drops onto a post in another app gave pictures with the window gone and the text under the character sharp at full size (`build/phone/drops/sheet-under.png`). The piece is the full width of the display and 560 pixels tall. The extension sends frames to the app over a local connection on port 47611; an app group for sharing files was refused by the free account's provisioning from the command line.
- The square window is 124 points after a pinch.

Not yet answered:

- A pill at the drop point itself. The window returns to a corner, so the pill opens there.
- Whether one tap can reach the app without the system's buttons showing first.
- Whether the app can set the window's size itself.

## Where step 3 stands

`Controls` is a control extension with one Control Center toggle named Claude. Its icon is the character as a system symbol (`Controls/Assets.xcassets/character.symbolset`, glyphs in three sizes; a symbol with one size showed blank in Control Center). The toggle runs `ToggleCharacterIntent`, which the system runs inside the app's process.

- **On.** `AVPictureInPictureController.startPictureInPicture()` refuses unless the app's scene is in front ("The UIScene for the content source has an activation state other than UISceneActivationStateForegroundActive"). That check is on the app's side. Calling `startPictureInPicture` on the system proxy (`PGPictureInPictureProxy`) starts the window anyway. In the simulator this worked with the app inactive behind Control Center. If it does not start within 1.2 seconds, the intent brings the app on screen and starts it there.
- **Off.** `stopPictureInPicture()` did nothing on the phone while another app was in front. `stopPictureInPictureAndRestoreUserInterface:` with NO on the proxy closes the window and leaves the user where they are; confirmed in the simulator. Off also tells the broadcast extension to end the broadcast.
- The toggle's state lives on a system notification channel (`dev.alara.phoneuse.on`), which the control reads, and the app reloads the control when the window starts or stops.
- The screen broadcast cannot be started by the switch. iOS starts one only from its own sheet.
- A newly installed control took a few minutes to show up in the phone's control gallery.

Confirmed on the phone: with another app in front and Claude Phone in the background, flipping the control on started the floating window in under a second, and flipping it off closed it. Two rounds, both through the proxy calls, and the app never came on screen.

Next, in order:

1. Remove the dark backing so only the character shows.
2. Hand the `under` picture to the model in step 5.
3. Step 4, the hands.

## The pill and the see-through window, as tried on the phone

Built and run on the phone on 2026-11-26, and rejected by Alara as a bad experience:

- **Pill by bringing the app forward.** A tap on the character (controls off) or a drop made the app come to the front showing a picture of the screen behind it, with a text field and the keyboard, and the x switched back to the app behind (`Stage`, `StageScreen`, `AppSwitcher`). The mechanics worked: the app brought itself forward from the background through the proxy's `stopPictureInPictureAndRestoreUserInterface:` with YES, the broadcast reported the app in front (`broadcastAnnotated`), and `LSApplicationWorkspace openApplicationWithBundleID:` returned to it. What it looked like: the floating window grew into a large black slab during the hand-over, the picture had leftover blocks of the character's colour in it, the pill sat away from the character, the keyboard could not be swiped away, and the whole thing read as switching apps. Alara's requirement: it must not switch apps.
- **See-through window by drawing the screen inside it.** The extension streamed the part of the display under the window and the app drew it behind a smaller character (`Wire`, `CleanPlate`, `FloatingContentView.under`). On the phone it lagged while the window moved and was often wrong.
- The window's own size is the system's: 124 points square at its smallest.

## The pill inside the character's window

Alara's decision, 2026-11-26: the pill stays inside the character's window with no app switch and takes the question by voice for now. Typing is still wanted.

Built and watched in the iPad simulator, with the simulator's screen fed in from the Mac:

- **One tap.** With all of the system's buttons enabled on the floating window (`controlsStyle` 0), a tap makes the system dim the window and show its buttons, and stays in the app underneath. The screen feed sees the character's colour darken and reports it; the app counts that as the tap (`ScreenTracker.tapped`). The app then switches the buttons off and on again within half a second, which removes the dimming, and it does not come back. Dimming in the first four seconds after the window starts, and dimming of the whole display (an alert, Control Center), are not taps.
- **Other settings.** With only close and return enabled (1), the buttons appear whenever the setting is applied and stay until the next tap. With none (2), a tap brings the app on screen.
- **The pill.** A tap or a drop widens the window to 3:1 with the character at the right (`WindowPill`, `FloatingContentView`). It shows LISTENING and the words as they are spoken (`Listener`: the microphone and on-device speech recognition), then the scripted reply for nine seconds, then folds back. A tap while it is open closes it.
- Jumps of the tracked character faster than a finger can move, and movement in the second and a half after the window changes shape, are not drops.

Run on the phone, 2026-11-26:

- **The microphone works with another app in front.** A tap opened the pill over another app and "Explain this please" was heard and answered.
- **Tap detection through the system's buttons is rejected.** With all buttons enabled the window was 189 points against 124, and the system's video buttons showed on every tap, sometimes for a long time. Switching the buttons off and on brought them back on the phone, which the simulator did not show, and that second dimming was read as a second tap and closed the pill a second and a half after it opened. The window's controls are back to none: smallest window, no system buttons, and a tap brings the app on screen.
- **Drops needed several tries.** Pausing with the finger down came to rest away from an edge, was logged as a hold, and the release that followed was thrown out because it began where the path began. The system only parks the window against the left or right edge, so a rest anywhere else is a finger holding it, and the next rest at an edge is a drop at the held point. Checked in the simulator.
- The listener waits eight seconds for the first word.

Not yet run on the phone: the drop fix.

Alara's requirement, restated 2026-11-26: a tap must not open the app. The chat has to open as an overlay on the app she is in, with typing.

**Keyboard for the floating window.** The keyboard is the system's own window and takes its own touches, so typing into the pill does not need touches on the floating window. It needs the system to send the keyboard to the floating window's scene.

- A `UITextField` added to the floating window becomes first responder there and the window becomes key, while another app is in front (`FloatingContentView.beginTyping`).
- That alone brings no keyboard and no keys in the simulator. UIKit asks the system for keyboard focus when the user touches a window, which never happens here.
- `SBSKeyboardFocusService` in SpringBoardServices has `requestKeyboardFocusForSceneIdentity:processID:completion:`. The app calls it for the floating window's scene (`PURequestKeyboardFocus`). It answers the same way for the floating window's scene as for the app's main scene on screen. In the simulator still no keyboard and no keys. The simulator routes keys from the Mac's keyboard, so the phone is the test.
- The pill opens with the field focused and the request made, and listens at the same time. Spoken words fill the field; the first typed key stops the microphone; return sends.

Run on the phone: the field became first responder, the focus request was answered, and no keyboard came up. Failed.

Most likely cause, not verified: on iPhone the keyboard is drawn by the app that has it, inside that app's own scene. The floating window's scene is the size of the window and takes no touches, so a keyboard for it has nowhere to appear.

**Next route for typing over the app: an expanded notification as the chat.** A notification content extension is a view the app draws inside an expanded notification, over whatever app is in front. It takes touches (`UNNotificationExtensionUserInteractionEnabled`), can hold a text field with the real keyboard, and can show the reply in place. What it needs from the user is the pull or hold that expands the banner. The automation layer of step 4 can make that gesture itself, so the chat would open on its own. The same layer reads the accessibility tree, which gives the character's position and what is under it without screen sharing.

The pill opens as soon as the window springs away after a hold, without waiting for it to reach the edge.

Open, in Alara's order of priority:

1. Opening the pill with one tap without leaving the app underneath, at the window's smallest size. With no system buttons a tap brings the app on screen; with them the window grows and the buttons show.
2. Typing in the pill. The floating window receives no touches, so nothing typed can reach it; the two routes tried for touches failed.
3. A character with no visible background, and a window no larger than the character needs.
4. Knowing what is under the character without screen sharing (the phone's accessibility tree, through the automation layer of step 4).

Before a build goes to the phone, run it in the simulator with the screen fed in from the Mac, and look at it.

## Where step 4 stands

First check, from the Mac over the cable, with pymobiledevice3 11.65 in `build/tools/pmd3` (a tool for exploring, not part of the app) and its no-root tunnel (`PYMOBILEDEVICE3_USERSPACE=1`), on the phone at iOS 27.2.1:

- **Screenshots work.** `developer dvt screenshot` returns the phone's screen at 1206x2622, with no screen broadcast.
- **The accessibility tree is readable.** `developer accessibility list-items` lists the elements of the app in front with their labels and roles.
- **Touch input is there but not reachable yet.** iOS 27 has `com.apple.coredevice.hid.universalhidservice` (tap, drag, type) and `com.apple.coredevice.displayservice` (screen stream). The tap command needs the display service, which comes with the iOS 27 developer disk image (27B52). The phone has the one Xcode 26.6 mounted (17F113).

- **With the iOS 27 developer disk image mounted (27B52, `mounter auto-mount --replace`), touch input works from the Mac.** A tap started the floating window, a two-finger pinch took it from 279 points to its smallest, 124, and a one-second hold expanded a notification banner. `tools/phone/ph.sh` wraps these in the phone's own points (`tap`, `hold`, `drag`, `home`, `type`, `shot`).
- Named commands reach the app on the phone from the Mac: `xcrun devicectl device notification post --device <id> --name dev.alara.phoneuse.lab.float` (also `.chat`, `.pill`).

Holds sent blind to the real phone twice landed on the wrong thing: once on an incoming message's banner, which opened its reply view, and once on a home screen widget, which opened its menu. Both were closed without choosing or typing anything. Touches on the phone are sent only after a screenshot shows the target, and anything that can be tried in the simulator is tried there.

## The chat overlay

`Chat` is a notification content extension: the view iOS shows inside an expanded notification, over whatever app is in front. `ChatViewController` draws the character and a text field, which takes focus and the keyboard, and shows the reply under it. The question goes to the app over a local connection (`ChatLink`, port 47612) and the reply comes back the same way. `ChatNotice` posts the banner; a drop posts it.

Watched in the simulator: the banner, pulled down, becomes a pill with the character and a focused text field over the dimmed app. A typed question returned its reply in place.

Not yet seen on the phone: the chat view there. On the phone it crashed on first load until the extension linked `UserNotificationsUI` explicitly, and has not been opened since.

Seen on the phone by Alara: the chat view opens from the banner and looks right. Her question got "I couldn't reach Claude Phone". Likely cause, not confirmed: the connection to the app reports a waiting state for a moment on the phone and that was treated as failure. `ChatLink.ask` now retries for eight seconds.

Alara's requirement, restated: the chat must not be something she pulls down from a notification. It has to open by itself, at once, as part of the character's overlay. She likes the chat view itself.

**Auto-open, with the Mac attached.** The app posts `dev.alara.phoneuse.chat.shown` when its banner is up. `scripts/tether.sh` on the Mac sees that and holds the banner open through one long-lived touch session (`tools/phone/tether.py`).

- The banner carries the character as its thumbnail (`ChatNotice.markAttachment`). `tools/phone/check.py` accepts a screenshot only if that thumbnail is there: the character's orange, 13 to 30 points wide, 14:9, on cream. It rejected every screenshot on hand of other apps' banners and of the floating character, and accepted this app's banner three times out of three in a dry run on the phone.
- **It grabs first and looks second.** The finger goes down on the banner and pulls it 22 points. Then the screenshot is taken, with the finger still down. If the held banner has the mark, the pull carries on and the chat opens. If not, the finger lifts in place.
- Why that leaves no gap, from the simulator: a 22-point pull held for 1.6 seconds opens nothing; lifting there lets the banner spring back unopened; carrying the pull on opens the chat; and while a banner is held, iOS keeps it and queues a newly posted one until the finger lifts (captured 1.7 seconds after the second one was posted, the held banner was still the first).
- It looks once more after opening. If the view is not the chat's cream panel, it presses the home button, which closes that view, and touches nothing else.
- The app announces its banner only when iOS will show one (notifications allowed, banners on), so the finger does not come down on an app with no banner over it.
- A screenshot takes 1.3 to 1.8 seconds, so the chat opens about two seconds after the drop.

First run on the phone with Alara dropping the character in another app (2026-11-26, 20:09):

- Second drop: the banner was grabbed, seen to be this app's after 0.45 seconds, and opened; the chat came up and answered a typed question. The chat opened by itself.
- First drop: the finger came down before the banner was on screen, so nothing with the mark was under it and it let go. The helper now waits until a screenshot shows the banner before touching.
- A third banner was posted with nobody touching the phone. The tracker reported a drop at nearly the same point as the real one. Something made the tracked position go there and back: the finder taking another orange thing on the screen for the character, or the system moving the window. Changes: the finder accepts a candidate only if it sits on the cream tile (`CharacterFinder.isOnTile`); a hold or drop counts only if the path to it has at least six steps of under 70 points over 0.2 seconds (`ScreenTracker.wasDragged`); movement is ignored for 6 seconds after a banner is posted, while the chat is open (the chat reports opening and closing on `dev.alara.phoneuse.chat.state`) and for 1.5 seconds after the window changes size.
- When the chat opened the screen dimmed, the dimming was read as a tap, and the voice pill opened and listened for four seconds. Dimming counts as a tap only when the system's buttons are enabled on the window, which they are not.
- After the third banner the helper could not see the chat and pressed the home button. It no longer presses home on not seeing the chat; it reports it.

**Smallest window by default.** The system starts the window at the size it was last left at, up to 279 points on the phone, and the app has no call that sets it. When the window is larger than 124 points 1.5 seconds after starting, the app posts `dev.alara.phoneuse.window.big`; the helper finds the window in a screenshot and pinches it with two fingers. A pinch from the Mac took it from 279 to 124 earlier. The automatic version has not run on the phone.

Checked in the simulator after these changes: a real drag still gives a hold, a drop on release and the banner.

Also checked: the phone's accessibility service can press an element by identity (`deviceElement:performAction:withValue:`), but only in apps that can be debugged, which leaves out the system's banners.

Next, in order:

1. See the chat open by itself on the phone.
2. While the chat is open, hide the character in the floating window so the two read as one thing.
3. Touch input from the phone itself (loopback VPN and a pairing record), so none of this needs the Mac, and with frames from the phone's own screen the look takes milliseconds.
4. A tap on the character that stays in place.

## Status on 2026-11-26, end of day

| Step | Status |
|---|---|
| 1. Floating character and drop detection | Works on the phone, with limits. The window is 124 points at its smallest and has an opaque tile. Drops are found only while the screen is shared, and in the last run two of three drags were not registered. |
| 2. Pill and scripted replies | Not accepted. A chat with typing exists as an expanded notification, and a voice pill exists inside the window. The chat opens by itself only with the Mac helper attached, 2 to 6 seconds after the drop. Alara's verdict: slow and not good UI. |
| 3. Control Center switch | Done. On and off from Control Center without opening the app, confirmed on the phone. Screen sharing still needs its own start. |
| 4. Hands | Started. From the Mac over the cable: taps, holds, pinches, typing, screenshots and the accessibility tree all work on the phone. Nothing runs on the phone itself yet. |
| 5. Brain | Not started. Replies are scripted. |

Requirements not met:

- One tap on the character that opens the chat without leaving the app underneath.
- A window smaller than 124 points, with no background.
- The chat as part of the character's overlay, opening at once.
- Knowing what is under the character without screen sharing.

Tried on 2026-11-26 for size and background:

- **The video-call kind of floating window** (`AVPictureInPictureVideoCallViewController`, `App/Lab/CallWindowLab.swift`, simulator). It takes the same route through the system as the video kind: no hosted window, no touches reach the app's view, the same size, and with a clear view the system draws its own dark backing behind the character.
- **Micro size.** The system has a much smaller window, but it is a second window tethered to another one (`+[PGPictureInPictureRemoteObject tetherRemoteObject:toRemoteObject:mode:]`), as FaceTime's tile is to a film during SharePlay. The app's side allows it only when `-[PGPictureInPictureProxy _isInCallService]` is true, which compares the app's bundle identifier with a fixed string, and `playbackState.supportsMicroPIP` is set. Both are in the app's own process and can be changed there. The system's side then decides with `canTetherRemoteObjectAsMicroPIP:`. Not yet tried.

## Second design: ask about the screen from Control Center

See `research/design-history.md` for why the floating character was set aside. This design has no floating window, no screen recording and nothing running on a Mac.

How it runs, checked end to end in the iPad simulator from Control Center over Safari:

1. A shortcut sits in Control Center. Its actions, in order: Get Current App; If Current App's Bundle Identifier has any value: Open App (Current App); Otherwise: Go to Home Screen; End If; Take Screenshot; Ask Claude about a screenshot.
2. Opening the app that is already in front closes Control Center without a visible switch, so the screenshot shows the app. Captures are clean apart from the small Shortcuts running indicator. On the home screen Control Center stays in the capture.
3. `AskAboutScreenIntent` (`Shared/`) takes the screenshot from the step before it, saves it to `Documents/asks/<ms>.png` and calls `AskHook.showChat`, which the app fills at launch with `ChatNotice.shared.show()`.
4. The chat banner appears, about 2.7 seconds after the tap in the simulator. Pulling it down opens the chat card (`Chat/ChatViewController.swift`): the character, a text field with the keyboard, and the reply under it. Closing it leaves nothing running.

Using an answer anywhere, checked in the iPad simulator:

- Each finished answer from the model has a Copy button under it in the card. It puts the answer on the pasteboard, and pasting it into Reminders works, so pasteboard writes work from the notification content extension.
- The card also stores the answer as the latest one, a single keychain item in the shared access group (`Shared/Draft.swift`). Error messages and the "can't answer" text are not stored.
- The Claude Phone keyboard (`Keyboard/`) shows that answer and types it into whatever field is active, in any app, with Insert. It also has space, delete (hold to repeat), return and the globe key. It is 200 points tall, reads the answer each time it appears and again every second while it is up, and uses about 19 MB.
- The keyboard reads the keychain item with Full Access off, so it doesn't ask for Full Access (`RequestsOpenAccess` is false). Not yet checked on the phone.
- When the last keyboard used was Claude Phone, the card's own field opens with it too. The globe key switches back.

Actions under answers, checked in the iPad simulator:

- Once an answer has finished, the card makes a second request to the on-device model in its own session, with short instructions of its own and guided generation (`ActionChoice` in `Shared/AnswerAction.swift`). It sends the question, the answer and at most 1500 characters of screen text, and picks one action or none: message, email, call, directions, web search, open link, reminder or calendar event. It takes 1.3 to 2.0 seconds and runs after the answer, so the answer is no slower.
- The pick is checked before a button appears. A recipient, phone number or link is kept only if it appears in the screen text, question or answer. Dates come from the user's own words through the system date detector, because the model gets weekdays wrong. A "Subject:" line at the top of a drafted email goes into the subject field.
- The action is one button next to Copy, labelled by what it does ("Open in Messages", "Email it", "Search the web", "Add reminder", "Add to Calendar"). Nothing is sent or saved until it is tapped. Messages and mail open with the text filled in, and the user sends from there.
- `extensionContext.open` works from the card for `sms:` and `https:` links. It refused `mailto:` because the simulator has no Mail app. When it refuses, the card puts the link in the keychain (`Shared/Handoff.swift`) and brings the app forward with `performNotificationDefaultAction()`, and the app opens it.
- The card can't ask for Reminders or Calendar access: the request returns false at once with no prompt. It does share the app's access, so once the app has it the card saves reminders and events itself (`Shared/AnswerSaver.swift`). Until then it hands the reminder or event to the app, which asks for access and saves it. That needs `NSRemindersFullAccessUsageDescription` and `NSCalendarsWriteOnlyAccessUsageDescription` in the app target, which are not in `project.yml` yet; with them added by hand to a copy of the build, the prompt appeared and the reminder was saved for 9:00 the next day.
- The answer model sometimes says it can't set reminders or add events while the button underneath does it.

Tried and ruled out for the input:

- A Control Center button running an intent with a required text parameter: no prompt appears (`LNActionExecutorErrorDomain` 2010). A control cannot ask for a value.
- The system's own prompt for the question (a shortcut asking for the parameter): works and opens by itself, but it is the system's grey card and Alara wants the app's own card.
- The app's own card as an App Intents snippet, with or without a text field: renders empty in the simulator (the snippet system protocol is unknown to the shortcut runner there). Untested on a device.

On the phone (iPhone 16 Pro, iOS 27.2.1), 2026-11-26 and 27:

- The flow works: Control Center, capture, banner, card, typed questions, answers from the screen by Apple's on-device model, follow-ups in a thread.
- The capture step flashes the screen. It is the system's screenshot flash from the shortcut's Take Screenshot action, and stock iOS has no setting that turns it off.
- "Get What's On Screen" with Text returned nothing over Safari and over X when run from Control Center, so it is no substitute for the screenshot.
- The model follows short instructions best. Longer instructions that sorted messages into kinds made it add notes about its sources and then echo the question, so the instructions are the short version.

Open:

- The flash. The ways to capture without it: from inside the app through the phone's developer services (needs a loopback VPN app and a pairing record; also the base for step 4), or a screen broadcast left running.
- The banner has to be pulled down to open the card.
- The reply does not use the screenshot yet; replies are scripted (step 5).
- The shortcut has to be built by hand on the phone, or exported from Shortcuts as a signed file.
- None of this has run on the phone.

### Phone link

The app's route to the phone's own developer services, for capture without the flash and for step 4. The code is the `Link` package (pairing, TLS, the tunnel and a userspace TCP stack), linked into the app, and the app's screen for it is Phone link on the home screen.

Measured on the phone:

- From the app, every connection to lockdownd (port 62078) fails with EPERM, on loopback and on every one of the phone's own addresses.
- From the app, Bonjour finds the phone's own `_remotepairing._tcp` service on lo0 and en0, and a TCP connection to it at the phone's Wi-Fi address, port 49152, opens in about 30 ms.
- From the Mac over Wi-Fi, the remote pairing handshake answers with wire protocol 26 (minimum 8) and the device options `allowsPairSetup` false and `allowsIncomingTunnelConnections` true. So the phone won't pair over Wi-Fi, but it accepts tunnels from a host it is already paired with.
- Over USB the phone's untrusted RSD (port 58783 on the USB interface) lists `com.apple.internal.dt.coredevice.untrusted.tunnelservice`, and its handshake answers `allowsPairSetup` true. `linktool pair-usb` made a record on 2026-11-29 after the Trust tap and passcode. On the Mac it needs a BSD socket (Network.framework writes to the USB interface fail with ENOTCONN), and RemoteXPC setup has to wait for the phone's SETTINGS and for its HEADERS on each stream before sending DATA on it, or the phone resets the stream.
- With that record, from the Mac over Wi-Fi, our own code runs the whole chain: pair-verify, createListener, TLS-PSK (suite 0x00A8), the tunnel (client `fd90:…::2`, MTU 16000), the userspace TCP stack and RSD inside the tunnel, which lists 85 services (`linktool tunnel build/phone/phone-link.plist 10.0.0.184 49152`).
- Touch works through our own tunnel. `linktool swipe 0.8 0.5 0.2 0.5 --record build/phone/phone-link.plist --wifi 10.0.0.184:49152` turned the home screen page on 2026-11-29, through `com.apple.coredevice.hid.universalhidservice` with no screen stream running and no entitlement check on the phone's side. Any service command takes `--record` and `--wifi` to use our tunnel in place of the Mac's.
- Reading the screen as text works through our tunnel. `linktool ax-tree --record … --wifi …` returned the home screen's elements with roles, frames and labels (the Claude Phone icon at 10,88 103x91, the Search pill reading "Page 3 of 3", Safari in the dock). Display info and the process list also answer.
- The screen capture service (`com.apple.coredevice.screencaptureservice`, entitlement `com.apple.private.CoreDevice.canViewDeviceDisplay`) closes the connection as soon as the capture request arrives, with no reply. Waiting a second before the request makes no difference.
- Why the phone refuses itself, from iOS 27.2.1 (24B156) `remotepairingdeviced` and `RemotePairingDevice.framework`, taken from Apple's restore image (the AEA keys are published at `wkms-public.apple.com/fcs-keys`, wrapped with HPKE P-256): one function decides `isLocal(connection) = nw_path_is_local(path) || nw_path_uses_interface_type(path, loopback)`. The control channel path calls it and rejects with "Rejecting control channel connection originating from local machine" with no exception. The two tunnel paths call it and reject unless a per-tunnel flag is set, which Apple's own entitled on-device clients get through the `tunnelmanagement` XPC service (`com.apple.dt.remotepairing.tunnelmanagement` entitlement). The network listener also prohibits loopback and a second interface type, very likely cellular. The XPC services (`tunnelmanagement`, `deviceInitiatedPairingService`, `pairingmanagement`) all need `com.apple.dt.remotepairing.*` entitlements.
- Measured with the app's self-test (`PHONEUSE_SELFTEST=1`): on every address the phone has (loopback, Wi-Fi IPv4 and IPv6, link-local, the USB and `llw0` links) the service accepts the TCP connection and closes it before any data is sent. A connection forced out over cellular to the phone's Wi-Fi IPv6 address connects in 1 to 3 ms from that same address, so iOS delivers it internally and it is local. Wi-Fi to the cellular addresses never connects. The router (an Xfinity gateway at 10.0.0.1) answers neither NAT-PMP nor UPnP, so the app can't ask it for a hairpin forward.
- So the daemon only accepts connections whose other end is a different machine. LocalDevVPN-style apps get there with a packet tunnel whose far end has its own address; inside Claude Phone that needs the Network Extension entitlement, which a free developer account can't sign.
- From the app, the same handshake to the phone's own service is reset by the phone right after it arrives, on every address: Wi-Fi 10.0.0.184, 127.0.0.1, ::1 and the link-local 169.254.45.211 on en2. The Mac's handshake to 10.0.0.184 a minute later was answered. So the service refuses connections that come from the phone itself. Poki and StikDebug get around this with a VPN app that bounces traffic to 10.7.0.1 back to the phone, so the connection arrives from an address that isn't the phone's own and on a utun interface rather than lo0.

The morning test:

1. Plug the phone into the Mac, unlock it, and on the Mac run `swift run --package-path Link linktool pair-usb build/phone/phone-link.plist`. It prints what it will do and waits for `yes`. The phone shows Trust This Computer; tap Trust and enter the passcode. The record is saved to `build/phone/phone-link.plist`, and the command checks it with a pair-verify over USB.
2. Install the app with `scripts/phone.sh install`, then copy the record into the app's Documents folder: `xcrun devicectl device copy to --device 5E70BD23-9E4E-5D3D-ADAC-127B6372721A --domain-type appDataContainer --domain-identifier dev.alara.phoneuse --source build/phone/phone-link.plist --destination Documents/phone-link.plist`.
3. On the phone, open the app and tap Phone link. On opening, the screen moves the record into the keychain (readable only by the app, only on this device after the first unlock), reads it back and deletes the file. It should then say "Pair record: present" with the host and device identifiers.
4. Leave "Stay awake in background" on and tap Connect. It browses for the phone's own remote pairing service, then runs the handshake and a pair-verify with the record. After that it asks for a tunnel listener, opens TLS with the session key and the tunnel, starts the TCP stack, and keeps an RSD connection open with the list of services, since the listed ports only take connections while it stays open. Each line has the time since the tap and goes to `lab.log` with the prefix `link `.
5. The test buttons appear once RSD is open. Run them one at a time, in this order:
   1. Screenshot. It saves `Documents/link-shots/<ms>.png` and shows it on the screen, with no flash.
   2. Accessibility tree. It writes up to 200 elements of the frontmost app (the app itself at this point) to `Documents/link-ax.txt` and to the log.
   3. Tap test in 5 s, then switch to the home screen within the five seconds. It taps the centre of the screen with no screen stream.
   4. If nothing was tapped, Tap test with stream in 5 s, the same with the screen stream running.
   5. Open Notes on a new note so the field has the keyboard up, switch back, tap Type test in 5 s and switch to Notes. It types "hello" with the stream running.
   6. Home button. It presses Home, which also shows whether input reaches the phone at all.
6. Tap Disconnect, copy the log back with `scripts/phone.sh log`, and read the `link` lines in `build/phone/lab.log`. The `link keep-awake:` lines show when the app went to the background, how much background time iOS gave it, any audio interruption or expired background task, and any time the process was suspended.

Staying alive in the background: iOS suspends an app a few seconds after it leaves the screen, and a suspended app's tunnel stops. The app declares the `audio` background mode, and while it is connected with the toggle on it plays a looping silent sound in a playback session mixed with other apps (`App/KeepAwake.swift`). iOS keeps an app running for as long as it plays audio, so music and other sound keep playing, and the app keeps running however long the user stays in other apps. Each test also runs inside a background task, which covers the seconds after the switch should the audio session fail. A one-second heartbeat logs any gap of more than 3 s as a suspension. The other ways were weaker for this. A background task alone gets about 30 s. Location needs a permission prompt and shows the location indicator. A Live Activity does not keep the app's process running. A packet tunnel extension would run on its own, but a free developer account can't sign the Network Extension entitlement.

The real flow starts in the background: the Ask Claude shortcut runs `AskAboutScreenIntent` in the app's own process without bringing it forward. `PhoneLink.shared` belongs to the process, not to the screen, so the intent can start it, connect it and start the keep-awake sound, and the tunnel then outlives the intent's `perform()`. The next ask finds it already connected, and the screenshot comes from the screen capture service, so the shortcut no longer needs its Take Screenshot step and the flash goes away.

In the iPad simulator the screen shows "Pair record: missing" and Connect stops at once with "there is no pair record". The test buttons stay hidden until RSD is open. A test record copied into the simulator app's Documents folder is imported into the app's own keychain group and the file is deleted. The simulator does not suspend the app in the background even with the silent sound off (45 s on the home screen with no gap in the heartbeat), so whether the sound keeps the app running can only be seen on the phone.

### Phone control through the phone's UI testing daemon

Claude Phone drives the screen by itself through `testmanagerd`, the daemon Xcode's UI tests use, with no Mac in the path (`App/Automation/DaemonAutomation.m`).

How testmanagerd decides, from the iOS 27.2.1 developer disk image (`usr/libexec/testmanagerd`):

- A process that connects to the `com.apple.dt.testmanagerd.runner` mach service gets a test session. If it has `get-task-allow` (any developer-signed build), the session can use the privileged testing APIs.
- `-[XCTestSession allowsUITestControl]` is `canSkipAutomationMode || automationModeInterface.isAutomationModeEnabled`. Nothing else is checked: no IDE authorization of the pid and no control session from a Mac.
- Automation Mode is turned on through `AutomationMode.framework`, whose writer daemon asks for Face ID or the passcode ("Enable UI Automation") the first time. The state lives in `/var/db/com.apple.dt.automationmode/`.
- The session offers taps and swipes (`synthesizeEvent`), typing (`XCPointerEventPath typeText`), hardware buttons (`performDeviceEvent`), screenshots (`requestScreenshotWithRequest:` with an `XCTScreenshotRequest`), element snapshots, app launch and terminate, and opening URLs.

How the app uses it: it loads `lib_TestingInterop.dylib`, `Testing`, `XCTAutomationSupport`, `XCTestCore`, `XCUIAutomation` and `XCTest` from `/System/Developer` (the app's runpath search paths include the developer disk's folders), takes `+[XCTRunnerDaemonSession sharedSession]`, enables Automation Mode, and calls the session's methods. The session-level replies for events and buttons are `(BOOL, NSError *)`, and the old `_XCT_requestScreenshot…` calls answer "Legacy screen requests are no longer supported".

Measured on the phone on 2026-11-29 (`PHONEUSE_SELFTEST=1 PHONEUSE_SELFTEST_ONLY=automation`): after one approval of the "Enable UI Automation" prompt, Automation Mode came on in 0.1 s, a full screenshot of Claude Phone (1206x2622 PNG) came back in 0.1 s, Home sent the app to the background, a swipe turned the home screen page, a second swipe turned it back, and the launch call brought Claude Phone to the front again. The app kept running in the background on the silent sound.

The developer disk image is mounted by the Mac when it connects and stays mounted until the phone restarts, so after a restart the phone needs the Mac once before testmanagerd exists.

Mounting it from the phone, tried on 2026-11-29:

- Only `MobileStorageMounter`, `mobile_storage_proxy`, `lockdownd`, `backboardd` (CopyDevices only) and the Diagnostics extension `Diagnostic-8262` (Apple's repair image at a fixed path only) hold `com.apple.private.mobile_storage.allowedSPI`. The mount daemon's XPC service checks it.
- The phone keeps the DDI's signed manifest between restarts ("cached manifest (im4m)"), so a remount needs no request to Apple, only a client that sends the image. Nothing remounts it at boot.
- From the app, `lockdownd` is out of reach: its Unix socket `/var/run/lockdown.sock` and port 62078 on every own address (loopback, Wi-Fi, cellular, USB link) fail at once with EPERM, also with `EnableWifiConnections` set in `com.apple.mobile.wireless_lockdown` (`linktool lockdown set …` through our tunnel). `EnableWifiConnections` is back to off.

`PhoneControl.start()` checks for `XCTest` and `XCUIAutomation` under `/System/Developer` before opening a session (the sandbox allows the check) and says the phone needs the Mac once when they are gone.

Reading the screen. `PhoneControl.readScreen()` finds the app in front with the session's `requestElementAtPoint:` at the screen's middle (the element carries the pid; `_XCT_requestBundleIDForPID:` names it) and reads its tree with `requestSnapshotForElement:attributes:parameters:reply:`, using the `XC_kAXXCAttribute…` constants exported by XCTAutomationSupport, passed through `+[XCElementSnapshot sanitizedElementSnapshotHierarchyAttributesForAttributes:isMacOS:]`. `loadAccessibilityWithTimeout:reply:` runs once first.

- testmanagerd captured the tree in 0.25 s, but every reply was dropped in the app ("Exception caught during decoding of reply", seen with `linktool syslog <seconds> <process>`, which streams the phone's log through our tunnel and keeps one process's lines). `-[XCElementSnapshot initWithCoder:]` decodes attribute values allowing only NSValue, NSNumber, NSString and NSDictionary, and the daemon sends some values as arrays of `XCAccessibilityElement`. The app adds those classes to that one allowed set on `NSXPCDecoder` in its own process.
- Claude Phone's screen: 46 elements in 0.25 s. The home screen page: 229 elements in 2 s. The App Library times out in SpringBoard ("kAXErrorIPCTimeout") and is read again nine levels deep, which takes about a minute. A 5 s accessibility timeout (`setAXTimeout:reply:`) made it fail at the main window lookup, so the default stays.
- `Screen.element(at:)` gives the innermost element under a point, preferring ones that take a tap. `Screen.find(_:)` matches words.

Acting fast. testmanagerd holds each touch's reply until the app confirms its touches ended ("implicit confirmation interval 5"), and apps outside a test run never confirm, so every tap took 5.5 s. `setImplicitEventConfirmationIntervalForCurrentContextWithoutSideEffects:0.1` on the session brings taps and swipes to 0.4 to 0.6 s. Button presses have a fixed 5 s hold for "ButtonEventsCompleted" inside `-[XCTouchGesturePerformer _queue_performButtonEvent:…]`, so a press with no error after 1 s counts as done.

The agent (`App/Automation/Agent.swift`) reads the screen, asks an `AgentBrain` for the next `AgentAction` and acts, until the brain says done. `ScriptedBrain` follows goals like "go home then open Claude Phone then scroll down then tap Try the card" and opens apps from their home screen icons. The model goes in the same slot. Measured on 2026-11-29 (`PHONEUSE_SELFTEST_ONLY=agent`, goal in `PHONEUSE_AGENT_GOAL`): Home, find and tap the Claude Phone icon, scroll down and up in 11 s. The session kept working after 80 s with Claude Phone in the background, and Automation Mode came back on with no prompt at each of about 25 launches that day. Whether a restart brings the Face ID prompt back is not tested yet.

`ScriptedBrain` opens an app from its icon when it is on the home screen page in view, by its bundle ID through testmanagerd when it is given one, and otherwise by searching from the home screen. It never pages through the home screen. Taps it can't place on the home screen fail, because scrolling there opens search.

Do it. Under each answer the card has a Do it button. It stores the question and answer in the shared keychain and posts a Darwin notification; the app (`App/Automation/DoItRunner.swift`), kept running for five minutes after each card goes up, takes the request, goes back to the app Alara was in when the card had to open it, and runs the agent with `PlanBrain` (`App/Automation/ModelBrain.swift`). `PlanBrain` has Apple's on-device model write a plan of at most eight steps in `ScriptedBrain`'s words from the question, the answer and the screen, carries it out, and plans again from the current screen when a step fails, up to three plans. It drops a last tap that sends, posts, pays or deletes and leaves it to Alara. Switches are flipped: Alara chose that on 2026-11-29. On her first try ("how do i turn off priority notifications") the tap went to the row's words, which a Settings switch row ignores, and the run said Done because the page around it had changed. A tap on a row with a switch now goes to the switch itself (the narrow unlabelled switch, or else 40 points in from the row's right end), counts only when the switch's value changes, and is left out when the switch is already as the request asks ("turn off" and off, "turn on" and on). A notification says how it went. `PHONEUSE_SELFTEST_ONLY=doit` hands the app a request the way the card does, from `PHONEUSE_DOIT_QUESTION` and `PHONEUSE_DOIT_ANSWER`. Measured on 2026-11-29: "scroll down, scroll back up, then press Home" planned in 3 s and carried out in 10 s. `ModelBrain`, which picks one step at a time from a numbered element list, tapped the same button 40 times in a row and isn't used.

Automation Mode stays on for as long as the Face ID approval lasts. The writer daemon (`automationmode-writer`, disassembled from the iOS 26.5 simulator runtime) keeps the approval for 28,800 s (8 hours), or 2,419,200 s (28 days) when the boolean preference `automation-mode-credential-use-extended-timeout` is true in the domain `com.apple.dt.xctest.automation-mode`, and a restart ends it. When the approval has run out, the daemon answers every call with XCTDaemonErrorDomain code 41, "Not authorized for performing UI testing actions"; `PhoneControl` then turns Automation Mode on again, which brings up the Face ID prompt, and retries once. Nothing in Xcode sets the extended timeout. The writer also has a "no authentication required" file, `/var/db/com.apple.dt.automationmode/no-auth-required`, made by `-[XAMWriter createNoAuthenticationRequiredCookieWithError:]`; the daemon checks the entitlement `com.apple.private.dt.automationmode.privileged-writer-client`. `XAMObserver` read from the app answers "off" even while the mode works, so the app can't use it to see the state.

The "Automation Running" overlay. While Automation Mode is on, launchd keeps `AutomationModeUI` running (its job is kept alive while `/var/db/com.apple.dt.automationmode/automation-enabled` exists). It draws the overlay over every display, darkens it when the user stops touching the screen and fades it when they touch, and turns the mode off when both volume buttons are held. Volume holds sent through testmanagerd don't trigger that. The app can't reach the writer daemon itself: `XAMWriter` from the app fails with "Sandbox restriction". testmanagerd (on the developer disk image, `usr/libexec/testmanagerd`) turns the mode off for a client when that client's session ends (`-[XCTestSession invalidate]` calls `disableAutomationModeForClient:`). So `PhoneControl` opens its own session with `+[XCTRunnerDaemonSession initiateSessionWithCompletion:]` instead of the shared one, and `stop()` closes that session's connection. Measured on 2026-11-29 (`PHONEUSE_SELFTEST_ONLY=amoff`): right after closing, a second session gets code 41, so the mode is off; a new session turns it on again in 0.39 s with no Face ID prompt while the approval lasts. Do it and every self-test end the session when they finish, so the overlay shows only while Claude Phone is acting. The other way testmanagerd allows control, `canSkipAutomationMode`, is set when a session opens, and only for a client with the entitlement `com.apple.private.dt.xctest.internal-client` (`-[XCTestSession initWithNSXPCConnection:delegate:automationModeInterface:…]`). iOS doesn't run a developer-signed app that claims a `com.apple.private` entitlement, so the app can't use it.

Claude writes the plan. When Do it is tapped on a claude.ai answer, the card sends one more message in the same chat, shown in the card as "Do it", asking for the steps one per line in `ScriptedBrain`'s words, and hands them over in the request (`DoIt.Request.steps`). `PlanBrain` follows them first and asks Apple's on-device model only when a step fails. When the card answered with Apple's model, Apple's model writes the plan. `PHONEUSE_DOIT_STEPS` (steps separated by "|") stands in for Claude's steps in the `doit` self-test, `PHONEUSE_DOIT_APPS` adds apps the test may work in, and `PHONEUSE_DOIT_SHOW=1` logs the buttons and fields on each screen.

Working in Settings, measured on 2026-11-29 with Alara's go-ahead: "open Settings, tap General, tap About" in 16.8 s, and "open Settings, tap Battery, tap Battery Health & Charging" in 26 s. Alara then ran it from a real claude.ai card: Claude wrote the steps and the run took 7.7 s, but its last tap missed and she tapped Battery Health herself. What it took:
- Apple's apps open by bundle ID from their names (`ScriptedBrain.appleApps`), so they don't go through search.
- Settings reopens on the last page it showed. A tap target that isn't on the page is looked for down the page, then back up, then a screen back, up to four screens. The back button is the one labelled Back, or else the button at the top left, which carries the previous screen's title.
- A search left in a field, or a search open with the keyboard up, is cleared or closed before looking further. Apps list what the keyboard covers as if it were showing, so `Screen.visible` leaves out anything below the keyboard's top; a tap on "Battery" in Settings' recent searches had landed on the space bar.
- Exact words win over words inside a longer label ("HDR, General → Screen-Capture" had been tapped for "General"). When neither is there, the button sharing two thirds of the words is tapped ("Battery Health" for "Battery Health & Charging").
- Before each tap the agent checks which app is under the point and waits up to 5 s while something else, such as a notification banner, is over it. A banner had come down over Settings' back button and the tap opened Messages; the fence sent the phone home without reading it.
- Typing happens only when a text field has focus, or when the keyboard is up and a text field shows: Settings' search field never reports focus, with all 15 attributes or with ten. A field just tapped is waited for, up to 1.5 s, and text left in it is cleared with its Clear text button first. When the step after a tap types, the tap goes to a text field ("tap Search" in Settings is the search field, not the row that opens Search settings), and a field floating at the bottom isn't nudged. "open Settings, tap Search, type wallpaper, tap Wallpaper" took 4.4 s, and 7.5 s with the last search's text still in the field.
- Shorter waits, measured on 2026-11-29. The run starts as soon as the card is no longer in front (at most 0.8 s). The first try at opening an app by name or bundle ID reads only which app is in front, so the app Alara was in (Messages, in one run) isn't read at all. After an open, the agent reads until that app is in front. After any tap, scroll, open or Home, every decision other than done is checked against a second read before it acts, since a page filling in had made the agent scroll for a row that was about to appear. The touch confirmation interval is 0.02 s (`PHONEUSE_CONFIRM_INTERVAL`), which brought a tap from 0.38 to 0.30 s. The battery steps from the Battery Health page went from 5.5 to 4.3 s.
- A decision made on a screen read more than a second earlier, such as one kept while Apple's model wrote a new plan (2.2 s), is checked against a new read before it acts. Without that, a tap meant for Wallpaper landed on a search suggestion that had come up meanwhile.
- When the approval has run out, turning Automation Mode on brings up Face ID, and its sheet (`com.apple.LocalAuthenticationUIService`) is still in front for a moment after it passes; on 2026-11-29 the mode took 4.7 s to come on that way. The agent doesn't read the Face ID or passcode sheet and waits for it to go, up to a minute.
- A new page keeps moving for a moment after a tap, an open, Home or a scroll. Before a tap that follows one of those, the agent reads the element under the point on its own (`requestElementAtPoint:`, then a snapshot of that element with no children) and taps once it is where the screen read had it; otherwise it reads the screen again and decides again. A read right after a tap that still shows the old page is taken again, twice at most. On Alara's own try the Battery page was still filling in its graphs when "Battery Health" was read and tapped, the tap missed, and the run still said "Done".
- A tap step finishes only when the screen changed. A tap that changed nothing rules that spot out and the looking goes on; two misses stop the step. That caught taps on a page's title and on rows under Settings' floating search bar.
- Words that are the title of the page already showing count as already there.
- Rows under a toolbar floating at the bottom, or near the bottom edge, are nudged up before the tap.
- After "open <app>", the agent goes back to the app's first page, since apps reopen where they were and written steps start from the first page. The back button is the one labelled Back or the one at the top left of the navigation bar, never an icon such as "chevron", Edit or Cancel, and nothing under the status bar counts: rows scrolled up there are still listed.

Measured afterwards: "open Settings, tap General, tap iPhone Storage" from the Accessibility page in 24 s, and the battery steps from the iPhone Storage page in 29.5 s. Reads of Settings pages took 0.85 to 2.1 s each, and the agent waited a fixed second after each tap. The snapshot had asked for 15 attributes per element, five of them (Title, IsVisible, ElementBaseType, IsUserInteractionEnabled, Traits) never used. Which of the five cost the time isn't measured. Asking only for the ten that are used brought reads down to 0.05 to 0.26 s (`PHONEUSE_ALL_ATTRIBUTES=1` asks for all 15). With the shorter waits, the battery steps from the Battery Health page take 5.5 s and the iPhone Storage steps from there 4.9 s, opening a session and turning Automation Mode on included (0.2 s). Do it logs, for a request from the card, how long after the tap the app took it and how long claude.ai took to write the steps.

Self-tests run the agent with `onlyApps` set to Claude Phone and the home screen: when another app comes to the front, the agent goes home without reading it and stops. A test before this fence existed tapped a Spotlight suggestion into Calendar. Alara tapped Do it in a real card on 2026-11-29 after "how do i scroll down on the screen": the app planned it, swiped down twice and finished in 5.4 s.

### The card as Alara's claude.ai chat

Signed in, the card is her own claude.ai chat, in the same account and chat list as the Claude app. Signed out, or when claude.ai doesn't load, Apple's on-device model answers as before.

How it works:

- She signs in once in the app (Sign in to Claude on the home screen, `App/ClaudeSignInScreen.swift`), full screen, where she can switch to Mail for the code. claude.ai's email sign-in asks for a code (its sign-in bundle has a `login.email.verifying_code` step). If the email has a link instead, she copies it and taps Open copied link. Google and Apple buttons are there too; Google may refuse an embedded web view.
- The app and the card can't share a web view store: free accounts have no App Groups, so each target keeps its own. The claude.ai cookies go through a keychain item in the shared access group (`Shared/ClaudeAccount.swift`). The app writes them every 2 s while signed in; the card loads them before opening claude.ai and writes them back after each page load and answer, so a session claude.ai refreshes on either side reaches the other.
- The card (`Chat/ClaudePage.swift`) loads `claude.ai/new` in a `WKWebView` with Mobile Safari's user agent. `Chat/claude-card.js` runs in its own content world and covers the page with the card's thread: cream, the card's 13 pt question and 15 pt answer type, Copy and the action button under each answer. It copies each question and Claude's rendered answer from the page into the thread while it streams. Every claude.ai selector is at the top of that file.
- The card's own field stays the input, so the keyboard comes up at once as before. On return the script pastes the text into claude.ai's composer with a synthetic paste event (ProseMirror takes it without focus, so the field keeps the keyboard; focus plus `insertText` is the backup), waits for the send button to enable and clicks it. Follow-ups go into the same claude.ai chat.
- As soon as the page is ready, the screenshot is re-encoded as JPEG (about 380 KB) and set on claude.ai's file input with a `DataTransfer`, so it uploads while she types. Paste and drop events are the backups. Only the first message carries it.
- The first message of each card chat carries one line after the question, "Answer in at most three short sentences, plainly." (`ClaudePage.firstMessageNote`, the on-device model's own wording). It shows in her claude.ai history; the card's thread shows only the question.
- Finished answers go to the keyboard's draft and get Copy and an action button, picked by the on-device model as for its own answers. Links in answers open in their app.
- The first question waits up to 15 s for the page. If claude.ai shows its sign-in page, never shows a composer, fails to load, or won't take the first question, the card answers with the on-device model.

Checked in the iPhone 17 Pro simulator (iOS 26.5), 2026-11-29:

- Signed out: the card opens unchanged, logs `not signed in`, and the on-device model answers (1.7 s).
- The real claude.ai sign-in page loads in the app's sign-in screen with email, Google and Apple.
- Against a stand-in page served from the Mac (a real ProseMirror editor, a file input, a send button that waits for the upload, a streamed answer marked with `data-is-streaming`; debug builds take it with the app's `-cardPage <url>` launch argument): the screenshot attached through the file input in 0.06 s and arrived as `screen.jpg`, 380,899 bytes; the question went in by paste and sent in 0.08 s; the streamed answer showed in the card's type with Copy; Copy put it on the pasteboard; a follow-up went to the same chat without the image; the field kept its cursor.

Needs her sign-in or her phone:

- Everything against real claude.ai while signed in: the selectors in `claude-card.js` were written from claude.ai's known markup (`data-testid="user-message"`, `data-is-streaming`, `.font-claude-response`, `.ProseMirror`, `aria-label="Send message"`, `data-testid="file-upload"`) without seeing her signed-in page. On first load the card logs `page report` with what each selector matched; a miss shows there.
- Whether the software keyboard stays up through a send. In the simulator text arrives as a hardware keyboard, which hides the software one.
- Whether claude.ai accepts the session cookies copied from the app into the card, and whether its bot checks pass the card's web view.
- Memory: the web content runs in its own process, but the card process is small and hasn't been measured with claude.ai loaded.

## Layout

- `project.yml` generates `PhoneUse.xcodeproj` with `xcodegen generate`. It has three targets: the app, the Chat extension and the Keyboard extension.
- `App` is the app: the home screen, the Shortcuts action `AskAboutScreenIntent` (with `Ask`, which saves the screenshot, reads its text and raises the banner), `ChatNotice` for the chat banner, `Lab` for `Documents/lab.log`, and the "character" symbol in `Assets.xcassets`.
- `App/Character` draws the character. The Chat extension uses it too.
- `Chat` is the chat card shown inside the expanded notification. It sends the questions to claude.ai through `ClaudePage` and `claude-card.js`, or answers them with the on-device model, and `ActionRunner` carries out the action under an answer.
- `Keyboard` is the Claude Phone keyboard, which types the latest answer into any text field.
- `Shared` is code the targets share: `ScreenReader` reads the text in a screenshot with Vision, `Brain` answers with Apple's on-device model, `ScreenDrop` hands the screen text from the app to the card, `Draft` keeps the latest answer for the keyboard, `AnswerAction` picks the action for an answer, `AnswerSaver` adds reminders and events, `Handoff` passes a link or an item from the card to the app, `ClaudeAccount` shares the claude.ai sign-in between the app and the card, and `SharedKeychain` names the keychain access group they use. The keyboard compiles only `Draft` and `SharedKeychain`.
- `scripts/phone.sh` builds, installs and launches on the iPhone and copies the lab log back.
