#if DEBUG
import FeedbackNetwork
import Foundation

/// The similar and My feedback routes, answered in memory for the debug stub (`features=…`): similar feedback, My
/// feedback with its threads, read state and the similar items' upvotes. Fixtures only; bounded.
/// Nothing leaves the device.
final class StubFeatures: @unchecked Sendable {
    private let lock = NSLock()
    private var upvoted: Set<String> = []
    private var seen: Set<String> = []
    private let similarFails: Bool
    private let myFeedbackOff: Bool
    private let myFeedbackExtras: Bool
    private let currentVersion: String

    init(similarFails: Bool, myFeedbackOff: Bool, myFeedbackExtras: Bool = false,
         currentVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0") {
        self.similarFails = similarFails
        self.myFeedbackOff = myFeedbackOff
        self.myFeedbackExtras = myFeedbackExtras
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
            let items = Self.similarFixtures.map { item -> [String: Any] in
                let on = lock.pintivLocked { upvoted.contains(item.id) }
                return ["id": item.id, "preview": item.preview, "statusId": item.statusId ?? NSNull(),
                        "upvotes": item.upvotes + (on ? 1 : 0), "upvoted": on]
            }
            return Self.ok(["items": items])
        case (.get, "/v1/sdk/me/feedback"):
            if myFeedbackOff { return StubPins.featureOff }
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
            guard let base = Self.similarFixtures.first(where: { $0.id == id }) else { return Self.status(404, "not_found") }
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
#endif
