import Foundation

// App Review on the phone (the code name stays `buildReview`): in a tester
// build with App Review on, pin mode also shows the team's review pins set to Team and testers
// (`GET /v1/sdk/review-build/pins`), and testers reply on them through the
// existing replies route. The team answers on a pin too: its replies come in
// order with the testers' (`author` `team`, with `teamByline`), and the pin and each reply carry
// their reactions, which testers change through the thread reaction routes with the pin's ID.
// Network side only: the models, their lenient bounded parsing, the requests and what pin mode
// reads from the cached config. Logs carry the route and status only,
// never a comment, a name or a screen.

/// The team member who left a review pin, as testers see them (`SdkTeamByline`): their first name
/// and last name's initial ("Alex K."), and their initials for the avatar ("AK"); "The team" ("T")
/// when the server has no name to show. Never a full name, an email or an ID.
package struct ReviewPinByline: Sendable, Equatable {
    package var name: String
    package var initials: String

    /// The spec's limits.
    package static let maxNameScalars = 160
    package static let maxInitialsScalars = 32
    /// What the pin and the avatar draw at most: two characters ("AK").
    package static let shownInitials = 2

    package init(name: String, initials: String) {
        self.name = name
        self.initials = initials
    }

    /// The initials the pin and the avatar draw: the first two characters (a grapheme each, so
    /// an emoji or an accented letter stays whole), upper-cased as the server sends them.
    package var shortInitials: String { String(initials.prefix(Self.shownInitials)) }
}

/// One of the team's review pins on this screen of this build (`SdkReviewBuildTeamPin`).
package struct ReviewPin: Sendable {
    /// The pin's ID: a reply goes to `POST /v1/sdk/feedback/{id}/replies` with it.
    package var id: String
    /// Where it is, as fractions of the screen (0 to 1 from the top-left corner).
    package var x: Double
    package var y: Double
    package var byline: ReviewPinByline
    /// The team's comment, in full.
    package var comment: String
    package var createdAt: Date?
    /// Every reply on the pin; `replies` holds the newest 20 at most, oldest first.
    package var replyCount: Int
    /// The testers' replies and the team's (`author` `team`, with `teamByline`), in order.
    package var replies: [PinReply]
    /// The pin's own reactions, all five in the spec's order (empty when it has none): testers'
    /// and the team's counts, with whether the caller gave each. No upvote: 👍 is an ordinary
    /// reaction on a review pin.
    package var reactions: [PinReaction]

    /// The spec's caps.
    package static let maxPins = 500
    package static let maxReplies = 20
    package static let maxCommentScalars = 2000
    /// The largest answer read: the transport's own ceiling (1 MB), so a request never asks for
    /// more than it can be given. A screen's review pins fit well under it; an answer past it is
    /// dropped (pin mode goes on without them).
    package static let maxResponseBytes = HTTPTransport.largestResponseBytes

    package init(id: String, x: Double, y: Double, byline: ReviewPinByline, comment: String, createdAt: Date? = nil,
                 replyCount: Int = 0, replies: [PinReply] = [], reactions: [PinReaction] = []) {
        self.id = id
        self.x = x
        self.y = y
        self.byline = byline
        self.comment = comment
        self.createdAt = createdAt
        self.replyCount = replyCount
        self.replies = replies
        self.reactions = reactions
    }
}

/// What pin mode needs to know about App Review, read from the cached config when feedback opens:
/// the build it is for and the screens the team asked testers to open. Nil (off) unless the
/// config says App Review saves this build's screens (`reviewBuild.capture`, which the server
/// answers only to a tester build named in full, on a plan with it and with the app's setting on),
/// the config is enabled, the build isn't an App Store install, and the app's version and build
/// number are valid.
package struct ReviewPinsSetup: Sendable {
    package var app: AppBuild
    package var buildKind: BuildKind
    /// The screen keys the team asked this build's testers to open (`reviewBuild.openRequests`).
    package var openRequests: [String]

    package init(app: AppBuild, buildKind: BuildKind, openRequests: [String] = []) {
        self.app = app
        self.buildKind = buildKind
        self.openRequests = openRequests
    }

    /// The gate, pure: `config` (the project's, enabled) says `capture`, and the build is a
    /// tester build (never `store`, whatever an identity token says) with a valid version and
    /// build number.
    package static func make(config: RemoteConfig?, buildKind: BuildKind, app: AppBuild?) -> ReviewPinsSetup? {
        guard let config, config.enabled, config.buildReview.capture, buildKind != .store, let app else { return nil }
        return ReviewPinsSetup(app: app, buildKind: buildKind, openRequests: config.buildReview.openRequests)
    }

    /// The key "Got it" is kept under: the build (its version and build number), never a person.
    package var buildKey: String { app.version + "\u{1F}" + app.buildNumber }
}

