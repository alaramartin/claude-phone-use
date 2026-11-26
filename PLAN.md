# Claude phone use

A Claude character that lives on a real iPhone (iOS 27, no jailbreak). It is off until you switch it on in Control Center. Once on, it idles in the bottom-right corner over whatever app you're in. Tap it, or drag it onto a sentence or a message, and a small pill opens at that spot where you type a request. Claude answers in a bubble under the pill or carries the request out on the phone. The x closes the pill and the character glides back to its corner. Switching it off in Control Center removes it.

## Steps

1. **Floating character and drop detection.** The character floats over other apps in a Picture in Picture window that the app draws itself. A lab inside the app records every signal the phone gives while the window is dragged, and the build keeps the signal that reports the exact drop point.
2. **Pill and scripted replies.** Tap or drop opens the pill at that spot, the keyboard comes up, and scripted replies appear as a bubble. The x sends the character back to its corner.
3. **Control Center switch.** A Control Center button turns the character on and off.
4. **Hands.** The app taps, types and scrolls in other apps through the phone's own automation services, in our own code.
5. **Brain.** Replace the scripted replies with a model. Which model, and whether it runs on the phone, is decided at this step.

## Where step 1 stands

Built and running in the iPhone simulator: the app, the animated character drawn into a video layer, the floating-window controller, and the lab (window watcher, touch tap on system-hosted windows, instance-variable differ, class dumper).

Not yet run: the floating window itself. The iPhone simulator reports Picture in Picture as unsupported, so this needs the iPad simulator or the phone. The phone is on iOS 27 and the Mac has Xcode 26.6, so check that Xcode can install to it.

Found in the system's Picture in Picture framework (`research/pegasus-classdump-ios26.5-sim.txt`):

- `PGLayerHostView` has `_manageSharingOfTouchesBetweenClientAndHostContext` and holds a `BKSTouchDeliveryPolicyAssertion`. The system can deliver touches on the floating window to both itself and the app. If the app receives them, the hardware event behind each touch carries the finger's position on the display, which gives the exact drop point at the moment the finger lifts.
- `_UIHostedWindow`, the class of the floating window in the app's process, has `_usesWindowServerHitTesting` and its own `hitTest:withEvent:`.
- `PGPictureInPictureProxy` (app side) receives `actionButtonTapped` and `handleCommand:`, and accepts `setMenuItems:` with `PGMenuItem(title, symbolName, action)`. That is a tap callback and app-defined menu entries on the floating window.
- There is a micro mode: `PGMicroPIPButtonView`, `_canBeShownInMicroPIPMode`, `supportsMicroPIP`, `canStartMicroPIP`. It is a much smaller floating window that behaves as a button.
- `PGBackgroundPIPAuthorization` and `_startBackgroundPIPWhilePrewarmingIfNeeded` start the floating window while the app is in the background, tied to an activity session. This is the route for the Control Center switch to work without opening the app.
- The proxy holds no position for the floating window. `_UIHostedWindowHostingHandle` carries only the app's own layer frame and transform.

Next, in order:

1. Disassemble `-[PGLayerHostView _manageSharingOfTouchesBetweenClientAndHostContext]` in the simulator runtime's `Pegasus` binary to see what turns touch sharing on (content type, micro mode, or a property the app sets).
2. Add to the lab: finger position from the hardware event (`-[UIEvent _hidEvent]`, digitizer X and Y as fractions of the display), menu items, the action button and micro mode.
3. Run on a target with Picture in Picture, drag the window, and read `lab.log` for touches and for any value that follows the window.
4. If no touches arrive in any mode, read the window's frame from the system accessibility tree with the automation layer from step 4.

## Layout

- `project.yml` generates `PhoneUse.xcodeproj` with `xcodegen generate`.
- `App/Float` draws the character and runs the floating window.
- `App/Lab` records what the phone exposes about the floating window and writes it to `Documents/lab.log` in the app's container.
