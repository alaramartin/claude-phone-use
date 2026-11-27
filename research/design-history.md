# Design history

## First design: a floating character (2026-11-26)

The first design was a Claude character that floats over other apps all the time once switched on. It lived in the corner, you dragged it onto a sentence or a message, and a pill opened there to answer or act.

It was built and runs on the phone, but as a whole it felt slow and wrong, and three things could not be made good:

- **The floating window is Picture in Picture, and nothing else.** That is the only window iOS lets an app keep over other apps and summon itself. It cannot go below 124 points, the system paints an opaque backing behind it, and it receives no touches. The micro window (the small FaceTime tile) was ruled out: it is walled to Apple's call apps and must ride beside another window.
- **Knowing where it was dropped, and what is under it, needs the screen shared** (a ReplayKit broadcast), which shows the recording indicator and has to be started by hand.
- **Opening a pill at the drop point without switching apps** meant a chat drawn in a notification, opened by a helper running on the Mac that pressed the banner. It took two to six seconds and depended on the Mac.

The commit tagged "last commit of the floating-character design" is the end of this line of work. What it proved and is kept for the next design: the Control Center switch (on and off without opening the app), the chat drawn over any app in a notification content extension with a real text field and keyboard, the screen broadcast and the finder that reads it, and on-device touch and screen reading from the Mac.

## Second design: ask about the screen from Control Center

Press the Control Center button. It captures the current screen as context and brings a pill to the top where you type a question. You get an answer; when you have no more, you click out and it turns off. Press the Control Center button again to ask about something else. No character, no floating window, no dragging.
