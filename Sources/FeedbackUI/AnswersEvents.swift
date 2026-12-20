import FeedbackNetwork
import UIKit

/// The events of answers and trust: the reply dot, fixed pins, clusters, What's
/// sent, comments on the whole screen and long-press reactions. Counts and fixed values only: never
/// a pin's text, a version, a screen name or an emoji the person typed.
///
/// The app gets each as a `PintivEvent`. pintiv's own usage counts take only the events the API's
/// `SdkAnalyticsEvent` lists (`UsageEventSpec`), so these reach them once the API lists them.
@MainActor
enum AnswersEvents {
    /// Where a comment on the whole screen started.
    enum WholeScreenFrom: String {
        case pill
        case voiceover
    }

    static func replyDotShown() { PintivStore.shared.emit(.replyDotShown) }
    static func newReplyOpened() { PintivStore.shared.emit(.newReplyOpened) }
    static func fixedPinOpened() { PintivStore.shared.emit(.fixedPinOpened) }
    static func updateNudgeShown() { PintivStore.shared.emit(.updateNudgeShown) }

    /// A bubble of `size` pins spread out.
    static func clusterExpanded(size: Int) {
        PintivStore.shared.emit(.clusterExpanded, properties: PintivEventProperties(size: max(0, size)))
    }

    static func screenshotPreviewOpened() { PintivStore.shared.emit(.screenshotPreviewOpened) }

    /// The screenshot turned off in What's sent.
    static func screenshotTurnedOffFromPreview() {
        PintivStore.shared.emit(.screenshotTurnedOff, properties: PintivEventProperties(from: "preview"))
    }

    static func wholeScreenStarted(from: WholeScreenFrom) {
        PintivStore.shared.emit(.wholeScreenStarted, properties: PintivEventProperties(from: from.rawValue))
    }

    static func wholeScreenSent() { PintivStore.shared.emit(.wholeScreenSent) }
}
