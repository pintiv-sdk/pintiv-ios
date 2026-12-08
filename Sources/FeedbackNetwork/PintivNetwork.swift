import Foundation

/// The SDK's networking: config, submissions, the draft, identity and sign-in. Internal to the
/// package (`package` access): FeedbackUI is its only caller, and wires the public API to it.
///
/// Thread safety: every member may be called from any thread; state sits behind locks. The
/// `async` members run off the main thread (they are never main-actor isolated), and so do the
/// Keychain reads. Nothing here throws into the host app: every failure is a value.
package final class PintivNetwork: @unchecked Sendable {
    package static let shared = PintivNetwork()

    /// How long `open()` waits for a first config before it opens with the app's own settings.
    package static let firstConfigWait: TimeInterval = 3

    package let clock: PintivClock
    package let transport: HTTPTransporting
    package let configStore: ConfigStore
    package let drafts: DraftStore
    package let identity: IdentityStore
    package let sessions: SessionStore
    package let installIds: InstallIDStore
    package let webAuth: WebAuthenticating
    package let deviceInfo: @Sendable () -> DeviceInfo
    /// The URL schemes the host app registers (`CFBundleURLTypes`), lowercase.
    private let appURLSchemes: @Sendable () -> Set<String>

    private let lock = NSLock()
    private var projectKeyProvider: @Sendable () -> String? = { nil }
    private var buildKindProvider: @Sendable () -> BuildKind = { .store }
    private var eventSink: (@Sendable (NetworkEvent) -> Void)?
    private var policy = RetryPolicy()
    /// Bumped by `reset()`: work that started before it drops its result.
    private var generation = 0
    private var submissions: [UUID: Task<Result<String?, APIFailure>, Never>] = [:]
    private var webSignIn: (attempt: UUID, verifier: String, scheme: String)?
    /// The config scheme last reported as unregistered (so the debug warning is logged once).
    private var warnedScheme: String?

    /// - Parameters:
    ///   - transport: the transport, given the base URL provider. Defaults to the real one.
    ///   - appURLSchemes: the URL schemes the app registers. Defaults to the main bundle's
    ///     `CFBundleURLTypes`.
    package init(clock: PintivClock = SystemClock(),
                 transport makeTransport: ((@escaping @Sendable () -> APIBase) -> HTTPTransporting)? = nil,
                 secureStore: SecureStoring = KeychainStore(),
                 defaults: UserDefaults = .standard,
                 webAuth: WebAuthenticating = SystemWebAuthenticator(),
                 deviceInfo: @escaping @Sendable () -> DeviceInfo = { DeviceInfo.current() },
                 appURLSchemes: @escaping @Sendable () -> Set<String> = { PintivNetwork.registeredURLSchemes() }) {
        self.clock = clock
        configStore = ConfigStore(clock: clock)
        drafts = DraftStore(clock: clock)
        identity = IdentityStore()
        sessions = SessionStore(secureStore: secureStore)
        installIds = InstallIDStore(defaults: defaults)
        self.webAuth = webAuth
        self.deviceInfo = deviceInfo
        self.appURLSchemes = appURLSchemes
        let baseBox = BaseBox()
        let provider: @Sendable () -> APIBase = { baseBox.value }
        transport = makeTransport?(provider) ?? HTTPTransport(base: provider)
        self.baseBox = baseBox
    }

    private let baseBox: BaseBox

    // MARK: Settings

    package func setProjectKeyProvider(_ provider: @escaping @Sendable () -> String?) {
        lock.lock()
        projectKeyProvider = provider
        lock.unlock()
    }

    /// What `X-Pintiv-Build` says (`.store` until set). Called for every request (the header goes on
    /// the in-app features' routes only), from any
    /// thread: it must be cheap and never block.
    package func setBuildKindProvider(_ provider: @escaping @Sendable () -> BuildKind) {
        lock.lock()
        buildKindProvider = provider
        lock.unlock()
    }

    /// The kind of build, as the provider says now.
    package var buildKind: BuildKind {
        lock.lock()
        let provider = buildKindProvider
        lock.unlock()
        return provider()
    }

    package func setEventSink(_ sink: (@Sendable (NetworkEvent) -> Void)?) {
        lock.lock()
        eventSink = sink
        lock.unlock()
    }

    package var retryPolicy: RetryPolicy {
        get { lock.lock(); defer { lock.unlock() }; return policy }
        set { lock.lock(); policy = newValue; lock.unlock() }
    }

    /// Points the SDK at another API (internal and debug-only callers: tests and samples). Nil
    /// goes back to the host the app configured (`setConfiguredBase`; production by default).
    /// Returns false, changing nothing, for a URL that isn't allowed (anything but HTTPS, except
    /// HTTP to 127.0.0.1 or localhost).
    @discardableResult
    package func setBaseURL(_ url: URL?) -> Bool {
        guard let url else {
            baseBox.setOverride(nil)
            forgetHostState()
            return true
        }
        guard let base = APIBase(url: url) else { return false }
        baseBox.setOverride(base)
        forgetHostState()
        return true
    }

    /// The pintiv host the app picked (`Pintiv.configure(projectKey:apiHost:)`): `.production` or
    /// `.staging`, never an arbitrary URL. A debug override (`setBaseURL`) still wins while set.
    /// When the host changes, the config cache and the unsent draft of the old host are dropped,
    /// and the new host's own session is used (sessions are kept per host), so nothing of one host
    /// is used with the other. Returns whether the host changed.
    @discardableResult
    package func setConfiguredBase(_ base: APIBase) -> Bool {
        guard baseBox.setConfigured(base) else { return false }
        // Only the config: sessions are kept per scope already, and the session cache holds the
        // marks of a reset still deleting the Keychain items (emptying it could bring a reset
        // user's session back).
        configStore.clear()
        drafts.discard()
        return true
    }

    /// The host the app configured (whatever a debug override says).
    package var configuredBase: APIBase { baseBox.configured }

    /// Drops what was cached for the previous API: its config (and the answer of a fetch still
    /// running) and the memory copy of its session.
    private func forgetHostState() {
        configStore.clear()
        sessions.forgetCache()
    }

    package var currentBase: APIBase { baseBox.value }

    var projectKey: String? {
        lock.lock()
        let provider = projectKeyProvider
        lock.unlock()
        guard let key = provider(), !key.isEmpty else { return nil }
        return key
    }

    private var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    package func emit(_ event: NetworkEvent) {
        lock.lock()
        let sink = eventSink
        lock.unlock()
        PintivNetLog.debug("event \(event.rawValue)")
        sink?(event)
    }

    /// The credentials for a request, bound to the API of this moment (`base`): the session is
    /// the one kept for that API, and every request built from them goes there. Reads the
    /// Keychain when `session` is true: not on the main thread.
    package func credentials(identity includeIdentity: Bool = false, session includeSession: Bool = false) -> RequestCredentials? {
        guard let key = projectKey else { return nil }
        let base = currentBase
        return RequestCredentials(projectKey: key, installId: installIds.installId(for: base),
                                  identityToken: includeIdentity ? identity.identityToken : nil,
                                  sessionToken: includeSession ? sessions.token(projectKey: base.scope(projectKey: key)) : nil,
                                  base: base, build: buildKind)
    }

    /// Where a project's session, config and draft are kept for the current API: by project key
    /// for production, and by host and key for any other (staging, or a debug base), so nothing
    /// kept for one API goes to another.
    package func sessionScope(_ projectKey: String) -> String {
        currentBase.scope(projectKey: projectKey)
    }

    // MARK: Config

    /// What `open()` can decide right now without waiting: nil when it must wait for a first
    /// config. A stale config decides at once and is refreshed in the background.
    package func immediateOpenDecision() -> OpenDecision? {
        guard let key = projectKey else { return .open(excludedScreenIds: []) }
        guard let cached = configStore.cached(scope: sessionScope(key)) else { return nil }
        if !cached.isFresh { refreshConfigInBackground() }
        return PintivNetwork.decision(for: cached.config)
    }

    /// The decision after fetching the config (waiting at most `firstConfigWait`; the fetch goes
    /// on after that and fills the cache). Opens with the app's own settings when there's none.
    package func openDecision() async -> OpenDecision {
        guard let credentials = credentials() else { return .open(excludedScreenIds: []) }
        let store = configStore
        let transport = transport
        let fetch = Task.detached(priority: .userInitiated) {
            await store.load(credentials: credentials, transport: transport)
        }
        // Whichever comes first: the config, or the end of the wait. (Not a task group: a group
        // waits for all its children, and the fetch is a detached task it can't cancel.)
        let clock = clock
        let config: RemoteConfig? = await withCheckedContinuation { continuation in
            let once = ResumeOnce<RemoteConfig?>(continuation)
            Task.detached(priority: .userInitiated) { once.resume(await fetch.value) }
            Task.detached(priority: .utility) {
                try? await clock.sleep(seconds: PintivNetwork.firstConfigWait)
                once.resume(nil)
            }
        }
        guard let config else {
            PintivNetLog.debug("no config; opening with the app's settings")
            return .open(excludedScreenIds: [])
        }
        return PintivNetwork.decision(for: config)
    }

    static func decision(for config: RemoteConfig) -> OpenDecision {
        config.enabled ? .open(excludedScreenIds: config.excludedScreenIds, entry: config.entry,
                                display: config.display) : .disabled
    }

    package func refreshConfigInBackground() {
        guard projectKey != nil else { return }
        Task.detached(priority: .utility) { [self] in
            guard let credentials = self.credentials() else { return }
            _ = await self.configStore.load(credentials: credentials, transport: self.transport)
        }
    }

    /// The sign-in methods the last config offers (empty without one).
    package var signInMethods: [SignInMethod] {
        guard let key = projectKey else { return [] }
        return configStore.current(scope: sessionScope(key))?.signInMethods ?? []
    }

    /// The scheme Google and Apple come back to: the last config's `signIn.callbackScheme`, when
    /// the app registers it as one of its URL schemes (`CFBundleURLTypes`). Nil otherwise, and
    /// then only the email code is offered: a scheme the app doesn't own would leave the browser
    /// with nowhere to come back to. An unregistered scheme is reported once, in debug builds.
    package var signInCallbackScheme: String? {
        guard let key = projectKey, let scheme = configStore.current(scope: sessionScope(key))?.callbackScheme else { return nil }
        // A universal or app link (`https`) can't bring the in-app browser back to the app here:
        // email only, whatever the app's URL types say.
        guard scheme != "http", scheme != "https" else {
            warnOnce(scheme, "sign-in: the project's return URL is a web link (https); the in-app browser "
                + "needs a custom URL scheme. Offering email only.")
            return nil
        }
        guard appURLSchemes().contains(scheme) else {
            warnOnce(scheme, "sign-in: the project's return URL scheme isn't in the app's CFBundleURLTypes; "
                + "offering email only. Add it to the app's URL types to offer Google and Apple.")
            return nil
        }
        return scheme
    }

    /// Logs `message` (debug builds only) the first time `scheme` is turned down.
    private func warnOnce(_ scheme: String, _ message: @autoclosure () -> String) {
        let warn: Bool = lock.pintivLocked {
            guard warnedScheme != scheme else { return false }
            warnedScheme = scheme
            return true
        }
        if warn { PintivNetLog.debug(message()) }
    }

    /// The URL schemes a bundle registers under `CFBundleURLTypes`, lowercase. Reads the bundle's
    /// Info.plist (kept in memory by Foundation): no file is written, and nothing is guessed.
    package static func registeredURLSchemes(bundle: Bundle = .main) -> Set<String> {
        guard let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [Any] else { return [] }
        var schemes = Set<String>()
        for case let type as [String: Any] in types {
            for case let scheme as String in (type["CFBundleURLSchemes"] as? [Any]) ?? [] {
                let trimmed = scheme.trimmingCharacters(in: .whitespaces).lowercased()
                if !trimmed.isEmpty { schemes.insert(trimmed) }
            }
        }
        return schemes
    }

    /// Whether the last config turned feedback off.
    package var isRemotelyDisabled: Bool {
        guard let key = projectKey else { return false }
        return configStore.current(scope: sessionScope(key))?.enabled == false
    }

    // MARK: Submitting

    /// Starts a new draft for the configured project (replacing any other), with a new
    /// idempotency key. The composer calls it when feedback opens without a live draft.
    @discardableResult
    package func createDraft(screenshot: Data?, capture: CaptureMetadata?, screenId: String?) -> Draft {
        // Before configure() the draft belongs to no project (""), so it's never sent to one.
        let key = projectKey ?? ""
        return drafts.create(screenshot: screenshot, capture: capture, screenId: screenId, projectKey: key,
                             scope: sessionScope(key))
    }

    /// The live draft to offer back when feedback reopens, if it was written for this project on
    /// this API.
    package func liveDraft() -> Draft? {
        guard let draft = drafts.live() else { return nil }
        let key = projectKey
        if let owner = draft.projectKey, owner != key {
            drafts.remove(id: draft.id)
            return nil
        }
        if let scope = draft.scope, scope != sessionScope(key ?? "") {
            drafts.remove(id: draft.id)
            return nil
        }
        return draft
    }

    /// Sends the live draft `draftId`: up to 3 retries (network errors, `5xx`, `429`) with its own
    /// idempotency key, so "Try again" and retries never make a second submission. On success
    /// the draft is dropped and the submission's ID returned (nil if the body had none). A send of
    /// the same draft while one runs joins it.
    package func submit(draftId: UUID) async -> Result<String?, APIFailure> {
        let task: Task<Result<String?, APIFailure>, Never> = lock.pintivLocked {
            if let running = submissions[draftId] { return running }
            let started = generation
            let task = Task.detached(priority: .userInitiated) { [self] in
                await self.performSubmit(draftId: draftId, generation: started)
            }
            submissions[draftId] = task
            return task
        }
        let result = await task.value
        lock.pintivLocked {
            if submissions[draftId] == task { submissions[draftId] = nil }
        }
        return result
    }

    /// Whether a submission of `draftId` is running (a session closed during "Sending…").
    package func isSubmitting(draftId: UUID) -> Bool {
        lock.pintivLocked { submissions[draftId] != nil }
    }

    private func performSubmit(draftId: UUID, generation started: Int) async -> Result<String?, APIFailure> {
        guard currentGeneration == started else { return .failure(.cancelled) }
        let result = await sendDraft(draftId: draftId, generation: started)
        guard currentGeneration == started else { return .failure(.cancelled) }
        switch result {
        case .success:
            drafts.remove(id: draftId)
            emit(.submitted)
        case .failure(.cancelled):
            break
        case .failure:
            emit(.submitFailed)
        }
        return result
    }

    private func sendDraft(draftId: UUID, generation started: Int) async -> Result<String?, APIFailure> {
        guard let draft = drafts.live(), draft.id == draftId else { return .failure(.invalidRequest) }
        guard let credentials = credentials(identity: true, session: true) else { return .failure(.notConfigured) }
        if let owner = draft.projectKey, owner != credentials.projectKey {
            // Written for another project (the key changed since): never sent to this one.
            drafts.remove(id: draftId)
            return .failure(.invalidRequest)
        }
        if let scope = draft.scope, scope != credentials.scope {
            // Written for another API (the host changed since): never sent to this one.
            drafts.remove(id: draftId)
            return .failure(.invalidRequest)
        }
        let config = configStore.current(scope: credentials.scope)
        if config?.enabled == false { return .failure(.feedbackDisabled) }
        let maxBytes = config?.maxUploadBytes ?? RemoteConfig.defaultMaxUploadBytes
        var meta: SubmissionMeta
        let screenshot: Data?
        switch SubmissionBuilder.build(draft, device: deviceInfo(), maxUploadBytes: maxBytes,
                                       context: identity.currentContext) {
        case .failure(let failure): return .failure(failure)
        case .success(let built): (meta, screenshot) = built
        }
        // The same key always carries the same meta: the first one sent is replayed.
        if let sent = draft.sentMeta {
            meta = sent
        } else if let recorded = drafts.recordSent(id: draft.id, idempotencyKey: draft.idempotencyKey, meta: meta) {
            meta = recorded
        }
        guard let request = APIRequests.submission(credentials, idempotencyKey: draft.idempotencyKey,
                                                   meta: meta, screenshot: screenshot) else {
            return .failure(.invalidRequest)
        }
        let sender = RetryingSender(transport: transport, clock: clock, policy: retryPolicy) { [weak self] in
            guard let self, self.currentGeneration == started else { return }
            self.emit(.retried)
        }
        let outcome = await sender.send(request)
        guard currentGeneration == started else { return .failure(.cancelled) }
        switch outcome {
        case .failure(let failure):
            return .failure(.from(failure))
        case .success(let response) where response.isSuccess:
            return .success(SubmissionBuilder.submissionId(from: response))
        case .success(let response):
            let failure = APIFailure.from(response, now: clock.now())
            if failure.isInvalidSession, let token = credentials.sessionToken {
                sessions.clear(projectKey: credentials.scope, ifToken: token)
            }
            if failure == .feedbackDisabled { configStore.markDisabled(scope: credentials.scope) }
            return .failure(failure)
        }
    }

    // MARK: Sign-in

    /// `POST /v1/auth/email/start`: sends a code to the address.
    package func startEmailSignIn(email: String) async -> Result<Void, SignInFailure> {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        emit(.signInStarted)
        guard (3...320).contains(address.unicodeScalars.count), address.contains("@") else {
            emit(.signInFailed)
            return .failure(.api(.invalidRequest))
        }
        guard let credentials = credentials() else {
            emit(.signInFailed)
            return .failure(.api(.notConfigured))
        }
        let outcome = await transport.send(APIRequests.emailStart(credentials, email: address))
        switch outcome {
        case .success(let response) where response.status == 202:
            return .success(())
        case .success(let response):
            emit(.signInFailed)
            return .failure(.api(.from(response, now: clock.now())))
        case .failure(let failure):
            emit(.signInFailed)
            return .failure(.api(.from(failure)))
        }
    }

    /// `POST /v1/auth/email/verify`: signs in with the emailed code and keeps the session.
    package func verifyEmailSignIn(email: String, code: String) async -> Result<SignedInCustomer, SignInFailure> {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...320).contains(address.unicodeScalars.count), address.contains("@"),
              digits.range(of: "^[0-9]{6}$", options: .regularExpression) != nil else {
            emit(.signInFailed)
            return .failure(.api(.invalidCode))
        }
        guard let credentials = credentials() else {
            emit(.signInFailed)
            return .failure(.api(.notConfigured))
        }
        let started = currentGeneration
        let epoch = sessions.epoch
        let outcome = await transport.send(APIRequests.emailVerify(credentials, email: address, code: digits))
        return finishSignIn(outcome, credentials: credentials, generation: started, epoch: epoch)
    }

    /// Google or Apple in the in-app browser: opens `/v1/auth/{provider}/start` with a new PKCE
    /// challenge, checks that the return URL belongs to this sign-in (the scheme, a single use,
    /// an exchange code), then trades the code and the verifier for a session.
    /// The return URL's scheme is the config's (`signInCallbackScheme`): without one the app
    /// registers, this fails with `.unavailable` and opens nothing.
    package func signIn(with provider: WebSignInProvider) async -> Result<SignedInCustomer, SignInFailure> {
        emit(.signInStarted)
        guard let credentials = credentials() else {
            emit(.signInFailed)
            return .failure(.api(.notConfigured))
        }
        guard let scheme = signInCallbackScheme,
              scheme.range(of: "^[a-z][a-z0-9+.-]*$", options: .regularExpression) != nil,
              scheme != "http", scheme != "https",
              let verifier = PKCE.makeVerifier(),
              let url = APIRequests.providerStartURL(base: credentials.base ?? currentBase, provider: provider,
                                                     projectKey: credentials.projectKey,
                                                     installId: credentials.installId,
                                                     codeChallenge: PKCE.challenge(for: verifier)) else {
            emit(.signInFailed)
            return .failure(.unavailable)
        }
        let attempt = UUID()
        let started: Int? = lock.pintivLocked {
            guard webSignIn == nil else { return nil }
            webSignIn = (attempt, verifier, scheme)
            return generation
        }
        guard let started else {
            emit(.signInFailed)
            return .failure(.inProgress)
        }
        let epoch = sessions.epoch

        let browser = await webAuth.authenticate(url: url, callbackScheme: scheme)
        let callbackURL: URL
        switch browser {
        case .failure(let failure):
            _ = takeWebSignIn(attempt: attempt)
            emit(.signInFailed)
            return .failure(failure)
        case .success(let returned):
            callbackURL = returned
        }
        return await completeWebSignIn(callbackURL, attempt: attempt, credentials: credentials, generation: started,
                                       epoch: epoch)
    }

    /// Checks the return URL against the sign-in `attempt` that waits for it and, when it holds
    /// an exchange code, trades it with that attempt's PKCE verifier. Used once per attempt.
    package func completeWebSignIn(_ callbackURL: URL, attempt: UUID, credentials: RequestCredentials,
                                   generation started: Int, epoch: Int? = nil) async -> Result<SignedInCustomer, SignInFailure> {
        let epoch = epoch ?? sessions.epoch
        guard let pending = takeWebSignIn(attempt: attempt) else {
            emit(.signInFailed)
            return .failure(.invalidCallback)
        }
        guard let callback = SignInCallback.parse(callbackURL, expectedScheme: pending.scheme) else {
            emit(.signInFailed)
            return .failure(.invalidCallback)
        }
        switch callback {
        case .error(let error):
            emit(.signInFailed)
            return .failure(error == "access_denied" ? .cancelled : .provider(error))
        case .code(let code):
            let outcome = await transport.send(APIRequests.exchange(credentials, code: code, codeVerifier: pending.verifier))
            return finishSignIn(outcome, credentials: credentials, generation: started, epoch: epoch)
        }
    }

    /// The sign-in waiting for a return URL, taken (so it is used once) when it is `attempt`.
    private func takeWebSignIn(attempt: UUID) -> (attempt: UUID, verifier: String, scheme: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let pending = webSignIn, pending.attempt == attempt else { return nil }
        webSignIn = nil
        return pending
    }

    /// For the tests: starts waiting for a return URL as `signIn(with:)` does, without a browser.
    package func beginWebSignInForTests(verifier: String, scheme: String) -> UUID {
        let attempt = UUID()
        lock.lock()
        webSignIn = (attempt, verifier, scheme)
        lock.unlock()
        return attempt
    }

    package var generationForTests: Int { currentGeneration }

    private func finishSignIn(_ outcome: Result<HTTPResponse, TransportFailure>, credentials: RequestCredentials,
                              generation started: Int, epoch: Int) -> Result<SignedInCustomer, SignInFailure> {
        guard currentGeneration == started else {
            emit(.signInFailed)
            return .failure(.api(.cancelled))
        }
        switch outcome {
        case .failure(let failure):
            emit(.signInFailed)
            return .failure(.api(.from(failure)))
        case .success(let response) where response.status == 200:
            guard let session = SessionResponse.parse(response.body) else {
                emit(.signInFailed)
                return .failure(.api(.invalidResponse))
            }
            // Saved only if no reset() came since the sign-in started (checked under the same lock
            // reset uses, so a reset can't slip in between).
            guard sessions.save(session.token, projectKey: credentials.scope, epoch: epoch) else {
                emit(.signInFailed)
                return .failure(.api(.cancelled))
            }
            emit(.signInCompleted)
            return .success(session.customer)
        case .success(let response):
            emit(.signInFailed)
            return .failure(.api(.from(response, now: clock.now())))
        }
    }

    /// Whether a session is kept for this project. Reads the Keychain: not on the main thread.
    package var hasSession: Bool {
        guard let key = projectKey else { return false }
        return sessions.token(projectKey: sessionScope(key)) != nil
    }

    /// `GET /v1/auth/session`: who is signed in. A `401` clears the kept session.
    package func currentSession() async -> Result<SignedInCustomer?, APIFailure> {
        guard let credentials = credentials(session: true) else { return .failure(.notConfigured) }
        guard let request = APIRequests.getSession(credentials) else { return .success(nil) }
        switch await transport.send(request) {
        case .failure(let failure):
            return .failure(.from(failure))
        case .success(let response) where response.status == 200:
            guard response.body.count <= HTTPTransport.maxResponseBytes,
                  let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                  let customer = SessionResponse.parseCustomer(object["customer"]) else { return .failure(.invalidResponse) }
            return .success(customer)
        case .success(let response):
            let failure = APIFailure.from(response, now: clock.now())
            // Only the server saying the session is gone clears it (not a bad key or a proxy's 401).
            if failure.isInvalidSession, let token = credentials.sessionToken {
                sessions.clear(projectKey: credentials.scope, ifToken: token)
                return .success(nil)
            }
            return .failure(failure)
        }
    }

    /// Signs out: `DELETE /v1/auth/session` (once, best effort) and the kept session cleared
    /// whatever the answer.
    package func signOut() async {
        guard let credentials = credentials(session: true) else { return }
        if let token = credentials.sessionToken {
            sessions.clear(projectKey: credentials.scope, ifToken: token)
        }
        if let request = APIRequests.deleteSession(credentials) {
            _ = await transport.send(request)
        }
    }

    // MARK: Reset

    /// Clears identity, context, the session (revoked on the server, best effort) and the draft,
    /// drops any submission or sign-in still running, and replaces the install ID with a new one
    /// (so the next user's feedback can't be linked to this user's). Returns at once; the
    /// Keychain and the server are dealt with off the calling thread.
    package func reset() {
        // Read before the lock: the key provider and the base have locks of their own. The base
        // is read once, for the scope and the revoke both: the revoke goes to the API the session
        // came from, even if the app switches hosts before it is sent.
        let key = projectKey
        let base = currentBase
        let build = buildKind
        let scope = key.map { base.scope(projectKey: $0) }
        // Everything the next request could read changes under the same lock that bumps the
        // generation: a send that starts after it finds no draft, no identity or context, no
        // session in memory and the new install ID; one that started before it is cancelled.
        lock.lock()
        generation += 1
        let running = Array(submissions.values)
        submissions = [:]
        let hadWebSignIn = webSignIn != nil
        webSignIn = nil
        identity.clear()
        drafts.discard()
        // From here on every request to this host carries a new install ID (install IDs are per
        // host; only the host in use gets a new one). The old one only revokes the old session
        // below, and is then forgotten. With no old one, the revoke gets a throwaway ID, never
        // the new one (that would link the old session to the next user).
        let revokeInstallId = installIds.rotate(for: base) ?? InstallIDStore.makeID()
        // The memory copy of the session goes now; the Keychain and the server are dealt with off
        // this thread, with the key, install ID and token of this moment. Sessions kept under
        // other keys or bases go too (a later switch back must not sign the next user in as this
        // one).
        let cleared = scope.map { self.sessions.markCleared(projectKey: $0) }
        let epoch = key == nil ? nil : sessions.markAllCleared()
        lock.unlock()
        running.forEach { $0.cancel() }
        if hadWebSignIn { webAuth.cancel() }
        let sessions = sessions
        guard let key, let scope, let cleared, let epoch else {
            // No key: every stored session goes. Marked and deleted together off this thread, so
            // a session read back into memory in between can't make the delete skip.
            Task.detached(priority: .utility) { sessions.removeAll() }
            return
        }
        let transport = transport
        Task.detached(priority: .utility) {
            let token = sessions.removeStored(projectKey: scope, cleared: cleared.mark) ?? cleared.token
            sessions.removeAll(ifEpoch: epoch)
            guard let token else { return }
            let credentials = RequestCredentials(projectKey: key, installId: revokeInstallId, sessionToken: token,
                                                 base: base, build: build)
            if let request = APIRequests.deleteSession(credentials) { _ = await transport.send(request) }
        }
    }
}

extension NSLock {
    /// Runs `body` holding the lock (usable from async code, unlike `lock()` and `unlock()`).
    package func pintivLocked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// The current API base, behind a lock: the host the app configured (production by default), or
/// a debug override while one is set.
private final class BaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var configuredBase = APIBase.production
    private var override: APIBase?

    var value: APIBase {
        lock.lock()
        defer { lock.unlock() }
        return override ?? configuredBase
    }

    var configured: APIBase {
        lock.lock()
        defer { lock.unlock() }
        return configuredBase
    }

    /// Sets the configured host; returns whether it changed.
    func setConfigured(_ base: APIBase) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard base != configuredBase else { return false }
        configuredBase = base
        return true
    }

    func setOverride(_ base: APIBase?) {
        lock.lock()
        override = base
        lock.unlock()
    }
}
