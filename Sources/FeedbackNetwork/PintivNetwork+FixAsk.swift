import Foundation

/// How an answer to "Is this fixed for you?" went.
package enum FixAnswerOutcome: Sendable, Equatable {
    /// The server took it.
    case sent
    /// Saved on the device: it goes by itself later (`retryLater`: the device was online, but
    /// the server couldn't take it now).
    case saved(retryLater: Bool)
    /// Neither sent nor saved (the server refused it for good, or it couldn't be written).
    case dropped
}

/// A due ask, with what its "Still happening" screenshot follows from the same config: Hide in
/// screenshots (`screenshotHiding`) and the project's excluded screens.
package struct FixAskOffer: Sendable {
    package var ask: FixAsk
    package var screenshotHiding: String
    package var excludedScreenIds: Set<String>
    /// `features.myFeedback` isn't off: the card reads the person's own list for its thumbnail.
    package var myFeedback: Bool
    /// The project and API the config was fetched for (`APIBase.scope`): the answer goes there
    /// only, never to another project or host the app switched to meanwhile.
    package var scope: String?

    package init(ask: FixAsk, screenshotHiding: String = ScreenshotHidingValue.standard,
                 excludedScreenIds: Set<String> = [], myFeedback: Bool = false, scope: String? = nil) {
        self.ask = ask
        self.screenshotHiding = screenshotHiding
        self.excludedScreenIds = excludedScreenIds
        self.myFeedback = myFeedback
        self.scope = scope
    }

    /// The config's ask, when it has one and feedback is on.
    @_optimize(size) package init?(_ config: RemoteConfig, scope: String? = nil) {
        guard config.enabled, let ask = config.fixAsk else { return nil }
        self.init(ask: ask, screenshotHiding: config.screenshotHiding, excludedScreenIds: config.excludedScreenIds,
                  myFeedback: config.features.myFeedback != .off, scope: scope)
    }
}

extension PintivNetwork {
    /// The first wait after a failed try of a saved answer (doubled after each), and the longest.
    package static let fixAnswerBackoff: TimeInterval = 30
    package static let maxFixAnswerBackoff: TimeInterval = 60 * 60
    /// A saved answer goes after this many failed tries.
    package static let maxFixAnswerFailures = 8
    /// The largest screenshot an answer carries (the answer route's limit for its image).
    package static let maxFixAnswerImageBytes = 2 * 1024 * 1024

    /// When the soonest saved answer this person can send may be tried again, for one flush then
    /// (nil when none waits out a backoff: another person's never sets one). Off the main thread.
    package func nextFixAnswerTry() -> Date? {
        let now = clock.now()
        return fixAnswers?.items().filter { item in
            guard let notBefore = item.notBefore, notBefore > now else { return false }
            return fixAnswerCredentials(for: item) != nil
        }.compactMap(\.notBefore).min()
    }

    /// `Application Support/pintiv/fix-answers` (nil without an Application Support folder).
    @_optimize(size) package static func fixAnswersDirectory() -> URL? {
        OutboxStore.defaultDirectory()?.deletingLastPathComponent().appendingPathComponent("fix-answers", isDirectory: true)
    }

    /// Asks the API for the config with the person's identity token and session (the config call
    /// is where a due "Is this fixed for you?" comes from), within the config's bounds: a fresh copy
    /// in memory answers without a request. Off the main thread.
    @_optimize(size) package func fetchFixAsk() async -> FixAskOffer? {
        // Nothing while the app has pintiv off (`isEnabled`), checked right before the request as
        // on every other route: off since the caller looked sends nothing.
        guard uploadsAllowedNow, let credentials = credentials(identity: true, session: true) else { return nil }
        // A fresh copy fetched for someone else (before a sign-in, or without the session) is asked again.
        // And again before each request the load starts after a wait (off meanwhile: none).
        let config = await configStore.load(credentials: credentials, transport: transport, forPerson: true)
        return config.flatMap { FixAskOffer($0, scope: credentials.scope) }
    }

    /// The ask in the config kept now for the current project and API (nil without one): an ask
    /// the person was forgotten for meanwhile (`identify` of someone else, `reset()`) is gone from
    /// it. Memory only: cheap on the main thread.
    @_optimize(size) package func keptFixAsk() -> FixAsk? {
        guard let key = projectKey else { return nil }
        return configStore.current(scope: sessionScope(key))?.fixAsk
    }

    /// The current project and API's scope (nil without a key). Memory only.
    package var currentScope: String? { projectKey.map { sessionScope($0) } }

    /// `POST /v1/sdk/fix-asks/{id}/shown`: once, when the card shows. A failure is dropped (a
    /// "Not now" counts as that showing too).
    @_optimize(size) package func markFixAskShown(askId: String) async {
        _ = await sendPinsRequest({ APIRequests.fixAskShown($0, askId: askId) }, expecting: 200) { _ in () }
    }

