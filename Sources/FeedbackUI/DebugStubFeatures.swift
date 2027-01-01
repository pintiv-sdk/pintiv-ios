#if DEBUG
import FeedbackNetwork
import Foundation

/// The similar and My feedback routes, answered in memory for the debug stub (`features=…`): similar feedback, My
/// feedback with its threads, read state and the similar items' upvotes. Fixtures only; bounded.
/// Nothing leaves the device.
final class StubFeatures: @unchecked Sendable {
    private let lock = NSLock()
    private var upvoted: Set<String> = []
    /// The top similar item is served as the screen's fixture pin 2 (so "Upvoted instead" can
    /// show that pin's halo): its served ID → the fixture's. Bounded by the screens asked about.
    private var servedAs: [String: String] = [:]
    private var seen: Set<String> = []
    private let similarFails: Bool
    private let myFeedbackOff: Bool
    private let myFeedbackExtras: Bool
    private let currentVersion: String
    /// What the person archived (shared with the pins stub, which leaves those pins out).
    let archive: StubArchive
    /// `myFeedbackEmpty=1`: nothing sent yet (both lists empty), for My feedback's empty state.
    var myFeedbackEmpty = false

    init(similarFails: Bool, myFeedbackOff: Bool, myFeedbackExtras: Bool = false, archive: StubArchive = StubArchive(),
         currentVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0") {
        self.similarFails = similarFails
        self.myFeedbackOff = myFeedbackOff
        self.myFeedbackExtras = myFeedbackExtras
        self.archive = archive
        self.currentVersion = currentVersion.isEmpty ? "1.0" : String(currentVersion.prefix(64))
    }

    /// Whether this stub answers `request` (the pins stub answers the rest of `/v1/sdk/feedback/…`).
    static func handles(_ request: APIRequest) -> Bool {
        if request.path == "/v1/sdk/similar" || request.path.hasPrefix("/v1/sdk/me/feedback") { return true }
        let parts = request.path.split(separator: "/").map(String.init)
        return parts.count == 5 && parts[2] == "feedback" && (parts[3].hasPrefix("sim_") || parts[3].hasPrefix("mine_"))
    }

    static let similarFixtures: [(id: String, preview: String, statusId: String?, upvotes: Int)] = [
        ("sim_1", "The countdown numbers are too small to read mid-exercise", "planned", 12),
        ("sim_2", "Hard to see the timer in dark mode", "open", 4),
        ("sim_3", "Timer text blends into the card", nil, 2),
    ]

    /// My feedback's fixtures, newest first: a new team reply, an open item, a fix in a later
    /// version than the running one ("Update the app to get it") and a fix in this version. By
    /// default each item is exactly the spec's `SdkMyFeedbackItem` (`teamReplies` a count, no
    /// other keys). With `myFeedbackExtras=1`, the sheet's optional fields the spec doesn't define
    /// (`newReplyCount`, `upvoteCount`, `fixedAt`, and on the first three a `thumbnailUrl` the stub
    /// draws in memory, `DebugThumbnails`) are added and `teamReplies` is the list. The thread
    /// route reads `replies`.
    private var mineFixtures: [(item: [String: Any], extras: [String: Any], replies: [[String: Any]])] {
        let later = Self.laterVersion(than: currentVersion)
        let now = Date()
        func date(_ daysAgo: Double) -> String { Self.dates.string(from: now.addingTimeInterval(-daysAgo * 86_400)) }
        func thumbnail(_ id: String) -> String { "https://\(DebugThumbnails.host)/\(id).jpg" }
        let firstNew = !isSeen("mine_1")
        return [
            (["id": "mine_1", "preview": "Smooth pursuits starts before the countdown finishes.", "statusId": "planned",
              "shippedVersion": NSNull(), "hasNewReply": firstNew, "createdAt": date(2)],
             ["newReplyCount": firstNew ? 1 : 0, "upvoteCount": 3, "thumbnailUrl": thumbnail("mine_1")],
             [["id": "r1", "author": "team", "text": "Good catch, fixing it in the next update.", "createdAt": date(0.5)]]),
            (["id": "mine_2", "preview": "Add a weekly progress summary.", "statusId": "open",
              "shippedVersion": NSNull(), "hasNewReply": false, "createdAt": date(8)],
             ["upvoteCount": 18, "thumbnailUrl": thumbnail("mine_2")], []),
            (["id": "mine_3", "preview": "The timer digits blur during saccades.", "statusId": "fixed",
              "shippedVersion": later, "hasNewReply": false, "createdAt": date(12)],
             ["fixedAt": date(9), "thumbnailUrl": thumbnail("mine_3")],
             [["id": "r2", "author": "team", "text": "Sharper digits are in \(later).", "createdAt": date(9)]]),
            (["id": "mine_4", "preview": "Sound cue plays twice at the end of a round", "statusId": "fixed",
              "shippedVersion": currentVersion, "hasNewReply": false, "createdAt": date(14)],
             ["upvoteCount": 2], []),
        ]
    }

