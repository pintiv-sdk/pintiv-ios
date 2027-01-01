import Foundation

// Reporting someone else's feedback and hiding a person (`PUT`/`DELETE
// /v1/sdk/feedback/{id}/report`, `POST`/`GET /v1/sdk/hidden-people`, `DELETE
// /v1/sdk/hidden-people/{id}`). Requests and answers only: they go out through `PintivNetwork`'s
// pins routes (one try each, failures as values). Nothing here holds a person's ID or email: the
// server gives a hidden person's byline as the caller already saw it, and when.

/// Why someone reports a comment, as the report route takes it.
package enum ReportReason: String, Sendable, Equatable, CaseIterable {
    case spam
    case abusive
    case privateInformation = "private_information"
    case somethingElse = "something_else"
}

/// A person the caller hid: the entry's ID (for Show again), their byline and when.
package struct HiddenPerson: Sendable, Identifiable {
    package var id: String
    package var byline: PinByline
    package var hiddenAt: Date?

    package init(id: String, byline: PinByline, hiddenAt: Date?) {
        self.id = id
        self.byline = byline
        self.hiddenAt = hiddenAt
    }

    /// The server's limit on one person's hidden people, and so on the list.
    package static let maxPeople = 500

    /// One entry; nil without an ID that can sit in a path or a readable byline.
    @_optimize(size)
    package static func parse(_ value: Any?) -> HiddenPerson? {
        guard let object = value as? [String: Any],
              let id = (object["id"] as? String).flatMap(APIRequests.validFeedbackId),
              let byline = PinByline.parse(object["byline"]) else { return nil }
        return HiddenPerson(id: id, byline: byline, hiddenAt: PinsJSON.date(object["hiddenAt"]))
    }

    /// `{ people: [...] }`: the readable entries, at most `maxPeople`, in the server's order (the
    /// most recently hidden first). Nil when the answer isn't such an object.
    @_optimize(size)
    package static func parseList(_ data: Data) -> [HiddenPerson]? {
        guard let object = PinsJSON.object(data, maxBytes: 512 * 1024),
              let people = object["people"] as? [Any] else { return nil }
        var list: [HiddenPerson] = []
        // Up to `maxPeople` readable entries. The server never lists more than that (its limit,
        // `409 hidden_people_limit`), so an unreadable one is never made up for in practice.
        for value in people {
            if list.count == maxPeople { break }
            if let person = parse(value) { list.append(person) }
        }
        return list
    }
}

extension APIRequests {
    /// `PUT …/report` with `{ reason }`, or `DELETE` (Undo) when `reason` is nil: the feedback's
    /// comment (the server also takes a reply's, at `…/replies/{replyId}/report`, which the SDK
    /// doesn't offer). Nil for an ID that can't sit in a path.
    @_optimize(size)
    package static func report(_ credentials: RequestCredentials, feedbackId: String,
                               reason: ReportReason?) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        var headers = pinsHeaders(credentials)
        var body: Data?
        if let reason {
            guard let json = try? JSONSerialization.data(withJSONObject: ["reason": reason.rawValue],
                                                         options: [.sortedKeys]) else { return nil }
            body = json
            headers["Content-Type"] = jsonType
        }
        return APIRequest(operationId: reason == nil ? "deleteSdkReport" : "putSdkReport",
                          method: reason == nil ? .delete : .put, path: "/v1/sdk/feedback/\(id)/report",
                          headers: headers, body: body, base: credentials.base)
    }

    /// `POST /v1/sdk/hidden-people` with `{ feedbackId }`: hides that item's author (the server
    /// also takes a `replyId`, for a reply's author, which the SDK doesn't offer).
    @_optimize(size)
    package static func hidePerson(_ credentials: RequestCredentials, feedbackId: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId),
              let body = try? JSONSerialization.data(withJSONObject: ["feedbackId": id]) else { return nil }
        var headers = pinsHeaders(credentials)
        headers["Content-Type"] = jsonType
        return APIRequest(operationId: "createSdkHiddenPerson", method: .post, path: "/v1/sdk/hidden-people",
                          headers: headers, body: body, base: credentials.base)
    }

    /// `GET /v1/sdk/hidden-people`: the people the caller hid.
    @_optimize(size)
    package static func hiddenPeople(_ credentials: RequestCredentials) -> APIRequest? {
        APIRequest(operationId: "listSdkHiddenPeople", method: .get, path: "/v1/sdk/hidden-people",
                   headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }

    /// `DELETE /v1/sdk/hidden-people/{id}`: Show again.
    @_optimize(size)
    package static func showAgain(_ credentials: RequestCredentials, hiddenId: String) -> APIRequest? {
        guard let id = validFeedbackId(hiddenId) else { return nil }
        return APIRequest(operationId: "deleteSdkHiddenPerson", method: .delete, path: "/v1/sdk/hidden-people/\(id)",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }
}

/// Whether the server has the report and hide routes. A server older than them answers their
/// list with `404` ("No such route"); one that has them answers `200`, or `403` when the app's
/// in-app features are all off for the caller.
package enum ModerationSupport: Sendable, Equatable {
    case unknown
    case supported
    case unsupported

    /// What the list's answer says about the server.
    @_optimize(size)
    package static func from(_ result: Result<[HiddenPerson], APIFailure>) -> ModerationSupport {
        switch result {
        case .success: return .supported
        case .failure(.featureOff): return .supported
        case .failure(.unexpected(status: 404)): return .unsupported
        case .failure: return .unknown
        }
    }
}
