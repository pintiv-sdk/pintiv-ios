import Foundation

// Similar feedback (`POST /v1/sdk/similar`) and My feedback (`GET /v1/sdk/me/feedback`,
// `POST /v1/sdk/me/feedback/{id}/seen`): their requests and their lenient, bounded parsing. A
// malformed item is dropped, never an error; every list and string is capped.

/// One of `POST /v1/sdk/similar`'s items: feedback on this screen that sounds like the draft.
package struct SimilarItem: Sendable, Equatable, Identifiable {
    package var id: String
    package var preview: String
    /// Nil when the server sends `null` (or an ID that isn't valid).
    package var statusId: String?
    package var upvotes: Int
    package var upvoted: Bool

    /// The most items shown (and kept from an answer).
    package static let maxItems = 3

    package init(id: String, preview: String, statusId: String?, upvotes: Int, upvoted: Bool) {
        self.id = id
        self.preview = preview
        self.statusId = statusId
        self.upvotes = upvotes
        self.upvoted = upvoted
    }

    /// One item; nil when its ID is missing or can't sit in a path.
    package static func parse(_ value: Any?) -> SimilarItem? {
        guard let object = value as? [String: Any],
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId) else { return nil }
        return SimilarItem(id: id, preview: PinsJSON.text(object["preview"], max: PinSummary.maxPreviewLength) ?? "",
                           statusId: PinsJSON.string(object["statusId"], max: PinStatus.maxIdLength),
                           upvotes: PinsJSON.integer(object["upvotes"], in: 0...PinSummary.maxCount) ?? 0,
                           upvoted: PinsJSON.bool(object["upvoted"]) ?? false)
    }

    /// `{ items: [...] }`; nil when it isn't an object with an `items` list. Bad items and repeated
    /// IDs are dropped; at most `maxItems` kept.
    package static func parseList(_ data: Data) -> [SimilarItem]? {
        guard let object = PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes),
              let list = object["items"] as? [Any] else { return nil }
        var seen = Set<String>()
        var items: [SimilarItem] = []
        for value in list.prefix(maxItems * 10) {
            guard let item = parse(value), !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            items.append(item)
            if items.count == maxItems { break }
        }
        return items
    }
}

