import Foundation

// Pins on the screen: the config's `features.pins` and `statuses`, and the models of the
// SDK's pins routes (`GET /v1/sdk/pins`, the thread, replies and upvotes), as the API specification
// describes them. Parsing is lenient and bounded (PinsParsing.swift): a malformed item is
// dropped, never an error.

/// `features.pins`: who sees other people's pins in pin mode.
package enum PinsFeature: String, Sendable, Equatable, CaseIterable {
    /// 0.2.0's pin mode, unchanged.
    case off
    /// Testers only: TestFlight, debug and internal builds, or an identity token with `tester: true`.
    case testers
    case everyone
}

/// One of the project's statuses (`statuses[]` in the config), shown ones only, in order.
package struct PinStatus: Sendable, Equatable, Identifiable {
    package var id: String
    package var name: String
    /// `#RRGGBB`.
    package var color: String
    /// The status's group (for example `open`, `planned`, `done`), as the server names it.
    package var group: String
    /// Whether moving to this status asks for the version that shipped it.
    package var asksVersion: Bool

    package init(id: String, name: String, color: String, group: String, asksVersion: Bool) {
        self.id = id
        self.name = name
        self.color = color
        self.group = group
        self.asksVersion = asksVersion
    }
}

/// Where a pin points, recorded at drop: what it sits on, where within it, and the nearest
/// scroll view's position. Never text, labels or values. At most 1 KB encoded and 24 levels deep.
package struct PinAnchor: Sendable, Equatable {
    /// The scroll view nearest the target when the pin was dropped.
    package struct Scroll: Sendable, Equatable {
        /// The scroll view's identity: an `id:` or `path:` target, as `target` is.
        package var container: String
        /// Its content offset, in points.
        package var offsetX: Double
        package var offsetY: Double
        /// Its content size, in points.
        package var contentWidth: Double
        package var contentHeight: Double

        package init(container: String, offsetX: Double, offsetY: Double, contentWidth: Double, contentHeight: Double) {
            self.container = container
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.contentWidth = contentWidth
            self.contentHeight = contentHeight
        }
    }

    /// `id:<accessibilityIdentifier>` for the deepest view under the point with one, else
    /// `path:<ViewControllerClass>/<ViewClass>[<siblingIndex>]/…` (24 levels at most).
    package var target: String
    /// The point within the target, 0 to 1 from its top-left corner.
    package var offsetX: Double
    package var offsetY: Double
    package var scroll: Scroll?

    package static let maxEncodedBytes = 1024
    package static let maxLevels = 24

    package init(target: String, offsetX: Double, offsetY: Double, scroll: Scroll? = nil) {
        self.target = target
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.scroll = scroll
    }
}

/// `scope`: the person's own pins, or everyone's.
package enum PinsScope: String, Sendable, Equatable, CaseIterable {
    case mine
    case all
}

/// The filters' "When". The raw values name the choices on this side only (the filter chips'
/// identifiers): the request sends `since` as a date-time (`parameter(now:)`), never them.
package enum PinsSince: String, Sendable, Equatable, CaseIterable {
    case last7Days = "7d"
    case last30Days = "30d"
    case allTime = "all"

    /// How many days back the window starts; nil for all time.
    package var days: Int? {
        switch self {
        case .last7Days: return 7
        case .last30Days: return 30
        case .allTime: return nil
        }
    }

    /// `GET /v1/sdk/pins`'s `since`, as the spec's `date-time`: `now` (the network's clock) minus
    /// the days, in UTC to the millisecond (`2026-12-15T20:23:45.000Z`), as the Android SDK sends
    /// it. Nil for all time: the parameter is left out.
    package func parameter(now: Date) -> String? {
        guard let days else { return nil }
        return UsageUploader.sentAtFormatter.string(from: now.addingTimeInterval(-Double(days) * 86_400))
    }
}

