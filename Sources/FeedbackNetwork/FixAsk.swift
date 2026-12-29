import Foundation

// "Is this fixed for you?": when a person accepts a fix,
// the report's sender gets one ask. The server decides when one is due and serves it with the
// config (`fixAsk`); the SDK holds it until it can show it (never in pin mode, never in a
// session's first `minSessionSeconds`), says when it showed it (`POST /v1/sdk/fix-asks/{id}/shown`)
// and sends the answer (`POST /v1/sdk/fix-asks/{id}/answer`). An answer that can't go now waits
// on the device, like a report, and goes later.

/// `GET /v1/sdk/config`'s `fixAsk` (`SdkFixAsk`): one of the caller's own reports whose fix
/// shipped in the version they run (or an earlier one). Memory only: never written to disk, never
/// logged. A class (immutable), so the config and the offers that carry it copy one reference.
package final class FixAsk: Sendable, Equatable {
    package let id: String
    package let reportId: String
    /// The start of the person's own comment (at most `maxCommentLength` characters).
    package let comment: String
    /// The version the fix shipped in (`shippedInVersion`).
    package let shippedInVersion: String
    /// 1, or 2 after a Not now (the last ask).
    package let askNumber: Int
    /// `rules.skipInPinMode`: never shown in pin mode (true unless the server says otherwise).
    package let skipInPinMode: Bool
    /// `rules.minSessionSeconds`: never shown in a session's first seconds.
    package let minSessionSeconds: Int
    // The report's details (newer servers). Each is nil when the server left it out (then My
    // feedback is read for it), `.some(nil)` when it sent null (nothing to show), else the value. A
    // malformed value counts as left out.
    /// `reportedAt`: when the report was sent.
    package let reportedAt: Date??
    /// `reportedVersion`: the app version it came from.
    package let reportedVersion: String??
    /// `screenName`: its screen.
    package let screenName: String??
    /// `thumbnail`: its screenshot, small.
    package let thumbnail: FixAskThumbnail??

    package static let maxCommentLength = 140
    package static let maxVersionLength = 64
    /// The longest wait at a session's start the SDK takes from the server.
    package static let maxMinSessionSeconds = 600
    /// The wait when the server sends none (the spec's value).
    package static let defaultMinSessionSeconds = 5

    package init(id: String, reportId: String, comment: String, shippedInVersion: String, askNumber: Int = 1,
                 skipInPinMode: Bool = true, minSessionSeconds: Int = FixAsk.defaultMinSessionSeconds,
                 reportedAt: Date?? = nil, reportedVersion: String?? = nil, screenName: String?? = nil,
                 thumbnail: FixAskThumbnail?? = nil) {
        self.reportedAt = reportedAt
        self.reportedVersion = reportedVersion
        self.screenName = screenName
        self.thumbnail = thumbnail
        self.id = id
        self.reportId = reportId
        self.comment = comment
        self.shippedInVersion = shippedInVersion
        self.askNumber = askNumber
        self.skipInPinMode = skipInPinMode
        self.minSessionSeconds = minSessionSeconds
    }

    /// A report detail: nil when absent or malformed, `.some(nil)` for null, else the value.
    private static func field<T>(_ object: [String: Any], _ key: String, _ read: (Any) -> T?) -> T?? {
        guard let value = object[key] else { return nil }
        if value is NSNull { return .some(nil) }
        return read(value).map { .some($0) } ?? nil
    }

    /// The ask, when `value` is one the SDK can show: IDs that can sit in a path, a version of 1
    /// to 64 characters, `askNumber` 1 or 2. The comment is cut to 140 characters (empty is
    /// allowed: the card then shows no quote); `rules` is read leniently (a pin mode rule that
    /// isn't `false` keeps the ask out of pin mode, and the wait is 0 to 600 seconds, 5 when
    /// absent). Nil for anything else.
    @_optimize(size) package static func parse(_ value: Any?) -> FixAsk? {
        guard let object = value as? [String: Any],
              let id = (object["id"] as? String).flatMap(APIRequests.validFeedbackId),
              let reportId = (object["reportId"] as? String).flatMap(APIRequests.validFeedbackId),
              let version = PinsJSON.text(object["shippedInVersion"], max: maxVersionLength), !version.isEmpty,
              let number = PinsJSON.integer(object["askNumber"], in: 0...3), (1...2).contains(number) else { return nil }
        let comment = PinsJSON.text(object["comment"], max: maxCommentLength) ?? ""
        let rules = object["rules"] as? [String: Any]
        let skip = PinsJSON.bool(rules?["skipInPinMode"]) ?? true
        let seconds = (rules?["minSessionSeconds"] as? NSNumber).map { number -> Int in
            let raw = number.doubleValue
            guard raw.isFinite else { return defaultMinSessionSeconds }
            return Int(min(Double(maxMinSessionSeconds), max(0, raw.rounded(.up))))
        } ?? defaultMinSessionSeconds
        return FixAsk(id: id, reportId: reportId, comment: comment, shippedInVersion: version, askNumber: number,
                      skipInPinMode: skip, minSessionSeconds: seconds,
                      reportedAt: field(object, "reportedAt") { PinsJSON.date($0) },
                      reportedVersion: field(object, "reportedVersion") {
                          PinsJSON.text($0, max: maxVersionLength).flatMap { $0.isEmpty ? nil : $0 }
                      },
                      screenName: field(object, "screenName") { PinsJSON.text($0, max: 200).flatMap { $0.isEmpty ? nil : $0 } },
                      thumbnail: field(object, "thumbnail") { FixAskThumbnail.parse($0, askId: id) })
    }

    /// The same ask: its ID and which ask it is (the server's details for it come with them).
    package static func == (lhs: FixAsk, rhs: FixAsk) -> Bool {
        lhs === rhs || (lhs.id == rhs.id && lhs.askNumber == rhs.askNumber)
    }
}