    /// Saves the answer on the device (the saved reports' store, in a folder of its own) and sends
    /// it now; when it can't go now (no network, the server couldn't take it, or a `401`), it stays
    /// and goes later (`flushFixAnswers`), like a saved report. `image`: the masked screenshot of a
    /// "Still happening" (JPEG), never anything unmasked. `scope`: the project and API the ask came
    /// from; when the app has switched to another since, nothing is sent or saved. Off the main
    /// thread.
    @_optimize(size)
    package func answerFixAsk(askId: String, answer: FixAskAnswer, text: String?, image: Data?,
                              scope: String? = nil, app: AppBuild? = .current) async -> FixAnswerOutcome {
        guard let credentials = credentials(identity: true, session: true),
              scope == nil || scope == credentials.scope else { return .dropped }
        let still = answer == .stillHappening
        // A screenshot over the API's 2 MB for an answer's image isn't kept: the answer goes without it.
        let screenshot = still ? image.flatMap { $0.count <= Self.maxFixAnswerImageBytes ? $0 : nil } : nil
        // The answer's `Idempotency-Key`, made now: a saved answer's ID, so every try of it sends
        // the same key and the server makes the answer once.
        let key = UUID().uuidString.lowercased()
        guard let store = fixAnswers, let user = fixAnswerUser(credentials) else {
            // Nowhere to keep it (no folder, or the Keychain can't be read now): one try, as it is.
            let result: Result<Void, APIFailure> = await sendPinsRequest({
                APIRequests.fixAskAnswer($0, askId: askId, answer: answer, text: text, image: screenshot, app: app,
                                         idempotencyKey: key)
            }, expecting: 200) { _ in () }
            if case .success = result { return .sent }
            return .dropped
        }
        var meta = ["answer": answer.rawValue]
        if still, let text = APIRequests.fixAnswerText(text) { meta["text"] = text }
        if let version = app?.version { meta["appVersion"] = version }
        guard let body = try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]) else { return .dropped }
        let item = OutboxItem(id: key, idempotencyKey: askId, createdAt: clock.now(),
                              projectKey: credentials.projectKey, scope: credentials.scope,
                              apiBase: credentials.base?.urlString ?? "", installId: credentials.installId,
                              who: user.who, sessionHash: user.session, meta: body, screenshotBytes: 0, comment: "",
                              process: "", epoch: 0)
        guard store.add(item, screenshot: screenshot).saved, let saved = store.item(id: item.id) else {
            // It couldn't be written (a full disk): one try, as it is.
            let result: Result<Void, APIFailure> = await sendPinsRequest({
                APIRequests.fixAskAnswer($0, askId: askId, answer: answer, text: text, image: screenshot, app: app,
                                         idempotencyKey: key)
            }, expecting: 200) { _ in () }
            if case .success = result { return .sent }
            return .dropped
        }
        return await sendSavedAnswer(saved, store: store)
    }

    /// Sends the saved answers that can go now (`fixAnswerCredentials`) and whose wait is over,
    /// oldest first, one at a time; those past 7 days go unsent. Another person's stay. Returns how
    /// many went. Off the main thread.
    @discardableResult @_optimize(size)
    package func flushFixAnswers() async -> Int {
        guard let store = fixAnswers else { return 0 }
        _ = store.removeExpired()
        var sent = 0
        for item in store.items() {
            guard !Task.isCancelled, uploadsAllowedNow else { break }
            if let notBefore = item.notBefore, notBefore > clock.now() { continue }
            let outcome = await sendSavedAnswer(item, store: store)
            if outcome == .sent { sent += 1 }
            // No network: the rest would fail the same way.
            if outcome == .saved(retryLater: false) { break }
        }
        return sent
    }

    /// One saved answer's try: sent (it goes), kept with a backoff (no network, `408`, `429`,
    /// `5xx`, `401`), or refused for good (it goes: the ask ended, or isn't this person's).
    @_optimize(size)
    private func sendSavedAnswer(_ item: OutboxItem, store: OutboxStore) async -> FixAnswerOutcome {
        // One send of an answer at a time: the first try and a flush never send it twice.
        guard FixAnswerSending.shared.claim(item.id) else { return .saved(retryLater: true) }
        defer { FixAnswerSending.shared.release(item.id) }
        // Still there (a flush that listed it may have lost the race to the one that sent it).
        guard store.exists(id: item.id) else { return .sent }
        guard let credentials = fixAnswerCredentials(for: item) else { return .saved(retryLater: true) }
        let meta = (try? JSONSerialization.jsonObject(with: item.meta)) as? [String: String] ?? [:]
        var image: Data?
        switch store.screenshot(for: item) {
        case .data(let data): image = data
        // Can't be read before the first unlock: later. Gone: the answer goes without it.
        case .unreadable: return .saved(retryLater: true)
        case .none, .missing: image = nil
        }
        let app = meta["appVersion"].flatMap { AppBuild(version: $0, buildNumber: "0") }
        guard let answer = meta["answer"].flatMap(FixAskAnswer.init(rawValue:)),
              let request = APIRequests.fixAskAnswer(credentials, askId: item.idempotencyKey, answer: answer,
                                                     text: meta["text"], image: image, app: app,
                                                     idempotencyKey: item.id) else {
            _ = store.remove(id: item.id)
            return .dropped
        }
        // The app turned pintiv off while it was read: it waits (not sent, not dropped).
        guard uploadsAllowedNow else { return .saved(retryLater: true) }
        let failure: APIFailure
        switch await transport.send(request) {
        case .success(let response) where response.isSuccess:
            _ = store.remove(id: item.id)
            return .sent
        case .success(let response):
            failure = APIFailure.from(response, now: clock.now())
        case .failure(let transportFailure):
            failure = APIFailure.from(transportFailure)
        }
        // Cancelled (the app's time in the background ran out): kept, not counted.
        if failure == .cancelled { return .saved(retryLater: true) }
        // The server says the pintiv session is gone: it is cleared (as the pins routes do), and the
        // next try goes without it.
        if failure.isInvalidSession, let token = credentials.sessionToken {
            sessions.clear(projectKey: credentials.scope, ifToken: token)
        }
        let failures = (item.failures ?? 0) + 1
        guard Self.keepsFixAnswer(failure), failures < Self.maxFixAnswerFailures else {
            _ = store.remove(id: item.id)
            return .dropped
        }
        store.recordFailure(id: item.id, failures: failures,
                            notBefore: clock.now().addingTimeInterval(Self.backoff(after: failures - 1, failure: failure)))
        return .saved(retryLater: failure != .network)
    }

    /// Whether a failed answer is kept for later: no network, the server couldn't take it now
    /// (`408`, `429`, `5xx`), or it refused the identity token or session (`401`: an expired token,
    /// which the app's next `identify` replaces), as saved reports are kept. Anything else (`400`,
    /// `403`, `404`, `413`, `415`) is final.
    @_optimize(size) static func keepsFixAnswer(_ failure: APIFailure) -> Bool {
        if PintivNetwork.isOffline(failure) { return true }
        if case .unauthorized = failure { return true }
        return false
    }

    /// The wait before the next try: the server's `Retry-After` for a `429`, else 30 s doubled
    /// after each failure, at most an hour.
    @_optimize(size) static func backoff(after failures: Int, failure: APIFailure) -> TimeInterval {
        if case .rateLimited(let after) = failure, let after, after > 0 { return min(after, maxFixAnswerBackoff) }
        return min(fixAnswerBackoff * pow(2, Double(min(max(failures, 0), 10))), maxFixAnswerBackoff)
    }

    /// Whether an answer to this ask waits on the device (so its card isn't shown again).
    @_optimize(size) package func hasSavedFixAnswer(askId: String) -> Bool {
        fixAnswers?.items().contains { $0.idempotencyKey == askId } ?? false
    }

    /// Whether any answer waits (a listing of the folder). Off the main thread.
    package var hasSavedFixAnswers: Bool { fixAnswers?.hasItems(excluding: []) ?? false }

    /// What a saved answer is sent with now, or nil when it can't go now: the same project, API and
    /// install as when it was answered (the server knows the sender by them), and, for an answer
    /// made while the app identified a person, that person identified again. An answer made with no
    /// identity goes without one; a pintiv session goes along only when it is still the one it was
    /// answered in (otherwise without a session, never with another person's). Reads the Keychain:
    /// off the main thread.
    @_optimize(size)
    func fixAnswerCredentials(for item: OutboxItem) -> RequestCredentials? {
        guard var credentials = credentials(identity: true, session: true),
              credentials.projectKey == item.projectKey, credentials.scope == item.scope,
              credentials.installId == item.installId, let user = fixAnswerUser(credentials) else { return nil }
        if item.who == OutboxIdentity.anonymous {
            credentials.identityToken = nil
        } else if item.who == OutboxIdentity.unknown || user.who != item.who {
            return nil
        }
        if item.sessionHash == nil || user.session != item.sessionHash { credentials.sessionToken = nil }
        return credentials
    }

    /// The person these credentials are for, as the outbox's one-way hashes (nil without the
    /// hashing key, which is made on the first save). Reads the Keychain: off the main thread.
    @_optimize(size) private func fixAnswerUser(_ credentials: RequestCredentials) -> (who: String, session: String?)? {
        guard let key = outboxKey(create: true) else { return nil }
        return (OutboxIdentity.who(projectKey: credentials.projectKey, identityToken: credentials.identityToken, key: key),
                OutboxIdentity.sessionHash(scope: credentials.scope, sessionToken: credentials.sessionToken, key: key))
    }

    /// Whether a background check for "Is this fixed for you?" is worth a request: this install
    /// sent feedback, the app identified a person, or a pintiv session is kept. Reads the Keychain
    /// (the session): off the main thread.
    @_optimize(size) package func mayHaveFixAsk() -> Bool {
        if reporterMarker.hasSent || identity.identityToken != nil { return true }
        return credentials(session: true)?.sessionToken != nil
    }
}

/// The saved answers being sent now (by id), so a flush never sends one that the first try is still
/// sending.
final class FixAnswerSending: @unchecked Sendable {
    static let shared = FixAnswerSending()
    private let lock = NSLock()
    private var ids: Set<String> = []

    func claim(_ id: String) -> Bool { lock.pintivLocked { ids.insert(id).inserted } }
    func release(_ id: String) { lock.pintivLocked { _ = ids.remove(id) } }
}