// MARK: Parsing

extension ReviewPinByline {
    /// `byline` (`SdkTeamByline`): nil unless it has a `name` (1 to 160 code points) and
    /// `initials` (1 to 32); control characters dropped and both trimmed.
    package static func parse(_ value: Any?) -> ReviewPinByline? {
        guard let object = value as? [String: Any],
              let name = shown(object["name"], max: maxNameScalars),
              let initials = shown(object["initials"], max: maxInitialsScalars) else { return nil }
        return ReviewPinByline(name: name, initials: initials)
    }

    private static func shown(_ value: Any?, max: Int) -> String? {
        guard let text = value as? String, text.unicodeScalars.count <= max else { return nil }
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .control
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }
}

extension ReviewPin {
    /// One pin; nil when its ID can't sit in a path, its position isn't two numbers, it has no
    /// byline, or its comment is empty. Positions are clamped to 0...1; a bad reply is dropped.
    package static func parse(_ value: Any?) -> ReviewPin? {
        guard let object = value as? [String: Any],
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId),
              let x = PinsJSON.fraction(object["x"]), let y = PinsJSON.fraction(object["y"]),
              let byline = ReviewPinByline.parse(object["byline"]),
              let comment = PinsJSON.text(object["comment"], max: maxCommentScalars), !comment.isEmpty else { return nil }
        let replies = ((object["replies"] as? [Any]) ?? []).prefix(maxReplies * 2).compactMap { PinReply.parse($0) }
        let kept = Array(replies.suffix(maxReplies))
        let count = PinsJSON.integer(object["replyCount"], in: 0...PinSummary.maxCount) ?? kept.count
        return ReviewPin(id: id, x: x, y: y, byline: byline, comment: comment, createdAt: PinsJSON.date(object["createdAt"]),
                         replyCount: max(count, kept.count), replies: kept,
                         reactions: PinReaction.parseList(object["reactions"]))
    }

    /// `GET /v1/sdk/review-build/pins`'s answer (`SdkReviewBuildTeamPins`): nil unless it is an
    /// object with a `pins` list; bad pins are dropped, an ID seen twice is kept once, and at most
    /// 500 are kept, in the server's order (oldest first).
    package static func parseList(_ data: Data) -> [ReviewPin]? {
        guard let object = PinsJSON.object(data, maxBytes: maxResponseBytes),
              let list = object["pins"] as? [Any] else { return nil }
        var seen = Set<String>()
        var pins: [ReviewPin] = []
        for item in list.prefix(maxPins * 2) {
            guard let pin = parse(item), seen.insert(pin.id).inserted else { continue }
            pins.append(pin)
            if pins.count == maxPins { break }
        }
        return pins
    }
}

// MARK: Requests

extension APIRequests {
    /// The headers that name the build, for the review pins and their replies: the platform
    /// (`ios`) and the app's version and build number.
    @inline(never)
    static func reviewBuildHeaders(_ app: AppBuild) -> [String: String] {
        appBuildHeaders(app).merging([InstallReport.platformHeader: InstallReport.platform]) { own, _ in own }
    }

    /// `GET /v1/sdk/review-build/pins?screen=<key>` with the pins routes' headers (the key, the
    /// install, `X-Pintiv-Build`, the identity token and the session) and the build's. Nil for a
    /// screen key the spec refuses.
    package static func reviewBuildPins(_ credentials: RequestCredentials, screen: String, app: AppBuild) -> APIRequest? {
        guard BuildReviewKey.isValid(screen) else { return nil }
        let headers = pinsHeaders(credentials).merging(reviewBuildHeaders(app)) { base, _ in base }
        return APIRequest(operationId: "getSdkReviewBuildTeamPins", method: .get, path: "/v1/sdk/review-build/pins",
                          headers: headers, body: nil, base: credentials.base,
                          query: [.init(name: "screen", value: screen)], maxResponseBytes: ReviewPin.maxResponseBytes)
    }

