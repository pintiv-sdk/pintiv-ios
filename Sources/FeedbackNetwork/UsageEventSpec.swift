import Foundation

/// The properties each SDK event may carry on `POST /v1/sdk/events`, as the spec's
/// `SdkAnalyticsEvent` lists them (a test checks this table against the API's specification): the
/// SDK sends exactly these, so the server never drops an event for an extra key. Counts and fixed
/// values only.
package enum UsageEventSpec {
    package enum Kind: Equatable, Sendable {
        /// A whole number, 0 to `maxCount`.
        case count
        /// Whole milliseconds, 0 to `maxMs` (a year).
        case ms
        case bool
        case oneOf([String])
    }

    package struct Prop: Equatable, Sendable {
        package var kind: Kind
        package var required: Bool

        package init(_ kind: Kind, required: Bool) {
            self.kind = kind
            self.required = required
        }
    }

    package static let maxCount = 1_000_000
    package static let maxMs = 365 * 24 * 60 * 60 * 1000

    /// `entry`: how this feedback was opened.
    package static let entries = ["button", "shake", "pin_here", "point_out", "chooser", "other"]
    /// `step`: where the flow was when it closed or was discarded.
    package static let steps = ["chooser", "pin", "comment", "draw", "sending"]
    /// `screenCountBucket`: the screens this feedback covers so far.
    package static let screenCountBuckets = ["0", "1", "2-3", "4-10", "11+"]
    package static let tourTips = ["where_to_find", "where_to_find_text", "tap", "adjust", "after_send"]
    package static let drawTools = ["arrow", "box", "pen", "highlight", "hide"]
    package static let expiryReasons = ["age", "limit", "signOut", "hostChange", "refused"]

    /// What every event may carry (all optional).
    package static let common: [String: Prop] = [
        "msSinceOpen": Prop(.ms, required: false),
        "entry": Prop(.oneOf(entries), required: false),
        "screenCountBucket": Prop(.oneOf(screenCountBuckets), required: false),
    ]

    private static let count = Prop(.count, required: true)
    private static let step = Prop(.oneOf(steps), required: true)
    private static let tip = Prop(.oneOf(tourTips), required: true)

    /// Each event's own properties, beyond `common` (an own `entry` replaces the common one).
    /// Every SDK event the API takes is here, the iOS SDK's and the others'.
    package static let own: [String: [String: Prop]] = [
        "opened": ["entry": Prop(.oneOf(entries), required: true), "haptics": Prop(.bool, required: false)],
        "closed": ["step": step],
        "cancelled": ["step": step],
        "feedbackDiscardAsked": ["step": step],
        "feedbackDiscarded": ["step": step],
        "shortcutUsed": [:],
        "shakeOpened": [:],
        "draftRestored": [:],
        "chooserShown": [:],
        "chooserCaptureChosen": [:],
        "chooserIdeasChosen": [:],
        "chooserLinkOpened": [:],
        "chooserDismissed": [:],
        "pickScreenShown": [:],
        "pickScreenHintShown": [:],
        "pickScreenCancelled": ["sent": count],
        "launcherMoved": ["side": Prop(.oneOf(["left", "right"]), required: true)],
        "pinModeLeftToScroll": [:],
        "pinPlaced": [:],
        "areaSelected": [:],
        "reviewOpened": [:],
        "areaHidden": [:],
        "screenshotRemoved": [:],
        "pinMovedBeforeSend": [:],
        "composerShown": [:],
        "composerLowered": [:],
        "composerRestored": [:],
        "typeChosen": [:],
        "sendTapped": [:],
        "tryAgainTapped": [:],
        "retried": [:],
        "submitted": [:],
        "submitFailed": [:],
        "submitRetried": [:],
        "submitDiscarded": [:],
        "outboxSent": ["count": count],
        "reportSavedOffline": [:],
        "savedReportSent": ["waitSeconds": count],
        "savedReportDiscarded": [:],
        "savedReportExpired": ["reason": Prop(.oneOf(expiryReasons), required: true)],
        "signInShown": [:],
        "signInSkipped": [:],
        "signInStarted": [:],
        "signInCompleted": [:],
        "signInFailed": [:],
        "pinsShown": [
            "count": count,
            "anchored": Prop(.count, required: false),
            "byScroll": Prop(.count, required: false),
            "byScreen": Prop(.count, required: false),
            "offscreen": Prop(.count, required: false),
        ],
        "pinOpened": [:],
        "pinsStepped": [:],
        "pinUpvoted": [:],
        "pinUnupvoted": [:],
        "pinReplySent": [:],
        "pinsScopeChanged": ["scope": Prop(.oneOf(["mine", "all"]), required: true)],
        "pinsFiltersApplied": ["count": count],
        "edgeMarkerClicked": [:],
        "toolboxOpened": [:],
        "toolboxClosed": [:],
        "drawToolUsed": ["tool": Prop(.oneOf(drawTools), required: true)],
        "drawUndone": [:],
        "similarShown": ["count": count],
        "similarUpvoted": [:],
        "myFeedbackOpened": [:],
        "myFeedbackItemOpened": [:],
        "screenshotPromptShown": [:],
        "screenshotPromptAccepted": [:],
        "screenshotPromptDismissed": [:],
        "poweredByTapped": [:],
        "tourTipShown": ["tip": tip],
        "tourTipDone": ["tip": tip],
        "tourSkipped": ["tip": tip],
    ]

    /// Every property `name` may carry: `common`, then its own.
    package static func props(of name: String) -> [String: Prop]? {
        guard let own = own[name] else { return nil }
        return common.merging(own) { _, mine in mine }
    }

    /// The event as sent: only the properties its spec lists, each checked (a count clamped to its
    /// range); nil when the name isn't an SDK event or a required property is missing or not one
    /// of its values. An optional property that doesn't fit is left out.
    package static func event(_ name: String, candidates: [String: UsageValue], sentAt: Date) -> UsageEvent? {
        guard let spec = props(of: name) else { return nil }
        var props: [String: UsageValue] = [:]
        for (key, prop) in spec {
            guard let value = candidates[key].flatMap({ fit($0, prop.kind) }) else {
                if prop.required { return nil }
                continue
            }
            props[key] = value
        }
        return UsageEvent(name: name, props: props, sentAt: sentAt)
    }

    /// `value` as `kind` takes it, or nil when it can't be.
    package static func fit(_ value: UsageValue, _ kind: Kind) -> UsageValue? {
        switch (kind, value) {
        case (.count, .int(let number)): return .int(min(max(0, number), maxCount))
        case (.ms, .int(let number)): return .int(min(max(0, number), maxMs))
        case (.bool, .bool): return value
        case (.oneOf(let values), .string(let word)): return values.contains(word) ? value : nil
        default: return nil
        }
    }
}
