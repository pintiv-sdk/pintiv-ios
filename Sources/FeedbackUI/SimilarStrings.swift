import Foundation

/// Similar feedback's strings.
enum SimilarStrings {
    static let upvotedAnnouncement = "Upvoted. Thanks!"

    // MARK: The dock's one line (as on the web)

    /// Before the match's text: "Similar: The countdown numbers are too small".
    static let dockPrefix = "Similar:"
    static let upvote = "Upvote"
    static let upvoted = "Upvoted"
    static let dockUpvoteHint = "Adds your vote. Your comment stays."

    /// "1 vote", "12 votes" (never negative).
    static func votes(_ count: Int) -> String {
        let n = max(0, count)
        return "\(n) \(n == 1 ? "vote" : "votes")"
    }

    /// The dock's line for VoiceOver: "Similar: <text>, Planned, 12 votes".
    static func dockLineLabel(preview: String, status: String?, count: Int) -> String {
        ["\(dockPrefix) \(preview)", status, votes(count)].compactMap { $0 }.joined(separator: ", ")
    }

    /// The dock's upvote button: "Upvote, 12 votes" or "Upvoted, 13 votes" (the web's label).
    static func dockUpvoteLabel(_ count: Int, upvoted: Bool) -> String {
        "\(upvoted ? Self.upvoted : upvote), \(votes(count))"
    }
}