    /// `POST /v1/sdk/feedback/{id}/replies` on a review pin: the JSON `{ text }` (no images: the
    /// route takes none on a team pin), with the build's headers, which the server matches against
    /// the build the pin is in.
    package static func reviewPinReply(_ credentials: RequestCredentials, pinId: String, text: String,
                                       app: AppBuild, idempotencyKey: String? = nil) -> APIRequest? {
        guard var request = reply(credentials, feedbackId: pinId, text: text, idempotencyKey: idempotencyKey) else {
            return nil
        }
        request.headers.merge(reviewBuildHeaders(app)) { base, _ in base }
        return request
    }

    /// `PUT` (on) or `DELETE` (off) a reaction on a review pin (`replyId` nil:
    /// `/v1/sdk/feedback/{id}/reactions/{reaction}`) or on one of its replies
    /// (`.../replies/{replyId}/reactions/{reaction}`), with the build's headers, which the server
    /// matches as for a reply. The ordinary routes' requests; nil for a bad ID.
    package static func reviewPinReaction(_ credentials: RequestCredentials, pinId: String, replyId: String?,
                                          reaction: PinReactionKey, on: Bool, app: AppBuild) -> APIRequest? {
        let built = replyId.map { replyReaction(credentials, feedbackId: pinId, replyId: $0, reaction: reaction, on: on) }
            ?? self.reaction(credentials, feedbackId: pinId, reaction: reaction, on: on)
        guard var request = built else { return nil }
        request.headers.merge(reviewBuildHeaders(app)) { base, _ in base }
        return request
    }
}

// MARK: The network

extension PintivNetwork {
    /// App Review in pin mode, from the cached config for the current project and API (memory
    /// only, any thread): nil when it's off for this build.
    package func reviewPinsSetup() -> ReviewPinsSetup? {
        guard let key = projectKey else { return nil }
        let config = configStore.current(scope: currentBase.scope(projectKey: key))
        return ReviewPinsSetup.make(config: config, buildKind: buildKind, app: AppBuild.current)
    }

    /// `GET /v1/sdk/review-build/pins` for `screen`: the team's review pins. One try; the result
    /// comes back off the main thread.
    package func reviewPins(screen: String, app: AppBuild) async -> Result<[ReviewPin], APIFailure> {
        await sendPinsRequest({ APIRequests.reviewBuildPins($0, screen: screen, app: app) }, expecting: 200) {
            ReviewPin.parseList($0.body)
        }
    }

    /// A tester's reply on a review pin (text only).
    package func replyToReviewPin(pinId: String, text: String, app: AppBuild) async -> Result<PinReply, APIFailure> {
        await replyToReviewPin(pinId: pinId, text: text, app: app, idempotencyKey: nil)
    }

    /// As above, with the reply's `Idempotency-Key` (the same on every retry of the same text).
    package func replyToReviewPin(pinId: String, text: String, app: AppBuild,
                                  idempotencyKey: String?) async -> Result<PinReply, APIFailure> {
        // Something from this install: the next reset() separates the next person.
        resetMarker.markSet()
        return await sendPinsRequest({ APIRequests.reviewPinReply($0, pinId: pinId, text: text, app: app,
                                                                  idempotencyKey: idempotencyKey) },
                                     expecting: 201) { PinReply.parse(json: $0.body) }
    }

    /// A tester's reaction on a review pin (`replyId` nil) or on one of its replies: the
    /// comment's reactions after the change. A review pin answers the ordinary list (by emoji;
    /// empty when none is left, and no votes), so both are read as a reply's answer.
    package func setReviewPinReaction(pinId: String, replyId: String?, reaction: PinReactionKey, on: Bool,
                                      app: AppBuild) async -> Result<ReplyReactionState, APIFailure> {
        resetMarker.markSet()
        return await sendPinsRequest({ APIRequests.reviewPinReaction($0, pinId: pinId, replyId: replyId,
                                                                     reaction: reaction, on: on, app: app) },
                                     expecting: 200) { ReplyReactionState.parse($0.body) }
    }
}
