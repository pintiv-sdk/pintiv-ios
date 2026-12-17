#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and catches any Objective-C exception it raises.
/// Returns YES when the block finished without an exception.
/// Used by FeedbackCore around UIKit rendering calls, so an exception inside UIKit
/// is dropped instead of crashing the host app.
BOOL PNTVPerformGuarded(NS_NOESCAPE void (^block)(void));

/// As `PNTVPerformGuarded`, and when an exception was caught, `outName` (when not NULL) gets its
/// name (`NSInvalidArgumentException`; nil for a thrown object that isn't an NSException). Never
/// its reason or user info: they can hold the app's text. Used by FeedbackUI's fail-safe at
/// pintiv's entry points and in pintiv's own windows.
///
/// An exception raised by the host app's own code inside `PNTVPerformHostCode` isn't pintiv's: it
/// is raised again, unchanged, so it reaches the app as it would without pintiv's guard.
BOOL PNTVPerformGuardedNamed(NS_NOESCAPE void (^block)(void), NSString * _Nullable * _Nullable outName);

/// Runs the host app's own code (its event handlers) from inside pintiv: an exception it raises
/// is marked as the app's and raised again, so pintiv's guards let it through to the app.
void PNTVPerformHostCode(NS_NOESCAPE void (^block)(void));

/// A `WKUserScript` of `source`, injected at document start into every frame, in `world` (a
/// `WKContentWorld`), made through the runtime (WebKit isn't linked): nil when WebKit's class or
/// initialiser isn't there, or when making it raised an exception (caught and dropped).
/// In Objective-C so the runtime's alloc and init keep their ownership rules.
id _Nullable PNTVMakeUserScript(NSString *source, id world);

NS_ASSUME_NONNULL_END
