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

/// Where a pin points, recorded at drop (§13): what it sits on, where within it, and the nearest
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

/// `since`, from the filters' "When".
package enum PinsSince: String, Sendable, Equatable, CaseIterable {
    case last7Days = "7d"
    case last30Days = "30d"
    case allTime = "all"
}

/// `GET /v1/sdk/pins`'s query.
package struct PinsQuery: Sendable, Equatable {
    /// The `setScreen` name the pins were left on.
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
    /// The start of the comment.
    package var preview: String
    package var anchor: PinAnchor?

    package init(id: String, number: Int, x: Double, y: Double, statusId: String? = nil, type: FeedbackType? = nil,
                 version: String? = nil, upvotes: Int = 0, replies: Int = 0, mine: Bool = false, upvoted: Bool = false,
                 preview: String = "", anchor: PinAnchor? = nil) {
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
    /// Any other app user ("A tester" on the comment, "Another tester" on a reply).
    case tester
    /// The app's team.
    case team
}

/// A reply in a thread.
package struct PinReply: Sendable, Equatable, Identifiable {
    package var id: String
    package var author: PinAuthor
    package var text: String
    package var createdAt: Date?

    package init(id: String, author: PinAuthor, text: String, createdAt: Date? = nil) {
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
    package var comment: String
    package var statusId: String?
    package var type: FeedbackType?
    package var version: String?
    package var createdAt: Date?
    package var upvotes: Int
    package var upvoted: Bool
    package var replies: [PinReply]

    package static let maxReplies = 100
    package static let maxReplyLength = 2000

    package init(id: String, author: PinAuthor, comment: String, statusId: String? = nil, type: FeedbackType? = nil,
                 version: String? = nil, createdAt: Date? = nil, upvotes: Int = 0, upvoted: Bool = false,
                 replies: [PinReply] = []) {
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
