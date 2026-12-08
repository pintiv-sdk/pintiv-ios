#if DEBUG
import Foundation

extension Pintiv {
    /// Debug builds only: does what a system screenshot does (the screenshot prompt, when the
    /// config turns it on), for UI tests, which can't take one. Posts no system notification.
    @_spi(PintivDebug)
    public static func simulateScreenshotForDebug() {
        PintivMain.run { FeedbackTriggers.shared.screenshotTaken() }
    }

    /// Debug builds only: does what shaking the device does (opens feedback, when the config turns
    /// shake on), for UI tests, which can't shake the device.
    @_spi(PintivDebug)
    public static func simulateShakeForDebug() {
        PintivMain.run { FeedbackTriggers.shared.shaken() }
    }
}
#endif
