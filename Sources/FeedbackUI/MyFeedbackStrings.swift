import Foundation

/// The words My feedback (the chooser's option and the sheet) shows and reads out. English only
/// for now.
enum MyFeedbackStrings {
    // The chooser's option.
    static let optionTitle = "My feedback"
    static let optionSubtitle = "See what you've shared and any replies."
    static let optionHint = "Shows the feedback you sent and the team's replies."
    /// The option's accessibility value with new replies: "1 new reply", "3 new replies".
    static func optionNewRepliesValue(_ pill: String) -> String { "\(pill), new" }

    // The sheet.
    static let title = "My feedback"
    static let close = "Close"
    static let closeHint = "Closes My feedback."
    static let back = "My feedback"
    static let backLabel = "Back to My feedback"
    static let loading = "Loading"
    static let emptyTitle = "Nothing here yet"
    static let emptyMessage = "What you send from this app shows here, with any replies."
    /// The empty list's one button: feedback opens.
    static let leaveFeedback = "Leave feedback"
    static let leaveFeedbackHint = "Opens feedback for this screen."
    static let failedMessage = "Couldn't load your feedback."
    static let offMessage = "My feedback isn't available right now."
    static let tryAgain = "Try again"
    static let tryAgainHint = "Loads your feedback again."
    static let justNow = "just now"
    static let thumbnailLabel = "Your screenshot"
    static let updateTheApp = "Update the app to get it"
    static let itemHint = "Opens the thread."
    static let statusLabel = "Status"

    /// "Fixed in 2.4.0".
    static func fixedIn(_ version: String) -> String { "Fixed in \(version)" }

    /// "1 new reply", "3 new replies"; "New reply" when the count isn't known (the server says
    /// only that there is one).
    static func newReplies(_ count: Int?) -> String {
        guard let count, count > 0 else { return "New reply" }
        return count == 1 ? "1 new reply" : "\(count) new replies"
    }

    /// "1 upvote", "18 upvotes".
    static func upvotes(_ count: Int) -> String {
        let count = max(0, count)
        return count == 1 ? "1 upvote" : "\(count) upvotes"
    }

    /// The chooser's pill: "1 reply", "3 replies"; "New" when no count is known.
    static func replyPill(_ count: Int?) -> String {
        guard let count, count > 0 else { return "New" }
        return count == 1 ? "1 reply" : "\(count) replies"
    }
}
