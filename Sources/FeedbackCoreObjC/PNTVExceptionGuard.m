#import "PNTVExceptionGuard.h"

BOOL PNTVPerformGuarded(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return YES;
    } @catch (__unused id exception) {
        // Dropped on purpose: the SDK never throws into the host app.
        return NO;
    }
}
