#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Finger positions carried by the hardware event behind a UIEvent, each as a
/// fraction of the display (0...1 on both axes).
NSArray<NSValue *> *PUDisplayFractionsForEvent(UIEvent *event);

/// Full text description of the hardware event behind a UIEvent.
NSString *PUDescribeHardwareEvent(UIEvent *event);

/// A menu entry for the floating window's system menu.
id _Nullable PUMakePictureInPictureMenuItem(NSString *title, NSString *symbolName, void (^action)(void));

/// Each sends one message with one argument and returns NO when the receiver
/// doesn't respond or the call raises.
BOOL PUSendObject(id receiver, NSString *selectorName, id _Nullable argument);
BOOL PUSendBool(id receiver, NSString *selectorName, BOOL argument);
BOOL PUSendInteger(id receiver, NSString *selectorName, NSInteger argument);

/// Result of a no-argument BOOL getter, NO when the receiver doesn't respond.
BOOL PUReadBool(id receiver, NSString *selectorName);

/// Asks the system to give keyboard focus to a scene of this app, so that a
/// text field in one of its windows gets the keyboard. `done` receives a
/// description of the system's answer.
void PURequestKeyboardFocus(UIScene *scene, void (^done)(NSString *answer));

/// Gives up keyboard focus for a scene of this app.
void PURemoveKeyboardFocus(UIScene *scene);

NS_ASSUME_NONNULL_END
