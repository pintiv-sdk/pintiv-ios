import Foundation

// The pins routes: `GET /v1/sdk/pins`, the thread, replies and upvotes, sent through the
// same transport and credentials as the rest (the identity token and the session go along, so
// the server can tell `mine` and the author). One try each: pin mode shows a failure and the
// person can try again. Every call runs off the main thread (the class isn't main-actor
// isolated) and returns failures as values. Logs carry the route and status only.

extension PintivNetwork {
    /// The cached config's `features.pins` and `statuses` for the current project and API, and
    /// whether the identity token says `tester: true` and hasn't expired (by the network's
    /// clock). `.off` without a config. Reads memory only (no Keychain, no network), so any
    /// thread may call it.
    package func pinsSetup() -> PinsSetup {
        guard let key = projectKey,
              let config = configStore.current(scope: currentBase.scope(projectKey: key)),
              config.enabled else { return PinsSetup() }
        return PinsSetup(feature: config.pins, statuses: config.statuses, identityIsTester: identity.isTester(now: clock.now()))
    }

    /// The cached config's feature levels (drawing, similar, My feedback, the screenshot prompt,
    /// shake), `branding` (`poweredBy`, the theme and the accent colors), `statuses` and `tour` for the current project and API, and whether the identity token says `tester: true`. Every feature `off`
    /// (and the footer on) without a config. Reads memory only, so any thread may call it.
    package func featuresSetup() -> FeaturesSetup {
        guard let key = projectKey,
              let config = configStore.current(scope: currentBase.scope(projectKey: key)) else { return FeaturesSetup() }
        guard config.enabled else { return FeaturesSetup(remoteOff: true) }
        return FeaturesSetup(levels: config.features, poweredBy: config.poweredBy, statuses: config.statuses,
                             identityIsTester: identity.isTester(now: clock.now()), tour: config.tour,
                             branding: config.branding, screenshotHiding: config.screenshotHiding,
                             sandboxSamples: config.sandboxSamples, appName: config.appName)
    }

    /// `POST /v1/sdk/similar`: up to 3 items like the draft text on this screen. The text goes to
    /// the server only for this and is never logged.
    package func similar(screen: String, text: String) async -> Result<[SimilarItem], APIFailure> {
        await sendPins({ APIRequests.similar($0, screen: screen, text: text) }, expecting: 200) { SimilarItem.parseList($0.body) }
    }

    /// `GET /v1/sdk/me/feedback`: the person's own feedback, newest first.
    /// A thumbnail link is kept only on the API's own host (the answer is dropped if the host
    /// changes while it runs), plus, in debug builds, the stub's in-memory thumbnail host.
    package func myFeedback() async -> Result<[MyFeedbackItem], APIFailure> {
        var hosts: Set<String> = [currentBase.host]
        #if DEBUG
        if let stub = MyFeedbackItem.debugThumbnailHost { hosts.insert(stub) }
        #endif
        return await sendPins({ APIRequests.myFeedback($0) }, expecting: 200) {
            MyFeedbackItem.parseList($0.body, thumbnailHosts: hosts)
        }
    }

    /// `POST /v1/sdk/me/feedback/{id}/seen` (answers `204`).
    package func markSeen(feedbackId: String) async -> Result<Void, APIFailure> {
        await sendPins({ APIRequests.markSeen($0, feedbackId: feedbackId) }, expecting: 204) { _ in () }
    }

    /// `GET /v1/sdk/me/feedback?archived=true`: what the person archived, newest archived first
    /// (each with `archivedAt` and `listUntil`). Thumbnails as `myFeedback()`.
    package func myArchivedFeedback() async -> Result<[MyFeedbackItem], APIFailure> {
        var hosts: Set<String> = [currentBase.host]
        #if DEBUG
        if let stub = MyFeedbackItem.debugThumbnailHost { hosts.insert(stub) }
        #endif
        return await sendPins({ APIRequests.myFeedback($0, archived: true) }, expecting: 200) {
            MyFeedbackItem.parseList($0.body, thumbnailHosts: hosts, archived: true)
        }
    }

