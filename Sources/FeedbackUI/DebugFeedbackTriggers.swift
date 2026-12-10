#if DEBUG
import Foundation

extension Pintiv {
    /// Debug builds only: does what a system screenshot does (the screenshot prompt, when the
    /// config turns it on), for UI tests, which can't take one. Posts no system notification.
    @_spi(PintivDebug)
    public static func simulateScreenshotForDebug() {
        PintivFailSafe.onMain(.shortcut) { FeedbackTriggers.shared.screenshotTaken() }
    }

    /// Debug builds only: does what shaking the device does (opens feedback, when the config turns
    /// shake on), for UI tests, which can't shake the device.
    @_spi(PintivDebug)
    public static func simulateShakeForDebug() {
        PintivFailSafe.onMain(.shortcut) { FeedbackTriggers.shared.shaken() }
    }

    /// Debug builds only: raises an Objective-C exception inside pintiv, at an entry point, as an
    /// error of pintiv's own would (for UI tests and the samples): pintiv catches it, closes what it
    /// shows, hides the floating button until the next launch and, unless `diagnostics: false`,
    /// reports it. Never reaches the app.
    @_spi(PintivDebug)
    public static func simulateSDKErrorForDebug() {
        PintivFailSafe.run(.other) {
            NSException(name: NSExceptionName("PintivSimulatedError"), reason: nil, userInfo: nil).raise()
        }
    }
}
#endif
