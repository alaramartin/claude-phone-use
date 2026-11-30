#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Drives the phone's screen through the phone's own UI testing daemon (testmanagerd), using
/// Apple's UI testing frameworks from the developer disk image mounted at /System/Developer.
/// testmanagerd gives a developer-signed app a test session, and allows its UI actions while
/// Automation Mode is on.
@interface DaemonAutomation : NSObject

/// Loads the UI testing frameworks. Returns one line per framework.
+ (NSString *)loadFrameworks;

/// Opens a session of the app's own with testmanagerd. Blocks; call off the main thread.
+ (nullable id)sessionWithLog:(void (^)(NSString *line))log;

/// Asks testmanagerd to turn Automation Mode on.
+ (BOOL)enableAutomationMode:(id)session error:(NSError * _Nullable * _Nullable)error;

/// Closes the session's connection to testmanagerd. testmanagerd then ends the session and turns
/// Automation Mode off for it.
+ (void)closeSession:(id)session;

/// A touch that goes down at `from`, moves to `to` over `duration` seconds and lifts.
/// Points are in screen points, portrait. A tap is a swipe with `from == to`.
+ (void)swipe:(id)session from:(CGPoint)from to:(CGPoint)to duration:(double)duration completion:(void (^)(NSError * _Nullable error))completion;

/// Types text into whatever has keyboard focus.
+ (void)type:(id)session text:(NSString *)text completion:(void (^)(NSError * _Nullable error))completion;

/// Presses a hardware button: 1 home, 2 volume up, 3 volume down, as XCUIDeviceButton numbers them.
+ (void)press:(id)session button:(NSInteger)button completion:(void (^)(NSError * _Nullable error))completion;

/// A PNG of the whole screen.
+ (void)screenshot:(id)session completion:(void (^)(NSData * _Nullable png, NSError * _Nullable error))completion;

/// Brings an app to the front by bundle identifier.
+ (void)launch:(id)session bundleID:(NSString *)bundleID completion:(void (^)(NSError * _Nullable error))completion;

/// The accessibility tree of one app, flattened in order. Each node has `depth`, `type`
/// (XCUIElementType), `x` `y` `w` `h` in screen points, and `label`, `value`, `identifier`,
/// `placeholder`, `enabled`, `focus` and `selected` where the app sets them. `depth` limits how
/// many levels below the app are read.
+ (void)elements:(id)session pid:(int)pid depth:(NSInteger)depth completion:(void (^)(NSArray<NSDictionary<NSString *, id> *> * _Nullable nodes, NSError * _Nullable error))completion;

/// The process that owns the element at a screen point, which is the app in front there.
+ (void)processAtPoint:(id)session point:(CGPoint)point completion:(void (^)(int pid, NSError * _Nullable error))completion;
/// The element at a point, read on its own without its children.
+ (void)nodeAtPoint:(id)session point:(CGPoint)point completion:(void (^)(NSDictionary<NSString *, id> * _Nullable node, NSError * _Nullable error))completion;

/// Sends the reason and stack of every Objective-C exception thrown in this process to `log`.
+ (void)logExceptions:(void (^)(NSString *line))log;

/// Tries each way of asking for an element tree and logs what comes back. Blocks.
+ (void)probeSnapshot:(id)session pid:(int)pid log:(void (^)(NSString *line))log;

/// Turns accessibility on in running apps so their element trees can be read.
+ (void)loadAccessibility:(id)session completion:(void (^)(NSError * _Nullable error))completion;

/// How long the daemon waits on an app's accessibility answers. The reply is the daemon's
/// accessibility result code, 0 when it took.
+ (void)setAccessibilityTimeout:(id)session seconds:(double)seconds completion:(void (^)(long long result))completion;

/// The bundle identifier of a running process.
+ (void)bundleID:(id)session pid:(int)pid completion:(void (^)(NSString * _Nullable bundleID, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
