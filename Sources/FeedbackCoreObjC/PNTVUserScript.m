#import "PNTVExceptionGuard.h"

/// `WKUserScript`'s initialiser (iOS 14 and later), declared here so the compiler applies the init
/// family's ownership rules to the runtime call.
@protocol PNTVUserScriptInitialising <NSObject>
- (instancetype)initWithSource:(NSString *)source
                 injectionTime:(NSInteger)injectionTime
              forMainFrameOnly:(BOOL)forMainFrameOnly
                inContentWorld:(id)contentWorld;
@end

id _Nullable PNTVMakeUserScript(NSString *source, id world) {
    @try {
        Class scriptClass = NSClassFromString(@"WKUserScript");
        SEL initialiser = @selector(initWithSource:injectionTime:forMainFrameOnly:inContentWorld:);
        if (scriptClass == Nil || ![scriptClass instancesRespondToSelector:initialiser]) {
            return nil;
        }
        // WKUserScriptInjectionTimeAtDocumentStart is 0; every frame, not the main frame only.
        return [(id<PNTVUserScriptInitialising>)[scriptClass alloc] initWithSource:source
                                                                     injectionTime:0
                                                                  forMainFrameOnly:NO
                                                                    inContentWorld:world];
    } @catch (__unused id exception) {
        // Dropped on purpose: the SDK never throws into the host app.
        return nil;
    }
}
