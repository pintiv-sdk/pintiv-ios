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
        /// A reaction (`ReactionEmoji`): one of the five's old keys (`reactionEmojis`), or any one
        /// emoji of at most 32 UTF-8 bytes (`PinReactionKey.validEmoji`), sent as given.
        case emoji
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

    /// `entry`: how this feedback was opened (`placement`: a named Send feedback button,
    /// `Pintiv.feedback(from:placement:)`, never its name).
    package static let entries = ["button", "shake", "pin_here", "point_out", "chooser", "placement", "other"]
    /// `step`: where the flow was when it closed or was discarded.
    package static let steps = ["chooser", "pin", "comment", "draw", "sending"]
    /// `screenCountBucket`: the screens this feedback covers so far.
    package static let screenCountBuckets = ["0", "1", "2-3", "4-10", "11+"]
    package static let tourTips = ["where_to_find", "where_to_find_text", "tap", "adjust", "after_send"]
    package static let drawTools = ["arrow", "box", "pen", "highlight", "hide"]
    package static let pinFilterSources = ["bar", "top_right"]
    /// `reason` on `buildReviewCaptureSkipped` (App Review).
    package static let buildReviewSkipReasons = ["lowData", "excludedScreen", "captureFailed", "screenChanged", "limit",
                                                 "refused"]
    package static let expiryReasons = ["age", "limit", "signOut", "hostChange", "refused", "unreadable", "userChanged"]
    /// `charsBucket` on `commentSent`: a comment's length as a bucket, never the text.
    package static let charsBuckets = ["1-19", "20-49", "50-99", "100-199", "200+"]
    /// `emoji` on `reactionAdded` and `reactionRemoved` for the five older reactions: their old keys.
    /// Any other one emoji (🔥, 👏, …) of at most 32 UTF-8 bytes goes as itself (`Kind.emoji`).
    package static let reactionEmojis = ["thumbs_up", "eyes", "heart", "tada", "joy"]
    /// `on` on the reaction events and `emojiPickerOpened` (the web and iOS).
    package static let reactionTargets = ["feedback", "reply", "team_reply"]
    /// `from` on the reaction events: the web's four, and iOS's `long_press` (a long press's quick
    /// reactions).
    package static let reactionSources = ["chip", "picker", "frequent", "search", "long_press"]
    /// `from` on `pinUpvoted` and `pinUnupvoted`, the spec's three (iOS sends `box` alone now;
    /// `picker`, deprecated, is still the spec's for older builds).
    package static let upvoteSources = ["box", "picker", "similar"]
    /// The filters `pinsFiltersApplied` says differ from their defaults, each a yes or no.
    package static let filterNames = ["show", "appVersion", "when", "status", "type"]
    /// `via` on `updatesToggled`: `app` (the app's identity covers the person) or `pintiv`.
    package static let updatesVia = ["app", "pintiv"]
    /// `source` on `imageAttached` (iOS only ever sends `picker`).
    package static let imageSources = ["picker", "paste", "drop"]
    /// `answer` on `reporterAskAnswered` ("Is this fixed for you?"; Not now is `reporterAskDismissed`).
    package static let fixAskAnswers = ["fixed", "still_happening"]

    /// `reason` on `webViewCoveredWhole`: why a web view in a screenshot was covered whole instead
    /// of only its page's password and one-time-code fields.
    package static let webViewCoverReasons = ["timeout", "script_error", "js_off", "loading", "zoom", "frame", "closed_root", "no_root_watch"]

    /// What every event may carry (all optional).
    package static let common: [String: Prop] = [
        "msSinceOpen": Prop(.ms, required: false),
        "entry": Prop(.oneOf(entries), required: false),
        "screenCountBucket": Prop(.oneOf(screenCountBuckets), required: false),
    ]

    private static let count = Prop(.count, required: true)
    /// What a report is on, as the spec's `on` (the feedback, or an app user's reply).
    private static let reportTarget = Prop(.oneOf(["feedback", "reply"]), required: true)
    private static let reportOn = ["on": reportTarget]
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
        "draftOffered": [:],
        "draftDiscarded": [:],
        "pinNudged": [:],
        "chooserShown": [:],
        "chooserCaptureChosen": [:],
        "chooserIdeasChosen": [:],
        "chooserLinkOpened": [:],
        "chooserDismissed": [:],
        "pickScreenShown": [:],
        "pickScreenHintShown": [:],
        "pickScreenCancelled": ["sent": count],
        "launcherMoved": ["side": Prop(.oneOf(["left", "right"]), required: true)],
        "pinModeLeftToScroll": [:],  // No longer sent: a drag in pin mode scrolls the app (pinModeScrolled).
        // The app (or the page) scrolling under pin mode, once it settled.
        "pinModeScrolled": ["axis": Prop(.oneOf(["x", "y"]), required: true)],
        "pinRedropped": ["via": Prop(.oneOf(["swipe_down", "close_button"]), required: true)],
        // The comment sheet's × or grabber, counted at the tap.
        "commentSheetClosed": [
            "via": Prop(.oneOf(["close_button", "swipe_down"]), required: true),
            "kept": Prop(.bool, required: true),
            "pinModeOn": Prop(.bool, required: true),
        ],
        // The comment sheet swiped down with something in it: "Discard your comment?" and its answer.
        "discardPromptShown": [:],
        "discardPromptAnswered": ["answer": Prop(.oneOf(["keep", "discard"]), required: true)],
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
        // The sandbox samples: `sample` is 1 to 3.
        "sandboxSamplesShown": [:],
        "sandboxSampleOpened": ["sample": count],
        "sandboxSampleReplyShown": [:],
        "pinOpened": [:],
        "pinsStepped": [:],
        // `from`: where (`box` or `picker` on iOS).
        "pinUpvoted": ["from": Prop(.oneOf(upvoteSources), required: false)],
        "pinUnupvoted": ["from": Prop(.oneOf(upvoteSources), required: false)],
        "pinReplySent": [:],
        // `from`: the web's pin mode tools at the bottom (`bar`) or a phone browser's filter (`top_right`); this SDK doesn't send it.
        "pinsScopeChanged": ["scope": Prop(.oneOf(["mine", "all"]), required: true), "from": Prop(.oneOf(pinFilterSources), required: false)],
        "pinsFiltersApplied": [
            "count": count,
            "from": Prop(.oneOf(pinFilterSources), required: false),
            "show": Prop(.bool, required: false),
            "appVersion": Prop(.bool, required: false),
            "when": Prop(.bool, required: false),
            "status": Prop(.bool, required: false),
            "type": Prop(.bool, required: false),
        ],
        "pinsFiltersOpened": [:],
        // The web's pin mode tools (sdk-web sends them); this SDK doesn't.
        "pinModeToolPicked": ["tool": Prop(.oneOf(["comment"] + drawTools), required: true)],
        "pinModeColorChanged": ["kind": Prop(.oneOf(["default", "custom"]), required: true)],
        "edgeMarkerClicked": [:],
        "toolboxOpened": [:],
        "toolboxClosed": [:],
        "drawToolUsed": ["tool": Prop(.oneOf(drawTools), required: true)],
        "drawUndone": [:],
        "similarShown": ["count": count],
        "similarUpvoted": [:],
        "upvotedInstead": [:],
        "upvotedInsteadUndone": [:],
        "myFeedbackOpened": [:],
        "myFeedbackItemOpened": [:],
        // "Is this fixed for you?" (the web, Android and iOS): the ask shown, answered (`answer`), or closed with
        // Not now, ✕ or a tap outside. Never the comment, the answer's text, the report or the version.
        "reporterAskShown": [:],
        "reporterAskAnswered": ["answer": Prop(.oneOf(fixAskAnswers), required: true)],
        "reporterAskDismissed": [:],
        "reporterAskPreviewShown": [:],
        "reporterAskHideOpened": [:],
        "reporterAskHideUsed": [:],
        "replyNotSentOpenTapped": [:],
        // Reporting someone else's feedback and hiding a person, and My feedback's Hidden people: the
        // web SDK's events, with its properties (what was reported and why, how many are hidden;
        // never the comment, a name or an ID). Then iOS's own: the ⋯ with Report and Hide, and the
        // empty My feedback's button.
        "reportStarted": reportOn,
        "feedbackReported": ["on": reportTarget,
                             "reason": Prop(.oneOf(["spam", "abusive", "private_information", "something_else"]),
                                            required: true)],
        "reportUndone": reportOn,
        "reportFailed": reportOn,
        "hidePersonStarted": [:],
        "personHidden": [:],
        "personHideFailed": [:],
        "hiddenPeopleShown": ["count": count],
        "hiddenPeopleOpened": ["count": count],
        "personShownAgain": [:],
        "personShowAgainFailed": [:],
        "reportHideMenuShown": [:],
        "myFeedbackLeaveFeedbackShown": [:],
        "myFeedbackLeaveFeedbackTapped": [:],
        "screenshotPromptShown": [:],
        "screenshotPromptAccepted": [:],
        "screenshotPromptDismissed": [:],
        "poweredByTapped": [:],
        "buildReviewCaptureSaved": [:],
        "buildReviewCaptureSkipped": ["reason": Prop(.oneOf(buildReviewSkipReasons), required: true)],
        // App Review in pin mode: a review pin's thread opened, the open-a-screen tip shown or dismissed.
        "buildReviewAskShown": [:],
        "buildReviewAskDismissed": [:],
        "buildReviewTeamPinOpened": [:],
        // These two mirror the spec's list of events (the web's Where people get stuck delivery: its
        // signals sent or dropped); iOS doesn't send them.
        "stuckSignalsSent": ["count": count],
        "stuckSignalsDropped": ["reason": Prop(.oneOf(["old", "retries", "refused", "lost"]), required: true)],
        // Mirrors the spec's list of events (the web's pintiv button moved, once per drop); iOS doesn't send it.
        "pintivButtonMoved": ["side": Prop(.oneOf(["left", "right"]), required: true), "by": Prop(.oneOf(["drag", "keyboard"]), required: true)],
        // Mirrors the spec's list of events (the web's own pin moved, before or after Send); iOS doesn't send it
        // (iOS's own move before Send is `pinMovedBeforeSend`).
        "pinMoved": ["when": Prop(.oneOf(["before_send", "after_send"]), required: true),
                     "by": Prop(.oneOf(["drag", "keyboard"]), required: true)],
        "tourTipShown": ["tip": tip],
        "tourTipDone": ["tip": tip],
        "tourSkipped": ["tip": tip],
        // Commenting (the web and iOS). `pinHovered` is the web's only.
        "commentFieldOpened": [:],
        "commentSent": [
            "charsBucket": Prop(.oneOf(charsBuckets), required: true),
            "screenshot": Prop(.oneOf(["kept", "removed", "none"]), required: true),
            "imagesCount": count,
            "drew": Prop(.bool, required: true),
            "updates": Prop(.bool, required: true),
        ],
        "commentUndone": [:],
        "commentEdited": [:],
        "commentDeleted": [:],
        // Archive (the web and iOS): the person's own feedback archived from the thread's ⋯, and
        // put back from the toast's Undo or My feedback › Archived. Stored as
        // `sdk_feedback_archived` and `sdk_feedback_restored`, apart from the server's own counts.
        "feedbackArchived": ["from": Prop(.oneOf(["menu"]), required: true)],
        "feedbackRestored": ["from": Prop(.oneOf(["toast", "my_feedback"]), required: true)],
        // Marking your own feedback as resolved, its Undo, reopening it, and a failure of any of them.
        // `scope`: for everyone (its status moved) or for the person only.
        "ownResolveMarked": ["scope": Prop(.oneOf(["everyone", "you"]), required: true)],
        "ownResolveUndone": ["scope": Prop(.oneOf(["everyone", "you"]), required: true)],
        "ownResolveReopened": ["scope": Prop(.oneOf(["everyone", "you"]), required: true)],
        "ownResolveFailed": ["action": Prop(.oneOf(["mark", "undo", "reopen"]), required: true)],
        // The spec takes any one emoji as `emoji` (and the five keys, which iOS sends for those);
        // `on` is what was reacted to and `from` where it was picked (the web and iOS send both: iOS
        // `long_press`, `frequent`, `search` and `picker`).
        "reactionAdded": ["emoji": Prop(.emoji, required: true),
                          "on": Prop(.oneOf(reactionTargets), required: false),
                          "from": Prop(.oneOf(reactionSources), required: false)],
        "reactionRemoved": ["emoji": Prop(.emoji, required: true),
                            "on": Prop(.oneOf(reactionTargets), required: false),
                            "from": Prop(.oneOf(reactionSources), required: false)],
        // The full emoji picker (the web's and iOS's): it opened, on what; a search settled, its count.
        "emojiPickerOpened": ["on": Prop(.oneOf(reactionTargets), required: true)],
        "emojiSearched": ["count": count],
        // These two mirror the spec's list of events (the web's comment switch and pin preview);
        // iOS never sends them.
        "commentsToggled": ["state": Prop(.oneOf(["on", "off"]), required: true),
                            "via": Prop(.oneOf(["button", "label", "shortcut", "done", "esc"]), required: true)],
        "pinPreviewShown": ["comments": count, "loaded": Prop(.bool, required: true)],
        // `browse` mirrors the spec's list: iOS only sends `pin_mode`.
        "threadOpened": ["from": Prop(.oneOf(["pin_mode", "browse"]), required: true)],
        "pinHovered": [:],
        "imageAttached": ["source": Prop(.oneOf(imageSources), required: true), "count": count],
        "imageRemoved": [:],
        "imageLimitReached": [:],
        "screenshotReviewed": [:],
        "screenshotRemoveAsked": [:],
        "screenshotRemoveCancelled": ["via": Prop(.oneOf(["keep", "hide_part"]), required: true)],
        // Updates: the popover (a person the app's identity covers) and the switch turned on or off.
        // Never the email or a name.
        "updatesPopoverShown": [:],
        "updatesToggled": ["on": Prop(.bool, required: true), "via": Prop(.oneOf(updatesVia), required: true)],
        // These three mirror the spec's list of events; iOS never sends them.
        "pinsBrowseShown": ["count": count],
        "pinsBrowseHidden": [:],
        "pinOpenedFromBrowse": [:],
        // Answers and trust (iOS): the reply dot, fixed pins, busy spots, What's sent and comments on the
        // whole screen. Counts and fixed values only: never a pin's text, a version or a screen.
        "replyDotShown": [:],
        "newReplyOpened": [:],
        "fixedPinOpened": [:],
        "updateNudgeShown": [:],
        "clusterExpanded": ["size": count],
        "screenshotPreviewOpened": [:],
        "screenshotTurnedOff": ["from": Prop(.oneOf(["preview"]), required: true)],
        "wholeScreenStarted": ["from": Prop(.oneOf(["pill", "voiceover"]), required: true)],
        "wholeScreenSent": [:],
        // A web view in a screenshot covered whole: its page couldn't be read for its password and
        // one-time-code fields. Only the reason, never a URL or the page's content.
        "webViewCoveredWhole": ["reason": Prop(.oneOf(webViewCoverReasons), required: true)],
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
        case (.emoji, .string(let word)):
            if reactionEmojis.contains(word) { return value }
            return PinReactionKey.validEmoji(word) == word ? value : nil
        default: return nil
        }
    }
}
