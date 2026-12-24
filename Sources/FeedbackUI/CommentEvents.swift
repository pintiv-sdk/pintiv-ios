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

/// What a reaction was on, for `reactionAdded`'s and `reactionRemoved`'s `target`.
enum ReactionEventTarget: String, Equatable, Sendable {
    /// The feedback itself.
    case feedback
    /// A reply from the person or another app user.
    case reply
    /// A reply from the app's team.
    case teamReply = "team_reply"

    /// A reply's target, by who wrote it.
    init(replyBy author: PinAuthor) {
        self = author == .team ? .teamReply : .reply
    }
}

/// Where a reaction was picked, for `reactionAdded`'s `from` (nil: a chip or the smiley's picker,
/// as before). The full picker's three are the web's (`REACTION_SOURCES`).
enum ReactionFrom: String, Equatable, Sendable {
    /// The long-press bar's quick reactions.
    case longPress = "long_press"
    /// The full picker (the bar's +): a category's grid.
    case picker
    /// The full picker's Frequently used.
    case frequent
    /// The full picker's search results.
    case search
}

/// Where an archive or a restore came from, for `feedbackArchived`'s and `feedbackRestored`'s
/// `from`.
enum FeedbackArchiveFrom: String, Equatable, Sendable {
    /// The thread's ⋯ menu.
    case menu
    /// The "Archived" toast's Undo.
    case toast
    /// My feedback › Archived's Restore.
    case myFeedback = "my_feedback"

    /// The archive route's `from`: the same place.
    var route: ArchiveSource {
        switch self {
        case .menu: return .menu
        case .toast: return .toast
        case .myFeedback: return .myFeedback
        }
    }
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

    /// The dock was swiped down and the unsent pin dropped somewhere else, the comment kept.
    static func pinRedropped(via: PinRedropVia) {
        PintivStore.shared.emit(.pinRedropped, properties: PintivEventProperties(via: via.rawValue))
    }

    /// The comment sheet closed by its × (`close_button`) or a swipe down (`swipe_down`): the
    /// comment kept or not, pin mode on or not, for pintiv's usage counts (the app's handlers get
    /// the event with `via`). A re-drop afterwards is `pinRedropped`.
    static func commentSheetClosed(via: PinRedropVia, kept: Bool, pinModeOn: Bool) {
        #if DEBUG
        sheetClosedForTests?(via, kept, pinModeOn)
        #endif
        PintivStore.shared.emit(.commentSheetClosed, properties: PintivEventProperties(via: via.rawValue),
                                usage: sheetClosedUsage(kept: kept, pinModeOn: pinModeOn))
    }

    static func sheetClosedUsage(kept: Bool, pinModeOn: Bool) -> [String: UsageValue] {
        ["kept": .bool(kept), "pinModeOn": .bool(pinModeOn)]
    }

    /// "Discard your comment?" asked, after a swipe down with something in the comment.
    static func discardPromptShown() {
        PintivStore.shared.emit(.discardPromptShown)
    }

    /// Its answer, for pintiv's usage counts.
    static func discardPromptAnswered(keep: Bool) {
        PintivStore.shared.emit(.discardPromptAnswered, usage: ["answer": .string(keep ? "keep" : "discard")])
    }

    #if DEBUG
    /// Tests: what the last close said (how, kept, pin mode on).
    static var sheetClosedForTests: ((PinRedropVia, Bool, Bool) -> Void)?
    #endif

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

    /// The author edited their comment (the thread's ⋯ › Edit, then Save), once the server took it.
    static func edited() {
        PintivStore.shared.emit(.commentEdited)
    }

    /// The author deleted their own feedback or reply (the server took it).
    static func deleted() {
        PintivStore.shared.emit(.commentDeleted)
    }

    /// The person archived their own feedback (the server took it).
    static func archived(from: FeedbackArchiveFrom) {
        PintivStore.shared.emit(.feedbackArchived, properties: PintivEventProperties(from: from.rawValue))
    }

    /// The person restored their archived feedback (the server took it).
    static func restored(from: FeedbackArchiveFrom) {
        PintivStore.shared.emit(.feedbackRestored, properties: PintivEventProperties(from: from.rawValue))
    }

    // MARK: Threads and reactions

    /// A reaction the server took (`on`: added), on `target`. 👍 is one, on the feedback
    /// too; never the feedback's upvote (its box): that is `pinUpvoted`/`pinUnupvoted`. `emoji` is the old key
    /// for the five (`thumbs_up`, …) and the emoji itself for any other (pintiv's usage counts
    /// take both: `UsageEventSpec.Kind.emoji`). `from` goes on an added one only.
    static func reaction(_ key: PinReactionKey, on: Bool, target: ReactionEventTarget, from: ReactionFrom? = nil) {
        PintivStore.shared.emit(on ? .reactionAdded : .reactionRemoved,
                                properties: PintivEventProperties(emoji: key.rawValue, from: on ? from?.rawValue : nil,
                                                                  target: target.rawValue))
    }

    /// The full emoji picker opened, for a reaction on `target`.
    static func emojiPickerOpened(target: ReactionEventTarget) {
        PintivStore.shared.emit(.emojiPickerOpened, properties: PintivEventProperties(target: target.rawValue))
    }

    /// A search in the full emoji picker settled with `count` emoji found (never the text).
    static func emojiSearched(count: Int) {
        PintivStore.shared.emit(.emojiSearched, properties: PintivEventProperties(count: max(0, count)))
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
