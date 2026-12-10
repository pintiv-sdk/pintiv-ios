#import "PNTVExceptionGuard.h"
#import <objc/runtime.h>

/// The mark on an exception the host app's own code raised (see `PNTVPerformHostCode`).
static char PNTVHostExceptionKey;

BOOL PNTVPerformGuarded(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return YES;
    } @catch (__unused id exception) {
        // Dropped on purpose: the SDK never throws into the host app.
        return NO;
    }
}

BOOL PNTVPerformGuardedNamed(NS_NOESCAPE void (^block)(void), NSString * _Nullable * _Nullable outName) {
    @try {
        block();
        return YES;
    } @catch (id exception) {
        // The app's own exception (from its event handler): not pintiv's to catch.
        if (exception != nil && objc_getAssociatedObject(exception, &PNTVHostExceptionKey) != nil) {
            @throw;
        }
        // Dropped on purpose: the SDK never throws into the host app. Only the name is kept.
        if (outName != NULL) {
            NSString *name = nil;
            @try {
                if ([exception isKindOfClass:[NSException class]]) {
                    name = [[(NSException *)exception name] copy];
                }
            } @catch (__unused id ignored) {
                name = nil;
            }
            *outName = name;
        }
        return NO;
    }
}

void PNTVPerformHostCode(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
    } @catch (id exception) {
        if (exception != nil) {
            objc_setAssociatedObject(exception, &PNTVHostExceptionKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        @throw;
    }
}