/// `GET /v1/sdk/pins`'s query.
package struct PinsQuery: Sendable, Equatable {
    /// The `Pintiv.screen` name the pins were left on.
    package var screen: String
    package var scope: PinsScope
    /// Empty means all versions.
    package var versions: [String]
    package var since: PinsSince
    /// Status IDs; empty means every status.
    package var statusIds: [String]
    /// Empty means both types.
    package var types: [FeedbackType]
    package init(screen: String, scope: PinsScope = .all, versions: [String] = [], since: PinsSince = .allTime,
                 statusIds: [String] = [], types: [FeedbackType] = []) {
        self.screen = screen
        self.scope = scope
        self.versions = versions
        self.since = since
        self.statusIds = statusIds
        self.types = types
    }
}

/// One pin in `GET /v1/sdk/pins`'s answer.
package struct PinSummary: Sendable, Equatable, Identifiable {
    /// The feedback's ID.
    package var id: String
    /// Its number on this screen, from 1.
    package var number: Int
    /// The screenshot position, 0 to 1 (the last placement fallback).
    package var x: Double
    package var y: Double
    package var statusId: String?
    package var type: FeedbackType?
    /// The app version it was left on.
    package var version: String?
    package var upvotes: Int
    /// The number of replies.
    package var replies: Int
    /// Left by this person.
    package var mine: Bool
    /// This person upvoted it.
    package var upvoted: Bool
    /// The start of the comment: the server sends its first `serverPreviewLength` code points,
    /// cut wherever that falls (even mid-word), so a preview that long may be only part of it.
    package var preview: String
    /// When it was sent (nil from an older server): the thread's header shows its date from the
    /// first frame.
    package var createdAt: Date?
    package var anchor: PinAnchor?
    /// The five reactions in the spec's order, then any other emoji given (empty when the answer
    /// had none).
    package var reactions: [PinReaction] = []
    /// When the author last edited the comment (nil: never).
    package var editedAt: Date?
    /// Who wrote it, as the server shows it (nil from an older server).
    package var byline: PinByline?
    /// The team replied since this person last opened it (their own pins only).
    package var newReply: Bool = false
    /// The status people see is the project's fixed one: the pin shows a check.
    package var fixed: Bool = false
    /// The version the fix shipped in, while `fixed` (nil when the team set none).
    package var fixedIn: String?

    package init(id: String, number: Int, x: Double, y: Double, statusId: String? = nil, type: FeedbackType? = nil,
                 version: String? = nil, upvotes: Int = 0, replies: Int = 0, mine: Bool = false, upvoted: Bool = false,
                 preview: String = "", anchor: PinAnchor? = nil, reactions: [PinReaction] = [], editedAt: Date? = nil,
                 byline: PinByline? = nil, newReply: Bool = false, fixed: Bool = false, fixedIn: String? = nil,
                 createdAt: Date? = nil) {
        self.createdAt = createdAt
        self.byline = byline
        self.newReply = newReply
        self.fixed = fixed
        self.fixedIn = fixedIn
        self.reactions = reactions
        self.editedAt = editedAt
        self.id = id
        self.number = number
        self.x = x
        self.y = y
        self.statusId = statusId
        self.type = type
        self.version = version
        self.upvotes = upvotes
        self.replies = replies
        self.mine = mine
        self.upvoted = upvoted
        self.preview = preview
        self.anchor = anchor
    }
}

/// `GET /v1/sdk/pins`'s answer: the pins and every version seen on this screen, newest first.
package struct PinsPage: Sendable, Equatable {
    package var pins: [PinSummary]
    package var versions: [String]

    package static let maxPins = 200
    package static let maxVersions = 50

    package init(pins: [PinSummary], versions: [String]) {
        self.pins = pins
        self.versions = versions
    }
}

/// Who wrote a comment or reply, as the server says it: a role, never a name or an email. The
/// thread's own author is `you` or `tester` only.
package enum PinAuthor: String, Sendable, Equatable, CaseIterable {
    /// The person using this app.
    case you
    /// Any other app user ("App user" on the comment, "Another app user" on a reply).
    case tester
    /// The app's team.
    case team
}

