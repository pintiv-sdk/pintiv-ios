import Foundation

/// Similar feedback's strings.
enum SimilarStrings {
    static let upvotedAnnouncement = "Upvoted. Thanks!"

    // MARK: The dock's one line (as on the web)

    /// Above the match's first line.
    static let dockPrefix = "Sounds like"
    static let upvote = "Upvote"
    static let upvoted = "Upvoted"
    static let dockUpvoteHint = "Adds your vote to it instead. Your comment isn't sent."
    /// The toast after the line's Upvote, with Undo for 5 seconds.
    static let upvotedInstead = "Upvoted instead. Your text wasn't sent."
    /// The button's words: "▲ 5 · Upvote".
    static func dockUpvoteTitle(_ count: Int) -> String { "\(max(0, count)) · \(upvote)" }

    /// The first line of an item's text (the line shows only that).
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// "1 vote", "12 votes" (never negative).
    static func votes(_ count: Int) -> String {
        let n = max(0, count)
        return "\(n) \(n == 1 ? "vote" : "votes")"
    }

    /// The dock's line for VoiceOver: "Sounds like <first line>, Planned, 12 votes".
    static func dockLineLabel(preview: String, status: String?, count: Int) -> String {
        ["\(dockPrefix) \(firstLine(preview))", status, votes(count)].compactMap { $0 }.joined(separator: ", ")
    }

    /// The dock's upvote button: "Upvote, 12 votes" or "Upvoted, 13 votes" (the web's label).
    static func dockUpvoteLabel(_ count: Int, upvoted: Bool) -> String {
        "\(upvoted ? Self.upvoted : upvote), \(votes(count))"
    }
}