    /// `GET /v1/sdk/me/feedback`'s body: the spec's shape, or with the extras.
    func myFeedbackBody() -> [String: Any] {
        let items = mineFixtures.map { fixture -> [String: Any] in
            var item = fixture.item
            if myFeedbackExtras {
                item.merge(fixture.extras) { _, extra in extra }
                item["teamReplies"] = fixture.replies
            } else {
                item["teamReplies"] = fixture.replies.count
            }
            return item
        }
        return ["items": items]
    }

    func answer(_ request: APIRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "/").map(String.init)
        switch (request.method, request.path) {
        case (.post, "/v1/sdk/similar"):
            if similarFails { return Self.status(429, "rate_limited") }
            let screen = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["screen"] as? String
            let items = Self.similarFixtures.enumerated().map { index, item -> [String: Any] in
                var id = item.id
                if index == 0, let screen {
                    id = StubPins.fixtureId(screen: screen, index: 2)
                    lock.pintivLocked { if servedAs.count < 64 { servedAs[id] = item.id } }
                }
                let on = lock.pintivLocked { upvoted.contains(id) }
                return ["id": id, "preview": item.preview, "statusId": item.statusId ?? NSNull(),
                        "upvotes": item.upvotes + (on ? 1 : 0), "upvoted": on]
            }
            return Self.ok(["items": items])
        case (.get, "/v1/sdk/me/feedback"):
            if myFeedbackOff { return StubPins.featureOff }
            if myFeedbackEmpty { return Self.ok(["items": [Any]()]) }
            if request.query.contains(where: { $0.name == "archived" && $0.value == "true" }) {
                return Self.ok(["items": archive.archivedItemsJSON()])
            }
            return Self.ok(myFeedbackBody())
        default:
            break
        }
        if request.method == .post, parts.count == 6, parts[2] == "me", parts[5] == "seen" {
            if myFeedbackOff { return StubPins.featureOff }
            lock.pintivLocked { _ = seen.insert(parts[4]) }
            return HTTPResponse(status: 204, headers: [:], body: Data())
        }
        guard parts.count == 5, parts[2] == "feedback" else { return Self.status(404, "not_found") }
        let id = parts[3]
        switch (request.method, parts[4]) {
        case (.put, "upvote"), (.delete, "upvote"):
            let fixtureId = lock.pintivLocked { servedAs[id] } ?? id
            guard let base = Self.similarFixtures.first(where: { $0.id == fixtureId }) else { return Self.status(404, "not_found") }
            let on = request.method == .put
            lock.pintivLocked { if on { upvoted.insert(id) } else { upvoted.remove(id) } }
            return Self.ok(["upvotes": base.upvotes + (on ? 1 : 0), "upvoted": on])
        case (.get, "thread"):
            guard let fixture = mineFixtures.first(where: { $0.item["id"] as? String == id }) else {
                return Self.status(404, "not_found")
            }
            let item = fixture.item
            return Self.ok([
                "id": id, "author": "you", "comment": item["preview"] ?? "", "statusId": item["statusId"] ?? NSNull(),
                "type": "problem", "version": currentVersion, "createdAt": item["createdAt"] ?? NSNull(),
                "upvotes": 1, "upvoted": false, "replies": fixture.replies,
            ])
        default:
            return Self.status(404, "not_found")
        }
    }

    private func isSeen(_ id: String) -> Bool { lock.pintivLocked { seen.contains(id) } }

    /// A version after `version` (its last number plus one), for the "update the app" fixture.
    static func laterVersion(than version: String) -> String {
        var numbers = version.split(separator: ".").map { Int($0) ?? 0 }
        if numbers.isEmpty { numbers = [1, 0] }
        numbers[numbers.count - 1] += 1
        return numbers.map(String.init).joined(separator: ".")
    }

    private static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func ok(_ object: [String: Any]) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: body)
    }

    private static func status(_ status: Int, _ code: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json"],
                     body: Data(#"{"error":{"code":"\#(code)","message":"stub"}}"#.utf8))
    }
}
/// The person's own archive (`POST` and `DELETE /v1/sdk/me/feedback/{id}/archive`, and
/// `GET /v1/sdk/me/feedback?archived=true`), in memory for the debug stub: two archived fixtures
/// to start with, kept 90 days on the list (a paid plan's), plus what's archived during the run
/// (the pins stub leaves those pins out). Bounded. Nothing leaves the device.
final class StubArchive: @unchecked Sendable {
    struct Entry {
        var id: String
        var preview: String
        var createdAt: Date
        var archivedAt: Date
    }

