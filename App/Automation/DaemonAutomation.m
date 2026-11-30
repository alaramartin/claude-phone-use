#import "DaemonAutomation.h"
#import <dlfcn.h>
#import <objc/runtime.h>

// Selectors of the UI testing frameworks, declared so the compiler knows their types.
@interface NSObject (DaemonAutomationSelectors)
+ (id)sharedSession;
- (id)daemonProxy;
- (BOOL)enableAutomationModeWithError:(NSError **)error;
- (BOOL)supportsAutomationMode;
- (id)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (id)initForTextInput;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (void)typeText:(NSString *)text atOffset:(double)offset typingSpeed:(unsigned long long)speed shouldRedact:(BOOL)redact;
- (id)initWithName:(NSString *)name interfaceOrientation:(long long)orientation;
- (void)addPointerEventPath:(id)path;
- (void)synthesizeEvent:(id)record completion:(void (^)(BOOL, NSError *))completion;
- (id)initWithUniformTypeIdentifier:(NSString *)uti compressionQuality:(double)quality;
- (id)initWithScreenID:(long long)screenID rect:(CGRect)rect encoding:(id)encoding;
- (void)requestScreenshotWithRequest:(id)request withReply:(void (^)(id, NSError *))reply;
- (NSData *)data;
+ (id)deviceEventWithPage:(unsigned int)page usage:(unsigned int)usage duration:(double)duration;
- (void)performDeviceEvent:(id)event completion:(void (^)(BOOL, NSError *))completion;
+ (id)mainScreen;
- (long long)displayID;
- (void)_XCT_launchApplicationWithBundleID:(NSString *)bundleID arguments:(NSArray *)arguments environment:(NSDictionary *)environment completion:(void (^)(NSError *))completion;
@end

static NSString *const DeveloperRoot = @"/System/Developer/Library";

static NSError *AutomationError(NSString *text) {
    return [NSError errorWithDomain:@"DaemonAutomation" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
}

@implementation DaemonAutomation

+ (NSString *)loadFrameworks {
    NSArray<NSString *> *paths = @[
        @"../usr/lib/lib_TestingInterop.dylib",
        @"Frameworks/Testing.framework/Testing",
        @"PrivateFrameworks/XCTAutomationSupport.framework/XCTAutomationSupport",
        @"PrivateFrameworks/XCTestCore.framework/XCTestCore",
        @"Frameworks/XCUIAutomation.framework/XCUIAutomation",
        @"Frameworks/XCTest.framework/XCTest",
    ];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *full = [DeveloperRoot stringByAppendingPathComponent:path];
        void *handle = dlopen(full.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (handle) {
            [lines addObject:[NSString stringWithFormat:@"loaded %@", path.lastPathComponent]];
        } else {
            const char *reason = dlerror();
            [lines addObject:[NSString stringWithFormat:@"%@ did not load: %s", path.lastPathComponent, reason ? reason : "unknown"]];
        }
    }
    for (NSString *name in @[@"XCTRunnerDaemonSession", @"XCPointerEventPath", @"XCSynthesizedEventRecord", @"XCDeviceEvent"]) {
        [lines addObject:[NSString stringWithFormat:@"%@ %@", name, NSClassFromString(name) ? @"found" : @"missing"]];
    }
    return [lines componentsJoinedByString:@"; "];
}

+ (id)sessionWithLog:(void (^)(NSString *))log {
    Class sessionClass = NSClassFromString(@"XCTRunnerDaemonSession");
    if (!sessionClass) { log(@"XCTRunnerDaemonSession is missing"); return nil; }
    @try {
        id session = [sessionClass sharedSession];
        log([NSString stringWithFormat:@"shared session %@", session]);
        return session;
    } @catch (NSException *exception) {
        log([NSString stringWithFormat:@"shared session threw %@: %@", exception.name, exception.reason]);
        return nil;
    }
}

+ (BOOL)enableAutomationMode:(id)session error:(NSError **)error {
    @try {
        if ([session respondsToSelector:@selector(supportsAutomationMode)] && ![session supportsAutomationMode]) {
            if (error) *error = AutomationError(@"the daemon does not support Automation Mode");
            return NO;
        }
        return [session enableAutomationModeWithError:error];
    } @catch (NSException *exception) {
        if (error) *error = AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]);
        return NO;
    }
}

+ (void)send:(id)session record:(id)record completion:(void (^)(NSError *))completion {
    @try {
        [session synthesizeEvent:record completion:^(BOOL done, NSError *error) {
            completion(done ? nil : (error ?: AutomationError(@"the daemon did not perform the event")));
        }];
    } @catch (NSException *exception) {
        completion(AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)swipe:(id)session from:(CGPoint)from to:(CGPoint)to duration:(double)duration completion:(void (^)(NSError *))completion {
    id path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTouchAtPoint:from offset:0];
    if (!CGPointEqualToPoint(from, to)) [path moveToPoint:to atOffset:duration];
    [path liftUpAtOffset:MAX(duration, 0.05)];
    id record = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc] initWithName:@"Claude Phone touch" interfaceOrientation:1];
    [record addPointerEventPath:path];
    [self send:session record:record completion:completion];
}

+ (void)type:(id)session text:(NSString *)text completion:(void (^)(NSError *))completion {
    id path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTextInput];
    [path typeText:text atOffset:0 typingSpeed:30 shouldRedact:NO];
    id record = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc] initWithName:@"Claude Phone typing" interfaceOrientation:1];
    [record addPointerEventPath:path];
    [self send:session record:record completion:completion];
}

+ (void)press:(id)session button:(NSInteger)button completion:(void (^)(NSError *))completion {
    unsigned int usage = button == 2 ? 0xE9 : button == 3 ? 0xEA : 0x40;
    id event = [NSClassFromString(@"XCDeviceEvent") deviceEventWithPage:0x0C usage:usage duration:0];
    @try {
        [session performDeviceEvent:event completion:^(BOOL done, NSError *error) {
            completion(done ? nil : (error ?: AutomationError(@"the daemon did not press the button")));
        }];
    } @catch (NSException *exception) {
        completion(AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)screenshot:(id)session completion:(void (^)(NSData *, NSError *))completion {
    @try {
        long long screenID = 0;
        @try {
            screenID = [[NSClassFromString(@"XCUIScreen") mainScreen] displayID];
        } @catch (NSException *exception) {
            screenID = 0;
        }
        id encoding = [[NSClassFromString(@"XCTImageEncoding") alloc] initWithUniformTypeIdentifier:@"public.png" compressionQuality:1];
        id request = [[NSClassFromString(@"XCTScreenshotRequest") alloc] initWithScreenID:screenID rect:CGRectNull encoding:encoding];
        [session requestScreenshotWithRequest:request withReply:^(id image, NSError *error) {
            completion([image respondsToSelector:@selector(data)] ? [image data] : nil, error);
        }];
    } @catch (NSException *exception) {
        completion(nil, AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)launch:(id)session bundleID:(NSString *)bundleID completion:(void (^)(NSError *))completion {
    @try {
        [[session daemonProxy] _XCT_launchApplicationWithBundleID:bundleID arguments:@[] environment:@{} completion:^(NSError *error) { completion(error); }];
    } @catch (NSException *exception) {
        completion(AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

@end
