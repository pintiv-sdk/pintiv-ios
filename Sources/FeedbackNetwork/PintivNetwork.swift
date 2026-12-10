import Foundation

/// The SDK's networking: config, submissions, the draft, identity and sign-in. Internal to the
/// package (`package` access): FeedbackUI is its only caller, and wires the public API to it.
///
/// Thread safety: every member may be called from any thread; state sits behind locks. The
/// `async` members run off the main thread (they are never main-actor isolated), and so do the
/// Keychain reads. Nothing here throws into the host app: every failure is a value.
package final class PintivNetwork: @unchecked Sendable {
    package static let shared = PintivNetwork(outboxDirectory: OutboxStore.defaultDirectory())

    /// How long `open()` waits for a first config before it opens with the app's own settings.
    package static let firstConfigWait: TimeInterval = 3
    /// How long an open with a config in use waits for the fresh one before it opens with the
    /// one it has (as the web SDK's `OPEN_WAIT_MS`).
    package static let openConfigWait: TimeInterval = 0.6
    /// The app coming back to the foreground asks for a config this old or older again.
    package static let foregroundRefreshAge: TimeInterval = 60

    package let clock: PintivClock
    package let transport: HTTPTransporting
    package let configStore: ConfigStore
    package let drafts: DraftStore
    package let identity: IdentityStore
    package let sessions: SessionStore
    package let installIds: InstallIDStore
    /// The last fetched config's Branding, kept between launches (the floating button's look
    /// before the first open).
    package let brandings: BrandingStore
    /// False for a network whose configs aren't the app's real ones (the debug stub's): it keeps
    /// no Branding and reads none.
    private let keepsBranding: Bool
    package let webAuth: WebAuthenticating
    /// The reports saved while offline, on disk (nil: none are saved; tests and the network's
    /// own users other than the app's).
    package let outbox: OutboxStore?
    /// Where the outbox's hashing key is kept (the Keychain in the app).
    private let secureStore: SecureStoring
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
    private var submissions: [UUID: Task<SubmitOutcome, Never>] = [:]
    private var outboxSink: (@Sendable (OutboxEvent) -> Void)?
    /// A flush of the outbox is running (one at a time).
    private var flushTask: Task<Int, Never>?
    /// The saved report a flush is sending now (so Discard knows it may still arrive). Guarded by
    /// `claimLock`, which is never taken while `lock` is held (so no disk work happens under
    /// `lock`, which the main thread may wait on).
    private var flushingItemId: String?
    private let claimLock = NSLock()
    /// Bumped when the saved reports are deleted (`reset()`, sign-out): a send or flush that
    /// started before neither saves nor sends anything after it.
    private var outboxEpoch = 0
    /// Saved reports that got a `5xx`, `408` or `401`: not tried again before `notBefore`
    /// (memory only; doubling from 30 s to 1 hour).
    private var outboxBackoff: [String: (failures: Int, notBefore: Date)] = [:]
    /// The per-install key the outbox's hashes are made with (read from the secure store once).
    /// Guarded by `keyLock` (taken before, never under, `lock`), as is `keyForgetPending`: a
    /// reset's delete of the stored key not yet done (whoever takes the lock first does it).
    private var outboxKeyCache: SymmetricKeyBox?
    private var keyForgetPending = false
    private let keyLock = NSLock()
    /// Set by `cancelFlush()`: the flush stops before its next report.
    private var flushStopRequested = false
    private var webSignIn: (attempt: UUID, verifier: String, scheme: String)?
    /// The config scheme last reported as unregistered (so the debug warning is logged once).
    private var warnedScheme: String?

    /// - Parameters:
    ///   - transport: the transport, given the base URL provider. Defaults to the real one.
    ///   - appURLSchemes: the URL schemes the app registers. Defaults to the main bundle's
    ///     `CFBundleURLTypes`.
    ///   - keepsBranding: whether fetched configs' Branding is kept for the next launch (false for
    ///     the debug stub's network, whose configs are made up).
    package init(clock: PintivClock = SystemClock(),
                 transport makeTransport: ((@escaping @Sendable () -> APIBase) -> HTTPTransporting)? = nil,
                 secureStore: SecureStoring = KeychainStore(),
                 defaults: UserDefaults = .standard,
                 webAuth: WebAuthenticating = SystemWebAuthenticator(),
                 deviceInfo: @escaping @Sendable () -> DeviceInfo = { DeviceInfo.current() },
                 appURLSchemes: @escaping @Sendable () -> Set<String> = { PintivNetwork.registeredURLSchemes() },
                 outboxDirectory: URL? = nil,
                 keepsBranding: Bool = true) {
        self.clock = clock
        outbox = outboxDirectory.map { OutboxStore(directory: $0, clock: clock) }
        let brandings = BrandingStore(defaults: defaults)
        self.brandings = brandings
        self.keepsBranding = keepsBranding
        var onFetched: (@Sendable (RemoteConfig, String) -> Void)?
        if keepsBranding {
            onFetched = { config, scope in brandings.save(config.branding, scope: scope) }
        }
        configStore = ConfigStore(clock: clock, onFetched: onFetched)
        drafts = DraftStore(clock: clock)
        identity = IdentityStore()
        sessions = SessionStore(secureStore: secureStore)
        self.secureStore = secureStore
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
        // The saved reports of the old host aren't listed or sent here, and the next flush (which
        // `configure` starts on a host change) deletes them (`savedReportExpired`, `hostChange`).
        // Not here: the first host given in a process (before `configure`, production) is no
        // switch, and an app launched on staging must keep its reports.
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

    /// The Branding kept from an earlier launch for the current project and API, while no config
    /// for them is in memory yet (at launch, before feedback first opens); nil once one is (its
    /// own Branding wins), without a project key, or with none kept. Memory and the defaults
    /// only: cheap on the main thread.
    package func keptBranding() -> BrandingConfig? {
        guard keepsBranding, let key = projectKey else { return nil }
        let scope = sessionScope(key)
        guard configStore.current(scope: scope) == nil else { return nil }
        return brandings.branding(scope: scope)
    }

    /// What `open()` can decide right now without waiting, from the config in use: nil when it
    /// must wait for a first config. Memory only: it never asks the API (`freshOpenDecision` does).
    package func immediateOpenDecision() -> OpenDecision? {
        guard let key = projectKey else { return .open(excludedScreenIds: []) }
        guard let config = configStore.current(scope: sessionScope(key)) else { return nil }
        return PintivNetwork.decision(for: config)
    }

    /// An open with a config in use asks for it again (within `ConfigStore`'s bounds), so a change
    /// made in the dashboard shows the next time feedback opens. Returns the open's wait: it
    /// waits for the answer `openConfigWait` at most, then gives the decision of the newest
    /// config (the fresh one when it came in time; otherwise the one in use, and the fresh one,
    /// kept when it arrives, is the next open's). Nil when there is nothing to wait for (no key,
    /// no config yet: `openDecision` waits for it; or past the bounds): the open goes on at once
    /// with `immediateOpenDecision`. Cheap on the main thread: a lock and the bounds' check; the
    /// request starts when the wait is awaited, off the main thread.
    ///
    /// - Parameter joinRunning: false for a capture that continues a flow whose open asked
    ///   already (the chooser's pick, the waiting pin's tap, the banner's accept): a request still
    ///   running is that open's, so it isn't waited for again; only a new one (past the 5 s gap)
    ///   is, as for any open.
    ///
    /// - Parameter placement: the named Send feedback button the open came from: its request
    ///   carries `X-Pintiv-Placement` (none when it joins a request already running).
    package func freshOpenDecision(joinRunning: Bool = true,
                                   placement: ConfigPlacement? = nil) -> (@Sendable () async -> OpenDecision?)? {
        guard let key = projectKey else { return nil }
        let scope = sessionScope(key)
        guard configStore.current(scope: scope) != nil,
              configStore.wouldRefresh(scope: scope, joinRunning: joinRunning) else { return nil }
        let store = configStore
        let transport = transport
        let clock = clock
        return { [weak self] in
            guard let self, let credentials = self.credentials(identity: true) else { return nil }
            if let task = store.refresh(credentials: credentials, transport: transport, joinRunning: joinRunning,
                                        placement: placement) {
                await PintivNetwork.wait(for: task, atMost: PintivNetwork.openConfigWait, clock: clock)
            }
            return store.current(scope: credentials.scope).map(PintivNetwork.decision(for:))
        }
    }

    /// Waits for `task`, or `seconds` on `clock`, whichever ends first (the task goes on).
    private static func wait(for task: Task<RemoteConfig?, Never>, atMost seconds: TimeInterval,
                             clock: PintivClock) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce<Void>(continuation)
            let timer = Task.detached(priority: .userInitiated) {
                do {
                    try await clock.sleep(seconds: seconds)
                } catch {
                    return
                }
                once.resume(())
            }
            Task.detached(priority: .userInitiated) {
                _ = await task.value
                timer.cancel()
                once.resume(())
            }
        }
    }

    /// The app came back to the foreground: a config in use that is `foregroundRefreshAge` old or
    /// more is asked for again, in the background, within the bounds. Without a config nothing is
    /// asked (FeedbackUI also calls it only once feedback was asked to open in the process). Call
    /// it off the main thread.
    package func refreshConfigOnForeground() {
        guard let key = projectKey else { return }
        let scope = sessionScope(key)
        guard let age = configStore.age(scope: scope), age >= PintivNetwork.foregroundRefreshAge || age < 0,
              configStore.wouldRefresh(scope: scope), let credentials = credentials(identity: true),
              credentials.scope == scope else { return }
        _ = configStore.refresh(credentials: credentials, transport: transport)
    }

    /// The decision after fetching the config (waiting at most `firstConfigWait`; the fetch goes
    /// on after that and fills the cache). Opens with the app's own settings when there's none.
    /// `placement`: the named Send feedback button the open came from (`X-Pintiv-Placement` on
    /// the request, when one is made).
    package func openDecision(placement: ConfigPlacement? = nil) async -> OpenDecision {
        guard let credentials = credentials(identity: true) else { return .open(excludedScreenIds: []) }
        let store = configStore
        let transport = transport
        let fetch = Task.detached(priority: .userInitiated) {
            await store.load(credentials: credentials, transport: transport, placement: placement)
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
                                display: config.display, buttons: config.buttons) : .disabled
    }

    package func refreshConfigInBackground() {
        guard projectKey != nil else { return }
        Task.detached(priority: .utility) { [self] in
            guard let credentials = self.credentials(identity: true) else { return }
            _ = await self.configStore.load(credentials: credentials, transport: self.transport)
        }
    }

    /// The person's update emails, when the app's identity covers them: the last config's
    /// `updates` (`via` `app`), only while the app's identity token is still the one of the
    /// person it was fetched for. Nil otherwise (no token, another person, `reset()`, a server
    /// without it): pintiv's own sign-in works as before. Memory only; never logged.
    package var appUpdates: AppUpdates? {
        guard let key = projectKey, let updates = configStore.current(scope: sessionScope(key))?.appUpdates,
              updates.belongs(to: identity.identityToken) else { return nil }
        return updates
    }

    /// `Pintiv.identify(token:)`: keeps the token; when it names another person (or none), the
    /// last person's updates are forgotten. Returns whether the person changed.
    @discardableResult
    package func identify(token: String?) -> Bool {
        let changed = identity.setIdentityToken(token)
        if changed { configStore.forgetAppUpdates() }
        return changed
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
    /// the same draft while one runs joins it. Never saves it in the outbox (`submitOrSave` does).
    package func submit(draftId: UUID) async -> Result<String?, APIFailure> {
        switch await submitOrSave(draftId: draftId, saveOffline: false) {
        case .sent(let id): return .success(id)
        case .failed(let failure): return .failure(failure)
        case .saved: return .failure(.network)
        }
    }

    /// As `submit(draftId:)`, but a send that fails for want of a connection (no response at all,
    /// or `408`, `429` or `5xx` once the retries are spent) is saved in the outbox, exactly as it
    /// was sent, and the draft dropped: `.saved`. It then sends itself later (`flushOutbox`). A
    /// refusal (any other `4xx`) is never saved. Without an outbox, it is `submit(draftId:)`.
    /// `start`: the moment the send began (`beginSubmitOrSave`): its draft, reset generation and
    /// outbox epoch. A reset since then cancels the send (`.failed(.cancelled)`, nothing sent);
    /// a sign-out since then keeps it from being saved. Nil: the send begins now.
    package func submitOrSave(draftId: UUID, saveOffline: Bool = true, snapshot: Draft? = nil,
                              start: SubmitStart? = nil) async -> SubmitOutcome {
        let snapshot = start?.snapshot ?? snapshot
        let task: Task<SubmitOutcome, Never> = lock.pintivLocked {
            if let running = submissions[draftId] { return running }
            let started = start?.generation ?? generation
            let epoch = start?.epoch
            let save = saveOffline && outbox != nil
            let task = Task.detached(priority: .userInitiated) { [self] in
                await self.performSubmit(draftId: draftId, generation: started, epoch: epoch, saveOffline: save,
                                         snapshot: snapshot)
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

    /// `submitOrSave` with the draft read now, before this returns, so a new draft (the next
    /// pin, made right after) can't take its place under the send.
    /// The reset generation and outbox epoch are read with the draft, under the reset's lock: a
    /// reset right after this (before the task runs) cancels the send, so the old user's comment
    /// is never sent under the next user's install.
    package func beginSubmitOrSave(draftId: UUID, saveOffline: Bool) -> Task<SubmitOutcome, Never> {
        let start = submitStart(draftId: draftId)
        return Task.detached(priority: .userInitiated) { [self] in
            await self.submitOrSave(draftId: draftId, saveOffline: saveOffline, start: start)
        }
    }

    /// What a send began with (`beginSubmitOrSave`).
    package struct SubmitStart: Sendable {
        package var snapshot: Draft?
        package var generation: Int
        package var epoch: Int
    }

    /// The live draft `draftId` (nil if another is live), with the reset generation and outbox
    /// epoch of the same moment (one locked read: a reset lands wholly before or after it).
    /// Memory only: cheap on the main thread.
    package func submitStart(draftId: UUID) -> SubmitStart {
        lock.pintivLocked {
            SubmitStart(snapshot: drafts.live().flatMap { $0.id == draftId ? $0 : nil },
                        generation: generation, epoch: outboxEpoch)
        }
    }

    /// Whether a submission of `draftId` is running (a session closed during "Sending…").
    package func isSubmitting(draftId: UUID) -> Bool {
        lock.pintivLocked { submissions[draftId] != nil }
    }

    /// Whether a failure means "no connection": no response at all, or `408`, `429` or `5xx`
    /// (once the retries are spent). Any other failure is a refusal, never saved.
    package static func isOffline(_ failure: APIFailure) -> Bool {
        switch failure {
        case .network, .server, .rateLimited, .unexpected(status: 408): return true
        default: return false
        }
    }

    private func performSubmit(draftId: UUID, generation started: Int, epoch startEpoch: Int?, saveOffline: Bool,
                               snapshot: Draft? = nil) async -> SubmitOutcome {
        guard currentGeneration == started else { return .failed(.cancelled) }
        let epoch = startEpoch ?? lock.pintivLocked { outboxEpoch }
        let (result, request) = await sendDraft(draftId: draftId, generation: started, saveOffline: saveOffline,
                                                snapshot: snapshot)
        guard currentGeneration == started else { return .failed(.cancelled) }
        switch result {
        case .success(let id):
            drafts.remove(id: draftId)
            emit(.submitted)
            return .sent(id)
        case .failure(.cancelled):
            return .failed(.cancelled)
        case .failure(let failure):
            if saveOffline, PintivNetwork.isOffline(failure), let request,
               save(request, draftId: draftId, generation: started, epoch: epoch) {
                return .saved
            }
            emit(.submitFailed)
            return .failed(failure)
        }
    }

    /// Saves the request in the outbox and drops the draft. False (nothing saved) when the
    /// outbox can't take it, or a reset or sign-out came since the send started.
    private func save(_ request: SavedRequest, draftId: UUID, generation started: Int, epoch: Int) -> Bool {
        guard let outbox, let key = outboxKey(create: true) else { return false }
        let credentials = request.credentials
        let item = OutboxItem(id: UUID().uuidString.lowercased(), idempotencyKey: request.idempotencyKey,
                              createdAt: clock.now(), projectKey: credentials.projectKey, scope: credentials.scope,
                              apiBase: (credentials.base ?? currentBase).urlString, installId: credentials.installId,
                              who: OutboxIdentity.who(projectKey: credentials.projectKey,
                                                      identityToken: credentials.identityToken, key: key),
                              sessionHash: OutboxIdentity.sessionHash(scope: credentials.scope,
                                                                      sessionToken: credentials.sessionToken, key: key),
                              meta: request.meta, screenshotBytes: request.screenshot?.count ?? 0,
                              comment: request.comment, process: PintivNetwork.processMark, epoch: epoch,
                              customerHash: customerHash(for: credentials))
        let current = { self.lock.pintivLocked { self.generation == started && self.outboxEpoch == epoch } }
        guard current() else { return false }
        // Under the claim lock, so the report a flush is sending is never deleted for room.
        let (saved, dropped) = claimLock.pintivLocked {
            outbox.add(item, screenshot: request.screenshot, images: request.images,
                       keeping: flushingItemId.map { Set([$0]) } ?? [])
        }
        guard saved else { return false }
        // A reset or sign-out while it was written: it must not stay.
        guard current() else {
            outbox.remove(id: item.id)
            return false
        }
        drafts.remove(id: draftId)
        emitOutbox(.saved)
        if !dropped.isEmpty { emitOutbox(.expired(.limit, count: dropped.count)) }
        return true
    }

    /// The customer fingerprint of the session a send carried, if it is still the session kept
    /// now (nil without a session, or when it has none: such a report waits for that session).
    private func customerHash(for credentials: RequestCredentials) -> String? {
        guard let token = credentials.sessionToken else { return nil }
        // One snapshot: a sign-in landing meanwhile can't pair its fingerprint with this session.
        let kept = sessions.sessionAndCustomer(projectKey: credentials.scope)
        guard kept.token == token else { return nil }
        return kept.customer
    }

    /// What a send sent, kept to save it in the outbox.
    private struct SavedRequest {
        var credentials: RequestCredentials
        var idempotencyKey: String
        var meta: Data
        var screenshot: Data?
        var images: [Data]
        var comment: String
    }

    private func sendDraft(draftId: UUID, generation started: Int, saveOffline: Bool,
                           snapshot: Draft? = nil) async -> (Result<String?, APIFailure>, SavedRequest?) {
        // A snapshot (a send held for Undo) was the live draft when the send began; a newer draft may
        // have replaced it since.
        guard let draft = snapshot ?? drafts.live(), draft.id == draftId else { return (.failure(.invalidRequest), nil) }
        guard let credentials = credentials(identity: true, session: true) else { return (.failure(.notConfigured), nil) }
        if let owner = draft.projectKey, owner != credentials.projectKey {
            // Written for another project (the key changed since): never sent to this one.
            drafts.remove(id: draftId)
            return (.failure(.invalidRequest), nil)
        }
        if let scope = draft.scope, scope != credentials.scope {
            // Written for another API (the host changed since): never sent to this one.
            drafts.remove(id: draftId)
            return (.failure(.invalidRequest), nil)
        }
        let config = configStore.current(scope: credentials.scope)
        if config?.enabled == false { return (.failure(.feedbackDisabled), nil) }
        let maxBytes = config?.maxUploadBytes ?? RemoteConfig.defaultMaxUploadBytes
        var meta: SubmissionMeta
        let screenshot: Data?
        switch SubmissionBuilder.build(draft, device: deviceInfo(), maxUploadBytes: maxBytes,
                                       context: identity.currentContext) {
        case .failure(let failure): return (.failure(failure), nil)
        case .success(let built): (meta, screenshot) = built
        }
        // The same key always carries the same meta: the first one sent is replayed.
        if let sent = draft.sentMeta {
            meta = sent
        } else if let recorded = drafts.recordSent(id: draft.id, idempotencyKey: draft.idempotencyKey, meta: meta) {
            meta = recorded
        }
        // The images go after the screenshot, in the draft's order: a changed set gets a new key
        // (`DraftStore.update`), so the same key always carries the same images.
        let images = draft.images
        guard let metaJSON = try? meta.jsonData(),
              let request = APIRequests.submission(credentials, idempotencyKey: draft.idempotencyKey,
                                                   metaJSON: metaJSON, screenshot: screenshot, images: images) else {
            return (.failure(.invalidRequest), nil)
        }
        let saved = SavedRequest(credentials: credentials, idempotencyKey: draft.idempotencyKey, meta: metaJSON,
                                 screenshot: screenshot, images: images, comment: meta.comment)
        var policy = retryPolicy
        // With the outbox, no answer at all is saved at once (the "saved" pill right after Send): no waits for
        // retries that can't get through. 408, 429 and 5xx keep their retries.
        if saveOffline { policy.retriesNetworkFailures = false }
        let sender = RetryingSender(transport: transport, clock: clock, policy: policy) { [weak self] in
            guard let self, self.currentGeneration == started else { return }
            self.emit(.retried)
        }
        let outcome = await sender.send(request)
        guard currentGeneration == started else { return (.failure(.cancelled), nil) }
        switch outcome {
        case .failure(let failure):
            return (.failure(.from(failure)), saved)
        case .success(let response) where response.isSuccess:
            return (.success(SubmissionBuilder.submissionId(from: response)), nil)
        case .success(let response):
            let failure = APIFailure.from(response, now: clock.now())
            if failure.isInvalidSession, let token = credentials.sessionToken {
                sessions.clear(projectKey: credentials.scope, ifToken: token)
            }
            if failure == .feedbackDisabled { configStore.markDisabled(scope: credentials.scope) }
            return (.failure(failure), saved)
        }
    }

    // MARK: Outbox

    /// A random mark of this process: a drop deletes every report saved by an earlier one.
    private static let processMark = UUID().uuidString.lowercased()
    /// The secure store's account for the outbox's hashing key.
    static let outboxKeyAccount = "outbox.key"
    /// For the debug stub's secure store.
    package static var outboxKeyAccountForDebug: String { outboxKeyAccount }

    /// Where the outbox's events go (FeedbackUI turns them into `PintivEvent`s).
    package func setOutboxEventSink(_ sink: (@Sendable (OutboxEvent) -> Void)?) {
        lock.pintivLocked { outboxSink = sink }
    }

    private func emitOutbox(_ event: OutboxEvent) {
        let sink = lock.pintivLocked { outboxSink }
        PintivNetLog.debug("outbox event \(event)")
        sink?(event)
    }

    /// The per-install key the outbox's one-way hashes are made with (HMAC-SHA256), so a hash on
    /// disk can't be matched against guessed user IDs off the device. Kept in the secure store
    /// (the Keychain), made on the first save; nil when it can't be read (before the first unlock).
    /// Reads the Keychain: off the main thread.
    private func outboxKey(create: Bool) -> Data? {
        keyLock.pintivLocked {
            if keyForgetPending {
                // A reset forgot it: the stored one goes first, so it is never read back.
                secureStore.delete(account: PintivNetwork.outboxKeyAccount)
                keyForgetPending = false
            }
            if let cached = outboxKeyCache { return cached.data }
            let read = secureStore.readResult(account: PintivNetwork.outboxKeyAccount)
            if case .found(let text) = read, let stored = Data(base64Encoded: text), stored.count == 32 {
                outboxKeyCache = SymmetricKeyBox(data: stored)
                return stored
            }
            // Only when the store says there's none (not when it can't be read now).
            guard create, read == .notFound else { return nil }
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
            let made = Data(bytes)
            guard secureStore.write(made.base64EncodedString(), account: PintivNetwork.outboxKeyAccount) else { return nil }
            outboxKeyCache = SymmetricKeyBox(data: made)
            return made
        }
    }

    /// Deletes every saved report (off the calling thread), reporting them as expired for
    /// `reason`, and stops a flush running: from now on nothing saved before is sent, and a send
    /// that started before saves nothing. With `forgetKey`, the hashing key goes too (`reset()`).
    private func dropOutbox(reason: OutboxExpiry, forgetKey: Bool = false) {
        guard let outbox else { return }
        if forgetKey {
            // In memory at once; the stored key is deleted off this thread (or by the next read).
            keyLock.pintivLocked {
                outboxKeyCache = nil
                keyForgetPending = true
            }
        }
        let (epoch, flushing): (Int, Task<Int, Never>?) = lock.pintivLocked {
            outboxEpoch += 1
            outboxBackoff = [:]
            let running = flushTask
            flushTask = nil
            return (outboxEpoch, running)
        }
        flushing?.cancel()
        let mark = PintivNetwork.processMark
        let secureStore = secureStore
        Task.detached(priority: .utility) { [weak self] in
            if forgetKey, let self {
                self.keyLock.pintivLocked {
                    guard self.keyForgetPending else { return }
                    secureStore.delete(account: PintivNetwork.outboxKeyAccount)
                    self.keyForgetPending = false
                }
            }
            // Every report saved before the drop: by an earlier process, or by this one under an
            // earlier epoch. (Not by the clock: a clock set back must not keep one.)
            let count = outbox.removeAll { $0.process != mark || $0.epoch < epoch }
            if count > 0 { self?.emitOutbox(.expired(reason, count: count)) }
        }
    }

    /// Who is signed in now, as the outbox's hashes, with what a resend would carry.
    private struct OutboxUser {
        var projectKey: String
        var base: APIBase
        var scope: String
        var installId: String
        var identityToken: String?
        var sessionToken: String?
        var who: String
        var session: String?
        /// The current session's customer fingerprint (nil without a session, or without one).
        var customer: String?
    }

    /// The current user (nil without a project key or the hashing key). Reads the Keychain.
    private func outboxUser() -> OutboxUser? {
        guard let projectKey, let key = outboxKey(create: false) else { return nil }
        let base = currentBase
        let scope = base.scope(projectKey: projectKey)
        let identityToken = identity.identityToken
        // The session and its customer from one snapshot (never one customer's fingerprint with
        // another's session).
        let (sessionToken, customer) = sessions.sessionAndCustomer(projectKey: scope)
        return OutboxUser(projectKey: projectKey, base: base, scope: scope, installId: installIds.installId(for: base),
                          identityToken: identityToken, sessionToken: sessionToken,
                          who: OutboxIdentity.who(projectKey: projectKey, identityToken: identityToken, key: key),
                          session: OutboxIdentity.sessionHash(scope: scope, sessionToken: sessionToken, key: key),
                          customer: customer)
    }

    /// Whether `item` is the current user's, here: the same project, host and install, the same
    /// identified user (or both anonymous) and, if it was made in a session, that session or a
    /// newer one of the same customer (both fingerprints known and equal; without either, that
    /// session only). One made signed out is anyone's here who is the same identified user (it
    /// is sent signed out). A different customer's never matches.
    private func belongs(_ item: OutboxItem, to user: OutboxUser) -> Bool {
        item.projectKey == user.projectKey && item.scope == user.scope && item.installId == user.installId
            && item.who != OutboxIdentity.unknown && item.who == user.who
            && PintivNetwork.sameSessionUser(item, user)
            && !isDropped(item)
    }

    private static func sameSessionUser(_ item: OutboxItem, _ user: OutboxUser) -> Bool {
        guard let itemSession = item.sessionHash else { return true }
        guard user.session != nil else { return false }
        if itemSession == user.session { return true }
        guard let itemCustomer = item.customerHash, let userCustomer = user.customer else { return false }
        return itemCustomer == userCustomer
    }

    /// Whether a drop (reset, sign-out) in this process covers `item`, even before its files are
    /// gone: then it is neither listed nor sent.
    private func isDropped(_ item: OutboxItem) -> Bool {
        let epoch = lock.pintivLocked { outboxEpoch }
        guard epoch > 0 else { return false }
        return item.process != PintivNetwork.processMark || item.epoch < epoch
    }

    /// The current user's reports waiting to be sent (for this project, host and install, and
    /// the user identified now), oldest first; another user's are never listed. Those older than
    /// 7 days are deleted first. Reads the disk and the Keychain: off the main thread.
    package func savedReports() -> [OutboxItem] {
        guard let outbox else { return [] }
        expireOld(outbox)
        guard let user = outboxUser() else { return [] }
        return outbox.items().filter { self.belongs($0, to: user) }
    }

    /// A saved report's masked JPEG. Reads the disk: off the main thread.
    package func savedScreenshot(_ item: OutboxItem) -> Data? {
        guard case .data(let data) = outbox?.screenshot(for: item) else { return nil }
        return data
    }

    /// Whether any report waits (any project), by listing the folder only.
    package var hasSavedReports: Bool {
        guard let outbox else { return false }
        return !outbox.isEmpty
    }

    /// "Discard": deletes the current user's saved report `id`. Returns whether it was deleted:
    /// false when it isn't theirs, is gone, or is being sent at this moment (it then arrives, and
    /// counts as sent; it can't be taken back).
    @discardableResult
    package func discardSavedReport(id: String) -> Bool {
        guard let outbox, let user = outboxUser() else { return false }
        let removed: OutboxItem? = claimLock.pintivLocked {
            guard flushingItemId != id else { return nil }
            // Under the claim lock, so a flush can't start sending it meanwhile.
            guard let item = outbox.item(id: id), belongs(item, to: user) else { return nil }
            return outbox.remove(id: id)
        }
        guard removed != nil else { return false }
        emitOutbox(.discarded)
        return true
    }

    private func expireOld(_ outbox: OutboxStore) {
        let expired = outbox.removeExpired()
        if !expired.isEmpty { emitOutbox(.expired(.age, count: expired.count)) }
    }

    /// Sends the saved reports for the configured project, oldest first and one at a time, each
    /// with its own Idempotency-Key (so a report whose answer was lost is never made twice). A
    /// report waits while another user is signed in (its `who` must match now's, and one made in
    /// a session needs that session or a newer one of the same customer: `belongs`). Stops at no network, `429`, the project turned off, or files that can't be read
    /// yet (before the first unlock), to go on at the next trigger; goes past a `5xx`, `408` or
    /// `401` (that report waits, backing off). A refusal deletes it. Reports of another host
    /// (or from before a reset) are deleted unsent. One flush at a time: a call while one runs
    /// joins it. Returns how many were sent.
    @discardableResult
    package func flushOutbox() async -> Int {
        guard let outbox else { return 0 }
        let task: Task<Int, Never> = lock.pintivLocked {
            if let running = flushTask { return running }
            let started = generation
            let epoch = outboxEpoch
            flushStopRequested = false
            let task = Task.detached(priority: .utility) { [self] in
                await self.performFlush(outbox, generation: started, epoch: epoch)
            }
            flushTask = task
            return task
        }
        let sent = await task.value
        lock.pintivLocked {
            if flushTask == task { flushTask = nil }
        }
        return sent
    }

    /// Stops a flush after the report it is sending (the app's background time ran out): that
    /// one isn't cut off mid-upload; no other starts.
    package func cancelFlush() {
        lock.pintivLocked { if flushTask != nil { flushStopRequested = true } }
    }

    /// Whether a flush is sending the saved report `id` right now.
    package func isFlushing(id: String) -> Bool {
        claimLock.pintivLocked { flushingItemId == id }
    }

    private func performFlush(_ outbox: OutboxStore, generation started: Int, epoch: Int) async -> Int {
        expireOld(outbox)
        guard let key = projectKey else { return 0 }
        let scope = sessionScope(key)
        // Saved for another host (the app switched, now or at an earlier launch): never sent there.
        for item in outbox.items() where item.projectKey == key && item.scope != scope {
            if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.hostChange, count: 1)) }
        }
        if configStore.current(scope: scope)?.enabled == false { return 0 }
        guard let firstUser = outboxUser() else { return 0 }
        // Saved before a reset (the install ID changed since): never sent as the next user.
        for item in outbox.items() where item.projectKey == key && item.scope == scope
            && item.installId != firstUser.installId {
            if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.signOut, count: 1)) }
        }
        let ids = outbox.items().filter { $0.projectKey == key && $0.scope == scope }.map(\.id)
        var sent = 0
        defer { if sent > 0 { emitOutbox(.flushed(count: sent)) } }
        for id in ids {
            if Task.isCancelled { break }
            // Who is signed in now (a sign-out or another user's sign-in counts at once).
            guard let user = outboxUser(), user.scope == scope else { break }
            let now = clock.now()
            // Claimed under the claim lock: the report as it is on disk now (a Discard or a drop
            // meanwhile means it's gone), and no reset or sign-out since the flush started.
            let claimed: OutboxItem? = claimLock.pintivLocked {
                let (current, waiting) = lock.pintivLocked {
                    (generation == started && outboxEpoch == epoch, outboxBackoff[id].map { $0.notBefore > now } ?? false)
                }
                guard current, !waiting, !Task.isCancelled, !lock.pintivLocked({ flushStopRequested }) else { return nil }
                guard let item = outbox.item(id: id), belongs(item, to: user) else { return nil }
                flushingItemId = id
                return item
            }
            guard let item = claimed else {
                if lock.pintivLocked({ generation != started || outboxEpoch != epoch || flushStopRequested }) { break }
                continue
            }
            let screenshot: Data?
            switch outbox.screenshot(for: item) {
            case .none:
                screenshot = nil
            case .data(let data):
                screenshot = data
            case .unreadable:
                // Protected until the first unlock (or a passing error): try again later.
                claimLock.pintivLocked { flushingItemId = nil }
                return sent
            case .missing:
                claimLock.pintivLocked { flushingItemId = nil }
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
                continue
            }
            let images: [Data]
            switch outbox.images(for: item) {
            case .none:
                images = []
            case .data(let data):
                images = data
            case .unreadable:
                claimLock.pintivLocked { flushingItemId = nil }
                return sent
            case .missing:
                claimLock.pintivLocked { flushingItemId = nil }
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
                continue
            }
            // A report made in a session goes with the current session (the same one, or a newer
            // one of the same customer: `belongs`); one made signed out goes signed out.
            let credentials = RequestCredentials(projectKey: key, installId: item.installId,
                                                 identityToken: item.who == OutboxIdentity.anonymous ? nil : user.identityToken,
                                                 sessionToken: item.sessionHash == nil ? nil : user.sessionToken,
                                                 base: user.base, build: buildKind)
            guard let request = APIRequests.submission(credentials, idempotencyKey: item.idempotencyKey,
                                                       metaJSON: item.meta, screenshot: screenshot, images: images) else {
                claimLock.pintivLocked { flushingItemId = nil }
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
                continue
            }
            // The last check before it goes: no reset or sign-out came while it was read.
            guard lock.pintivLocked({ generation == started && outboxEpoch == epoch }) else {
                claimLock.pintivLocked { flushingItemId = nil }
                break
            }
            let outcome = await transport.send(request)
            switch outcome {
            case .success(let response) where response.isSuccess || response.status == 409:
                // 409: this key was used already; the same bytes went under it, so it arrived.
                // Removed while still claimed (Discard can't take it meanwhile). Counted as sent
                // unless a drop (reset, sign-out) already deleted and reported it.
                lock.pintivLocked { outboxBackoff[item.id] = nil }
                let removed = claimLock.pintivLocked { () -> OutboxItem? in
                    defer { flushingItemId = nil }
                    return outbox.remove(id: item.id)
                }
                if removed != nil {
                    sent += 1
                    let waited = max(0, Int(clock.now().timeIntervalSince(item.createdAt).rounded()))
                    emitOutbox(.sent(waitSeconds: waited))
                }
                continue
            default:
                claimLock.pintivLocked { flushingItemId = nil }
            }
            // A reset or sign-out meanwhile: the answer is dropped (the outbox is being emptied).
            guard lock.pintivLocked({ generation == started && outboxEpoch == epoch }) else { break }
            switch outcome {
            case .failure(.network), .failure(.cancelled):
                return sent
            case .failure(.invalidRequest):
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
            case .success(let response):
                let failure = APIFailure.from(response, now: clock.now())
                switch failure {
                case .rateLimited:
                    return sent
                case .feedbackDisabled:
                    configStore.markDisabled(scope: scope)
                    return sent
                case .server, .unexpected(status: 408), .unauthorized:
                    // It waits (the identity token or session may have run out), backing off so
                    // it isn't uploaded again at every trigger.
                    if failure.isInvalidSession, let token = user.sessionToken {
                        sessions.clear(projectKey: scope, ifToken: token)
                    }
                    backOff(item.id, now: clock.now())
                default:
                    // Refused (400, 413, 415, …): it will never be taken.
                    if outbox.remove(id: item.id) != nil {
                        emit(.submitFailed)
                        emitOutbox(.expired(.refused, count: 1))
                    }
                }
            }
        }
        return sent
    }

    /// The next try of a report that got a `5xx`, `408` or `401`: 30 s, doubling, at most 1 hour.
    private func backOff(_ id: String, now: Date) {
        lock.pintivLocked {
            let failures = (outboxBackoff[id]?.failures ?? 0) + 1
            let delay = min(3600, 30 * pow(2, Double(min(failures - 1, 7))))
            outboxBackoff[id] = (failures, now.addingTimeInterval(delay))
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
            // reset uses, so a reset can't slip in between). With it, the customer's fingerprint
            // (a keyed hash of the verified address, never the address), so a report saved
            // offline in an earlier session of the same customer sends with this one.
            let customer = (outbox == nil ? nil : outboxKey(create: true)).flatMap {
                OutboxIdentity.customerHash(scope: credentials.scope, email: session.customer.email, key: $0)
            }
            guard sessions.save(session.token, projectKey: credentials.scope, epoch: epoch, customer: customer) else {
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
        // The saved reports were the signed-in person's: they go with the session.
        dropOutbox(reason: .signOut)
        if let request = APIRequests.deleteSession(credentials) {
            _ = await transport.send(request)
        }
    }

    // MARK: Reset

    /// Clears identity, context, the session (revoked on the server, best effort), the draft and
    /// the Branding kept for the next launch,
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
        // The config in memory stays (as before), without anything about the person.
        configStore.forgetAppUpdates()
        drafts.discard()
        // From here on every request to this host carries a new install ID (install IDs are per
        // host; only the host in use gets a new one). The old one only revokes the old session
        // below, and is then forgotten. With no old one, the revoke gets a throwaway ID, never
        // the new one (that would link the old session to the next user).
        let revokeInstallId = installIds.rotate(for: base) ?? InstallIDStore.makeID()
        // The Branding kept for the next launch goes too (the config in memory stays, as before).
        if keepsBranding { brandings.clear() }
        // The memory copy of the session goes now; the Keychain and the server are dealt with off
        // this thread, with the key, install ID and token of this moment. Sessions kept under
        // other keys or bases go too (a later switch back must not sign the next user in as this
        // one).
        let cleared = scope.map { self.sessions.markCleared(projectKey: $0) }
        let epoch = key == nil ? nil : sessions.markAllCleared()
        lock.unlock()
        running.forEach { $0.cancel() }
        if hadWebSignIn { webAuth.cancel() }
        // The saved reports and their hashing key go (off this thread), and a flush still running
        // stops.
        dropOutbox(reason: .signOut, forgetKey: true)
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

/// The outbox's hashing key, as held in memory.
private struct SymmetricKeyBox: Sendable {
    let data: Data
}
