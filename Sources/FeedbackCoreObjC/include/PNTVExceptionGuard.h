#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and catches any Objective-C exception it raises.
/// Returns YES when the block finished without an exception.
/// Used by FeedbackCore around UIKit rendering calls, so an exception inside UIKit
/// is dropped instead of crashing the host app.
BOOL PNTVPerformGuarded(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