/// Who wrote a comment or reply, as the server shows it to this caller (`byline`, `SdkByline`):
/// the name and its initial come from the server as they are, and the SDK keeps no naming rules
/// of its own. Nil on the models when an older server sent none (then `author` decides).
package struct PinByline: Sendable, Equatable {
    package enum Kind: String, Sendable, Equatable, CaseIterable {
        /// The caller's own ("You").
        case you
        /// Someone else the app identified (a valid identity token with a name).
        case identified
        /// Anyone else ("App user", "Another app user").
        case tester
        /// The project's team ("The team").
        case team
    }

    package var kind: Kind
    /// The display name, at most `maxNameScalars` code points.
    package var name: String
    /// The name's first character, for the avatar, at most `maxInitialScalars` code points.
    package var initial: String

    /// The spec's limits.
    package static let maxNameScalars = 160
    package static let maxInitialScalars = 16

    package init(kind: Kind, name: String, initial: String) {
        self.kind = kind
        self.name = name
        self.initial = initial
    }

    /// The role the byline stands for, for the UI's colors and badges.
    package var author: PinAuthor {
        switch kind {
        case .you: return .you
        case .team: return .team
        case .identified, .tester: return .tester
        }
    }
}

/// A reply in a thread.
package struct PinReply: Sendable, Equatable, Identifiable {
    package var id: String
    package var author: PinAuthor
    /// Who wrote it, as the server shows it (nil from an older server).
    package var byline: PinByline?
    package var text: String
    package var createdAt: Date?
    /// The reply's images (only ever on the caller's own replies).
    package var images: [PinImage] = []
    /// Set only in `POST .../replies`'s answer when the images were refused (the reply's
    /// text still went through): the refusal's `code`, e.g. `plan_limit`.
    package var imagesRefused: String?
    package var editedAt: Date?
    /// The reply's reactions, all five in the spec's order (empty when the answer had none). 👍
    /// here is an ordinary reaction, not an upvote.
    package var reactions: [PinReaction] = []
    /// A team reply that came after this person last opened their own feedback (the thread
    /// answer's `isNew`): marked New.
    package var isNew: Bool = false
    /// Only on the team's reply on a review pin (`GET /v1/sdk/review-build/pins`): the member who
    /// sent it, as the pin's own byline shows them (their name and initials, or "The team" and
    /// "T"). Nil everywhere else.
    package var teamByline: ReviewPinByline?

    package init(id: String, author: PinAuthor, text: String, createdAt: Date? = nil, images: [PinImage] = [],
                 imagesRefused: String? = nil, editedAt: Date? = nil, byline: PinByline? = nil,
                 reactions: [PinReaction] = [], isNew: Bool = false, teamByline: ReviewPinByline? = nil) {
        self.byline = byline
        self.isNew = isNew
        self.reactions = reactions
        self.teamByline = teamByline
        self.images = images
        self.imagesRefused = imagesRefused
        self.editedAt = editedAt
        self.id = id
        self.author = author
        self.text = text
        self.createdAt = createdAt
    }
}

