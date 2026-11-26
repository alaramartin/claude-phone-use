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

On the phone (iPhone 16 Pro, iOS 27.2.1): Xcode 26.6 installs and launches the app, and the lab reports the floating window as supported and possible. `scripts/phone.sh` does the build, install, launch and log copy.

Next, in order:

1. On the phone, start the floating window, drag it, tap it, and read `build/phone/lab.log` for `DROP`, `hardware` and `sendEvent` lines and for any value that follows the window.
2. If no touch arrives on the phone either, read the window's frame from the system accessibility tree, through the automation layer built for step 4.
3. Remove the dark backing so only the character shows.
4. Menu items, the action button and micro mode: exercise the lab buttons on the phone and keep what reports a usable signal.

## Layout

- `project.yml` generates `PhoneUse.xcodeproj` with `xcodegen generate`.
- `App/Float` draws the character and runs the floating window.
- `App/Lab` records what the phone exposes about the floating window and writes it to `Documents/lab.log` in the app's container.
