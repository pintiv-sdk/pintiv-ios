import Foundation

/// The SDK's networking: config, submissions, the draft, identity and sign-in. Internal to the
/// package (`package` access): FeedbackUI is its only caller, and wires the public API to it.
///
/// Thread safety: every member may be called from any thread; state sits behind locks. The
/// `async` members run off the main thread (they are never main-actor isolated), and so do the
/// Keychain reads. Nothing here throws into the host app: every failure is a value.
package final class PintivNetwork: @unchecked Sendable {
    package static let shared = PintivNetwork(outboxDirectory: OutboxStore.defaultDirectory(),
                                              draftDirectory: DraftFile.defaultDirectory(),
                                              fixAnswersDirectory: PintivNetwork.fixAnswersDirectory())

    /// How long `open()` waits for a first config before it opens with the app's own settings.
    package static let firstConfigWait: TimeInterval = 3
    /// How long an open with a config in use waits for the fresh one before it opens with the
    /// one it has (as the web SDK's `OPEN_WAIT_MS`).
    package static let openConfigWait: TimeInterval = 0.6

    package let clock: PintivClock
    package let transport: HTTPTransporting
    package let configStore: ConfigStore
    /// The change signal's long poll (`ConfigChangeWatcher`): FeedbackUI says when it may run.
    package let configChanges: ConfigChangeWatcher
    package let drafts: DraftStore
    package let identity: IdentityStore
    package let sessions: SessionStore
    package let installIds: InstallIDStore
    /// Whether anything about a person was set since the last `reset()` (kept across launches).
    package let resetMarker: ResetMarker
    /// The last fetched config's Branding, kept between launches (the floating button's look
    /// before the first open).
    package let brandings: BrandingStore
    /// The last fetched config's `stuckSignals`, kept between launches ("Where people get stuck").
    package let stuckFlags: StuckSignalsFlagStore
    /// False for a network whose configs aren't the app's real ones (the debug stub's): it keeps
    /// no Branding and reads none.
    private let keepsBranding: Bool
    package let webAuth: WebAuthenticating
    /// The reports saved while offline, on disk (nil: none are saved; tests and the network's
    /// own users other than the app's).
    package let outbox: OutboxStore?
    /// The answers to "Is this fixed for you?" waiting on the device (nil: none are saved).
    /// (An outbox of their own: the saved reports' store, caps and file handling.)
    package let fixAnswers: OutboxStore?
    /// Whether this install has sent feedback (`FixAskReporterMarker`).
    package let reporterMarker: FixAskReporterMarker
    /// Where the outbox's hashing key is kept (the Keychain in the app).
    private let secureStore: SecureStoring
    package let deviceInfo: @Sendable () -> DeviceInfo
    /// The URL schemes the host app registers (`CFBundleURLTypes`), lowercase.
    private let appURLSchemes: @Sendable () -> Set<String>

    private let lock = NSLock()
    private var projectKeyProvider: @Sendable () -> String? = { nil }
    private var buildKindProvider: @Sendable () -> BuildKind = { .store }
    private var eventSink: (@Sendable (NetworkEvent, SubmitFailureReason?) -> Void)?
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
    /// Reports the composer's own send wrote to the outbox before sending (so a send cut short
    /// by the app's end isn't lost) and is still sending: a flush never takes them, My feedback
    /// doesn't list them and Discard can't delete them. Guarded by `claimLock`.
    private var sendingIds: Set<String> = []
    /// Drafts held for Undo's seconds (the person was told "Sent"; the upload waits). A reset in
    /// those seconds keeps such a draft as a saved report of its sender. Guarded by `lock`.
    private var heldDraftIds: Set<UUID> = []
    /// The copy on the device of each comment held for Undo (its outbox item's ID, written at the
    /// tap: `writeHeldCopy`), claimed as being sent so nothing in this launch sends or lists it.
    /// The send adopts it; Undo deletes it; a reset, a host switch or pintiv's own error guard
    /// keeps it as a saved report. One the app's end leaves behind is sent at a later launch.
    private var heldCopies: [UUID: String] = [:]
    /// Drafts whose person was told "Sent" (online at Send): kept for later, they're saved quiet.
    /// At most 64 (the oldest go).
    private var quietDraftIds: [UUID] = []
    /// How many quiet reports flushes have sent (since launch): the outbox's pill leaves them out.
    private var quietSentCount = 0
    package var quietReportsSent: Int { lock.pintivLocked { quietSentCount } }
    /// The reports that landed since launch, by idempotency key, with the feedback ID they landed as
    /// (a just-sent pin's thread, Edit, Archive and Delete use it). At most 64 (the oldest go).
    /// Guarded by `lock`.
    private var landedKeys: [String: String] = [:]
    private let claimLock = NSLock()
    /// Bumped when the saved reports are deleted (`reset()`, sign-out): a send or flush that
    /// started before neither saves nor sends anything after it.
    private var outboxEpoch = 0
    /// Whether saved reports may be uploaded now (`Pintiv.isEnabled`: an app turns it off to
    /// withdraw consent). Read at each flush and before each report it sends.
    private var uploadsAllowedProvider: @Sendable () -> Bool = { true }
    /// The per-install key the outbox's hashes are made with (read from the secure store once).
    /// Guarded by `keyLock` (taken before, never under, `lock`), as is `keyForgetPending`: a
    /// reset's delete of the stored key not yet done (whoever takes the lock first does it).
    private var outboxKeyCache: SymmetricKeyBox?
    private var keyForgetPending = false
    private let keyLock = NSLock()
    /// Set by `cancelFlush()`: the flush stops before its next report.
    private var flushStopRequested = false
    /// The kinds of wait (`OutboxWait`) something outside the timer has ended since the last flush
    /// started (the network came back, a new identity token or a sign-in): that flush doesn't hold
    /// back the reports waiting for them. Guarded by `lock`.
    private var liftedWaits: Set<String> = []
    private var webSignIn: (attempt: UUID, verifier: String, scheme: String)?
    /// The config scheme last reported as unregistered (so the debug warning is logged once).
    private var warnedScheme: String?

    /// - Parameters:
    ///   - transport: the transport, given the base URL provider. Defaults to the real one.
    ///   - appURLSchemes: the URL schemes the app registers. Defaults to the main bundle's
    ///     `CFBundleURLTypes`.
    ///   - keepsBranding: whether fetched configs' Branding is kept for the next launch (false for
    ///     the debug stub's network, whose configs are made up).
    @_optimize(size)
    package init(clock: PintivClock = SystemClock(),
                 transport makeTransport: ((@escaping @Sendable () -> APIBase) -> HTTPTransporting)? = nil,
                 secureStore: SecureStoring = KeychainStore(),
                 defaults: UserDefaults = .standard,
                 webAuth: WebAuthenticating = SystemWebAuthenticator(),
                 deviceInfo: @escaping @Sendable () -> DeviceInfo = { DeviceInfo.current() },
                 appURLSchemes: @escaping @Sendable () -> Set<String> = { PintivNetwork.registeredURLSchemes() },
                 outboxDirectory: URL? = nil,
                 draftDirectory: URL? = nil,
                 keepsBranding: Bool = true,
                 fixAnswersDirectory: URL? = nil) {
        self.clock = clock
        outbox = outboxDirectory.map { OutboxStore(directory: $0, clock: clock) }
        fixAnswers = fixAnswersDirectory.map { OutboxStore(directory: $0, clock: clock) }
        reporterMarker = FixAskReporterMarker(defaults: defaults)
        let brandings = BrandingStore(defaults: defaults)
        self.brandings = brandings
        self.keepsBranding = keepsBranding
        let stuckFlags = StuckSignalsFlagStore(defaults: defaults)
        self.stuckFlags = stuckFlags
        let configObservers = ConfigObserverBox()
        self.configObservers = configObservers
        let configChanges = ConfigChangeWatcher(clock: clock)
        self.configChanges = configChanges
        let onFetched: @Sendable (RemoteConfig, String) -> Void = { config, scope in
            configChanges.configFetched(config)
            if keepsBranding {
                brandings.save(config.branding, scope: scope)
                stuckFlags.save(on: config.stuckSignals, day: StuckSignalRules.utcDay(clock.now()), scope: scope,
                                excludedScreens: config.excludedScreenIds)
            }
            configObservers.notify(config, scope: scope)
        }
        configStore = ConfigStore(clock: clock, onFetched: onFetched,
                                  onRevalidated: { config, _ in configChanges.configFetched(config) })
        drafts = DraftStore(clock: clock, file: draftDirectory.map { DraftFile(directory: $0, clock: clock) })
        identity = IdentityStore()
        sessions = SessionStore(secureStore: secureStore)
        self.secureStore = secureStore
        installIds = InstallIDStore(defaults: defaults)
        resetMarker = ResetMarker(defaults: defaults)
        self.webAuth = webAuth
        self.deviceInfo = deviceInfo
        self.appURLSchemes = appURLSchemes
        let baseBox = BaseBox()
        let provider: @Sendable () -> APIBase = { baseBox.value }
        transport = makeTransport?(provider) ?? HTTPTransport(base: provider)
        self.baseBox = baseBox
        configChanges.setSource(ConfigChangeWatcher.Source(
            current: { [weak self] in self?.configChangeSignal() },
            wait: { [weak self] since in
                guard let self else { return .failure(.cancelled) }
                return await self.waitForConfigChange(since: since)
            },
            refetch: { [weak self] reason in
                guard let self else { return .stopped }
                return await self.refetchConfig(for: reason)
            }))
    }

    private let baseBox: BaseBox
    private let configObservers: ConfigObserverBox

    // MARK: Settings

    /// Called with each config fetched in this launch (an open's, the tour's, the foreground's)
    /// and its scope, off the main thread: App Review starts or stops on it. It must be cheap.
    package func setConfigObserver(_ observer: (@Sendable (RemoteConfig, String) -> Void)?) {
        configObservers.set(observer)
    }

    package func setProjectKeyProvider(_ provider: @escaping @Sendable () -> String?) {
        lock.lock()
        projectKeyProvider = provider
        lock.unlock()
    }

    /// What `X-Pintiv-Build` says (`.store` until set). Called for every request (the header goes on
    /// the in-app features' routes, the config, App Review's and submissions only), from any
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

    /// Whether saved reports may be uploaded (`Pintiv.isEnabled`). Called from any thread: it
    /// must be cheap and never block.
    package func setUploadsAllowedProvider(_ provider: @escaping @Sendable () -> Bool) {
        lock.pintivLocked { uploadsAllowedProvider = provider }
        configStore.setMayFetchForPerson(provider)
    }

    private var uploadsAllowed: Bool {
        let provider = lock.pintivLocked { uploadsAllowedProvider }
        return provider()
    }

    /// For tests: what the uploads provider says now.
    package var uploadsAllowedForTests: Bool { uploadsAllowed }

    /// Whether saved answers to "Is this fixed for you?" may go now (`Pintiv.isEnabled`).
    var uploadsAllowedNow: Bool { uploadsAllowed }

    package func setEventSink(_ sink: (@Sendable (NetworkEvent) -> Void)?) {
        let wrapped: (@Sendable (NetworkEvent, SubmitFailureReason?) -> Void)? = sink.map { sink in
            { @Sendable event, _ in sink(event) }
        }
        setEventSink(withReason: wrapped)
    }

    /// As `setEventSink(_:)`, with why a `submitFailed` failed (nil for every other event).
    package func setEventSink(withReason sink: (@Sendable (NetworkEvent, SubmitFailureReason?) -> Void)?) {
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
        configChanges.reset()
        // In memory only: `configure` sets the host at every launch (staging too), and the kept
        // draft on disk carries its own host, checked before it is ever offered.
        drafts.forgetMemory()
        // The saved reports of the old host aren't listed or sent here, and the next flush (once
        // the app has been active 3 s or feedback opens, never at `configure` itself) deletes them
        // (`savedReportExpired`, `hostChange`).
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
        configChanges.reset()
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

    package func emit(_ event: NetworkEvent, reason: SubmitFailureReason? = nil) {
        lock.lock()
        let sink = eventSink
        lock.unlock()
        PintivNetLog.debug("event \(event.rawValue)\(reason.map { " (\($0.rawValue))" } ?? "")")
        sink?(event, reason)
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
            guard let self, let credentials = self.credentials(identity: true, session: true) else { return nil }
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

    /// The app came back to the foreground: the config is asked for again, in the background,
    /// whatever its age or `cacheSeconds` (`refreshConfig(kind: .moment)`). FeedbackUI calls it
    /// only when something of pintiv's shows or did in this process. Call it off the main thread.
    package func refreshConfigOnForeground() {
        refreshConfig(kind: .moment)
    }

    /// Every config request carries the identity token and the pintiv session kept (the config's
    /// "Is this fixed for you?" is the person's, whichever request fetched it: a person known only
    /// by their pintiv sign-in gets theirs too).
    ///
    /// Asks the API for the config now, in the background, within the bounds of `kind` (the
    /// launch with pintiv on screen, the foreground, an open). The answer
    /// replaces the copy, and the config observer hears of it, so what shows can follow. A
    /// request already running is shared. Returns whether one is running for it (false: no key,
    /// or past the bounds). Call it off the main thread (the identity token is read from the
    /// Keychain).
    @discardableResult
    package func refreshConfig(kind: ConfigFetchKind) -> Bool {
        // Nothing while the app has pintiv off (`isEnabled`), as the background refresh.
        guard uploadsAllowed, let key = projectKey else { return false }
        let scope = sessionScope(key)
        guard configStore.wouldRefresh(scope: scope, kind: kind), let credentials = credentials(identity: true, session: true),
              credentials.scope == scope else { return false }
        return configStore.refresh(credentials: credentials, transport: transport, kind: kind) != nil
    }

    // MARK: The change signal

    /// The config in use for the current project and API, for the change signal: its version and
    /// whether it allows waiting. Nil without a key, a config or a version (or with pintiv off).
    func configChangeSignal() -> ConfigChangeWatcher.Signal? {
        guard uploadsAllowed, let key = projectKey,
              let config = configStore.current(scope: sessionScope(key)), let version = config.configVersion else {
            return nil
        }
        return ConfigChangeWatcher.Signal(version: version, enabled: config.configChangesEnabled)
    }

    /// `GET /v1/sdk/config/changes?since=` (the key and install ID only; no identity, no session,
    /// so no Keychain read). Off the main thread; a cancelled task cancels the request.
    func waitForConfigChange(since: String) async -> Result<HTTPResponse, TransportFailure> {
        guard uploadsAllowed, let credentials = credentials() else { return .failure(.invalidRequest) }
        return await transport.send(APIRequests.configChanges(credentials, since: since))
    }

    /// Fetches the config again for the change signal (`If-None-Match` with the copy's `ETag`),
    /// as `refreshConfig` does, waiting for the answer: `fetched` for a `200` (applied, and what
    /// shows restyles through the config observer) or a `304`. Off the main thread (the identity
    /// token is read from the Keychain).
    func refetchConfig(for reason: ConfigChangeWatcher.RefetchReason) async -> ConfigChangeWatcher.Refetch {
        guard uploadsAllowed, let key = projectKey else { return .stopped }
        let scope = sessionScope(key)
        let kind: ConfigFetchKind = reason == .change ? .change : .moment
        guard let credentials = credentials(identity: true, session: true), credentials.scope == scope else {
            return .stopped
        }
        guard let task = configStore.refresh(credentials: credentials, transport: transport, kind: kind) else {
            return .refused(retryIn: configStore.waitBeforeRefresh(scope: scope, kind: kind))
        }
        guard await task.value != nil else {
            return .failed(retryAfter: configStore.retryAfterOfLastFailure)
        }
        return .fetched
    }

    /// The decision after fetching the config (waiting at most `firstConfigWait`; the fetch goes
    /// on after that and fills the cache). Opens with the app's own settings when there's none.
    /// `placement`: the named Send feedback button the open came from (`X-Pintiv-Placement` on
    /// the request, when one is made).
    package func openDecision(placement: ConfigPlacement? = nil) async -> OpenDecision {
        guard let credentials = credentials(identity: true, session: true) else { return .open(excludedScreenIds: []) }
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
            // Nothing while the app has pintiv off (`isEnabled`): the next open asks again.
            guard self.uploadsAllowed, let credentials = self.credentials(identity: true, session: true) else { return }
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
        identifyChange(token: token).changed
    }

    /// As `identify(token:)`, and whether a person identified before is no longer (another one,
    /// or none): feedback open for them then closes. A comment of theirs still in its Undo
    /// seconds (they were told "Sent") is first kept in the outbox under them, as `reset()` keeps
    /// it, so it sends later as theirs and is never the next person's.
    /// Also says whether the same person now has another token (`renewed`): their reports
    /// waiting for a refused token may go at the next flush.
    package func identifyChange(token: String?) -> (changed: Bool, leftPerson: Bool, renewed: Bool) {
        let previous = identity.identityToken
        // Read before the token changes: who sent it is the person identified until now.
        let held = previous != nil && token != previous ? heldForSender() : nil
        let changed = identity.setIdentityToken(token)
        let leftPerson = changed && previous != nil
        if leftPerson, let held { keepHeldForSender(held) }
        // Signed out, or someone else: the person's unsent draft is never offered to the next.
        if leftPerson { drafts.discard() }
        // Someone identified where nobody was: comments set aside while nobody was identified are
        // never offered to them (the kept draft stays: it is matched to its sender when offered).
        if changed, previous == nil { drafts.forgetAside() }
        if identity.identityToken != nil { resetMarker.markSet() }
        if changed { configStore.forgetAppUpdates() }
        // A new token (the same person's refreshed one too): saved reports whose token was
        // refused may go at the next flush.
        if let now = identity.identityToken, now != previous { liftWaits(.auth) }
        let current = identity.identityToken
        let renewed = !changed && previous != nil && current != nil && previous != current
        return (changed, leftPerson, renewed)
    }

    /// The comment held for Undo now (its person was told "Sent"), with who sent it, read from
    /// memory before the person or the project changes; nil when none is held (or it wouldn't be
    /// kept: pintiv off, or feedback turned off for the project). Off any lock of the caller's:
    /// it may read the install ID from the app's defaults.
    package func heldForSender() -> SenderSnapshot? {
        guard lock.pintivLocked({ !heldDraftIds.isEmpty }) else { return nil }
        return heldSenderSnapshot()
    }

    /// Keeps `held` (`heldForSender`) in the outbox under its sender, off the calling thread; it
    /// is no longer held, so the composer's own send of it can't go under someone else.
    @_optimize(size)
    package func keepHeldForSender(_ held: SenderSnapshot) {
        let copy: String? = lock.pintivLocked {
            heldDraftIds.remove(held.draft.id)
            return heldCopies.removeValue(forKey: held.draft.id)
        }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            // Saved from the snapshot taken before the person changed (its copy written at the tap
            // may have read the next person's identity); then the copy goes, so the comment is on
            // the device at every moment.
            self.saveForSender(held)
            if let copy { self.discardPending(copy) }
        }
    }

    /// `Pintiv.setContext(_:)`: replaces the context (memory only); any context kept means the
    /// next `reset()` has something to forget.
    package func setContext(_ context: [String: String]) {
        identity.setContext(context)
        if !identity.currentContext.isEmpty { resetMarker.markSet() }
    }

    /// The context kept from the last `setContext(_:)` (the pairs the server keeps), for
    /// `Pintiv.context`'s getter. Memory only.
    package var currentContext: [String: String] { identity.currentContext }

    /// Whether `reset()` has anything to forget: an identity, context or sign-in session set
    /// since the last reset (in this launch or an earlier one), or no reset yet on this install.
    /// Memory and one user defaults read: cheap on the main thread.
    package var hasSomethingToForget: Bool {
        !resetMarker.isClean || identity.identityToken != nil || !identity.currentContext.isEmpty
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
    @_optimize(size)
    package func createDraft(screenshot: Data?, capture: CaptureMetadata?, screenId: String?) -> Draft {
        // Something of this person's on the device (a draft, its screenshot): the next reset()
        // separates the next person, even if it's never sent.
        resetMarker.markSet()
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

    /// The draft to offer back when feedback opens: the live one, else the one kept on disk from an
    /// earlier launch, if it was written for this project on this API (another
    /// project's or API's is deleted). Reads the disk: call it off the main thread.
    package func keptDraft() -> Draft? {
        guard let draft = drafts.restoreKept() else { return nil }
        // Read back from disk: only for the person it was written by. Another person identified
        // deletes it. An identified person's draft while nobody is identified yet (the app gets
        // its token after launch), or while whose it is can't be told now: not offered, and left
        // on disk for when that person is identified again.
        if let sender = draft.sender {
            let now = draftSender()
            if now == nil || (now == OutboxIdentity.anonymous && sender != OutboxIdentity.anonymous) {
                drafts.forgetMemory(id: draft.id)
                return nil
            }
            if sender != now {
                drafts.remove(id: draft.id)
                return nil
            }
        }
        return liveDraft()
    }

    /// Whose a draft written now is (`OutboxIdentity.who`): `anon` without an identity token, else
    /// the outbox's keyed one-way hash; nil when the hashing key can't be had. Reads the Keychain:
    /// off the main thread only (the draft's file queue, or `keptDraft`).
    package func draftSender() -> String? {
        let token = identity.identityToken
        guard token != nil else { return OutboxIdentity.anonymous }
        guard let key = outboxKey(create: true) else { return nil }
        return OutboxIdentity.who(projectKey: projectKey ?? "", identityToken: token, key: key)
    }

    /// Deletes the kept draft on disk once it is 24 hours old (queued, off the main thread).
    package func pruneExpiredDraft() {
        drafts.pruneExpired()
    }

    /// Drops the draft, in memory and on disk (another project key was configured).
    package func discardDraft() {
        drafts.discard()
    }

    /// Waits for the kept draft's queued writes. For tests.
    package func waitForDraftFile() {
        drafts.waitForFile()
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
        case .savedRetryLater: return .failure(.server(status: 503))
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
            let sender = start?.identityToken
            let save = saveOffline && outbox != nil
            let task = Task.detached(priority: .userInitiated) { [self] in
                await self.performSubmit(draftId: draftId, generation: started, epoch: epoch, saveOffline: save,
                                         snapshot: snapshot, sender: sender)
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
        /// The identity token of the person who sent it, at that moment: a send that would carry
        /// another person's (the app identified someone else since) never goes.
        package var identityToken: String? = nil
    }

    /// The live draft `draftId` (nil if another is live), with the reset generation and outbox
    /// epoch of the same moment (one locked read: a reset lands wholly before or after it).
    /// Memory only: cheap on the main thread.
    package func submitStart(draftId: UUID) -> SubmitStart {
        let sender = identity.identityToken
        return lock.pintivLocked {
            SubmitStart(snapshot: drafts.live().flatMap { $0.id == draftId ? $0 : nil },
                        generation: generation, epoch: outboxEpoch, identityToken: sender)
        }
    }

    /// Whether a submission of `draftId` is running (a session closed during "Sending…").
    package func isSubmitting(draftId: UUID) -> Bool {
        lock.pintivLocked { submissions[draftId] != nil }
    }

    /// Whether a failed send is kept in the outbox: no connection (no response at all), or the
    /// server couldn't take it now (`408`, `429` or `5xx`, once the retries are spent). Any other
    /// failure is a refusal, never saved.
    package static func isOffline(_ failure: APIFailure) -> Bool {
        failure == .network || isRetryLater(failure)
    }

    /// Whether a failure came from a server that answered but couldn't take it now (`429`, `5xx`,
    /// `408`): the device is online, so it isn't told as "back online".
    package static func isRetryLater(_ failure: APIFailure) -> Bool {
        switch failure {
        case .server, .rateLimited, .unexpected(status: 408): return true
        default: return false
        }
    }

    /// Whether a live send's failure is the identity token it carried being refused (`401`, not
    /// for the project key nor a sign-in session): the token may have run out, so the comment is
    /// kept for its sender and goes with the next token the app gives for the same person.
    package static func isTokenRefusal(_ failure: APIFailure, _ credentials: RequestCredentials) -> Bool {
        guard credentials.identityToken != nil, case .unauthorized(let code) = failure else { return false }
        return code != "invalid_project_key" && code != "invalid_session"
    }

    /// Whether a report saved after `failure` waits before its next try: the server couldn't take
    /// it now, or its identity token was refused.
    static func backsOff(_ failure: APIFailure) -> Bool {
        if case .unauthorized = failure { return true }
        return isRetryLater(failure)
    }

    @_optimize(size) @inline(never)
    private func performSubmit(draftId: UUID, generation started: Int, epoch startEpoch: Int?, saveOffline: Bool,
                               snapshot: Draft? = nil, sender startSender: String?? = nil) async -> SubmitOutcome {
        // Who sent it: the person identified at Send (or now, for a send that didn't say).
        let sender = startSender ?? identity.identityToken
        // Held for Undo until now: the mark goes once this send ends, whatever its outcome.
        defer { setHeld(draftId: draftId, held: false) }
        // Told "Sent" at Send (the mark goes with this send, whatever its outcome): kept quiet.
        let quiet = takeQuiet(draftId)
        guard currentGeneration == started else { return .failed(.cancelled) }
        let epoch = startEpoch ?? lock.pintivLocked { outboxEpoch }
        let (result, request, pending) = await sendDraft(draftId: draftId, generation: started, epoch: epoch,
                                                         saveOffline: saveOffline, snapshot: snapshot, sender: sender)
        guard currentGeneration == started else {
            // A reset while it was on its way: the report written before it went stays, as a
            // saved report of its sender (sent later with its own install ID and identity).
            keepPendingAfterReset(pending)
            return .failed(.cancelled)
        }
        switch result {
        case .success(let id):
            discardPending(pending)
            drafts.remove(id: draftId)
            reporterMarker.markSent()
            emit(.submitted)
            if let key = request?.idempotencyKey { landed(key: key, feedbackId: id) }
            return .sent(id)
        case .failure(.cancelled):
            discardPending(pending)
            return .failed(.cancelled)
        case .failure(let failure):
            // Deleted from its pin while it was on its way: never kept, never sent again.
            if let key = request?.idempotencyKey, outbox?.isWithdrawn(key) == true {
                discardPending(pending)
                drafts.remove(id: draftId)
                return .failed(.cancelled)
            }
            // No connection, the server busy, or the identity token refused (it may have run out:
            // the comment waits for its sender's next token, as a saved report's `401` does).
            if saveOffline, let request,
               PintivNetwork.isOffline(failure) || PintivNetwork.isTokenRefusal(failure, request.credentials) {
                // Written before it went (kept as it is), or saved now (not written, or gone since).
                dropStaleAuthLift(failure, refusedToken: request.credentials.identityToken)
                let kept = pending.flatMap { keepPending($0, failure: failure, draftId: draftId, generation: started, epoch: epoch,
                                                         quiet: quiet) }
                    ?? save(request, failure: failure, draftId: draftId, generation: started, epoch: epoch, quiet: quiet)
                if kept {
                    // Withdrawn while it was being kept: it goes now (`withdraw` left it to this send).
                    if outbox?.isWithdrawn(request.idempotencyKey) == true {
                        discardSaved(idempotencyKey: request.idempotencyKey)
                        drafts.remove(id: draftId)
                        return .failed(.cancelled)
                    }
                    return PintivNetwork.backsOff(failure) ? .savedRetryLater : .saved
                }
            } else {
                discardPending(pending)
            }
            // Refused while a newer draft took its place: its text is set aside, offered once
            // nothing newer is open (never written over).
            // Only while its sender is still the person identified (nobody, for one sent while nobody
            // was): never offered to another person, nor to one identified later.
            // The store's epoch is read before the check: an `identify` in between (its token change,
            // then its `forgetAside`) either shows in the check or refuses the set-aside.
            let asideEpoch = drafts.asideEpoch
            if let snapshot, snapshot.id == draftId, drafts.live()?.id != draftId,
               !IdentityStore.personChanged(from: sender, to: identity.identityToken) {
                drafts.setAside(snapshot, ifEpoch: asideEpoch)
            }
            emit(.submitFailed, reason: SubmitFailureReason(failure))
            return .failed(failure)
        }
    }

    /// The composer holds `draftId` for Undo's seconds (`held`), or not any more (sent, undone,
    /// dropped). Memory only: cheap on the main thread.
    @_optimize(size)
    package func setHeld(draftId: UUID, held: Bool) {
        let dropped: String? = lock.pintivLocked {
            if held {
                heldDraftIds.insert(draftId)
                return nil
            }
            heldDraftIds.remove(draftId)
            return heldCopies.removeValue(forKey: draftId)
        }
        if held {
            // On the device from the tap, off the main thread: a comment told "Sent" survives the
            // app's end in its Undo seconds.
            Task.detached(priority: .userInitiated) { [weak self] in self?.writeHeldCopy(draftId: draftId) }
        } else if let dropped {
            // Undone (or its send ended without it): the copy goes, off the main thread.
            Task.detached(priority: .utility) { [weak self] in self?.discardPending(dropped) }
        }
    }

    /// Writes the copy of the held comment `draftId` (`heldCopies`): the outbox item its send would
    /// write, marked `pending` and claimed. Nothing when it is no longer held, already has one, or
    /// can't be built or written (no room: nothing is deleted for it); its send then goes as before.
    @_optimize(size)
    private func writeHeldCopy(draftId: UUID) {
        guard let outbox, let snapshot = heldSenderSnapshot(), snapshot.draft.id == draftId,
              let built = senderItem(snapshot) else { return }
        var item = built.item
        let request = built.request
        item.pending = true
        item.quiet = true
        claimLock.pintivLocked {
            guard lock.pintivLocked({ heldDraftIds.contains(draftId) && heldCopies[draftId] == nil }),
                  identity.identityToken == snapshot.credentials.identityToken else { return }
            guard outbox.add(item, screenshot: request.screenshot, images: request.images, makeRoom: false).saved else {
                return
            }
            // Recorded only while it is still held; undone meanwhile, the copy goes at once.
            let kept = lock.pintivLocked { () -> Bool in
                guard heldDraftIds.contains(draftId) else { return false }
                heldCopies[draftId] = item.id
                return true
            }
            if kept { sendingIds.insert(item.id) } else { outbox.remove(id: item.id) }
        }
    }

    /// The held comment's copy becomes a saved report of its sender (sent later with the install ID
    /// and identity it was written with, quietly). False when it is gone.
    @discardableResult
    @_optimize(size)
    private func keepHeldCopy(_ id: String) -> Bool {
        guard let outbox else { return false }
        return claimLock.pintivLocked {
            defer { sendingIds.remove(id) }
            return outbox.update(id: id) {
                $0.pending = nil
                $0.quiet = true
            }
        }
    }

    /// The comment held for Undo stays on the device for its sender: its copy written at the tap
    /// becomes a saved report, or, without one, it is saved now (as `reset()` keeps it). For pintiv's
    /// own error guard and a host switch, which close feedback with it in its Undo seconds.
    @_optimize(size)
    package func keepHeld(draftId: UUID) {
        let snapshot = lock.pintivLocked({ heldCopies[draftId] }) == nil ? heldForSender() : nil
        let copy: String? = lock.pintivLocked {
            heldDraftIds.remove(draftId)
            return heldCopies.removeValue(forKey: draftId)
        }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            if let copy, self.keepHeldCopy(copy) { return }
            if let snapshot, snapshot.draft.id == draftId { self.saveForSender(snapshot) }
        }
    }

    /// For tests: whether `draftId` is held for Undo.
    package func isHeldForTests(draftId: UUID) -> Bool {
        lock.pintivLocked { heldDraftIds.contains(draftId) }
    }

    /// What a held comment needs to be saved as its sender's: the draft and who sent it, from
    /// memory only (the identity, the context, the install ID and the session in memory), read
    /// before a reset clears them.
    package struct SenderSnapshot: Sendable {
        var draft: Draft
        var credentials: RequestCredentials
        var context: [String: String]
    }

    private func heldSenderSnapshot() -> SenderSnapshot? {
        guard let key = projectKey else { return nil }
        let base = currentBase
        let scope = base.scope(projectKey: key)
        let draft: Draft? = lock.pintivLocked {
            guard let live = drafts.live(), heldDraftIds.contains(live.id) else { return nil }
            return live
        }
        // The same project and host only (as a send), and only with consent (`isEnabled`) and
        // feedback on: a comment withdrawn in its Undo seconds is never kept.
        guard let draft, draft.projectKey == nil || draft.projectKey == key,
              draft.scope == nil || draft.scope == scope,
              uploadsAllowed, configStore.current(scope: scope)?.enabled != false else { return nil }
        let credentials = RequestCredentials(projectKey: key, installId: installIds.installId(for: base),
                                             identityToken: identity.identityToken,
                                             sessionToken: sessions.cachedToken(projectKey: scope),
                                             base: base, build: buildKind)
        return SenderSnapshot(draft: draft, credentials: credentials, context: identity.currentContext)
    }

    /// Saves a held comment (`heldSenderSnapshot`) in the outbox under its sender, quietly: it
    /// sends later with its sender's install ID and identity, and is listed to nobody else. Off
    /// the main thread (it builds the request and writes the disk).
    @_optimize(size)
    private func saveForSender(_ snapshot: SenderSnapshot) {
        guard let outbox, let (item, request) = senderItem(snapshot) else { return }
        let (saved, dropped) = claimLock.pintivLocked {
            outbox.add(item, screenshot: request.screenshot, images: request.images,
                       keeping: sendingIds.union(flushingItemId.map { [$0] } ?? []))
        }
        if !dropped.isEmpty { emitOutbox(.expired(.limit, count: dropped.count)) }
        PintivNetLog.debug(saved ? "outbox: a comment held at a reset is kept for its sender"
                                 : "outbox: a comment held at a reset couldn't be kept")
    }

    /// The outbox item (and its request) for a held comment's snapshot, as its send would write
    /// it; nil when it can't be built. Off the main thread (it builds the request).
    @_optimize(size)
    private func senderItem(_ snapshot: SenderSnapshot) -> (item: OutboxItem, request: SavedRequest)? {
        let draft = snapshot.draft
        let scope = snapshot.credentials.scope
        let maxBytes = configStore.current(scope: scope)?.maxUploadBytes ?? RemoteConfig.defaultMaxUploadBytes
        guard case .success(let built) = SubmissionBuilder.build(draft, device: deviceInfo(), maxUploadBytes: maxBytes,
                                                                 context: snapshot.context) else { return nil }
        let meta = draft.sentMeta ?? built.0
        guard let metaJSON = try? meta.jsonData() else { return nil }
        let request = SavedRequest(credentials: snapshot.credentials, idempotencyKey: draft.idempotencyKey,
                                   meta: metaJSON, screenshot: built.1, images: draft.images, comment: meta.comment)
        let epoch = lock.pintivLocked { outboxEpoch }
        guard let item = outboxItem(for: request, epoch: epoch) else { return nil }
        return (item, request)
    }

    /// The outbox item the composer's send wrote before sending: `item` as built, written only
    /// when it fits beside the reports already waiting (none is deleted for it). Nil: not written
    /// (no outbox, no hashing key, no room, a reset since the send started); the send goes on
    /// with the report in memory, as before, and is saved if it fails for want of a connection.
    private func writePending(_ request: SavedRequest, draftId: UUID, generation started: Int, epoch: Int) -> String? {
        let current = { self.lock.pintivLocked { self.generation == started && self.outboxEpoch == epoch } }
        guard var item = outboxItem(for: request, epoch: epoch), let outbox else { return nil }
        // Its copy written at the tap (`writeHeldCopy`): the send adopts it (already claimed), so
        // there is one copy on the device, when it is this send's (the same key, install and
        // person); else that copy goes. Its own quiet mark is the send's again.
        if current(), let copy = claimLock.pintivLocked({ () -> String? in
            let taken: String? = lock.pintivLocked { heldCopies.removeValue(forKey: draftId) }
            guard let taken else { return nil }
            let same = outbox.item(id: taken).map {
                $0.idempotencyKey == item.idempotencyKey && $0.installId == item.installId && $0.who == item.who
                    && $0.scope == item.scope
            } ?? false
            guard same, outbox.update(id: taken, { $0.quiet = nil }) else {
                sendingIds.remove(taken)
                outbox.remove(id: taken)
                return nil
            }
            lock.pintivLocked { _ = heldDraftIds.remove(draftId) }
            return taken
        }) {
            return copy
        }
        item.pending = true
        guard current() else { return nil }
        // Under the claim lock, with its mark: a flush can never take it while this send runs.
        let saved = claimLock.pintivLocked { () -> Bool in
            guard outbox.add(item, screenshot: request.screenshot, images: request.images, makeRoom: false).saved else {
                return false
            }
            sendingIds.insert(item.id)
            // On the device now: a reset keeps this copy (not the held draft) from here on.
            lock.pintivLocked { _ = heldDraftIds.remove(draftId) }
            return true
        }
        guard saved else { return nil }
        guard current() else {
            discardPending(item.id)
            return nil
        }
        return item.id
    }

    /// A reset cancelled the send that wrote `id` first: it becomes a saved report (`.saved`),
    /// never lost and never the next person's (its install ID and identity are the sender's).
    /// Whether the person was told "Sent" for `draftId` at Send (online): if its send ends saved for
    /// later, the report is kept quiet (its later send shows no pill). False (offline at Send) clears
    /// an earlier mark (an Undo and a Send again).
    package func setQuiet(draftId: UUID, _ quiet: Bool) {
        lock.pintivLocked {
            quietDraftIds.removeAll { $0 == draftId }
            guard quiet else { return }
            quietDraftIds.append(draftId)
            if quietDraftIds.count > 64 { quietDraftIds.removeFirst(quietDraftIds.count - 64) }
        }
    }

    /// Whether `draftId` was set quiet; it's forgotten either way.
    private func takeQuiet(_ draftId: UUID) -> Bool {
        lock.pintivLocked {
            guard let index = quietDraftIds.firstIndex(of: draftId) else { return false }
            quietDraftIds.remove(at: index)
            return true
        }
    }

    private func keepPendingAfterReset(_ id: String?) {
        guard let id, let outbox else { return }
        let kept: Bool = claimLock.pintivLocked {
            defer { sendingIds.remove(id) }
            return outbox.update(id: id) { $0.pending = nil }
        }
        // Quietly: the next person's session gets no "saved" event or pill for it.
        if kept { PintivNetLog.debug("outbox: a send a reset cut short is kept") }
    }

    /// The send that wrote `id` first ended without needing it (sent, refused, cancelled): it
    /// goes, with no outbox event (it was never "saved").
    private func discardPending(_ id: String?) {
        guard let id, let outbox else { return }
        claimLock.pintivLocked {
            sendingIds.remove(id)
            outbox.remove(id: id)
        }
    }

    /// The send that wrote `id` first failed for want of a connection (or the server couldn't
    /// take it now): it stays in the outbox, now a saved report (`.saved`), and the draft goes.
    /// False (and gone) when a reset or sign-out came since the send started; nil when its files
    /// are gone (it is then saved again from memory).
    private func keepPending(_ id: String, failure: APIFailure, draftId: UUID, generation started: Int,
                             epoch: Int, quiet: Bool) -> Bool? {
        guard let outbox else { return false }
        let current = lock.pintivLocked { generation == started && outboxEpoch == epoch }
        let now = clock.now()
        let there: Bool = claimLock.pintivLocked {
            // Still marked as sending while it becomes a saved report (and gets its backoff), so
            // a flush can't take it in between.
            defer { sendingIds.remove(id) }
            guard current else {
                outbox.remove(id: id)
                return false
            }
            // Its file, read or not (before the first unlock it can't be read, but it is there).
            guard outbox.exists(id: id) else { return false }
            outbox.update(id: id) { item in
                item.pending = nil
                if quiet { item.quiet = true }
                PintivNetwork.applySavedWait(&item, failure: failure, now: now)
            }
            return true
        }
        guard current else { return false }
        guard there else { return nil }
        drafts.remove(id: draftId)
        emitOutbox(.saved)
        return true
    }

    /// The outbox item for a send's request (nil without an outbox or its hashing key).
    private func outboxItem(for request: SavedRequest, epoch: Int) -> OutboxItem? {
        guard outbox != nil, let key = outboxKey(create: true) else { return nil }
        let credentials = request.credentials
        return OutboxItem(id: UUID().uuidString.lowercased(), idempotencyKey: request.idempotencyKey,
                          createdAt: clock.now(), projectKey: credentials.projectKey, scope: credentials.scope,
                          apiBase: (credentials.base ?? currentBase).urlString, installId: credentials.installId,
                          who: OutboxIdentity.who(projectKey: credentials.projectKey,
                                                  identityToken: credentials.identityToken, key: key),
                          sessionHash: OutboxIdentity.sessionHash(scope: credentials.scope,
                                                                  sessionToken: credentials.sessionToken, key: key),
                          meta: request.meta, screenshotBytes: request.screenshot?.count ?? 0,
                          comment: request.comment, process: PintivNetwork.processMark, epoch: epoch,
                          customerHash: customerHash(for: credentials))
    }

    /// Saves the request in the outbox and drops the draft. False (nothing saved) when the
    /// outbox can't take it, or a reset or sign-out came since the send started.
    private func save(_ request: SavedRequest, failure: APIFailure, draftId: UUID, generation started: Int,
                      epoch: Int, quiet: Bool) -> Bool {
        guard let outbox, var item = outboxItem(for: request, epoch: epoch) else { return false }
        if quiet { item.quiet = true }
        // Its backoff from the start, so the retry timer doesn't take it before the wait is over
        // (no answer at all gets a wait of its own: a timed retry even when no "back online"
        // ever comes, as after a timeout while online).
        PintivNetwork.applySavedWait(&item, failure: failure, now: clock.now())
        let current = { self.lock.pintivLocked { self.generation == started && self.outboxEpoch == epoch } }
        guard current() else { return false }
        // Under the claim lock, so neither the report a flush is sending nor one the composer is
        // sending is deleted for room.
        let (saved, dropped) = claimLock.pintivLocked {
            outbox.add(item, screenshot: request.screenshot, images: request.images,
                       keeping: sendingIds.union(flushingItemId.map { [$0] } ?? []))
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

    @_optimize(size)
    private func sendDraft(draftId: UUID, generation started: Int, epoch: Int, saveOffline: Bool,
                           snapshot: Draft? = nil, sender: String? = nil) async -> (Result<String?, APIFailure>, SavedRequest?, String?) {
        // A snapshot (a send held for Undo) was the live draft when the send began; a newer draft may
        // have replaced it since.
        guard let draft = snapshot ?? drafts.live(), draft.id == draftId else { return (.failure(.invalidRequest), nil, nil) }
        guard let credentials = credentials(identity: true, session: true) else { return (.failure(.notConfigured), nil, nil) }
        // A reset rotates the install ID and bumps the generation in one locked step: unchanged
        // now, the credentials just read are the sender's (from before any reset). Changed, they
        // may be the next user's: nothing goes.
        guard lock.pintivLocked({ generation == started }) else { return (.failure(.cancelled), nil, nil) }
        // The person identified at Send isn't any more (another one, or none): the credentials just
        // read aren't theirs, so nothing goes (a comment held for Undo was kept for them then). A
        // comment sent before any identify goes as before.
        if sender != nil, IdentityStore.personChanged(from: sender, to: credentials.identityToken) {
            return (.failure(.cancelled), nil, nil)
        }
        if let owner = draft.projectKey, owner != credentials.projectKey {
            // Written for another project (the key changed since): never sent to this one.
            drafts.remove(id: draftId)
            return (.failure(.invalidRequest), nil, nil)
        }
        if let scope = draft.scope, scope != credentials.scope {
            // Written for another API (the host changed since): never sent to this one.
            drafts.remove(id: draftId)
            return (.failure(.invalidRequest), nil, nil)
        }
        let config = configStore.current(scope: credentials.scope)
        if config?.enabled == false { return (.failure(.feedbackDisabled), nil, nil) }
        // The app turned pintiv off since Send (`isEnabled = false`, for example consent
        // withdrawn during Undo's seconds): nothing goes.
        guard uploadsAllowed else { return (.failure(.feedbackDisabled), nil, nil) }
        let maxBytes = config?.maxUploadBytes ?? RemoteConfig.defaultMaxUploadBytes
        var meta: SubmissionMeta
        let screenshot: Data?
        switch SubmissionBuilder.build(draft, device: deviceInfo(), maxUploadBytes: maxBytes,
                                       context: identity.currentContext) {
        case .failure(let failure): return (.failure(failure), nil, nil)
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
            return (.failure(.invalidRequest), nil, nil)
        }
        var saved = SavedRequest(credentials: credentials, idempotencyKey: draft.idempotencyKey, meta: metaJSON,
                                 screenshot: screenshot, images: images, comment: meta.comment)
        // Feedback from this install (sent or saved): the next reset() separates the next person.
        // Before anything is written or sent, so a reset can never find it clean afterwards.
        resetMarker.markSet()
        // On the device before it goes, exactly as it goes: a send cut short (the app ended, or
        // iOS suspended it) is sent by a later flush under the same key, never lost. Removed once
        // the send ends without needing it.
        let pending = saveOffline ? writePending(saved, draftId: draft.id, generation: started, epoch: epoch) : nil
        var policy = retryPolicy
        // With the outbox, no answer at all is saved at once (the "saved" pill right after Send): no waits for
        // retries that can't get through. 408, 429 and 5xx keep their retries.
        if saveOffline { policy.retriesNetworkFailures = false }
        let sender = RetryingSender(transport: transport, clock: clock, policy: policy, onRetry: { [weak self] in
            guard let self, self.currentGeneration == started else { return }
            self.emit(.retried)
        }, mayContinue: { [weak self] in
            // Each try, retries included, only while the app has pintiv on.
            self?.uploadsAllowed ?? false
        })
        // The last check before it goes (no reset since the credentials were read).
        guard lock.pintivLocked({ generation == started }) else {
            return (.failure(.cancelled), nil, pending)
        }
        // And pintiv still on (`isEnabled`): a send that began while on never goes once it is off.
        guard uploadsAllowed else { return (.failure(.feedbackDisabled), nil, pending) }
        var outcome = await sender.send(request)
        // The pintiv sign-in session it carried has ended (`401 invalid_session`): the session is
        // forgotten and the comment goes again at once, signed out of pintiv (under the same key:
        // it was refused, so nothing was made), rather than being lost.
        if case .success(let response) = outcome, !response.isSuccess,
           APIFailure.from(response, now: clock.now()).isInvalidSession, let token = credentials.sessionToken,
           lock.pintivLocked({ generation == started }), uploadsAllowed {
            sessions.clear(projectKey: credentials.scope, ifToken: token)
            var signedOut = credentials
            signedOut.sessionToken = nil
            if let again = APIRequests.submission(signedOut, idempotencyKey: draft.idempotencyKey, metaJSON: metaJSON,
                                                  screenshot: screenshot, images: images) {
                PintivNetLog.debug("submit: the sign-in session ended; sending again signed out")
                saved.credentials = signedOut
                outcome = await sender.send(again)
            }
        }
        // Stopped before a try because the app turned pintiv off: not sent, and not saved for later.
        if case .failure(.cancelled) = outcome, !uploadsAllowed, currentGeneration == started {
            return (.failure(.feedbackDisabled), nil, pending)
        }
        guard currentGeneration == started else {
            // A reset while it was on its way: the copy written before it went stays only when
            // it didn't get through (no answer, or the server couldn't take it now); taken or
            // refused, it goes.
            let kept: Bool
            switch outcome {
            // No answer (or the reset cancelled it on its way): it may not have arrived; kept, and
            // a resend under the same key can't make a second submission.
            case .failure(.network), .failure(.cancelled): kept = true
            case .failure: kept = false
            case .success(let response):
                kept = !response.isSuccess && response.status != 409
                    && PintivNetwork.isRetryLater(APIFailure.from(response, now: clock.now()))
            }
            if !kept {
                discardPending(pending)
                return (.failure(.cancelled), nil, nil)
            }
            return (.failure(.cancelled), nil, pending)
        }
        switch outcome {
        case .failure(let failure):
            return (.failure(.from(failure)), saved, pending)
        case .success(let response) where response.isSuccess:
            return (.success(SubmissionBuilder.submissionId(from: response)), saved, pending)
        case .success(let response):
            let failure = APIFailure.from(response, now: clock.now())
            if failure.isInvalidSession, let token = credentials.sessionToken {
                sessions.clear(projectKey: credentials.scope, ifToken: token)
            }
            // Only pintiv's own answer that feedback is off marks the project off (a 403 from a proxy
            // or another route doesn't).
            if failure == .feedbackDisabled, PintivNetwork.isProjectOff(response) {
                configStore.markDisabled(scope: credentials.scope)
            }
            return (.failure(failure), saved, pending)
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
    func outboxKey(create: Bool) -> Data? {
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

    /// Whether a flush may send `item` now for `user` (wider than `belongs`, which decides what
    /// is listed): the same project, host and install, no drop since, and either made signed out
    /// of the app (`anon`: sent signed out whoever is identified now; it was made on this install
    /// with no reset since) or by the user identified now. A report made in a pintiv session goes
    /// with the current session when it is that one or a newer one of the same customer, and
    /// signed out of pintiv otherwise (its session ended, or another customer's is kept): never
    /// with another person's identity or session, and never stuck.
    private func sendable(_ item: OutboxItem, to user: OutboxUser) -> Bool {
        // Any install ID: one saved before a reset goes with its own (the request carries the
        // item's), never the current one.
        item.projectKey == user.projectKey && item.scope == user.scope
            && (item.who == OutboxIdentity.anonymous || (item.who != OutboxIdentity.unknown && item.who == user.who))
            && !isDropped(item)
    }

    /// Whether `item` can never be sent on this install as things stand: made by an identified
    /// user (or one whose token had no `sub`) who isn't the one identified now.
    private static func waitsForAnotherUser(_ item: OutboxItem, _ user: OutboxUser?) -> Bool {
        guard item.who != OutboxIdentity.anonymous else { return false }
        guard item.who != OutboxIdentity.unknown else { return true }
        guard let user, item.projectKey == user.projectKey else { return false }
        return item.who != user.who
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
    @_optimize(size)
    package func savedReports() -> [OutboxItem] {
        guard let outbox else { return [] }
        expireOld(outbox)
        guard let user = outboxUser() else { return [] }
        let items = outbox.items()
        // Read after the listing: a send that wrote its file meanwhile is in it by now.
        let sending = claimLock.pintivLocked { sendingIds }
        let listed = items.filter { !sending.contains($0.id) && self.belongs($0, to: user) }
        emitUnread(outbox)
        return listed
    }

    /// A saved report's masked JPEG. Reads the disk: off the main thread.
    package func savedScreenshot(_ item: OutboxItem) -> Data? {
        guard case .data(let data) = outbox?.screenshot(for: item) else { return nil }
        return data
    }

    /// Whether any report waits (any project), by listing the folder only.
    package var hasSavedReports: Bool {
        guard let outbox else { return false }
        let sending = claimLock.pintivLocked { sendingIds }
        return outbox.hasItems(excluding: sending)
    }

    /// "Discard": deletes the current user's saved report `id`. Returns whether it was deleted:
    /// false when it isn't theirs, is gone, or is being sent at this moment (it then arrives, and
    /// counts as sent; it can't be taken back).
    @discardableResult
    @_optimize(size)
    package func discardSavedReport(id: String) -> Bool {
        guard let outbox, let user = outboxUser() else { return false }
        let removed: OutboxItem? = claimLock.pintivLocked {
            guard flushingItemId != id, !sendingIds.contains(id) else { return nil }
            // Under the claim lock, so a flush can't start sending it meanwhile.
            guard let item = outbox.item(id: id), belongs(item, to: user) else { return nil }
            return outbox.remove(id: id)
        }
        guard removed != nil else { return false }
        emitOutbox(.discarded)
        return true
    }

    /// Deletes the reports older than 7 days: `userChanged` for those that could never be sent
    /// here (made by an identified user who isn't the one now), `age` for the rest. Then reports
    /// those deleted unread. Reads the disk and the Keychain: off the main thread.
    private func expireOld(_ outbox: OutboxStore) {
        let expired = outbox.removeExpired()
        if !expired.isEmpty {
            let user = outboxUser()
            let stuck = expired.filter { PintivNetwork.waitsForAnotherUser($0, user) }.count
            if stuck > 0 { emitOutbox(.expired(.userChanged, count: stuck)) }
            if expired.count > stuck { emitOutbox(.expired(.age, count: expired.count - stuck)) }
        }
        emitUnread(outbox)
    }

    /// Reports the saved reports the store deleted unread since the last time (`unreadable`).
    private func emitUnread(_ outbox: OutboxStore) {
        let unread = outbox.takeDroppedUnread()
        if unread > 0 { emitOutbox(.expired(.unreadable, count: unread)) }
    }

    /// Sends the saved reports for the configured project, oldest first and one at a time, each
    /// with its own Idempotency-Key (so a report whose answer was lost is never made twice). A
    /// report waits while another user is signed in (its `who` must match now's, and one made in
    /// a session needs that session or a newer one of the same customer: `belongs`). Stops at
    /// `429`, pintiv's own answer that the project is off, a second report with no answer, or
    /// files that can't be read yet (before the first unlock), to go on at the next trigger;
    /// goes past anything else (that report waits, backing off). Only pintiv's own error code for
    /// a permanent refusal deletes it, as does its project key refused `keyRefusalLimit` times
    /// (`401` `invalid_project_key`). `liftingNetworkWaits`: a trigger from outside (feedback
    /// opening, the app in front, the network back, an `identify`) doesn't hold back the reports
    /// waiting after no answer; the retry timer's flush (false) does. A
    /// report goes only where it was made: the configured project key and host must be the ones it
    /// was saved with (its `scope`). Another key's reports wait (for that key and host again, at
    /// most 7 days); the same key's reports for another host are deleted unsent. One flush at a time: a call while one runs
    /// joins it. Returns how many were sent.
    @discardableResult
    package func flushOutbox(liftingNetworkWaits: Bool = true) async -> Int {
        guard let outbox else { return 0 }
        let task: Task<Int, Never> = lock.pintivLocked {
            if let running = flushTask { return running }
            let started = generation
            let epoch = outboxEpoch
            flushStopRequested = false
            var lifted = liftedWaits
            liftedWaits = []
            if liftingNetworkWaits { lifted.insert(OutboxWait.network.rawValue) }
            let task = Task.detached(priority: .utility) { [self] in
                await self.performFlush(outbox, generation: started, epoch: epoch, lifted: lifted)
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

    @_optimize(size)
    private func performFlush(_ outbox: OutboxStore, generation started: Int, epoch: Int,
                              lifted: Set<String> = []) async -> Int {
        expireOld(outbox)
        guard let key = projectKey else { return 0 }
        let scope = sessionScope(key)
        // Saved for another host (the app switched, now or at an earlier launch): never sent there.
        for item in outbox.items() where item.projectKey == key && item.scope != scope {
            if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.hostChange, count: 1)) }
        }
        if configStore.current(scope: scope)?.enabled == false { return 0 }
        // The app turned pintiv off (`isEnabled = false`, for example consent withdrawn): nothing
        // saved is uploaded until it is on again.
        guard uploadsAllowed else { return 0 }
        // Pins deleted before they landed, that landed anyway: their deletes on the server, again.
        deleteWithdrawnLanded(outbox)
        guard let firstUser = outboxUser() else { return 0 }
        // Saved before a reset (the install ID changed since): kept, and sent as their sender
        // (`sendable`), with their own install ID.
        _ = firstUser
        // Oldest first, but those that failed fewer times before those that failed more: one that
        // keeps failing (too large to upload on this connection) never holds back the newer ones.
        let ids = outbox.items().filter { $0.projectKey == key && $0.scope == scope }.enumerated()
            .sorted { ($0.element.failures ?? 0, $0.offset) < ($1.element.failures ?? 0, $1.offset) }
            .map(\.element.id)
        var sent = 0
        // Reports this round got no answer for: after `maxNetworkFailuresPerRound` the network
        // itself is likely down, and the rest wait for the next trigger.
        var networkFailures = 0
        defer {
            emitUnread(outbox)
            if sent > 0 { emitOutbox(.flushed(count: sent)) }
        }
        for id in ids {
            if Task.isCancelled { break }
            // Who is signed in now (a sign-out or another user's sign-in counts at once).
            guard let user = outboxUser(), user.scope == scope, uploadsAllowed else { break }
            let now = clock.now()
            // Claimed under the claim lock: the report as it is on disk now (a Discard or a drop
            // meanwhile means it's gone), and no reset or sign-out since the flush started.
            let claimed: OutboxItem? = claimLock.pintivLocked {
                let current = lock.pintivLocked { generation == started && outboxEpoch == epoch }
                guard current, !Task.isCancelled, !lock.pintivLocked({ flushStopRequested }) else { return nil }
                // The composer's own send is sending it (it was written before it went).
                guard !sendingIds.contains(id) else { return nil }
                guard let item = outbox.item(id: id), sendable(item, to: user),
                      !PintivNetwork.isBackingOff(item, now: now, lifted: lifted) else { return nil }
                // Deleted from its just-sent pin: never sent.
                if outbox.isWithdrawn(item.idempotencyKey) {
                    outbox.remove(id: id)
                    return nil
                }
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
                // Its screenshot is gone or cut short: deleted unread.
                claimLock.pintivLocked { flushingItemId = nil }
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.unreadable, count: 1)) }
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
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.unreadable, count: 1)) }
                continue
            }
            // A report made in a session goes with the current session when it is that one or a
            // newer one of the same customer (`sameSessionUser`), and signed out of pintiv
            // otherwise; one made signed out goes signed out. The identity token only when it was
            // made by the user identified now (`sendable`).
            let withSession = item.sessionHash != nil && PintivNetwork.sameSessionUser(item, user)
            let credentials = RequestCredentials(projectKey: key, installId: item.installId,
                                                 identityToken: item.who == OutboxIdentity.anonymous ? nil : user.identityToken,
                                                 sessionToken: withSession ? user.sessionToken : nil,
                                                 base: user.base, build: buildKind)
            guard var request = APIRequests.submission(credentials, idempotencyKey: item.idempotencyKey,
                                                       metaJSON: item.meta, screenshot: screenshot, images: images) else {
                claimLock.pintivLocked { flushingItemId = nil }
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
                continue
            }
            // A resend nobody is waiting on: never over a network in Low Data Mode (it goes when
            // the path is no longer constrained, or at the next trigger).
            request.allowsConstrainedNetworkAccess = false
            // The last check before it goes: no reset or sign-out came while it was read, and the
            // app still has pintiv on (`isEnabled`).
            guard lock.pintivLocked({ generation == started && outboxEpoch == epoch }), uploadsAllowed else {
                claimLock.pintivLocked { flushingItemId = nil }
                break
            }
            let outcome = await transport.send(request)
            switch outcome {
            case .success(let response) where response.isSuccess || response.status == 409:
                // 409: this key was used already; the same bytes went under it, so it arrived.
                // Removed while still claimed (Discard can't take it meanwhile). Counted as sent
                // unless a drop (reset, sign-out) already deleted and reported it.
                let removed = claimLock.pintivLocked { () -> OutboxItem? in
                    defer { flushingItemId = nil }
                    return outbox.remove(id: item.id)
                }
                // Its pin can be opened, edited or deleted by its ID now (and one deleted while
                // this sent it is deleted on the server).
                if response.isSuccess { landed(key: item.idempotencyKey, feedbackId: SubmissionBuilder.submissionId(from: response)) }
                if let removed, removed.pending == true {
                    // Written by a send the app's end cut short: delivered now, but it was never
                    // a saved report (no "saved" before it), so it isn't counted as one.
                    PintivNetLog.debug("outbox: a send cut short was delivered")
                } else if let removed, removed.installId != user.installId {
                    // Saved before a reset, by the person before: delivered quietly (no pill and
                    // no event in the next person's session).
                    PintivNetLog.debug("outbox: a report from before a reset was delivered")
                } else if removed != nil {
                    sent += 1
                    reporterMarker.markSent()
                    // Told "Sent" at Send: delivered out of sight (its events still go).
                    if removed?.quiet == true { lock.pintivLocked { quietSentCount += 1 } }
                    let waited = max(0, Int(clock.now().timeIntervalSince(item.createdAt).rounded()))
                    emitOutbox(.sent(waitSeconds: waited))
                    if Self.isWholeScreen(meta: item.meta) { emitOutbox(.wholeScreenSent) }
                }
                continue
            default:
                claimLock.pintivLocked { flushingItemId = nil }
            }
            // A reset or sign-out meanwhile: the answer is dropped (the outbox is being emptied).
            guard lock.pintivLocked({ generation == started && outboxEpoch == epoch }) else { break }
            switch outcome {
            case .failure(.cancelled):
                return sent
            case .failure(.network):
                // No answer (offline, a timeout, DNS, TLS, Low Data Mode): it waits a while of its
                // own, backing off (the network coming back ends the wait), and the round goes on
                // with the next report, so one too slow to upload never holds back the others.
                backOff(item, failure: .network, now: clock.now())
                networkFailures += 1
                if networkFailures >= PintivNetwork.maxNetworkFailuresPerRound { return sent }
            case .failure(.invalidRequest):
                if outbox.remove(id: item.id) != nil { emitOutbox(.expired(.refused, count: 1)) }
            case .success(let response) where PintivNetwork.isKeyRefusal(response):
                // The key it was made with is refused where it was made (revoked or rotated):
                // never sent anywhere else, and not tried forever. The others
                // carry the same key: the flush stops here (each is counted when its turn comes).
                if keyRefused(item) {
                    PintivNetLog.debug("outbox: a saved report's key was refused \(PintivNetwork.keyRefusalLimit) times: deleted")
                }
                return sent
            case .success(let response):
                let failure = APIFailure.from(response, now: clock.now())
                switch failure {
                case .rateLimited:
                    // Kept, and not tried before the server's Retry-After (or the backoff's next
                    // step). The rate limit is the install's, not this report's: the others of
                    // this project and host wait as long (none goes into it at the next trigger).
                    let now = clock.now()
                    var next = item
                    PintivNetwork.applyBackoff(&next, failure: failure, now: now)
                    backOff(item, failure: failure, now: now)
                    if let until = next.notBefore {
                        for other in ids where other != item.id {
                            outbox.update(id: other) { waiting in
                                if (waiting.notBefore ?? .distantPast) < until { waiting.notBefore = until }
                                // The rate limit holds it now: no trigger ends this wait early.
                                waiting.waitReason = nil
                            }
                        }
                    }
                    return sent
                case .feedbackDisabled where PintivNetwork.isProjectOff(response):
                    // Pintiv's own answer that feedback is off or the project archived: kept, and
                    // nothing more is sent until a config says otherwise.
                    configStore.markDisabled(scope: scope)
                    return sent
                case _ where PintivNetwork.isPermanentRefusal(response):
                    // Pintiv's own refusal of this report (400, 413, 415 with its error code): it
                    // will never be taken.
                    if outbox.remove(id: item.id) != nil {
                        emit(.submitFailed, reason: SubmitFailureReason(failure))
                        emitOutbox(.expired(.refused, count: 1))
                    }
                default:
                    // Anything else (5xx, 408, a 401 for the identity token or session, a 403,
                    // 404, 405 or redirect without pintiv's error code, a proxy's answer): it waits,
                    // backing off so it isn't uploaded again at every trigger, and is deleted only
                    // when it is 7 days old.
                    if failure.isInvalidSession, let token = user.sessionToken {
                        sessions.clear(projectKey: scope, ifToken: token)
                    }
                    backOff(item, failure: failure, now: clock.now())
                }
            }
        }
        return sent
    }

    /// The longest a saved report waits between tries.
    package static let maxBackoff: TimeInterval = 3600

    /// How many saved reports a flush tries without an answer before it stops (the network itself
    /// is then likely down; the rest go at the next trigger).
    package static let maxNetworkFailuresPerRound = 2

    /// Pintiv's own error codes for a submission it will never take, by status: deleting a saved
    /// report needs one of these (a proxy's or a misrouted answer never deletes it).
    static let permanentRefusalCodes: [Int: Set<String>] = [
        400: ["invalid_request", "too_many_images"],
        413: ["payload_too_large", "image_too_large"],
        415: ["unsupported_media_type"],
    ]

    /// Whether pintiv's API itself refused this report for good (its error code, not just the status).
    static func isPermanentRefusal(_ response: HTTPResponse) -> Bool {
        guard let code = response.errorCode else { return false }
        return permanentRefusalCodes[response.status]?.contains(code) == true
    }

    /// Whether pintiv's API said feedback is off for the project, or the project is archived
    /// (`403` with its own code). Any other `403` doesn't turn the project off.
    static func isProjectOff(_ response: HTTPResponse) -> Bool {
        response.status == 403 && ["feedback_disabled", "project_archived"].contains(response.errorCode ?? "")
    }

    /// Something outside the timer ended waits of `kind` (the network came back, a new identity
    /// token or a sign-in): the next flush doesn't hold back the reports waiting for it. Memory
    /// only: cheap on any thread.
    package func liftWaits(_ kind: OutboxWait) {
        lock.pintivLocked { _ = liftedWaits.insert(kind.rawValue) }
    }

    /// A comment the live send just saved because the token it carried was refused: when that
    /// token is still the one identified now, a lift recorded earlier (from when that token was
    /// given) is stale and mustn't send it again with the same token at the next flush.
    private func dropStaleAuthLift(_ failure: APIFailure, refusedToken: String?) {
        guard case .unauthorized(let code) = failure, code != "invalid_project_key" else { return }
        let current = identity.identityToken
        guard current == refusedToken else { return }
        lock.pintivLocked { _ = liftedWaits.remove(OutboxWait.auth.rawValue) }
    }

    /// Whether a wait was ended (`liftWaits`) since the last flush started: a flush is worth it.
    package var hasLiftedWaits: Bool { lock.pintivLocked { !liftedWaits.isEmpty } }

    /// How many times a saved report is tried while its project key is refused: once, then the
    /// retries a send makes (`RetryPolicy.maxRetries`). At the last refusal it is deleted.
    package static let keyRefusalLimit = 1 + RetryPolicy().maxRetries

    /// Whether the server refused the project key itself: `401` `invalid_project_key` (revoked or
    /// rotated). Not a `401` for an identity token or a session (that report waits for a newer one),
    /// nor a `403` (`feedback_disabled`, `project_archived`): the team can turn feedback back on or
    /// unarchive the app, so sending stops and the report is kept, as before.
    static func isKeyRefusal(_ response: HTTPResponse) -> Bool {
        response.status == 401 && response.errorCode == "invalid_project_key"
    }

    /// One more refusal of `item`'s key: below the limit it backs off as a `401` does; at the limit
    /// it is deleted, and the SDK's own error (`submitFailed`) is told once, with
    /// `savedReportExpired` (`refused`). Returns whether it was deleted.
    @discardableResult
    private func keyRefused(_ item: OutboxItem) -> Bool {
        guard let outbox else { return false }
        let refusals = min((item.keyRefusals ?? 0) + 1, PintivNetwork.keyRefusalLimit)
        guard refusals < PintivNetwork.keyRefusalLimit else {
            guard outbox.remove(id: item.id) != nil else { return false }
            emit(.submitFailed, reason: .unauthorized)
            emitOutbox(.expired(.refused, count: 1))
            return true
        }
        var next = item
        PintivNetwork.applyBackoff(&next, failure: .unauthorized(code: "invalid_project_key"), now: clock.now())
        outbox.update(id: item.id) {
            $0.keyRefusals = refusals
            $0.failures = next.failures
            $0.notBefore = next.notBefore
            // A refused key: no new token or sign-in ends this wait early.
            $0.waitReason = next.waitReason
        }
        return false
    }

    /// The next try of a report that got a `5xx`, `408`, `401` or `429`: 30 s, doubling, at most 1
    /// hour; for a `429`, the server's `Retry-After` (at least 30 s, at most 1 hour) when it gave
    /// one. Kept in the report's file, so a relaunch doesn't send it again early.
    private func backOff(_ item: OutboxItem, failure: APIFailure, now: Date) {
        guard let outbox else { return }
        var next = item
        PintivNetwork.applyBackoff(&next, failure: failure, now: now)
        if let failures = next.failures, let notBefore = next.notBefore {
            outbox.recordFailure(id: item.id, failures: failures, notBefore: notBefore, waitReason: next.waitReason)
        }
    }

    /// One more failure on `item`, and its next try.
    static func applyBackoff(_ item: inout OutboxItem, failure: APIFailure, now: Date) {
        let failures = min((item.failures ?? 0) + 1, 1000)
        var delay = min(maxBackoff, 30 * pow(2, Double(min(failures - 1, 7))))
        if case .rateLimited(let retryAfter?) = failure, retryAfter.isFinite {
            delay = min(maxBackoff, max(30, retryAfter))
        }
        item.failures = failures
        item.notBefore = now.addingTimeInterval(delay)
        switch failure {
        case .network: item.waitReason = OutboxWait.network.rawValue
        case .unauthorized(let code) where code != "invalid_project_key": item.waitReason = OutboxWait.auth.rawValue
        default: item.waitReason = nil
        }
    }

    /// The first wait of a report the composer's send saved: a server that couldn't take it backs
    /// off as at a resend; no answer at all gets the first step (30 s) without counting a failure,
    /// so the retry timer tries it even when no "back online" comes (a timeout while online).
    static func applySavedWait(_ item: inout OutboxItem, failure: APIFailure, now: Date) {
        if failure == .network {
            item.notBefore = now.addingTimeInterval(30)
            item.waitReason = OutboxWait.network.rawValue
        } else if backsOff(failure) {
            applyBackoff(&item, failure: failure, now: now)
        }
    }

    /// When the soonest saved report backing off may be tried again: always a moment still to
    /// come (a wait already over never sets a timer: a flush has tried it, or something only an
    /// outside event can change holds it), and only for reports a flush could send now (this
    /// project and host, the person identified now or none, pintiv on and allowed to upload).
    /// Nil: no timer helps. Reads the disk and the Keychain: off the main thread.
    package func nextRetryDate() -> Date? {
        guard let outbox, let key = projectKey else { return nil }
        let scope = sessionScope(key)
        guard uploadsAllowed, configStore.current(scope: scope)?.enabled != false,
              let user = outboxUser(), user.scope == scope else { return nil }
        let now = clock.now()
        return outbox.items()
            .filter { $0.projectKey == key && $0.scope == scope && sendable($0, to: user) }
            .compactMap(\.notBefore)
            .filter { $0 > now && $0.timeIntervalSince(now) <= PintivNetwork.maxBackoff }
            .min()
    }

    /// Whether `item` waits for its backoff at `now`. A `notBefore` further off than the longest
    /// backoff (the clock was set back) doesn't hold it, nor a wait of a kind in `lifted` (ended
    /// by the network coming back, a new identity token or a sign-in).
    static func isBackingOff(_ item: OutboxItem, now: Date, lifted: Set<String> = []) -> Bool {
        guard let notBefore = item.notBefore else { return false }
        if let reason = item.waitReason, lifted.contains(reason) { return false }
        let wait = notBefore.timeIntervalSince(now)
        return wait > 0 && wait <= maxBackoff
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
        // Not while the app has pintiv off (`isEnabled`): the address never leaves the device.
        guard uploadsAllowed else {
            emit(.signInFailed)
            return .failure(.api(.cancelled))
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
        guard uploadsAllowed else {
            emit(.signInFailed)
            return .failure(.api(.cancelled))
        }
        let outcome = await transport.send(APIRequests.emailVerify(credentials, email: address, code: digits))
        return finishSignIn(outcome, credentials: credentials, generation: started, epoch: epoch)
    }

    /// Google or Apple in the in-app browser: opens `/v1/auth/{provider}/start` with a new PKCE
    /// challenge, checks that the return URL belongs to this sign-in (the scheme, a single use,
    /// an exchange code), then trades the code and the verifier for a session.
    /// The return URL's scheme is the config's (`signInCallbackScheme`): without one the app
    /// registers, this fails with `.unavailable` and opens nothing.
    @_optimize(size)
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
            guard uploadsAllowed else {
                emit(.signInFailed)
                return .failure(.api(.cancelled))
            }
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
            // A session is something the next reset() must forget (marked first: a reset landing
            // after the save then still finds it set).
            resetMarker.markSet()
            guard sessions.save(session.token, projectKey: credentials.scope, epoch: epoch, customer: customer) else {
                emit(.signInFailed)
                return .failure(.api(.cancelled))
            }
            // A new session: saved reports whose session was refused may go at the next flush.
            liftWaits(.auth)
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
    @_optimize(size)
    package func currentSession() async -> Result<SignedInCustomer?, APIFailure> {
        guard let credentials = credentials(session: true) else { return .failure(.notConfigured) }
        guard let request = APIRequests.getSession(credentials) else { return .success(nil) }
        // Not while the app has pintiv off (`isEnabled`).
        guard uploadsAllowed else { return .failure(.cancelled) }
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
        // The saved reports stay, as on reset(): each still sends as its sender (one made in this
        // session goes signed out of pintiv), and is listed only to them.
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
    @_optimize(size)
    package func reset() {
        // A comment held for Undo (its person was told "Sent"): built now, before anything of
        // its sender is cleared, and saved under them once the reset is done.
        let held = heldSenderSnapshot()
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
        // Nothing about a person is set once this reset is done (its Keychain work included): a
        // reset() before anything else is set again does nothing (`hasSomethingToForget`). The
        // ticket, taken before anything is cleared, keeps an identify or context set meanwhile.
        let markerTicket = resetMarker.ticket()
        identity.clear()
        // The config in memory stays (as before), without anything about the person.
        configStore.forgetAppUpdates()
        drafts.discard()
        // From here on every request to this host carries a new install ID (install IDs are per
        // host; only the host in use gets a new one). The old one only revokes the old session
        // below, and is then forgotten. With no old one, the revoke gets a throwaway ID, never
        // the new one (that would link the old session to the next user).
        // In memory here; stored once the lock is released (below).
        let revokeInstallId = installIds.rotateInMemory(for: base) ?? InstallIDStore.makeID()
        // The long poll held now carries the old install ID: it is dropped, and the next one (its
        // loop starts only now, after the new ID is in memory) carries the new ID.
        configChanges.restart()
        // Every other host's install ID goes too: one used again gets a new ID, so a report
        // saved there before can't be listed to the next person.
        installIds.forgetOtherHosts(than: base)
        heldDraftIds = []
        // The held comment's copy on the device: kept for its sender (below) when it is kept,
        // else it goes; any other copy goes.
        let copies = heldCopies
        heldCopies = [:]
        // The Branding kept for the next launch goes too (the config in memory stays, as before).
        if keepsBranding { brandings.forgetInMemory() }
        // The memory copy of the session goes now; the Keychain and the server are dealt with off
        // this thread, with the key, install ID and token of this moment. Sessions kept under
        // other keys or bases go too (a later switch back must not sign the next user in as this
        // one).
        let cleared = scope.map { self.sessions.markCleared(projectKey: $0) }
        let epoch = key == nil ? nil : sessions.markAllCleared()
        lock.unlock()
        // The settings are written only now, with no lock held: a write runs the app's observers
        // of the defaults, which may call back into pintiv (even `reset()` itself).
        installIds.storeRotated(for: base)
        if keepsBranding { brandings.store() }
        // The stored IDs of the other hosts, outside the lock (forgotten in memory already).
        installIds.removeForgottenHosts()
        // The answers to "Is this fixed for you?" still waiting were this person's: they go.
        if let fixAnswers { Task.detached(priority: .utility) { fixAnswers.removeAll() } }
        reporterMarker.clear()
        running.forEach { $0.cancel() }
        if hadWebSignIn { webAuth.cancel() }
        // The saved reports stay, with their hashing key: each still sends as its sender (with
        // the install ID and identity it was saved under), and none is listed to the next person
        // (listing needs the current install ID, which just changed). A flush running stops at
        // its next report (the generation changed); the next trigger sends them.
        if held != nil || !copies.isEmpty {
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                var keptHeld = false
                for (draftId, copy) in copies {
                    if let held, held.draft.id == draftId, self.keepHeldCopy(copy) {
                        keptHeld = true
                    } else {
                        self.discardPending(copy)
                    }
                }
                if let held, !keptHeld { self.saveForSender(held) }
            }
        }
        let sessions = sessions
        let marker = resetMarker
        guard let key, let scope, let cleared, let epoch else {
            // No key: every stored session goes. Marked and deleted together off this thread, so
            // a session read back into memory in between can't make the delete skip.
            Task.detached(priority: .utility) {
                sessions.removeAll()
                marker.markClean(ticket: markerTicket)
            }
            return
        }
        let transport = transport
        Task.detached(priority: .utility) {
            let token = sessions.removeStored(projectKey: scope, cleared: cleared.mark) ?? cleared.token
            sessions.removeAll(ifEpoch: epoch)
            // Clean only once the stored sessions are gone: an app ended before this keeps the
            // next reset a full one.
            marker.markClean(ticket: markerTicket)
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

/// The config observer, behind a lock (set from any thread, called off the main thread).
private final class ConfigObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: (@Sendable (RemoteConfig, String) -> Void)?

    func set(_ observer: (@Sendable (RemoteConfig, String) -> Void)?) {
        lock.pintivLocked { self.observer = observer }
    }

    func notify(_ config: RemoteConfig, scope: String) {
        let observer = lock.pintivLocked { self.observer }
        observer?(config, scope)
    }
}

extension PintivNetwork {
    /// Whether a saved report's `meta` says it's about the whole screen (`target: screen`). Off the
    /// main thread (the outbox's flush); a meta that can't be read says no.
    static func isWholeScreen(meta: Data) -> Bool {
        guard meta.count <= OutboxStore.maxMetaBytes,
              let object = (try? JSONSerialization.jsonObject(with: meta)) as? [String: Any] else { return false }
        return object["target"] as? String == "screen"
    }
}

// MARK: Deleted from a just-sent pin before it landed

extension PintivNetwork {
    /// The person deleted their just-sent pin before it landed (its report sent under `key`): the
    /// key is kept on the device, so the report is never sent again (after a relaunch too); a saved
    /// copy is deleted now (one being sent ends and checks the key); and if it lands anyway, or
    /// already did, it's deleted on the server. Reads and writes the disk: off the main thread.
    package func withdraw(idempotencyKey key: String) {
        guard !key.isEmpty else { return }
        discardSaved(idempotencyKey: key)
        if let id = landedId(idempotencyKey: key) { deleteWithdrawn(key: key, feedbackId: id) }
    }

    /// The feedback ID the report sent under `key` landed as since launch (nil: not known to land).
    package func landedId(idempotencyKey key: String) -> String? {
        lock.pintivLocked { landedKeys[key] }
    }

    /// A report sent under `key` landed (as `feedbackId`, when the answer said): remembered for its
    /// pin, and deleted on the server when it was withdrawn meanwhile.
    func landed(key: String, feedbackId: String?) {
        guard let feedbackId, !feedbackId.isEmpty else { return }
        lock.pintivLocked {
            if landedKeys.count >= 64 { landedKeys.remove(at: landedKeys.startIndex) }
            landedKeys[key] = feedbackId
        }
        if outbox?.isWithdrawn(key) == true { deleteWithdrawn(key: key, feedbackId: feedbackId) }
    }

    /// Keeps `key` as withdrawn and deletes its saved copies but one being sent (its send checks).
    func discardSaved(idempotencyKey key: String) {
        guard let outbox else { return }
        claimLock.pintivLocked { outbox.withdraw(key: key, keeping: sendingIds.union(flushingItemId.map { [$0] } ?? [])) }
    }

    /// Withdrawn, but it landed as `feedbackId`: kept on the device until the server deleted it (a
    /// `404`: gone already). Tried now, and again at each flush while it waits.
    private func deleteWithdrawn(key: String, feedbackId: String) {
        outbox?.withdrawnLanded(key: key, feedbackId: feedbackId)
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            // Bounded: kept for another try only when the server or the connection may let it through.
            switch await self.deleteFeedback(feedbackId: feedbackId) {
            case .failure(.network), .failure(.server), .failure(.rateLimited), .failure(.cancelled):
                PintivNetLog.debug("outbox: a pin deleted before it landed waits for its delete")
            default: self.outbox?.withdrawnLanded(key: key, feedbackId: nil)
            }
        }
    }

    /// At a flush: the withdrawn reports that landed and whose delete didn't go through yet.
    private func deleteWithdrawnLanded(_ outbox: OutboxStore) {
        for report in outbox.withdrawnToDelete().prefix(OutboxStore.maxItems) {
            if let id = report.feedbackId { deleteWithdrawn(key: report.key, feedbackId: id) }
        }
    }
}
