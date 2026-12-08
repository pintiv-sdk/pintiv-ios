import FeedbackNetwork
import Foundation

/// The words the pin's thread (frame 3) and the filters sheet (frames 4 and 4b) show and read out.
/// English only for now.
enum PinsStrings {
    // The thread (frame 3).
    static let authorYou = "You"
    static let authorTester = "A tester"
    static let authorAnotherTester = "Another tester"
    static let authorTeam = "The team"
    static let teamBadge = "Team"
    static let upvote = "Upvote"
    static let upvoted = "Upvoted"
    static let upvoteHint = "Adds your vote."
    static let unupvoteHint = "Takes your vote back."
    static let addToThis = "Add to this…"
    static let addToThisLabel = "Add to this"
    static let sendReply = "Send reply"
    static let sendReplyDisabledHint = "Write a reply first."
    static let sendingReply = "Sending"
    static let replyFailed = "Couldn't send. Try again."
    static let replyFailedHint = "Sends your reply again."
    static let loadFailed = "Couldn't load this thread."
    static let tryAgain = "Try again"
    static let loading = "Loading"
    static let statusLabel = "Status"
    static let threadLabel = "Pin thread"

    /// The comment's author: "A tester", "You" (or "The team").
    static func commentAuthor(_ author: PinAuthor) -> String {
        switch author {
        case .you: return authorYou
        case .tester: return authorTester
        case .team: return authorTeam
        }
    }

    /// A reply's author: "Another tester", "You" or "The team".
    static func replyAuthor(_ author: PinAuthor) -> String {
        switch author {
        case .you: return authorYou
        case .tester: return authorAnotherTester
        case .team: return authorTeam
        }
    }

    /// "▲ 12 · Upvoted" (the button's text, without the triangle).
    static func upvoteButton(count: Int, upvoted: Bool) -> String {
        "\(max(0, count)) · \(upvoted ? Self.upvoted : upvote)"
    }

    /// VoiceOver's value for the upvote button.
    static func upvoteCount(_ count: Int) -> String {
        let count = max(0, count)
        return count == 1 ? "1 upvote" : "\(count) upvotes"
    }

    /// "2 replies".
    static func replies(_ count: Int) -> String {
        let count = max(0, count)
        return count == 1 ? "1 reply" : "\(count) replies"
    }

    /// "A tester · 2 days ago · 6.0.3", leaving out the parts it doesn't have.
    static func threadHeader(author: String, relativeDate: String?, version: String?) -> String {
        [author, relativeDate, version]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // The filters sheet (frames 4 and 4b).
    static let filtersTitle = "Filters"
    static let reset = "Reset"
    static let resetHint = "Goes back to all pins, this version, all time, every status and type."
    static let appVersion = "App version"
    static let allVersions = "All versions"
    static let thisVersion = "This version"
    static let versionsExpandHint = "Shows the versions to pick from."
    static let versionsCollapseHint = "Hides the versions."
    static let when = "When"
    static let last7Days = "Last 7 days"
    static let last30Days = "Last 30 days"
    static let allTime = "All time"
    static let status = "Status"
    static let type = "Type"
    static let typeIdea = "Idea"
    static let typeProblem = "Something’s wrong"
    static let showPins = "Show pins"
    static let showPinsHint = "Closes the filters and shows the pins that match."

    static func since(_ since: PinsSince) -> String {
        switch since {
        case .last7Days: return last7Days
        case .last30Days: return last30Days
        case .allTime: return allTime
        }
    }

    /// The filters' first row (frame 4): Show All | Mine.
    static let show = "Show"

    static func scope(_ scope: PinsScope) -> String {
        switch scope {
        case .all: return PintivStrings.pinsScopeAll
        case .mine: return PintivStrings.pinsScopeMine
        }
    }

    static func type(_ type: FeedbackType) -> String {
        switch type {
        case .idea: return typeIdea
        case .problem: return typeProblem
        }
    }

    /// "Show 5 pins", or "Show pins" while the count is unknown.
    static func showPins(count: Int?) -> String {
        guard let count else { return showPins }
        let pins = max(0, count)
        return pins == 1 ? "Show 1 pin" : "Show \(pins) pins"
    }

    /// The version field's summary: "All versions", "6.0.3", "6.0.3, 6.0.2" or "3 versions".
    static func versionSummary(_ versions: [String]) -> String {
        switch versions.count {
        case 0: return allVersions
        case 1, 2: return versions.joined(separator: ", ")
        default: return "\(versions.count) versions"
        }
    }
}
