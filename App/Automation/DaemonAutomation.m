#import "DaemonAutomation.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <objc/objc-exception.h>

// Selectors of the UI testing frameworks, declared so the compiler knows their types.
@interface NSObject (DaemonAutomationSelectors)
+ (id)sharedSession;
+ (void)initiateSessionWithCompletion:(void (^)(id session, NSError *error))completion;
- (id)connection;
- (void)invalidate;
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
+ (id)elementWithProcessIdentifier:(int)pid;
- (int)processIdentifier;
+ (NSArray *)sanitizedElementSnapshotHierarchyAttributesForAttributes:(NSArray *)attributes isMacOS:(BOOL)isMacOS;
- (void)requestSnapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters reply:(void (^)(id, NSError *))reply;
- (void)requestElementAtPoint:(CGPoint)point reply:(void (^)(id, NSError *))reply;
- (void)_XCT_requestBundleIDForPID:(int)pid reply:(void (^)(NSString *, NSError *))reply;
- (void)loadAccessibilityWithTimeout:(double)timeout reply:(void (^)(BOOL, NSError *))reply;
- (void)setImplicitEventConfirmationIntervalForCurrentContextWithoutSideEffects:(double)interval;
- (void)setAXTimeout:(double)timeout reply:(void (^)(long long))reply;
+ (id)sharedDevice;
- (id)accessibilityInterface;
- (NSDictionary *)defaultParameters;
- (id)requestSnapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters error:(NSError **)error;
- (void)fetchSnapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters reply:(void (^)(id, NSError *))reply;
- (id)rootElementSnapshot;
- (NSArray *)children;
- (NSString *)label;
- (id)value;
- (NSString *)identifier;
- (NSString *)placeholderValue;
- (CGRect)frame;
- (unsigned long long)elementType;
- (BOOL)isEnabled;
- (BOOL)hasFocus;
- (BOOL)isSelected;
@end

static NSString *const DeveloperRoot = @"/System/Developer/Library";

// XCElementSnapshot decodes its attribute values as NSValue, NSNumber, NSString or NSDictionary,
// and the daemon sends some values as arrays, including arrays of elements. That exact set gets
// those classes added in this process.
static IMP OriginalDecodeObjectOfClasses;

static id DecodeObjectOfClasses(id self, SEL _cmd, NSSet *classes, NSString *key) {
    if (classes.count == 4 && ![classes containsObject:NSArray.class] && [classes containsObject:NSValue.class]
        && [classes containsObject:NSNumber.class] && [classes containsObject:NSString.class] && [classes containsObject:NSDictionary.class]) {
        NSMutableSet *wider = [classes mutableCopy];
        [wider addObjectsFromArray:@[NSArray.class, NSNull.class, NSData.class, NSDate.class, NSAttributedString.class]];
        Class element = NSClassFromString(@"XCAccessibilityElement");
        if (element) [wider addObject:element];
        classes = wider;
    }
    return ((id (*)(id, SEL, NSSet *, NSString *))OriginalDecodeObjectOfClasses)(self, _cmd, classes, key);
}

static void AllowArraysInSnapshotValues(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class decoder = NSClassFromString(@"NSXPCDecoder");
        SEL selector = @selector(decodeObjectOfClasses:forKey:);
        Method method = class_getInstanceMethod(decoder, selector);
        if (!method) return;
        OriginalDecodeObjectOfClasses = method_getImplementation(method);
        if (!class_addMethod(decoder, selector, (IMP)DecodeObjectOfClasses, method_getTypeEncoding(method))) {
            method_setImplementation(method, (IMP)DecodeObjectOfClasses);
        }
    });
}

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
    AllowArraysInSnapshotValues();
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
        __block id session = nil;
        dispatch_semaphore_t opened = dispatch_semaphore_create(0);
        [sessionClass initiateSessionWithCompletion:^(id newSession, NSError *error) {
            session = newSession;
            if (error) log([NSString stringWithFormat:@"session error %@", error]);
            dispatch_semaphore_signal(opened);
        }];
        if (dispatch_semaphore_wait(opened, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC))) {
            log(@"no session within 15 s");
            return nil;
        }
        log([NSString stringWithFormat:@"session %@", session]);
        // The daemon holds each event's reply until the app confirms its touches ended, or for
        // this many seconds. Apps outside a test run never confirm, so the wait is kept short.
        if ([session respondsToSelector:@selector(setImplicitEventConfirmationIntervalForCurrentContextWithoutSideEffects:)]) {
            const char *interval = getenv("PHONEUSE_CONFIRM_INTERVAL");
            [session setImplicitEventConfirmationIntervalForCurrentContextWithoutSideEffects:interval ? atof(interval) : 0.02];
        }
        return session;
    } @catch (NSException *exception) {
        log([NSString stringWithFormat:@"shared session threw %@: %@", exception.name, exception.reason]);
        return nil;
    }
}

