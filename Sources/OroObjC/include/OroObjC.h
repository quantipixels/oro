#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and returns nil, or an NSError carrying the name and reason of any
/// NSException it raised. Swift cannot catch an NSException, so AVAudioEngine's
/// would end the process.
NSError *_Nullable OroCatchException(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
