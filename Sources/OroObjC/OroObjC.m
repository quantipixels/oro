#import "OroObjC.h"

NSError *_Nullable OroCatchException(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSString *name = exception.name ?: @"";
        NSString *reason = exception.reason ?: @"";
        return [NSError errorWithDomain:@"OroObjC.NSException"
                                   code:1
                               userInfo:@{
                                   NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@: %@", name, reason],
                                   @"name": name,
                                   @"reason": reason,
                               }];
    }
}
