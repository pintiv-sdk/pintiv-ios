import Foundation

/// Similar feedback's strings (§5, frame 2).
enum SimilarStrings {
    static let title = "Similar on this screen"
    static let subtitle = "Same thing? Upvote it instead of sending a new one."
    static let upvotedTitle = "Upvoted. Thanks!"
    static let upvotedBody = "Your vote was added to this feedback."
    static let upvotedAnnouncement = "Upvoted. Thanks!"
    static let upvoteHint = "Adds your vote instead of sending a new one, and closes."

    /// The upvote button's label: "Upvote, 12 votes".
    static func upvoteLabel(_ count: Int) -> String {
        "Upvote, \(count) \(count == 1 ? "vote" : "votes")"
    }
}