    /// `PUT …/report` with a reason, or `DELETE` (Undo) with none (both answer `200`): someone
    /// else's comment. Success: reported now (or not).
    @_optimize(size)
    package func setReported(feedbackId: String, reason: ReportReason?) async -> Result<Bool, APIFailure> {
        await sendPins({ APIRequests.report($0, feedbackId: feedbackId, reason: reason) },
                       expecting: 200) { response in
            PinsJSON.object(response.body, maxBytes: 16 * 1024).flatMap { PinsJSON.bool($0["reported"]) }
        }
    }

    /// `POST /v1/sdk/hidden-people` (`201`, or `200` when already hidden): the item's author.
    @_optimize(size)
    package func hidePerson(feedbackId: String) async -> Result<HiddenPerson, APIFailure> {
        await sendPins({ APIRequests.hidePerson($0, feedbackId: feedbackId) },
                       expecting: 201) { response in
            HiddenPerson.parse(PinsJSON.object(response.body, maxBytes: 16 * 1024))
        }
    }

    /// `GET /v1/sdk/hidden-people` (`200`): the people the caller hid, the most recent first.
    @_optimize(size)
    package func hiddenPeople() async -> Result<[HiddenPerson], APIFailure> {
        await sendPins({ APIRequests.hiddenPeople($0) }, expecting: 200) { HiddenPerson.parseList($0.body) }
    }

    /// `DELETE /v1/sdk/hidden-people/{id}` (`204`): Show again.
    @_optimize(size)
    package func showAgain(hiddenId: String) async -> Result<Void, APIFailure> {
        await sendPins({ APIRequests.showAgain($0, hiddenId: hiddenId) }, expecting: 204) { _ in () }
    }

    /// `DELETE /v1/sdk/feedback/{id}` (answers `204`): the person's own feedback, for everyone.
    package func deleteFeedback(feedbackId: String) async -> Result<Void, APIFailure> {
        await sendPins({ APIRequests.deleteFeedback($0, feedbackId: feedbackId) }, expecting: 204) { _ in () }
    }

    /// `DELETE /v1/sdk/feedback/{id}/replies/{replyId}` (answers `204`): the person's own reply.
    package func deleteReply(feedbackId: String, replyId: String) async -> Result<Void, APIFailure> {
        await sendPins({ APIRequests.deleteReply($0, feedbackId: feedbackId, replyId: replyId) }, expecting: 204) { _ in () }
    }

    /// `PATCH /v1/sdk/feedback/{id}` (answers `200`): the person's own comment, edited. Once the
    /// team replied or set a status, `409 edit_closed` (`editClosed`).
    package func editFeedback(feedbackId: String, text: String) async -> Result<FeedbackEdited, APIFailure> {
        await sendPins({ APIRequests.editFeedback($0, feedbackId: feedbackId, text: text) }, expecting: 200) { response in
            // The feedback edited, never another one.
            FeedbackEdited.parse(response.body).flatMap { $0.id.lowercased() == feedbackId.lowercased() ? $0 : nil }
        }
    }

    /// `GET /v1/sdk/pins`, its `since` by the network's clock.
    package func pins(_ query: PinsQuery) async -> Result<PinsPage, APIFailure> {
        let clock = clock
        return await sendPins({ APIRequests.pins($0, query: query, now: clock.now()) }, expecting: 200) { PinsPage.parse($0.body) }
    }

    /// `GET /v1/sdk/feedback/{id}/thread`. Image links are kept only on the API's own host.
    package func thread(feedbackId: String) async -> Result<PinThread, APIFailure> {
        let base = currentBase
        return await sendPins({ APIRequests.thread($0, feedbackId: feedbackId) }, expecting: 200) { response in
            // The thread asked for, never another one.
            PinThread.parse(response.body, imageBase: base).flatMap { $0.id == feedbackId ? $0 : nil }
        }
    }

    package func reply(feedbackId: String, text: String) async -> Result<PinReply, APIFailure> {
        await reply(feedbackId: feedbackId, text: text, images: [])
    }

    /// `POST /v1/sdk/feedback/{id}/replies` with up to 3 images (multipart; JSON without any). An
    /// answer whose images were refused (`imagesRefused`) is still a success: the text went in.
    package func reply(feedbackId: String, text: String, images: [Data]) async -> Result<PinReply, APIFailure> {
        await reply(feedbackId: feedbackId, text: text, images: images, idempotencyKey: nil)
    }