/// One of `GET /v1/sdk/me/feedback`'s items: feedback this person left.
package struct MyFeedbackItem: Sendable, Equatable, Identifiable {
    package var id: String
    package var preview: String
    package var statusId: String?
    /// The version a fix shipped in (`Fixed in {shippedVersion}`); nil when none.
    package var shippedVersion: String?
    /// The team's replies, when the server sends them as a list (oldest first, at most
    /// `maxReplies`).
    package var teamReplies: [PinReply]
    /// How many replies the team left: the list's length, or the count when the server sends a
    /// number.
    package var teamReplyCount: Int
    package var hasNewReply: Bool
    package var createdAt: Date?
    /// Optional fields the server sends (or is about to send) beside `thumbnailUrl`; each one is
    /// read when present, else absent. How many of the team's replies are new (`newReplyCount`);
    /// nil when absent (then the pill and the row fall back to `hasNewReply`).
    package var newReplyCount: Int?
    /// Its upvotes (`upvoteCount`); 0 when absent.
    package var upvotes: Int
    /// When the fix shipped (`fixedAt`); nil when absent (then the row shows no fix date).
    package var shippedAt: Date?
    /// The person's own screenshot's thumbnail (`thumbnailUrl`): `https` on the API's own host
    /// only, else nil.
    package var thumbnailURL: URL?
    /// When the person archived it (`archivedAt`): only on the archived list's items.
    package var archivedAt: Date?
    /// Until when it stays on the person's archived list (`listUntil`): only on the archived
    /// list's items.
    package var listUntil: Date?

    package static let maxItems = 100
    package static let maxReplies = 20
    /// The longest thumbnail link kept (a presigned link is a few hundred characters).
    package static let maxThumbnailURLLength = 2048

    package init(id: String, preview: String, statusId: String? = nil, shippedVersion: String? = nil,
                 teamReplies: [PinReply] = [], teamReplyCount: Int? = nil, hasNewReply: Bool = false,
                 createdAt: Date? = nil, newReplyCount: Int? = nil, upvotes: Int = 0, shippedAt: Date? = nil,
                 thumbnailURL: URL? = nil, archivedAt: Date? = nil, listUntil: Date? = nil) {
        self.archivedAt = archivedAt
        self.listUntil = listUntil
        self.id = id
        self.preview = preview
        self.statusId = statusId
        self.shippedVersion = shippedVersion
        self.teamReplies = teamReplies
        self.teamReplyCount = teamReplyCount ?? teamReplies.count
        self.hasNewReply = hasNewReply
        self.createdAt = createdAt
        self.newReplyCount = newReplyCount
        self.upvotes = upvotes
        self.shippedAt = shippedAt
        self.thumbnailURL = thumbnailURL
    }

    /// A thumbnail link the SDK loads: an absolute `https` URL whose host is one of `hosts` (the
    /// API's own host; nothing else), at most `maxThumbnailURLLength` characters. Anything else is nil.
    package static func thumbnailURL(_ value: Any?, hosts: Set<String>) -> URL? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= maxThumbnailURLLength,
              let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              hosts.contains(where: { $0.lowercased() == host }) else { return nil }
        return url
    }

    /// One item; nil when its ID is missing or can't sit in a path. `teamReplies` may be a list
    /// of replies (or of plain texts) or a count.
    package static func parse(_ value: Any?, thumbnailHosts: Set<String> = []) -> MyFeedbackItem? {
        guard let object = value as? [String: Any],
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId) else { return nil }
        var replies: [PinReply] = []
        var count: Int?
        if let list = object["teamReplies"] as? [Any] {
            for (index, entry) in list.enumerated() {
                if let reply = PinReply.parse(entry) {
                    replies.append(PinReply(id: reply.id, author: .team, text: reply.text, createdAt: reply.createdAt))
                } else if let text = PinsJSON.text(entry, max: PinThread.maxReplyLength), !text.isEmpty {
                    replies.append(PinReply(id: "\(id)-\(index)", author: .team, text: text))
                }
            }
            count = replies.count
            replies = Array(replies.suffix(maxReplies))
        } else {
            count = PinsJSON.integer(object["teamReplies"], in: 0...PinSummary.maxCount)
        }
        return MyFeedbackItem(id: id, preview: PinsJSON.text(object["preview"], max: PinSummary.maxPreviewLength) ?? "",
                              statusId: PinsJSON.string(object["statusId"], max: PinStatus.maxIdLength),
                              shippedVersion: PinsJSON.string(object["shippedVersion"], max: PinSummary.maxVersionLength),
                              teamReplies: replies, teamReplyCount: count ?? 0,
                              hasNewReply: PinsJSON.bool(object["hasNewReply"]) ?? false,
                              createdAt: PinsJSON.date(object["createdAt"]),
                              newReplyCount: PinsJSON.integer(object["newReplyCount"], in: 0...PinSummary.maxCount),
                              upvotes: PinsJSON.integer(object["upvoteCount"], in: 0...PinSummary.maxCount) ?? 0,
                              shippedAt: PinsJSON.date(object["fixedAt"]),
                              thumbnailURL: thumbnailURL(object["thumbnailUrl"], hosts: thumbnailHosts),
                              archivedAt: PinsJSON.date(object["archivedAt"]), listUntil: PinsJSON.date(object["listUntil"]))
    }

    /// `{ items: [...] }`, newest first (sorted again by `createdAt` when every item has one;
    /// `archived`: the archived list, newest archived first, by `archivedAt`);
    /// nil when it isn't an object with an `items` list. Bad items and repeated IDs are dropped;
    /// at most `maxItems` kept. A thumbnail link is kept only on one of `thumbnailHosts`.
    package static func parseList(_ data: Data, thumbnailHosts: Set<String> = [],
                                  archived: Bool = false) -> [MyFeedbackItem]? {
        guard let object = PinsJSON.object(data, maxBytes: APIRequests.maxMyFeedbackResponseBytes),
              let list = object["items"] as? [Any] else { return nil }
        var seen = Set<String>()
        var items: [MyFeedbackItem] = []
        for value in list {
            guard let item = parse(value, thumbnailHosts: thumbnailHosts), !seen.contains(item.id) else { continue }
            // The archived list's items all carry `archivedAt`: one without it is from a server
            // that doesn't know `archived=true` (it answered with the ordinary list), so it's left out.
            if archived, item.archivedAt == nil { continue }
            seen.insert(item.id)
            items.append(item)
            if items.count == maxItems { break }
        }
        let key: (MyFeedbackItem) -> Date? = archived ? { $0.archivedAt } : { $0.createdAt }
        if items.allSatisfy({ key($0) != nil }) {
            // A stable sort: equal dates keep the server's order.
            items = items.enumerated().sorted { lhs, rhs in
                let left = key(lhs.element) ?? .distantPast, right = key(rhs.element) ?? .distantPast
                return left == right ? lhs.offset < rhs.offset : left > right
            }.map(\.element)
        }
        return items
    }
}

