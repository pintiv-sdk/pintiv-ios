import FeedbackNetwork
import Foundation

/// The words the pin's thread and the filters sheet show and read out.
/// English only for now.
enum PinsStrings {
    // The thread.
    static let authorYou = "You"
    static let authorAppUser = "App user"
    static let authorAnotherAppUser = "Another app user"
    static let authorTeam = "The team"
    static let teamBadge = "Team"
    static let upvote = "Upvote"
    static let upvoted = "Upvoted"
    static let removeUpvote = "Remove your upvote"
    static let sendReply = "Send reply"
    static let sendReplyDisabledHint = "Write a reply first."
    static let sendingReply = "Sending"
    static let replyFailed = "Couldn't send. Try again."
    /// A reply that failed after its thread closed (feedback open or closed): the notice.
    static let replyNotSentKept = "Your reply wasn't sent. It's kept in its thread to send again."
    /// Several replies failed after their threads closed: the notice's words.
    @_optimize(size) static func repliesNotSentKept(_ count: Int) -> String {
        count <= 1 ? replyNotSentKept : "\(count) replies weren't sent. They're kept in their threads to send again."
    }
    /// The notice's button: the thread (or My feedback) with the words kept.
    static let openKept = "Open"
    static let openKeptHint = "Opens the thread with your words, to send them again."
    static let openKeptManyHint = "Opens My feedback, where your words are kept in their threads."
    static let replyFailedHint = "Sends your reply again."
    static let loadFailed = "Couldn't load this thread."
    static let tryAgain = "Try again"
    static let loading = "Loading"
    static let statusLabel = "Status"
    static let threadLabel = "Pin thread"

    // The compact thread.
    static let feedbackTitle = "Feedback"
    static let moreActions = "More"
    static let close = "Close"
    static let reply = "Reply"
    static let addReaction = "Add a reaction"
    static let attachImages = "Add images"
    /// Announced when the attach button is tapped with no room left.
    static let imageLimit = "Up to \(PinThread.maxImages) images."
    static let imagesRefused = "Images weren't added: storage is full."
    static let nextPin = "Next pin"
    static let previousPin = "Previous pin"
    static let selected = "selected"

    /// A reaction's spoken name: the five's and the quick reactions' own words; any other emoji
    /// as itself (VoiceOver reads its name).
    static func reactionName(_ key: PinReactionKey) -> String {
        switch key {
        case .thumbsUp: return "Thumbs up"
        case .eyes: return "Eyes"
        case .heart: return "Heart"
        case .tada: return "Party popper"
        case .joy: return "Laughing"
        case QuickReactions.fire: return "Fire"
        case QuickReactions.clap: return "Clapping"
        default: return key.emoji
        }
    }

    // Answers and trust.
    /// The status chip of a fixed item without a version.
    static let fixed = "Fixed"
    /// The status chip of a fixed item: "Fixed in 6.0.4".
    static func fixedIn(_ version: String) -> String { "Fixed in \(version)" }
    /// The line under the header when the running app is older than the fix: "You’re on 6.0.3.
    /// Update the app to get the fix."
    static func updateForFix(current: String) -> String {
        "You\u{2019}re on \(current). Update the app to get the fix."
    }
    /// The badge on a team reply that came since the person last looked.
    static let newBadge = "New"
    /// VoiceOver's name for the long-press bar, and the action that opens it.
    static let quickReactions = "Quick reactions"
    /// The bar's + and the full picker's title.
    static let allReactions = addReaction

    /// VoiceOver's label for a reaction: "Thumbs up, 5, selected" on a chip, "Thumbs up,
    /// selected" in the picker.
    static func reactionLabel(_ reaction: PinReaction, showsCount: Bool = true) -> String {
        var parts = [reactionName(reaction.key)]
        if showsCount { parts.append("\(max(0, reaction.count))") }
        if reaction.reacted { parts.append(selected) }
        return parts.joined(separator: ", ")
    }

    /// "1 image", "2 images".
    static func images(_ count: Int) -> String {
        let count = max(0, count)
        return count == 1 ? "1 image" : "\(count) images"
    }

    /// The attach button's value: "2 of 3" images attached.
    static func attachedImages(_ count: Int, of total: Int) -> String {
        "\(max(0, count)) of \(total)"
    }

    /// "Remove image 1 of 3".
    static func removeImage(_ index: Int, of total: Int) -> String {
        "Remove image \(index) of \(total)"
    }

    /// The comment's author: "App user", "You" (or "The team").
    static func commentAuthor(_ author: PinAuthor) -> String {
        switch author {
        case .you: return authorYou
        case .tester: return authorAppUser
        case .team: return authorTeam
        }
    }

    /// A reply's author: "Another app user", "You" or "The team".
    static func replyAuthor(_ author: PinAuthor) -> String {
        switch author {
        case .you: return authorYou
        case .tester: return authorAnotherAppUser
        case .team: return authorTeam
        }
    }

    /// The comment's author as the server shows it (`byline.name`); from a server without
    /// bylines, `commentAuthor(author)`.
    static func commentAuthor(_ author: PinAuthor, byline: PinByline?) -> String {
        byline?.name ?? commentAuthor(author)
    }

    /// A reply's author as the server shows it (`byline.name`); from a server without bylines,
    /// `replyAuthor(author)`.
    static func replyAuthor(_ author: PinAuthor, byline: PinByline?) -> String {
        byline?.name ?? replyAuthor(author)
    }

    /// The upvote box as VoiceOver reads it: "Upvote, 12", or "Remove your upvote, 12" when the
    /// caller upvoted.
    static func upvoteBoxLabel(count: Int, upvoted: Bool) -> String {
        "\(upvoted ? removeUpvote : upvote), \(max(0, count))"
    }

    /// "▲ 12 · Upvoted" (the button's text, without the triangle).
    static func upvoteButton(count: Int, upvoted: Bool) -> String {
        "\(max(0, count)) · \(upvoted ? Self.upvoted : upvote)"
    }

    /// "2 replies".
    static func replies(_ count: Int) -> String {
        let count = max(0, count)
        return count == 1 ? "1 reply" : "\(count) replies"
    }

    /// "App user · 2 days ago · 6.0.3", leaving out the parts it doesn't have.
    static func threadHeader(author: String, relativeDate: String?, version: String?) -> String {
        [author, threadHeaderDetails(relativeDate: relativeDate, version: version)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// The header after the author's name: "2 days ago · 6.0.3"; nil when it has neither.
    static func threadHeaderDetails(relativeDate: String?, version: String?) -> String? {
        let parts = [relativeDate, version].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // The filters sheet.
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

    /// The filters' first row: Show All | Mine.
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