    /// As above, with the reply's `Idempotency-Key`: the same key on every retry of the same text
    /// and images, so a retry of a reply the server already made is answered with it (`201`,
    /// `Idempotent-Replayed`) and never posted twice.
    package func reply(feedbackId: String, text: String, images: [Data],
                       idempotencyKey: String?) async -> Result<PinReply, APIFailure> {
        // Feedback from this install: the next reset() separates the next person.
        resetMarker.markSet()
        let base = currentBase
        return await sendPins({ APIRequests.reply($0, feedbackId: feedbackId, text: text, images: images,
                                                  idempotencyKey: idempotencyKey) },
                              expecting: 201) { PinReply.parse(json: $0.body, imageBase: base) }
    }

    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/reactions/{reaction}`. `thumbsUp` is
    /// an ordinary reaction, never the upvote (that is `setUpvote`): the answer's
    /// `upvotes` and `upvoted` are the upvotes alone.
    package func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool) async -> Result<ReactionState, APIFailure> {
        await setReaction(feedbackId: feedbackId, reaction: reaction, on: on, from: nil)
    }

    /// As above, with where it was picked (`?from=`, for the server's counts only).
    package func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool,
                             from: String?) async -> Result<ReactionState, APIFailure> {
        resetMarker.markSet()
        return await sendPins({ APIRequests.reaction($0, feedbackId: feedbackId, reaction: reaction, on: on, from: from) },
                       expecting: 200) { ReactionState.parse($0.body) }
    }

    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/replies/{replyId}/reactions/{reaction}`:
    /// a reaction on a reply (👍 there is an ordinary reaction, not an upvote).
    package func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey,
                                  on: Bool) async -> Result<ReplyReactionState, APIFailure> {
        await setReplyReaction(feedbackId: feedbackId, replyId: replyId, reaction: reaction, on: on, from: nil)
    }

    /// As above, with where it was picked (`?from=`, for the server's counts only).
    package func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey, on: Bool,
                                  from: String?) async -> Result<ReplyReactionState, APIFailure> {
        resetMarker.markSet()
        return await sendPins({ APIRequests.replyReaction($0, feedbackId: feedbackId, replyId: replyId,
                                                          reaction: reaction, on: on, from: from) },
                              expecting: 200) { ReplyReactionState.parse($0.body) }
    }

    package func setUpvote(feedbackId: String, on: Bool) async -> Result<UpvoteState, APIFailure> {
        resetMarker.markSet()
        return await sendPins({ APIRequests.upvote($0, feedbackId: feedbackId, on: on) }, expecting: 200) {
            UpvoteState.parse($0.body)
        }
    }

    /// Builds the request from fresh credentials (identity and session), sends it and reads the
    /// answer. A refused build is `invalidRequest`; a 2xx that isn't `status` or doesn't parse is
    /// `invalidResponse`; a `404` (feedback gone or another project's) is `unexpected(404)`; a
    /// `409 edit_closed` (the team has acted, for an edit or a reply's delete) is `editClosed`. When
    /// the server says the session is gone (`401` `invalid_session`), it is cleared and the
    /// request is sent once more without it (the routes take the key alone). A `reset()`, a
    /// host switch or another project key while it runs makes it `cancelled`: one person's
    /// answer is never handed to the next.
    private func sendPins<Value>(_ build: @escaping (RequestCredentials) -> APIRequest?, expecting status: Int,
                                 parse: (HTTPResponse) -> Value?) async -> Result<Value, APIFailure> {
        // The sending is one copy for every route (the request closure goes in a box, so the
        // optimizer doesn't copy it per closure); only the parse is generic.
        switch await sendPinsAnswer(PinsRequestBuilder(build), expecting: status) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let answer):
            guard let value = parse(answer.response) else {
                PintivNetLog.debug("\(answer.operationId) answer unreadable")
                return .failure(.invalidResponse)
            }
            return .success(value)
        }
    }

    /// `sendPins` up to the parse: the answer with the expected status, or the failure.
    @inline(never)
    private func sendPinsAnswer(_ builder: PinsRequestBuilder,
                                expecting status: Int) async -> Result<PinsAnswer, APIFailure> {
        let build = builder.build
        let started = pinsGeneration
        guard let first = credentials(identity: true, session: true) else { return .failure(.notConfigured) }
        let outcome = await sendPinsOnce(build, credentials: first, expecting: status, started: started)
        guard case .failure(let failure) = outcome, failure.isInvalidSession, first.sessionToken != nil else { return outcome }
        // The session was cleared (in `sendPinsOnce`): once more with fresh credentials, which
        // no longer carry it.
        // The same person only: an identify() since (another person) never sends this one's request.
        guard let retry = credentials(identity: true, session: true), retry.base == first.base,
              retry.scope == first.scope, retry.identityToken == first.identityToken,
              retry.sessionToken != first.sessionToken else { return outcome }
        return await sendPinsOnce(build, credentials: retry, expecting: status, started: started)
    }

    /// `sendPins` for the other routes pin mode calls (App Review's review pins, ReviewPins.swift):
    /// the same credentials, session retry and generation check.
    func sendPinsRequest<Value>(_ build: @escaping (RequestCredentials) -> APIRequest?, expecting status: Int,
                                parse: (HTTPResponse) -> Value?) async -> Result<Value, APIFailure> {
        await sendPins(build, expecting: status, parse: parse)
    }

    /// What the generation check compares: the reset generation, the API and the project key.
    private var pinsGeneration: PinsGeneration {
        PinsGeneration(generation: generationForTests, base: currentBase, projectKey: projectKey)
    }

    private func sendPinsOnce(_ build: (RequestCredentials) -> APIRequest?, credentials: RequestCredentials,
                              expecting status: Int, started: PinsGeneration) async -> Result<PinsAnswer, APIFailure> {
        guard let request = build(credentials) else { return .failure(.invalidRequest) }
        guard pinsGeneration == started else { return .failure(.cancelled) }
        // The app turned pintiv off (`isEnabled = false`, for example consent withdrawn): nothing
        // goes, checked right before the request (replies, edits, reactions, upvotes, similar
        // feedback, the lists). Quietly, as a cancel.
        guard uploadsAllowedNow else {
            PintivNetLog.debug("\(request.operationId) not sent (pintiv is off)")
            return .failure(.cancelled)
        }
        let outcome = await transport.send(request)
        guard pinsGeneration == started else {
            PintivNetLog.debug("\(request.operationId) answer dropped (reset or host switch)")
            return .failure(.cancelled)
        }
        switch outcome {
        case .failure(let failure):
            PintivNetLog.debug("\(request.operationId) failed")
            return .failure(.from(failure))
        case .success(let response) where response.status == status
            // Hiding someone already hidden answers 200 with the same entry.
            || (status == 201 && response.status == 200 && request.operationId == "createSdkHiddenPerson"):
            return .success(PinsAnswer(response: response, operationId: request.operationId))
        case .success(let response) where response.isSuccess:
            return .failure(.invalidResponse)
        case .success(let response):
            PintivNetLog.debug("\(request.operationId) status \(response.status)")
            if response.status == 404 { return .failure(.unexpected(status: 404)) }
            if response.status == 409, response.errorCode == "edit_closed" { return .failure(.editClosed) }
            let failure = APIFailure.from(response, now: clock.now())
            // Only the server saying the session is gone clears it, as for the other routes.
            if failure.isInvalidSession, let token = credentials.sessionToken {
                sessions.clear(projectKey: credentials.scope, ifToken: token)
            }
            return .failure(failure)
        }
    }
}

/// A pins route's request closure, boxed so the shared sending code takes one type.
private final class PinsRequestBuilder {
    let build: (RequestCredentials) -> APIRequest?

    init(_ build: @escaping (RequestCredentials) -> APIRequest?) {
        self.build = build
    }
}

/// An answer with the status a pins route expects, before it is parsed.
private struct PinsAnswer {
    var response: HTTPResponse
    var operationId: String
}

private struct PinsGeneration: Equatable {
    var generation: Int
    var base: APIBase
    var projectKey: String?
}
