import Foundation

// The person's own feedback: Archive (for them only) and Restore (`POST` and `DELETE
// /v1/sdk/me/feedback/{id}/archive`), the archived list (`GET
// /v1/sdk/me/feedback?archived=true`), Edit (`PATCH /v1/sdk/feedback/{id}`) and Delete (`DELETE
// /v1/sdk/feedback/{id}` and `DELETE /v1/sdk/feedback/{id}/replies/{replyId}`), the routes the web
// SDK uses. Requests only: they go out through `PintivNetwork`'s pins routes (one try each,
// failures as values).

/// The person's comment after an edit (`PATCH /v1/sdk/feedback/{id}`'s answer).
package struct FeedbackEdited: Sendable, Equatable {
    package var id: String
    package var comment: String
    /// When it was last edited; nil only when it never was and the edit changed nothing.
    package var editedAt: Date?

    package init(id: String, comment: String, editedAt: Date? = nil) {
        self.id = id
        self.comment = comment
        self.editedAt = editedAt
    }

    /// Nil unless it has an ID that can sit in a path and a non-empty comment (cut to 5,000
    /// code points).
    package static func parse(_ data: Data) -> FeedbackEdited? {
        guard let object = PinsJSON.object(data, maxBytes: 64 * 1024),
              let id = (object["id"] as? String).flatMap(APIRequests.validFeedbackId),
              let comment = PinsJSON.text(object["comment"], max: PinThread.maxCommentLength), !comment.isEmpty
        else { return nil }
        return FeedbackEdited(id: id, comment: comment, editedAt: PinsJSON.date(object["editedAt"]))
    }
}

/// Where an archive or a restore came from, as the archive routes' `from` takes it (for pintiv's
/// counts only). A server that doesn't know a value counts it as `other` and never refuses it.
package enum ArchiveSource: String, Sendable, Equatable, CaseIterable {
    /// The ⋯ menu on the person's own feedback.
    case menu
    /// My feedback, or its Archived list.
    case myFeedback = "my_feedback"
    /// Undo on the "Archived" toast.
    case toast
}

extension APIRequests {
    /// `GET /v1/sdk/me/feedback`, or with `archived=true` the person's archived feedback.
    package static func myFeedback(_ credentials: RequestCredentials, archived: Bool) -> APIRequest? {
        guard var request = myFeedback(credentials) else { return nil }
        if archived { request.query = [.init(name: "archived", value: "true")] }
        return request
    }

    /// `POST` (archive) or `DELETE` (restore) `/v1/sdk/me/feedback/{id}/archive?from=…` (nil for
    /// an ID that can't sit in a path). No body.
    package static func archive(_ credentials: RequestCredentials, feedbackId: String, archived: Bool,
                                from: ArchiveSource) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        return APIRequest(operationId: archived ? "archiveSdkMyFeedback" : "restoreSdkMyFeedback",
                          method: archived ? .post : .delete, path: "/v1/sdk/me/feedback/\(id)/archive",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base,
                          query: [.init(name: "from", value: from.rawValue)])
    }

    /// `PATCH /v1/sdk/feedback/{id}` with the JSON `{ text }`: the person's own comment, edited (nil
    /// for a bad ID, or a text that is empty once trimmed or over 5,000 code points).
    package static func editFeedback(_ credentials: RequestCredentials, feedbackId: String, text: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= PinThread.maxCommentLength,
              let body = try? JSONSerialization.data(withJSONObject: ["text": trimmed], options: [.sortedKeys]) else {
            return nil
        }
        var headers = pinsHeaders(credentials)
        headers["Content-Type"] = jsonType
        return APIRequest(operationId: "editSdkFeedback", method: .patch, path: "/v1/sdk/feedback/\(id)",
                          headers: headers, body: body, base: credentials.base)
    }

    /// `DELETE /v1/sdk/feedback/{id}`: the person's own feedback, for everyone (nil for a bad ID).
    package static func deleteFeedback(_ credentials: RequestCredentials, feedbackId: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        return APIRequest(operationId: "deleteSdkFeedback", method: .delete, path: "/v1/sdk/feedback/\(id)",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }

    /// `DELETE /v1/sdk/feedback/{id}/replies/{replyId}`: the person's own reply (nil for a bad ID).
    package static func deleteReply(_ credentials: RequestCredentials, feedbackId: String, replyId: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId), let reply = validFeedbackId(replyId) else { return nil }
        return APIRequest(operationId: "deleteSdkReply", method: .delete, path: "/v1/sdk/feedback/\(id)/replies/\(reply)",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base)
    }
}