+ (void)closeSession:(id)session {
    @try {
        id connection = [session respondsToSelector:@selector(connection)] ? [session connection] : nil;
        if ([connection respondsToSelector:@selector(invalidate)]) [connection invalidate];
    } @catch (NSException *exception) {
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

static NSArray *SnapshotAttributes(void) {
    // Only what Flatten reads. Each extra attribute is fetched for every element of the tree.
    NSArray<NSString *> *names = getenv("PHONEUSE_ALL_ATTRIBUTES")
        ? @[@"Children", @"Label", @"Value", @"Frame", @"ElementType", @"Identifier", @"PlaceholderValue", @"Title",
            @"Enabled", @"HasFocus", @"Selected", @"IsVisible", @"ElementBaseType", @"IsUserInteractionEnabled", @"Traits"]
        : @[@"Children", @"Label", @"Value", @"Frame", @"ElementType", @"Identifier", @"PlaceholderValue",
            @"Enabled", @"HasFocus", @"Selected"];
    NSMutableArray *attributes = [NSMutableArray array];
    for (NSString *name in names) {
        NSString *symbol = [@"XC_kAXXCAttribute" stringByAppendingString:name];
        void *address = dlsym(RTLD_DEFAULT, symbol.UTF8String);
        if (!address) continue;
        id attribute = (__bridge id)(*(void **)address);
        if (attribute) [attributes addObject:attribute];
    }
    Class snapshotClass = NSClassFromString(@"XCElementSnapshot");
    if ([snapshotClass respondsToSelector:@selector(sanitizedElementSnapshotHierarchyAttributesForAttributes:isMacOS:)]) {
        NSArray *sanitized = [snapshotClass sanitizedElementSnapshotHierarchyAttributesForAttributes:attributes isMacOS:NO];
        if (sanitized.count) return sanitized;
    }
    return attributes;
}

static id SafeValue(id object, SEL selector) {
    if (![object respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (NSException *exception) {
        return nil;
    }
}

static void Flatten(id snapshot, NSInteger depth, NSMutableArray<NSDictionary *> *out) {
    NSMutableDictionary *node = [NSMutableDictionary dictionary];
    node[@"depth"] = @(depth);
    @try {
        if ([snapshot respondsToSelector:@selector(elementType)]) node[@"type"] = @([snapshot elementType]);
        if ([snapshot respondsToSelector:@selector(frame)]) {
            CGRect frame = [snapshot frame];
            node[@"x"] = @(frame.origin.x); node[@"y"] = @(frame.origin.y);
            node[@"w"] = @(frame.size.width); node[@"h"] = @(frame.size.height);
        }
        if ([snapshot respondsToSelector:@selector(isEnabled)]) node[@"enabled"] = @([snapshot isEnabled]);
        if ([snapshot respondsToSelector:@selector(hasFocus)]) node[@"focus"] = @([snapshot hasFocus]);
        if ([snapshot respondsToSelector:@selector(isSelected)]) node[@"selected"] = @([snapshot isSelected]);
    } @catch (NSException *exception) {}
    NSString *label = SafeValue(snapshot, @selector(label));
    if ([label isKindOfClass:NSString.class] && label.length) node[@"label"] = label;
    id value = SafeValue(snapshot, @selector(value));
    if (value && value != NSNull.null) {
        NSString *text = [value isKindOfClass:NSString.class] ? value : [value description];
        if (text.length) node[@"value"] = text;
    }
    NSString *identifier = SafeValue(snapshot, @selector(identifier));
    if ([identifier isKindOfClass:NSString.class] && identifier.length) node[@"identifier"] = identifier;
    NSString *placeholder = SafeValue(snapshot, @selector(placeholderValue));
    if ([placeholder isKindOfClass:NSString.class] && placeholder.length) node[@"placeholder"] = placeholder;
    [out addObject:node];
    NSArray *children = SafeValue(snapshot, @selector(children));
    if (![children isKindOfClass:NSArray.class]) return;
    for (id child in children) Flatten(child, depth + 1, out);
}

+ (void)elements:(id)session pid:(int)pid depth:(NSInteger)depth completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    @try {
        id element = [NSClassFromString(@"XCAccessibilityElement") elementWithProcessIdentifier:pid];
        NSDictionary *parameters = @{@"maxDepth": @(depth), @"maxChildren": @(INT_MAX), @"maxArrayCount": @(INT_MAX),
                                     @"traverseFromParentsToChildren": @YES};
        [session requestSnapshotForElement:element attributes:SnapshotAttributes() parameters:parameters reply:^(id result, NSError *error) {
            id root = SafeValue(result, @selector(rootElementSnapshot)) ?: ([result respondsToSelector:@selector(children)] ? result : nil);
            if (!root) { completion(nil, error ?: AutomationError(@"the daemon sent no snapshot")); return; }
            NSMutableArray *nodes = [NSMutableArray array];
            Flatten(root, 0, nodes);
            completion(nodes, nil);
        }];
    } @catch (NSException *exception) {
        completion(nil, AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)processAtPoint:(id)session point:(CGPoint)point completion:(void (^)(int, NSError *))completion {
    @try {
        [session requestElementAtPoint:point reply:^(id element, NSError *error) {
            if (![element respondsToSelector:@selector(processIdentifier)]) { completion(0, error ?: AutomationError(@"no element at that point")); return; }
            completion([element processIdentifier], nil);
        }];
    } @catch (NSException *exception) {
        completion(0, AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)nodeAtPoint:(id)session point:(CGPoint)point completion:(void (^)(NSDictionary<NSString *, id> *, NSError *))completion {
    @try {
        [session requestElementAtPoint:point reply:^(id element, NSError *error) {
            if (!element) { completion(nil, error ?: AutomationError(@"no element at that point")); return; }
            NSDictionary *parameters = @{@"maxDepth": @0, @"maxChildren": @0, @"maxArrayCount": @(INT_MAX), @"traverseFromParentsToChildren": @YES};
            [session requestSnapshotForElement:element attributes:SnapshotAttributes() parameters:parameters reply:^(id result, NSError *snapshotError) {
                id root = SafeValue(result, @selector(rootElementSnapshot)) ?: result;
                if (!root) { completion(nil, snapshotError ?: AutomationError(@"the daemon sent no snapshot")); return; }
                NSMutableArray *nodes = [NSMutableArray array];
                Flatten(root, 0, nodes);
                completion(nodes.firstObject, nil);
            }];
        }];
    } @catch (NSException *exception) {
        completion(nil, AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

static void (^ExceptionLog)(NSString *);
static objc_exception_preprocessor PreviousPreprocessor;

static id LogException(id exception) {
    if (ExceptionLog && [exception isKindOfClass:NSException.class]) {
        NSException *e = exception;
        NSArray *stack = [NSThread callStackSymbols];
        NSRange top = NSMakeRange(0, MIN((NSUInteger)14, stack.count));
        ExceptionLog([NSString stringWithFormat:@"exception %@: %@ %@ | %@", e.name, e.reason, e.userInfo ?: @{},
                      [[stack subarrayWithRange:top] componentsJoinedByString:@" | "]]);
    }
    return PreviousPreprocessor ? PreviousPreprocessor(exception) : exception;
}

+ (void)logExceptions:(void (^)(NSString *))log {
    ExceptionLog = [log copy];
    PreviousPreprocessor = objc_setExceptionPreprocessor(LogException);
}

+ (void)probeSnapshot:(id)session pid:(int)pid log:(void (^)(NSString *))log {
    NSArray *attributes = SnapshotAttributes();
    log([NSString stringWithFormat:@"attributes %@", [attributes componentsJoinedByString:@","]]);
    id element = [NSClassFromString(@"XCAccessibilityElement") elementWithProcessIdentifier:pid];
    log([NSString stringWithFormat:@"element %@", element]);
    id client = nil;
    NSDictionary *defaults = nil;
    @try {
        client = [[NSClassFromString(@"XCUIDevice") sharedDevice] accessibilityInterface];
        if ([client respondsToSelector:@selector(defaultParameters)]) defaults = [client defaultParameters];
    } @catch (NSException *exception) {
        log([NSString stringWithFormat:@"client threw %@", exception.reason]);
    }
    log([NSString stringWithFormat:@"client %@ default parameters %@", client, defaults]);
    NSDictionary *parameters = defaults ?: @{};
    void (^describe)(NSString *, id, NSError *) = ^(NSString *name, id result, NSError *error) {
        id root = SafeValue(result, @selector(rootElementSnapshot)) ?: result;
        NSMutableArray *nodes = [NSMutableArray array];
        if (root) Flatten(root, 0, nodes);
        log([NSString stringWithFormat:@"%@: %@ nodes %lu error %@", name, [result class], (unsigned long)nodes.count, error]);
    };
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    @try {
        [session requestSnapshotForElement:element attributes:attributes parameters:parameters reply:^(id result, NSError *error) {
            describe(@"session request, default parameters", result, error);
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) log(@"session request, default parameters: no reply in 10 s");
    } @catch (NSException *exception) { log([NSString stringWithFormat:@"session request threw %@", exception.reason]); }
    done = dispatch_semaphore_create(0);
    @try {
        [session fetchSnapshotForElement:element attributes:attributes parameters:parameters reply:^(id result, NSError *error) {
            describe(@"session fetch, default parameters", result, error);
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) log(@"session fetch: no reply in 10 s");
    } @catch (NSException *exception) { log([NSString stringWithFormat:@"session fetch threw %@", exception.reason]); }
    if ([client respondsToSelector:@selector(requestSnapshotForElement:attributes:parameters:error:)]) {
        @try {
            NSError *error = nil;
            id result = [client requestSnapshotForElement:element attributes:attributes parameters:parameters error:&error];
            describe(@"client request", result, error);
        } @catch (NSException *exception) { log([NSString stringWithFormat:@"client request threw %@", exception.reason]); }
    }
}

+ (void)loadAccessibility:(id)session completion:(void (^)(NSError *))completion {
    @try {
        [session loadAccessibilityWithTimeout:30 reply:^(BOOL loaded, NSError *error) {
            completion(loaded ? nil : (error ?: AutomationError(@"the daemon did not load accessibility")));
        }];
    } @catch (NSException *exception) {
        completion(AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

+ (void)setAccessibilityTimeout:(id)session seconds:(double)seconds completion:(void (^)(long long))completion {
    @try {
        [session setAXTimeout:seconds reply:^(long long result) { completion(result); }];
    } @catch (NSException *exception) {
        completion(-1);
    }
}

+ (void)bundleID:(id)session pid:(int)pid completion:(void (^)(NSString *, NSError *))completion {
    @try {
        [[session daemonProxy] _XCT_requestBundleIDForPID:pid reply:^(NSString *bundleID, NSError *error) { completion(bundleID, error); }];
    } @catch (NSException *exception) {
        completion(nil, AutomationError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

@end