/// `GET /v1/sdk/feedback/{id}/thread`'s answer. Never anyone else's screenshot.
package struct PinThread: Sendable, Equatable {
    package var id: String
    package var author: PinAuthor
    /// Who wrote it, as the server shows it (nil from an older server).
    package var byline: PinByline?
    package var comment: String
    package var statusId: String?
    package var type: FeedbackType?
    package var version: String?
    package var createdAt: Date?
    package var upvotes: Int
    package var upvoted: Bool
    package var replies: [PinReply]
    /// The five reactions, in the spec's order (empty when the answer had none).
    package var reactions: [PinReaction] = []
    /// The comment's images (only when `author` is `you`).
    package var images: [PinImage] = []
    package var editedAt: Date?
    /// The status people see is the project's fixed one.
    package var fixed: Bool = false
    /// The version the fix shipped in, while `fixed` (nil when the team set none).
    package var fixedIn: String?

    package static let maxReplies = 100
    package static let maxReplyLength = 2000
    /// Images on a reply (and on a comment).
    package static let maxImages = 3

    package init(id: String, author: PinAuthor, comment: String, statusId: String? = nil, type: FeedbackType? = nil,
                 version: String? = nil, createdAt: Date? = nil, upvotes: Int = 0, upvoted: Bool = false,
                 replies: [PinReply] = [], reactions: [PinReaction] = [], images: [PinImage] = [],
                 editedAt: Date? = nil, byline: PinByline? = nil, fixed: Bool = false, fixedIn: String? = nil) {
        self.byline = byline
        self.fixed = fixed
        self.fixedIn = fixedIn
        self.reactions = reactions
        self.images = images
        self.editedAt = editedAt
        self.id = id
        self.author = author
        self.comment = comment
        self.statusId = statusId
        self.type = type
        self.version = version
        self.createdAt = createdAt
        self.upvotes = upvotes
        self.upvoted = upvoted
        self.replies = replies
    }
}

/// `PUT` and `DELETE /v1/sdk/feedback/{id}/upvote`'s answer.
package struct UpvoteState: Sendable, Equatable {
    package var upvotes: Int
    package var upvoted: Bool

    package init(upvotes: Int, upvoted: Bool) {
        self.upvotes = upvotes
        self.upvoted = upvoted
    }
}

/// What pin mode needs from the config and the identity, read when feedback opens.
package struct PinsSetup: Sendable, Equatable {
    package var feature: PinsFeature
    package var statuses: [PinStatus]
    /// The identity token (`Pintiv.identify`) says `tester: true`.
    package var identityIsTester: Bool

    package init(feature: PinsFeature = .off, statuses: [PinStatus] = [], identityIsTester: Bool = false) {
        self.feature = feature
        self.statuses = statuses
        self.identityIsTester = identityIsTester
    }
}

// MARK: Reactions and images

