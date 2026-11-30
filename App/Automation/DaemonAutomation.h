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

/// Opens the shared session with testmanagerd. Blocks; call off the main thread.
+ (nullable id)sessionWithLog:(void (^)(NSString *line))log;

/// Asks testmanagerd to turn Automation Mode on.
+ (BOOL)enableAutomationMode:(id)session error:(NSError * _Nullable * _Nullable)error;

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

@end

NS_ASSUME_NONNULL_END
