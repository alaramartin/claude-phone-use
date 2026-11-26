#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Key-value read that returns nil when the key is missing or the getter raises.
id _Nullable PUTryValueForKey(id object, NSString *key);

/// Runs the block and returns NO if it raised an Objective-C exception.
BOOL PUTry(void (NS_NOESCAPE ^block)(void));

NS_ASSUME_NONNULL_END