/// A reaction: any one emoji (`ReactionEmoji`). The older five (`SdkReactionState`'s old keys,
/// `allCases`, in the spec's order) keep their keys; `thumbsUp` is an ordinary reaction everywhere,
/// on the feedback too, apart from the upvotes.
package struct PinReactionKey: Sendable, Hashable {
    /// The emoji, as the server stores it (a lone emoji that has an emoji form with U+FE0F, such
    /// as ❤, with it).
    package let emoji: String

    package static let thumbsUp = PinReactionKey(known: "\u{1F44D}")
    package static let eyes = PinReactionKey(known: "\u{1F440}")
    package static let heart = PinReactionKey(known: "\u{2764}\u{FE0F}")
    package static let tada = PinReactionKey(known: "\u{1F389}")
    package static let joy = PinReactionKey(known: "\u{1F602}")

    /// the older five, in the spec's order.
    package static let allCases: [PinReactionKey] = [.thumbsUp, .eyes, .heart, .tada, .joy]

    /// The spec's limit on one emoji, in UTF-8 bytes.
    package static let maxEmojiBytes = 32

    private static let legacyKeys: [String: String] = [
        "\u{1F44D}": "thumbs_up", "\u{1F440}": "eyes", "\u{2764}\u{FE0F}": "heart", "\u{1F389}": "tada", "\u{1F602}": "joy",
    ]

    private init(known emoji: String) {
        self.emoji = emoji
    }

    /// The old key of one of the five (`thumbs_up`, …); nil for any other emoji.
    package var legacyKey: String? { Self.legacyKeys[emoji] }

    /// One of the older five.
    package var isLegacy: Bool { legacyKey != nil }

    /// What the SDK names it by (events, identifiers, the feedback's route): the old key for the
    /// five, the emoji itself for any other.
    package var rawValue: String { legacyKey ?? emoji }

    /// An old key (`thumbs_up`, …) or one emoji (`init(emoji:)`); nil for anything else.
    package init?(rawValue: String) {
        if let key = Self.allCases.first(where: { $0.legacyKey == rawValue }) {
            self = key
        } else {
            self.init(emoji: rawValue)
        }
    }

    /// One of the five's old keys only; nil for anything else.
    package static func legacy(key: String) -> PinReactionKey? {
        allCases.first { $0.legacyKey == key }
    }

    /// The reaction for `emoji` when it is exactly one emoji of at most 32 UTF-8 bytes
    /// (`validEmoji`); one of the five's emoji (❤ with or without U+FE0F, as the server takes
    /// both) is that key. Nil for text, several emoji or anything longer.
    package init?(emoji: String) {
        guard let valid = Self.validEmoji(emoji) else { return nil }
        let plain = valid.replacingOccurrences(of: "\u{FE0F}", with: "")
        if let key = Self.allCases.first(where: { $0.emoji.replacingOccurrences(of: "\u{FE0F}", with: "") == plain }) {
            self = key
        } else {
            self.emoji = valid
        }
    }

    /// `text` as a reaction's emoji, or nil: one grapheme, at most 32 UTF-8 bytes, no control
    /// characters or spaces, and an emoji (an emoji-presentation scalar, a keycap, U+FE0F after an
    /// emoji, or a non-ASCII emoji with a text default, which then gets U+FE0F as the server does).
    package static func validEmoji(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= maxEmojiBytes, text.count == 1,
              let first = text.unicodeScalars.first else { return nil }
        let scalars = text.unicodeScalars
        guard !scalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.isWhitespace })
        else { return nil }
        let presentation = scalars.contains { $0.properties.isEmojiPresentation }
        let selected = first.properties.isEmoji && scalars.contains { $0 == "\u{FE0F}" || $0 == "\u{20E3}" }
        let textDefault = first.properties.isEmoji && first.value > 0x7F
        guard presentation || selected || textDefault else { return nil }
        if scalars.count == 1, !first.properties.isEmojiPresentation {
            let selectedForm = text + "\u{FE0F}"
            return selectedForm.utf8.count <= maxEmojiBytes ? selectedForm : nil
        }
        return text
    }
}

/// One reaction's count on a comment, and whether the caller gave it.
package struct PinReaction: Sendable, Equatable {
    package var key: PinReactionKey
    package var count: Int
    package var reacted: Bool

    package init(key: PinReactionKey, count: Int = 0, reacted: Bool = false) {
        self.key = key
        self.count = count
        self.reacted = reacted
    }

    package var emoji: String { key.emoji }
}

/// `PUT` and `DELETE /v1/sdk/feedback/{id}/reactions/{reaction}`'s answer (`SdkReactionState`).
package struct ReactionState: Sendable, Equatable {
    package var reactions: [PinReaction]
    package var upvotes: Int
    package var upvoted: Bool

    package init(reactions: [PinReaction], upvotes: Int, upvoted: Bool) {
        self.reactions = reactions
        self.upvotes = upvotes
        self.upvoted = upvoted
    }
}

/// `PUT` and `DELETE /v1/sdk/feedback/{id}/replies/{replyId}/reactions/{reaction}`'s answer
/// (`SdkReplyReactionState`): the reply's reactions now.
package struct ReplyReactionState: Sendable, Equatable {
    package var reactions: [PinReaction]

    package init(reactions: [PinReaction]) {
        self.reactions = reactions
    }
}

/// An image on the caller's own comment or reply (`SdkImage`): an expiring link on the API's own
/// host, loaded with no headers.
package struct PinImage: Sendable, Equatable, Identifiable {
    package var id: String
    package var url: URL
    package var width: Int
    package var height: Int

    package init(id: String, url: URL, width: Int, height: Int) {
        self.id = id
        self.url = url
        self.width = width
        self.height = height
    }
}