    static let keptDays: Double = 90
    static let maxEntries = 50
    private let lock = NSLock()
    private var entries: [Entry]
    private var froms: [String] = []
    /// Previews of feedback that can be archived (the pins stub's own pins), by ID.
    var preview: (String) -> String? = { _ in nil }

    init(now: Date = Date()) {
        let day: TimeInterval = 86_400
        entries = [
            Entry(id: "archived_2", preview: "The total doesn't include my coupon. It shows the full price even though the code was accepted.",
                  createdAt: now.addingTimeInterval(-20 * day), archivedAt: now.addingTimeInterval(-9 * day)),
            Entry(id: "archived_1", preview: "The payment sheet closes before I can confirm the order.",
                  createdAt: now.addingTimeInterval(-30 * day), archivedAt: now.addingTimeInterval(-18 * day)),
        ]
    }

    /// `/v1/sdk/me/feedback/{id}/archive`.
    static func handles(_ request: APIRequest) -> Bool {
        let parts = request.path.split(separator: "/")
        return parts.count == 6 && parts[2] == "me" && parts[3] == "feedback" && parts[5] == "archive"
            && (request.method == .post || request.method == .delete)
    }

    /// The archive routes' `from` values the server knows.
    static let sources: Set<String> = ["menu", "my_feedback", "toast"]

    /// Each archive or restore request's `from`, oldest first, as the server would count it
    /// (`other` for one it doesn't know). The last 50.
    var receivedFroms: [String] { lock.pintivLocked { froms } }

    func isArchived(_ id: String) -> Bool { lock.pintivLocked { entries.contains { $0.id == id } } }

    /// `204`, or `404` for an ID the stub doesn't know as the person's own.
    func answer(_ request: APIRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count == 6 else { return Self.notFound }
        let id = parts[4]
        let known = preview(id)
        // `from` as the server takes it: `menu`, `my_feedback` or `toast`, anything else counted
        // as `other`, never refused.
        let from = request.query.first { $0.name == "from" }?.value
        let source = from.flatMap { Self.sources.contains($0) ? $0 : nil } ?? "other"
        let done: Bool = lock.pintivLocked {
            froms.append(source)
            if froms.count > Self.maxEntries { froms.removeFirst(froms.count - Self.maxEntries) }
            if request.method == .delete {
                guard entries.contains(where: { $0.id == id }) || known != nil else { return false }
                entries.removeAll { $0.id == id }
                return true
            }
            guard let known else { return entries.contains { $0.id == id } }
            if !entries.contains(where: { $0.id == id }) {
                entries.insert(Entry(id: id, preview: known, createdAt: Date(), archivedAt: Date()), at: 0)
                if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
            }
            return true
        }
        return done ? HTTPResponse(status: 204, headers: [:], body: Data()) : Self.notFound
    }

    /// The archived list's items, newest archived first, in the spec's item shape plus
    /// `archivedAt` and `listUntil`.
    func archivedItemsJSON() -> [[String: Any]] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return lock.pintivLocked { entries }.sorted { $0.archivedAt > $1.archivedAt }.map { entry in
            ["id": entry.id, "preview": entry.preview, "statusId": "open", "shippedVersion": NSNull(),
             "teamReplies": 0, "hasNewReply": false, "createdAt": formatter.string(from: entry.createdAt),
             "archivedAt": formatter.string(from: entry.archivedAt),
             "listUntil": formatter.string(from: entry.archivedAt.addingTimeInterval(Self.keptDays * 86_400)),
             // The person's own screenshot, as the server links it (drawn by `DebugThumbnails`).
             "thumbnailUrl": "https://\(DebugThumbnails.host)/\(entry.id).jpg"]
        }
    }

    private static let notFound = HTTPResponse(status: 404, headers: ["Content-Type": "application/json"],
                                               body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8))
}
#endif