/// `fixAsk.thumbnail` (`SdkFixAskThumbnail`): a signed link to this ask's own thumbnail route,
/// the size it's served at, and when the link expires. Memory only; never logged.
package struct FixAskThumbnail: Sendable, Equatable {
    package var url: URL
    package var width: Int
    package var height: Int
    package var expiresAt: Date

    package init(url: URL, width: Int, height: Int, expiresAt: Date) {
        self.url = url
        self.width = width
        self.height = height
        self.expiresAt = expiresAt
    }

    /// The thumbnail, when its link is an `https` (or the debug stub's) link to this ask's own
    /// thumbnail route with no user info, its size 1 to 4,096 pixels a side and its expiry a date;
    /// nil for anything else. (Its host is checked against the API's where it loads.)
    @_optimize(size) static func parse(_ value: Any, askId: String) -> FixAskThumbnail? {
        guard let object = value as? [String: Any], let text = object["url"] as? String, text.utf8.count <= 2048,
              let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              url.path.lowercased().hasSuffix("/v1/sdk/fix-asks/\(askId.lowercased())/thumbnail"),
              let width = PinsJSON.integer(object["width"], in: 0...4097), (1...4096).contains(width),
              let height = PinsJSON.integer(object["height"], in: 0...4097), (1...4096).contains(height),
              let expiresAt = PinsJSON.date(object["expiresAt"]) else { return nil }
        return FixAskThumbnail(url: url, width: width, height: height, expiresAt: expiresAt)
    }
}

/// The person's answer (`SdkFixAskAnswerRequest.answer`).
package enum FixAskAnswer: String, Sendable {
    case fixed
    case stillHappening = "still_happening"
    case notNow = "not_now"
}

extension APIRequests {
    /// The longest text a "Still happening" carries (the spec's `maxLength`).
    package static let maxFixAnswerTextLength = 1000

    /// The answer's headers: the pins routes' (the key, the install, `X-Pintiv-Build`, the
    /// identity token and the session, as My feedback identifies the person) and the running app's
    /// version, `X-Pintiv-App-Version` (the fix card says which version they answered on).
    @inline(never)
    @_optimize(size) static func fixAskHeaders(_ credentials: RequestCredentials, app: AppBuild?) -> [String: String] {
        var headers = pinsHeaders(credentials)
        if let app { headers[AppBuild.versionHeader] = app.version }
        return headers
    }

