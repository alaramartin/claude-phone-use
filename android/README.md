# Claude Phone for Android

A native Kotlin app with the design from the top of `PLAN.md`. A Quick Settings tile switches the character on. It waits in the bottom-right corner over whatever app is open. Drag it onto a message or a sentence and it perches on top of it, outlines it, and opens a pill right there with the keyboard up. Type a request and the answer shows in a bubble under the pill, or the character does it in the app. The x closes the pill and the character walks back to its corner. The tile switches it off and it disappears.

It has only been run in the Android emulator.

## Building and installing

Needs the Android SDK (`~/Library/Android/sdk`) and a JDK 17 or newer. Android Studio's bundled one works:

```bash
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
```

```bash
cd android && ./gradlew assembleDebug
```

```bash
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

The two permissions can be granted from the app's setup screen, or with adb:

```bash
adb shell appops set dev.alara.phoneuse SYSTEM_ALERT_WINDOW allow
```

```bash
adb shell settings put secure enabled_accessibility_services dev.alara.phoneuse/dev.alara.phoneuse.Hands
```

The setup screen also has a button that asks the system to add the tile. With adb:

```bash
adb shell cmd statusbar add-tile dev.alara.phoneuse/.CharacterTile
```

In the emulator, the soft keyboard stays hidden while the emulator reports a hardware keyboard. This shows it:

```bash
adb shell settings put secure show_ime_with_hard_keyboard 1
```

The app logs to logcat with the tag `PhoneUse`: what each drop landed on, each request and reply, each action the hands take, and where the pill is.

```bash
adb logcat -s PhoneUse
```

## How it fits together

All of it is in `app/src/main/java/dev/alara/phoneuse/`.

- `Mascot.kt` draws the pixel character from `App/Character/Mascot.swift`: same grid, colours, bob, blink, walk, wave and hop. While you drag it, or while it walks home, its legs walk. With the pill open it raises an arm.
- `CharacterController.kt` owns the windows: the character, the outline over what it is on, and the pill with its bubble. It handles the drag, the drop, the walk home and where the pill goes. The pill sits under the target when there is room above the keyboard, and above the character otherwise. When the app underneath moves things (the keyboard opening, a new message arriving, a scroll), the character, outline and pill follow the target.
- `Hands.kt` is the accessibility service. On a drop it finds the smallest node with text under the character's body and reads its text and bounds. It carries out the actions: typing into the app's field with `ACTION_SET_TEXT`, pressing the send button, tapping a control by its label, scrolling, back, home, opening an app and copying to the clipboard. Node actions come first, and `dispatchGesture` taps and swipes are the fallback.
- `Brain.kt` is the interface between the pill and whatever answers. A `Request` carries your words, the target text and bounds, and every piece of text on screen with its bounds. A `Reply` is something to say plus a list of `Action`s. `ScriptedBrain.kt` is the scripted version.
- `CharacterTile.kt` is the Quick Settings tile. It opens the setup screen if neither permission is granted.
- `MainActivity.kt` is the setup screen.

While the hands are connected, the windows are added through the accessibility service as accessibility overlays. The system keeps those over every app, Settings included, and passes touches around them. Without the hands they are ordinary "display over other apps" windows, and Android hides those while a Settings screen is open.

Before an action that changes the screen, the pill hands keyboard focus back to the app, so back, typing and sending go to the app. Tapping the pill's field takes focus back.

## What the scripted brain understands

- "what does this say" (also "read this", "explain this") reads the target back, picks out a time if there is one, and says when it is a question.
- "reply to this" writes a short reply that fits the message and types it into the app's text field. "reply saying …" types your words.
- "send it" presses the app's send button.
- "copy this" puts the target's text on the clipboard.
- "open Chrome", or any app by its name on the home screen.
- "tap Settings", "scroll down", "scroll up", "go back", "go home", "type …".

## Choosing a model

The brain is one call: `respond(request, answer)`. A model gets the request (words, target, screen text) and returns text to say and a list of actions, which maps onto tool use. The options on Android:

- **Claude through the API.** An HTTPS call to the Messages API with the actions as tools. Needs a network connection and an API key on the phone, or a small server holding the key.
- **Gemini Nano on the phone.** Google's ML Kit GenAI APIs run it through AICore. Only on supported phones (recent Pixels and some Samsung and other flagships), and not in the emulator.
- **Gemma through MediaPipe / LiteRT-LM.** Google's on-device LLM runtime runs Gemma 3 1B or Gemma 3n on the phone's CPU or GPU. The model file is several hundred MB to a few GB.
- **llama.cpp over JNI.** Runs any small GGUF model (Llama 3.2 1B or 3B, Qwen small models, Phi mini). The most control, and the most native code to maintain.
- **ExecuTorch.** Meta's PyTorch runtime for phones, with Llama 3.2 builds for Android.

With a local model the Claude branding comes off, as `CLAUDE.md` says.

## Checked in the emulator

Pixel-sized emulator, Android 16 (API 36), Google Messages, Chrome and Settings, driven with `adb shell input`:

- The tile switches the character on (it appears in the corner over Messages) and off (it disappears).
- Dragging it onto "Can you grab the cake on your way over?" picks up that message's text and bounds. The character perches on the message, the message is outlined, and the pill opens under it with the message in its hint and the keyboard up.
- "what does this say" answers in the bubble.
- "reply to this" types "Sure, I'll take care of it." into Messages' field, and "send it" sends it.
- "copy this" puts the message on the clipboard. Android's own copy preview appears, and the keyboard offers it to paste.
- A tap on the character in its corner lifts it above the keyboard and opens the pill there. From that pill, "open Chrome", "go back", "tap 555-1234", "go home", "open Settings" and "scroll down" each worked.
- The x closes the pill and the character walks back to its corner.

## What needs a real Android phone

- How the drag feels under a finger. adb drags in a straight line at a constant speed.
- Speed. The emulator lagged under screen recording, and the character and pill sometimes opened a second late.
- The extra lock Android 13 and later put on sideloaded apps. On a phone, the accessibility switch for an app installed outside the Play Store is greyed out until you allow restricted settings in the app's App info. The emulator was set up with adb, which skips that.
- Phone makers' versions of Android (Samsung, Xiaomi and others), which stop background services more aggressively and handle overlays in their own ways.
- Gemini Nano, if that is the model chosen.
