import FeedbackNetwork
import Foundation

// Commenting's events (the web's, sent from iOS too), counts and fixed values only: never the
// comment's text, an image, a screen name or an ID. Each goes through `PintivStore.emit`, so the
// app's handlers get it and pintiv's usage counts queue it (`UsageAnalytics`, the spec's
// `SdkAnalyticsEvent`). `pinHovered` is the web's only (there is no hover on a phone).

/// The screenshot of a sent comment, for `commentSent`'s `screenshot`.
enum CommentScreenshotState: String, Equatable, Sendable {
    /// Sent with the screenshot.
    case kept
    /// The comment had a screenshot, removed before sending.
    case removed
    /// Text only: no screenshot was taken.
    case none

    /// `had`: the comment had a screenshot at some point; `has`: it still does.
    static func of(had: Bool, has: Bool) -> CommentScreenshotState {
        has ? .kept : had ? .removed : .none
    }
}

/// Where a pin's thread was opened, for `threadOpened`'s `from`.
enum ThreadOpenedFrom: String, Equatable, Sendable {
    case pinMode = "pin_mode"
}

/// How the screenshot was kept at "Send without the screenshot?", for
/// `screenshotRemoveCancelled`'s `via`.
enum ScreenshotKeptVia: String, Equatable, Sendable {
    case keep
    case hidePart = "hide_part"
}

@MainActor
enum CommentEvents {
    // MARK: Buckets (pure)

    /// A comment's length as `commentSent`'s bucket. `characters` counts Unicode scalars, as the
    /// web counts code points; an empty comment can't be sent, so anything under 20 (0 or a
    /// negative too) is `1-19`.
    nonisolated static func charsBucket(_ characters: Int) -> String {
        switch characters {
        case 200...: return "200+"
        case 100...: return "100-199"
        case 50...: return "50-99"
        case 20...: return "20-49"
        default: return "1-19"
        }
    }

    /// The length counted for `charsBucket`: the comment as sent (trimmed), in Unicode scalars.
    nonisolated static func characters(in comment: String) -> Int {
        comment.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    }

    /// A comment's images at most (`ComposerModel.maxImages`, `PinThread.maxImages`).
    nonisolated static let maxImages = 3

    /// `commentSent`'s properties. Images are clamped to 0...3.
    nonisolated static func sentProperties(chars: Int, screenshot: CommentScreenshotState, images: Int, drew: Bool,
                                           updates: Bool) -> PintivEventProperties {
        PintivEventProperties(charsBucket: charsBucket(chars), screenshot: screenshot.rawValue,
                              imagesCount: min(max(0, images), maxImages), drew: drew, updates: updates)
    }

    // MARK: The comment field

    /// The dock opened for a new comment.
    static func fieldOpened() {
        PintivStore.shared.emit(.commentFieldOpened)
    }

    /// A comment from the field was sent (Undo's time ran out, or it was committed early).
    static func sent(chars: Int, screenshot: CommentScreenshotState, images: Int, drew: Bool, updates: Bool) {
        PintivStore.shared.emit(.commentSent, properties: sentProperties(chars: chars, screenshot: screenshot,
                                                                          images: images, drew: drew, updates: updates))
    }

    /// `sent` for a dock comment: its length, screenshot, images and Updates read from `model`;
    /// `drawing` is the drawing it was sent with (its marks, hidden areas included).
    static func sent(_ model: ComposerModel, drawing: DrawingModel?) {
        let drew = drawing?.hasMarks == true || !model.drawingMasks.isEmpty
        sent(chars: characters(in: model.comment),
             screenshot: .of(had: model.canHaveScreenshot, has: model.hasScreenshot),
             images: model.images.count, drew: drew, updates: model.getsUpdates)
    }

    /// Undo on the "Sent" toast.
    static func undone() {
        PintivStore.shared.emit(.commentUndone)
    }

    /// The author edited their comment or reply. iOS has no edit yet: nothing calls this.
    static func edited() {
        PintivStore.shared.emit(.commentEdited)
    }

    /// The author deleted their comment or reply. iOS has no delete yet: nothing calls this.
    static func deleted() {
        PintivStore.shared.emit(.commentDeleted)
    }

    // MARK: Threads and reactions

    /// A reaction the server took (`on`: added). 👍 too (the upvote also sends `pinUpvoted`).
    static func reaction(_ key: PinReactionKey, on: Bool) {
        PintivStore.shared.emit(on ? .reactionAdded : .reactionRemoved, properties: PintivEventProperties(emoji: key.rawValue))
    }

    static func threadOpened(from: ThreadOpenedFrom) {
        PintivStore.shared.emit(.threadOpened, properties: PintivEventProperties(from: from.rawValue))
    }

    // MARK: Images

    /// `count` images attached at once from the photo picker (nothing for none).
    static func imagesAttached(count: Int) {
        guard count > 0 else { return }
        PintivStore.shared.emit(.imageAttached, properties: PintivEventProperties(count: count, source: "picker"))
    }

    static func imageRemoved() {
        PintivStore.shared.emit(.imageRemoved)
    }

    /// Images were refused: the limit (3) was reached.
    static func imageLimitReached() {
        PintivStore.shared.emit(.imageLimitReached)
    }

    // MARK: The screenshot

    static func screenshotReviewed() {
        PintivStore.shared.emit(.screenshotReviewed)
    }

    static func screenshotRemoveAsked() {
        PintivStore.shared.emit(.screenshotRemoveAsked)
    }

    static func screenshotRemoveCancelled(via: ScreenshotKeptVia) {
        PintivStore.shared.emit(.screenshotRemoveCancelled, properties: PintivEventProperties(via: via.rawValue))
    }
}