    /// `POST /v1/sdk/fix-asks/{id}/shown` (no body; nil for an ID that can't sit in a path).
    @_optimize(size) package static func fixAskShown(_ credentials: RequestCredentials, askId: String) -> APIRequest? {
        guard let id = validFeedbackId(askId) else { return nil }
        return APIRequest(operationId: "showSdkFixAsk", method: .post, path: "/v1/sdk/fix-asks/\(id)/shown",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }

    /// `POST /v1/sdk/fix-asks/{id}/answer`: JSON `{ answer, text? }`, or, with an image (a
    /// `still_happening` only), `multipart/form-data` with `answer`, `text` and `image`. The text
    /// is trimmed and goes only when something is left, cut to 1,000 UTF-16 code units; text and image go
    /// with `still_happening` only (dropped otherwise, as the server would refuse them). Nil for a
    /// bad ID, or an image that isn't a JPEG or PNG. `idempotencyKey`: the answer's own key, the
    /// same on each retry of it (left out when it isn't one the API takes).
    package static func fixAskAnswer(_ credentials: RequestCredentials, askId: String, answer: FixAskAnswer,
                                     text: String? = nil, image: Data? = nil, app: AppBuild? = .current,
                                     idempotencyKey: String? = nil,
                                     boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        guard let id = validFeedbackId(askId) else { return nil }
        var headers = fixAskHeaders(credentials, app: app)
        // The same key on every try of one answer: the server makes it once.
        if let key = idempotencyKey.flatMap(validIdempotencyKey) { headers["Idempotency-Key"] = key }
        let still = answer == .stillHappening
        let trimmed = still ? fixAnswerText(text) : nil
        let body: Data
        if still, let image {
            guard let type = ImageSignature.screenshotType(of: image) else { return nil }
            var parts = [Multipart.Part(name: "answer", fileName: nil, contentType: "text/plain",
                                        data: Data(answer.rawValue.utf8))]
            if let trimmed {
                parts.append(Multipart.Part(name: "text", fileName: nil, contentType: "text/plain", data: Data(trimmed.utf8)))
            }
            parts.append(Multipart.Part(name: "image", fileName: ImageSignature.fileName("screen", contentType: type),
                                        contentType: type, data: image))
            headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
            body = Multipart.body(parts, boundary: boundary)
        } else {
            var object = ["answer": answer.rawValue]
            if let trimmed { object["text"] = trimmed }
            guard let json = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
            headers["Content-Type"] = jsonType
            body = json
        }
        return APIRequest(operationId: "answerSdkFixAsk", method: .post, path: "/v1/sdk/fix-asks/\(id)/answer",
                          headers: headers, body: body, base: credentials.base)
    }

    /// The answer's text as sent: trimmed, without control characters other than line breaks,
    /// cut to `maxFixAnswerTextLength` UTF-16 code units (the server counts JavaScript string
    /// length); nil when nothing is left.
    @_optimize(size) package static func fixAnswerText(_ text: String?) -> String? {
        guard let text else { return nil }
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0 == "\n" || !CharacterSet.controlCharacters.contains($0)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else { return nil }
        guard kept.utf16.count > maxFixAnswerTextLength else { return kept }
        let cut = cutToUTF16(kept, maxFixAnswerTextLength).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }

    /// `text` cut to at most `limit` UTF-16 code units (what the server's length counts), on a
    /// character boundary.
    @_optimize(size) package static func cutToUTF16(_ text: String, _ limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var count = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text.index(after: index)
            let length = text.utf16.distance(from: index, to: next)
            if count + length > limit { break }
            count += length
            end = next
        }
        return String(text[..<end])
    }
}

/// Whether this install has sent feedback (kept across launches, in the app's defaults: one flag,
/// nothing about the feedback). The SDK asks for a due "Is this fixed for you?" in the background
/// only when it has, or the app identified a person or a pintiv session is kept: an install that
/// never sent anything makes no request for it.
package final class FixAskReporterMarker: @unchecked Sendable {
    static let key = "pintivSentFeedback"
    private let defaults: UserDefaults

    @_optimize(size) package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    package var hasSent: Bool { defaults.bool(forKey: Self.key) }

    @_optimize(size) package func markSent() {
        guard !hasSent else { return }
        defaults.set(true, forKey: Self.key)
    }

    @_optimize(size) package func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
