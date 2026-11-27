#import "PUHardware.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <unistd.h>
#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - Hardware events

typedef void *PUHIDEventRef;

static const uint32_t PUHIDEventTypeDigitizer = 11;
static const uint32_t PUHIDFieldDigitizerX = (PUHIDEventTypeDigitizer << 16) | 0;
static const uint32_t PUHIDFieldDigitizerY = (PUHIDEventTypeDigitizer << 16) | 1;

static void *PUIOKitSymbol(const char *name) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    });
    void *symbol = handle ? dlsym(handle, name) : NULL;
    return symbol ?: dlsym(RTLD_DEFAULT, name);
}

static PUHIDEventRef PUHardwareEvent(UIEvent *event) {
    SEL selector = NSSelectorFromString(@"_hidEvent");
    if (![event respondsToSelector:selector]) {
        return NULL;
    }
    return ((PUHIDEventRef (*)(id, SEL))objc_msgSend)(event, selector);
}

NSArray<NSValue *> *PUDisplayFractionsForEvent(UIEvent *event) {
    PUHIDEventRef hid = PUHardwareEvent(event);
    if (!hid) {
        return @[];
    }
    uint32_t (*getType)(PUHIDEventRef) = PUIOKitSymbol("IOHIDEventGetType");
    CFArrayRef (*getChildren)(PUHIDEventRef) = PUIOKitSymbol("IOHIDEventGetChildren");
    double (*getFloat)(PUHIDEventRef, uint32_t) = PUIOKitSymbol("IOHIDEventGetFloatValue");
    if (!getType || !getChildren || !getFloat) {
        return @[];
    }

    NSMutableArray<NSValue *> *points = [NSMutableArray array];
    CFArrayRef children = getChildren(hid);
    CFIndex count = children ? CFArrayGetCount(children) : 0;
    for (CFIndex index = 0; index < count; index++) {
        PUHIDEventRef child = (PUHIDEventRef)CFArrayGetValueAtIndex(children, index);
        if (getType(child) != PUHIDEventTypeDigitizer) {
            continue;
        }
        CGPoint point = CGPointMake(getFloat(child, PUHIDFieldDigitizerX), getFloat(child, PUHIDFieldDigitizerY));
        [points addObject:[NSValue valueWithCGPoint:point]];
    }
    if (points.count == 0 && getType(hid) == PUHIDEventTypeDigitizer) {
        CGPoint point = CGPointMake(getFloat(hid, PUHIDFieldDigitizerX), getFloat(hid, PUHIDFieldDigitizerY));
        [points addObject:[NSValue valueWithCGPoint:point]];
    }
    return points;
}

NSString *PUDescribeHardwareEvent(UIEvent *event) {
    PUHIDEventRef hid = PUHardwareEvent(event);
    if (!hid) {
        return @"none";
    }
    CFStringRef description = CFCopyDescription((CFTypeRef)hid);
    return CFBridgingRelease(description) ?: @"none";
}

#pragma mark - Messaging

id _Nullable PUMakePictureInPictureMenuItem(NSString *title, NSString *symbolName, void (^action)(void)) {
    Class itemClass = NSClassFromString(@"PGMenuItem");
    SEL selector = NSSelectorFromString(@"initWithTitle:symbolName:action:");
    if (!itemClass || ![itemClass instancesRespondToSelector:selector]) {
        return nil;
    }
    @try {
        id item = [itemClass alloc];
        return ((id (*)(id, SEL, id, id, id))objc_msgSend)(item, selector, title, symbolName, [action copy]);
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL PUSendObject(id receiver, NSString *selectorName, id _Nullable argument) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![receiver respondsToSelector:selector]) {
        return NO;
    }
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(receiver, selector, argument);
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

BOOL PUSendBool(id receiver, NSString *selectorName, BOOL argument) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![receiver respondsToSelector:selector]) {
        return NO;
    }
    @try {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(receiver, selector, argument);
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

BOOL PUSendInteger(id receiver, NSString *selectorName, NSInteger argument) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![receiver respondsToSelector:selector]) {
        return NO;
    }
    @try {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(receiver, selector, argument);
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

BOOL PUReadBool(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![receiver respondsToSelector:selector]) {
        return NO;
    }
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(receiver, selector);
    } @catch (NSException *exception) {
        return NO;
    }
}

#pragma mark - Keyboard focus

static id PUKeyboardFocusService(void) {
    static id service;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW);
        service = [[NSClassFromString(@"SBSKeyboardFocusService") alloc] init];
    });
    return service;
}

static id PUSceneIdentity(UIScene *scene) {
    @try {
        id systemScene = [scene valueForKey:@"_FBSScene"];
        return [systemScene valueForKey:@"identityToken"];
    } @catch (NSException *exception) {
        return nil;
    }
}

void PURequestKeyboardFocus(UIScene *scene, void (^done)(NSString *answer)) {
    id service = PUKeyboardFocusService();
    id identity = PUSceneIdentity(scene);
    SEL selector = NSSelectorFromString(@"requestKeyboardFocusForSceneIdentity:processID:completion:");
    if (!service || !identity || ![service respondsToSelector:selector]) {
        done([NSString stringWithFormat:@"unavailable (service=%@ identity=%@)", service, identity]);
        return;
    }
    @try {
        ((void (*)(id, SEL, id, int, id))objc_msgSend)(service, selector, identity, getpid(), ^(void *first, void *second) {
            NSString *detail = @"";
            if ((uintptr_t)second > 0x100000) {
                @try {
                    detail = [(__bridge id)second description];
                } @catch (NSException *exception) {
                }
            }
            done([NSString stringWithFormat:@"answered (%p, %p) %@", first, second, detail]);
        });
    } @catch (NSException *exception) {
        done([NSString stringWithFormat:@"raised %@", exception.reason]);
    }
}

void PURemoveKeyboardFocus(UIScene *scene) {
    id service = PUKeyboardFocusService();
    id identity = PUSceneIdentity(scene);
    SEL selector = NSSelectorFromString(@"removeKeyboardFocusFromSceneIdentity:processID:");
    if (!service || !identity || ![service respondsToSelector:selector]) {
        return;
    }
    @try {
        ((void (*)(id, SEL, id, int))objc_msgSend)(service, selector, identity, getpid());
    } @catch (NSException *exception) {
    }
}