extension APIRequests {
    /// The largest My feedback answer read (100 items with their replies).
    package static let maxMyFeedbackResponseBytes = 1024 * 1024
    /// The most of the draft's text sent to `POST /v1/sdk/similar` (a comment's own limit).
    package static let maxSimilarTextLength = 5000

    /// `POST /v1/sdk/similar` with `{ screen, text }` (nil for an empty screen or a text that is
    /// empty once trimmed). The text is cut to `maxSimilarTextLength` code points.
    package static func similar(_ credentials: RequestCredentials, screen: String, text: String) -> APIRequest? {
        let screen = DeviceInfo.prefix(screen, scalars: SubmissionBuilder.maxScreenIdLength)
        let trimmed = DeviceInfo.prefix(text.trimmingCharacters(in: .whitespacesAndNewlines), scalars: maxSimilarTextLength)
        guard !screen.isEmpty, !trimmed.isEmpty,
              let body = try? JSONSerialization.data(withJSONObject: ["screen": screen, "text": trimmed],
                                                     options: [.sortedKeys]) else { return nil }
        var headers = pinsHeaders(credentials)
        headers["Content-Type"] = "application/json"
        return APIRequest(operationId: "findSdkSimilar", method: .post, path: "/v1/sdk/similar", headers: headers,
                          body: body, base: credentials.base)
    }

    /// `GET /v1/sdk/me/feedback`.
    package static func myFeedback(_ credentials: RequestCredentials) -> APIRequest? {
        APIRequest(operationId: "listSdkMyFeedback", method: .get, path: "/v1/sdk/me/feedback",
                   headers: pinsHeaders(credentials), body: nil, base: credentials.base,
                   maxResponseBytes: maxMyFeedbackResponseBytes)
    }

    /// `POST /v1/sdk/me/feedback/{id}/seen` (nil for an ID that can't sit in a path).
    package static func markSeen(_ credentials: RequestCredentials, feedbackId: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        return APIRequest(operationId: "markSdkFeedbackSeen", method: .post, path: "/v1/sdk/me/feedback/\(id)/seen",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }
}

#if DEBUG
extension MyFeedbackItem {
    /// Debug builds only: the debug stub's in-memory thumbnail host, accepted besides the API's
    /// own while the stub network is on (set by FeedbackUI). Any thread.
    package static var debugThumbnailHost: String? {
        get { debugHostBox.value }
        set { debugHostBox.value = newValue }
    }

    private static let debugHostBox = DebugHostBox()
}

private final class DebugHostBox: @unchecked Sendable {
    private let lock = NSLock()
    private var host: String?
    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return host }
        set { lock.lock(); host = newValue; lock.unlock() }
    }
}
#endif
