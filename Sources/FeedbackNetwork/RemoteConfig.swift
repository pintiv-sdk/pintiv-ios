import Foundation

/// The sign-in methods `GET /v1/sdk/config` can offer.
package enum SignInMethod: String, Sendable, Equatable, CaseIterable {
    case email
    case google
    case apple
}

/// `GET /v1/sdk/config`'s answer: what the SDK needs before it shows feedback.
package struct RemoteConfig: Sendable, Equatable {
    /// The remote off switch: when false, feedback doesn't open and nothing is sent.
    package var enabled: Bool
    /// `branding`'s theme and accent colors; pintiv's own when absent.
    package var branding: BrandingConfig = .none
    /// `branding.accentColor` (the light theme's), `#RRGGBB`; nil for pintiv's.
    package var accentColor: String? {
        get { branding.accentColor }
        set { branding.accentColor = newValue.flatMap(BrandingConfig.validColor) }
    }
    package var logoURL: URL?
    /// Screens where the SDK must not capture (adds to the app's own exclusions).
    package var excludedScreenIds: Set<String>
    package var maxUploadBytes: Int
    package var allowedTypes: [String]
    /// The sign-in methods to offer, in the server's order (for the sign-in sheet).
    package var signInMethods: [SignInMethod]
    /// The scheme of the project's sign-in return URL (`signIn.callbackScheme`, lowercase, without
    /// `://`), for Google and Apple to come back to. Nil when the project has no return URL.
    package var callbackScheme: String?
    package var cacheSeconds: Int
    /// What `open()` does first (`entry`): capture at once, or the chooser. For servers without
    /// `buttons` (and when `buttons` isn't valid).
    package var entry: EntryConfig
    /// `buttons`: what each Send feedback button does; nil when absent or not valid (an older
    /// server): then `entry` decides.
    package var buttons: ButtonsConfig?
    /// How feedback mode draws the screenshot (`display`); nil when the server sends none.
    package var display: DisplayConfig?
    /// `features.pins`: who sees pins in pin mode (`off` without the key: 0.2.0's pin mode).
    package var pins: PinsFeature = .off
    /// `statuses`: the project's shown statuses, in order (for the thread's chip and the filters).
    package var statuses: [PinStatus] = []
    /// `features.drawing`, `similar`, `myFeedback`, `screenshotPrompt` and `shake` (each `off`
    /// without its key).
    package var features: FeatureLevels = .allOff
    /// `branding.poweredBy`: whether the "Powered by pintiv" footer shows (true when absent).
    package var poweredBy: Bool = true
    /// `tour`: the intro tour's switches (its defaults when absent or malformed).
    package var tour: TourConfig = .default
    /// `sandboxSamples`: show the sandbox samples in pin mode (a sandbox key,
    /// feedback on, and no test report yet). False when absent or not a boolean.
    package var sandboxSamples: Bool = false
    /// `appName`: the app's display name, as the team named it (the samples'
    /// reply is signed "{appName} team"). Nil when absent, empty after trimming, or over
    /// `maxAppNameLength` characters.
    package var appName: String?
    /// `updates` (`SdkAppUpdates`): the person the app identified is covered for update emails by
    /// the app's identity (`via` `app`, to their email). Only in an answer to a request that
    /// carried their identity token, and only for that person: memory only, never logged, never
    /// kept for the next launch.
    package var appUpdates: AppUpdates?
    /// `screenshotHiding` (App settings › Privacy › Hide in screenshots): `standard`,
    /// `secure_fields_only` or `none`; `standard` when absent or unknown (`ScreenshotHidingValue`).
    package var screenshotHiding: String = ScreenshotHidingValue.standard
    /// `reviewBuild` (App Review): whether this build saves its screens.
    /// `.off` when absent or malformed.
    package var buildReview: BuildReviewConfig = .off
    /// `stuckSignals`: whether the SDK counts and sends "Where people get
    /// stuck". False when absent or not a boolean: an answer without it turns counting off.
    package var stuckSignals: Bool = false
    /// `fixAsk`: the person's "Is this fixed for you?", when one is due. Only
    /// in an answer to a request that identified the person (the identity token, the session or
    /// the install), and only for them: memory only, forgotten with `appUpdates`.
    package var fixAsk: FixAsk?
    /// `configVersion`: the app's config version, moved by every save that changes this config.
    /// Opaque (compared for equality only, and sent back as `since` to the change signal). Nil when
    /// absent or not of the API's form (`digits.digits`).
    package var configVersion: String?
    /// `configChanges.enabled`: whether the SDK may wait on the change signal. False when absent
    /// (an older server) or malformed.
    package var configChangesEnabled: Bool = false

    package static let defaultMaxUploadBytes = 5_242_880
    static let maxExcludedScreens = 500
    static let maxScreenIdLength = 200
    /// `appName`'s longest value (the spec's `maxLength`).
    package static let maxAppNameLength = 200

    package init(enabled: Bool = true, accentColor: String? = nil, logoURL: URL? = nil,
                 excludedScreenIds: Set<String> = [], maxUploadBytes: Int = RemoteConfig.defaultMaxUploadBytes,
                 allowedTypes: [String] = ["image/jpeg", "image/png"], signInMethods: [SignInMethod] = [],
                 callbackScheme: String? = nil, cacheSeconds: Int = 600, entry: EntryConfig = .capture,
                 display: DisplayConfig? = nil) {
        self.enabled = enabled
        self.branding = BrandingConfig(accentColor: accentColor)
        self.logoURL = logoURL
        self.excludedScreenIds = excludedScreenIds
        self.maxUploadBytes = maxUploadBytes
        self.allowedTypes = allowedTypes
        self.signInMethods = signInMethods
        self.callbackScheme = callbackScheme
        self.cacheSeconds = cacheSeconds
        self.entry = entry
        self.display = display
    }

    /// Reads the response leniently: a missing or malformed field falls back to its default (an
    /// unknown sign-in method is skipped), except `enabled`, which must be there.
    package init?(json data: Data) {
        guard data.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let enabled = object["enabled"] as? Bool else { return nil }
        self.init(enabled: enabled)
        branding = BrandingConfig.parse(object["branding"])
        if let branding = object["branding"] as? [String: Any] {
            if let logo = branding["logoUrl"] as? String, logo.count <= 2048, logo.hasPrefix("https://") {
                logoURL = URL(string: logo)
            }
        }
        if let screens = object["excludedScreenIds"] as? [Any] {
            let names = screens.compactMap { $0 as? String }
                .filter { !$0.isEmpty && $0.count <= RemoteConfig.maxScreenIdLength }
            excludedScreenIds = Set(names.prefix(RemoteConfig.maxExcludedScreens))
        }
        if let upload = object["upload"] as? [String: Any] {
            if let maxBytes = upload["maxBytes"] as? Int, maxBytes > 0 { maxUploadBytes = maxBytes }
            if let types = upload["allowedTypes"] as? [String] {
                let known = types.filter { $0 == "image/jpeg" || $0 == "image/png" }
                if !known.isEmpty { allowedTypes = known }
            }
        }
        if let signIn = object["signIn"] as? [String: Any] {
            if let methods = signIn["methods"] as? [Any] {
                var seen: [SignInMethod] = []
                for case let name as String in methods {
                    if let method = SignInMethod(rawValue: name), !seen.contains(method) { seen.append(method) }
                }
                signInMethods = seen
            }
            callbackScheme = (signIn["callbackScheme"] as? String).flatMap(RemoteConfig.validScheme)
        }
        if let seconds = object["cacheSeconds"] as? Int { cacheSeconds = min(86_400, max(0, seconds)) }
        entry = EntryConfig.parse(object["entry"])
        buttons = ButtonsConfig.parse(object["buttons"])
        display = DisplayConfig.parse(object["display"])
        pins = PinsFeature.parse(object["features"])
        statuses = PinStatus.parseList(object["statuses"])
        sandboxSamples = PinsJSON.bool(object["sandboxSamples"]) ?? false
        appName = RemoteConfig.validAppName(object["appName"])
        features = FeatureLevels.parse(object["features"])
        poweredBy = PoweredByFlag.parse(object["branding"])
        tour = TourConfig.parse(object["tour"])
        appUpdates = AppUpdates.parse(object["updates"])
        screenshotHiding = ScreenshotHidingValue.parse(object["screenshotHiding"])
        buildReview = BuildReviewConfig.parse(object["reviewBuild"])
        stuckSignals = PinsJSON.bool(object["stuckSignals"]) ?? false
        fixAsk = FixAsk.parse(object["fixAsk"])
        configVersion = RemoteConfig.validConfigVersion(object["configVersion"])
        configChangesEnabled = PinsJSON.bool((object["configChanges"] as? [String: Any])?["enabled"]) ?? false
    }

    /// The config version when it is the API's form, `^[0-9]{1,18}\.[0-9]{1,18}$` (ASCII digits
    /// only); nil for anything else.
    package static func validConfigVersion(_ value: Any?) -> String? {
        guard let text = value as? String, text.utf8.count <= 37 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ part in
            (1...18).contains(part.utf8.count) && part.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        }) else { return nil }
        return text
    }

    /// `appName` trimmed, when it is a string of 1 to `maxAppNameLength` characters with no
    /// control characters; nil otherwise.
    package static func validAppName(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxAppNameLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }

    /// The scheme when it is one the spec allows (`^[a-z][a-z0-9+.-]{1,62}$`, compared
    /// case-insensitively and kept lowercase); nil for anything else.
    package static func validScheme(_ value: String) -> String? {
        let scheme = value.lowercased()
        guard scheme.unicodeScalars.count <= 63,
              scheme.range(of: "^[a-z][a-z0-9+.-]{1,62}$", options: .regularExpression) != nil else { return nil }
        return scheme
    }
}

/// The API's `ScreenshotHiding` values (`GET /v1/sdk/config`'s `screenshotHiding`, and
/// `meta.screenshotHiding` on a submission). FeedbackUI turns them into capture's
/// `ScreenshotHiding` level.
package enum ScreenshotHidingValue {
    package static let standard = "standard"
    package static let secureFieldsOnly = "secure_fields_only"
    package static let none = "none"
    package static let all = [standard, secureFieldsOnly, none]

    /// The value as sent, when it is one of `all`; `standard` for anything else (missing, `null`,
    /// another type, an unknown or differently cased string).
    package static func parse(_ value: Any?) -> String {
        guard let text = value as? String, all.contains(text) else { return standard }
        return text
    }
}

/// `GET /v1/sdk/config`'s `updates` (`SdkAppUpdates`): update emails go to the email of the
/// person the app identified, with no pintiv sign-in. Held with a one-way match of the person the
/// answer was for (never their token), so it is never shown to anyone else (`PintivNetwork.appUpdates`).
package struct AppUpdates: Sendable, Equatable {
    /// Where update emails go: the identity token's own `email` claim, as the server read it.
    package var email: String
    /// Who the request was for: a hash, in memory only, of its identity token's `sub` (or of the
    /// token, without one), set by `ConfigStore` when the answer comes in. Never the token itself.
    package var owner: Int?

    package static let minEmailScalars = 3
    package static let maxEmailScalars = 320

    package init(email: String, identityToken: String? = nil) {
        self.email = email
        owner = identityToken.map(Self.owner(of:))
    }

    /// The one-way match of the person a token is for (the same `sub`: a refreshed token for them
    /// matches).
    package static func owner(of token: String) -> Int {
        var hasher = Hasher()
        hasher.combine(OutboxIdentity.subject(of: token) ?? token)
        return hasher.finalize()
    }

    /// `{"via": "app", "email": …}`; nil for anything else (another `via`, an email that isn't
    /// 3 to 320 code points with an `@`, or one with spaces or control characters).
    package static func parse(_ value: Any?) -> AppUpdates? {
        guard let object = value as? [String: Any], object["via"] as? String == "app",
              let email = object["email"] as? String,
              (minEmailScalars...maxEmailScalars).contains(email.unicodeScalars.count), email.contains("@"),
              !email.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else { return nil }
        return AppUpdates(email: email)
    }

    /// Whether it may be shown while the app's identity token is `current`: the answer was for
    /// the same person (the same `sub`; a refreshed token for them is the same person).
    package func belongs(to current: String?) -> Bool {
        guard let current, let owner else { return false }
        return Self.owner(of: current) == owner
    }
}

/// What `Pintiv.open()` should do, from the config.
package enum OpenDecision: Sendable, Equatable {
    /// Open, with these screens excluded by the server (on top of the app's own), going first
    /// where `entry` says (capture at once unless the server asks for the chooser).
    /// `display` is the config's, nil without one. `buttons`: what each Send feedback button does
    /// (nil without it: `entry` decides).
    case open(excludedScreenIds: Set<String>, entry: EntryConfig = .capture, display: DisplayConfig? = nil,
              buttons: ButtonsConfig? = nil)
    /// The remote off switch is on: open nothing, say nothing.
    case disabled
}

/// Why the config is asked for: one of the moments a dashboard change must show at (`moment`),
/// or anything else (`other`: the intro tour's fetch, the daily one for "Where people get stuck").
package enum ConfigFetchKind: Sendable, Equatable {
    /// The app's launch (with pintiv on screen), its return to the foreground, or an open (the
    /// floating button, shake, `open()`): asked whatever the config's `cacheSeconds`, at most one
    /// request every `ConfigStore.minFetchGap`.
    case moment
    /// Any other ask: at most one request every `ConfigStore.otherFetchGap`.
    case other
    /// The check for "Is this fixed for you?" when the copy kept was fetched for someone else:
    /// within the hourly bound only.
    case person
    /// The change signal said the config changed: asked at most one request every
    /// `ConfigStore.changeFetchGap`, within the hourly bound.
    case change

    /// The shortest time between two requests for an ask of this kind.
    package var gap: TimeInterval {
        switch self {
        case .moment: return ConfigStore.minFetchGap
        case .other: return ConfigStore.otherFetchGap
        case .person: return 0
        case .change: return ConfigStore.changeFetchGap
        }
    }
}

/// `GET /v1/sdk/config`, kept in memory. Asked for at the moments a dashboard change must show
/// (`ConfigFetchKind.moment`: the launch with pintiv on screen, the return to the foreground,
/// every open), whatever the config's `cacheSeconds`; what it changes on screen is restyled at
/// once (FeedbackUI's `LiveConfig`). A failed fetch (a network error, a timeout, a `429` or any
/// other status) keeps using the last copy; with no copy at all, feedback opens with the app's
/// own settings. One fetch at a time: concurrent asks share it.
///
/// Conditional: when the API sent an `ETag` with the copy in use, the next request carries it
/// (`If-None-Match`), and a `304` keeps the copy (as if fetched again) without a body.
///
/// The requests are bounded: none within `minFetchGap` of the last for a moment
/// (`otherFetchGap` for any other ask), at most `maxFetchesPerHour` in any hour, and each dropped
/// after `requestTimeout`. An ask past the bounds uses the copy it has. With no copy for the
/// scope yet, the SDK always asks (its open waits for it).
///
/// Kept per scope (`APIBase.scope(projectKey:)`: the project key for production, the host and
/// key for any other API), so a config fetched from one host is never used with another.
package final class ConfigStore: @unchecked Sendable {
    /// The longest a copy counts as fresh for `load` (which only the first open and the tour's
    /// fetch call: every other open asks again whatever its age).
    package static let maxAge: TimeInterval = 600
    /// No request within this long of the last one, for a moment (`ConfigFetchKind.moment`).
    package static let minFetchGap: TimeInterval = 5
    /// No request within this long of the last one, for any other ask (`ConfigFetchKind.other`).
    package static let otherFetchGap: TimeInterval = 30
    /// No request within this long of the last one, for a change the change signal announced
    /// (`ConfigFetchKind.change`).
    package static let changeFetchGap: TimeInterval = 1
    /// At most this many requests in any hour: half the API's per-install limit (120 an hour).
    package static let maxFetchesPerHour = 60
    /// A request that hasn't answered by then is dropped (and cancelled), so a stalled one can't
    /// hold up later asks.
    package static let requestTimeout: TimeInterval = 10

    private struct Entry {
        var config: RemoteConfig
        var fetchedAt: Date
        var scope: String
        /// The answer's `ETag`, sent back as `If-None-Match` (nil: the API sent none, or the copy
        /// was changed here since, so the next answer must be a whole one).
        var etag: String?
        /// Who the request was for (`person(_:)` of its identity token and session; nil: unknown).
        var person: Int? = nil
    }

    /// Who a request is for, in memory only: a hash of its identity token and session (the config's
    /// "Is this fixed for you?" is that person's).
    static func person(_ credentials: RequestCredentials) -> Int {
        var hasher = Hasher()
        hasher.combine(credentials.identityToken)
        hasher.combine(credentials.sessionToken)
        return hasher.finalize()
    }

    /// The longest `ETag` kept (a longer one is ignored: no conditional request).
    package static let maxETagLength = 256

    private let lock = NSLock()
    private var entry: Entry?
    private var inFlight: (key: String, id: UUID, task: Task<RemoteConfig?, Never>)?
    /// Whether a request for the person may start now (the network's `isEnabled` check).
    private var mayFetchForPerson: @Sendable () -> Bool = { true }

    package func setMayFetchForPerson(_ check: @escaping @Sendable () -> Bool) {
        lock.pintivLocked { mayFetchForPerson = check }
    }
    /// The fetch running when the person's updates were forgotten: its answer comes in without them.
    private var forgetsAppUpdatesOfRunning: UUID?
    /// When the requests went out, the last hour's (at most `maxFetchesPerHour`), oldest first.
    private var fetchTimes: [Date] = []
    private let clock: PintivClock
    /// Waits out `requestTimeout`: real time (not `clock`, whose fakes return at once). A seam for tests.
    private let timeoutWait: @Sendable (TimeInterval) async throws -> Void

    /// Called with each fetched config that replaced the copy, and its scope, off the main thread
    /// (`PintivNetwork` keeps its Branding for the next launch). Never with an answer older than
    /// one it was already called with (`deliveryLock`), so what is kept is always the newest.
    private let onFetched: (@Sendable (RemoteConfig, String) -> Void)?
    /// Numbers each stored answer (guarded by `lock`).
    private var storedCount = 0
    /// Guards `deliveredCount`, `delivering` and `pendingDelivery`, so answers are delivered one at
    /// a time, in order (never held while `onFetched` runs); never taken under `lock`.
    private let deliveryLock = NSLock()
    private var deliveredCount = 0
    /// Whether a caller is running `onFetched` now.
    private var delivering = false
    /// The newest answer that came in while another was being delivered (older ones are skipped).
    private var pendingDelivery: (config: RemoteConfig, scope: String)?
    /// Called, off the main thread and with no lock held, when a `304` kept the copy: the config
    /// kept and its scope (the change signal learns the copy is still the API's).
    private let onRevalidated: (@Sendable (RemoteConfig, String) -> Void)?
    /// The `Retry-After` of the last request that failed with one (`429`, `503`), in seconds; nil
    /// after any other end. Guarded by `lock`.
    private var lastRetryAfter: TimeInterval?

    package init(clock: PintivClock,
                 timeoutWait: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
                     try await Task.sleep(nanoseconds: PintivNumber.nanoseconds(seconds))
                 },
                 onFetched: (@Sendable (RemoteConfig, String) -> Void)? = nil,
                 onRevalidated: (@Sendable (RemoteConfig, String) -> Void)? = nil) {
        self.clock = clock
        self.timeoutWait = timeoutWait
        self.onFetched = onFetched
        self.onRevalidated = onRevalidated
    }

    /// The `Retry-After` the last failed request came with (seconds), nil when it had none or the
    /// last request didn't fail.
    package var retryAfterOfLastFailure: TimeInterval? {
        lock.pintivLocked { lastRetryAfter }
    }

    /// How long until the bounds of `kind` let a new request start for this scope: 0 when one
    /// may start now (or one is running), else the time to the end of the gap, or to the moment
    /// the oldest request of the last hour leaves the hourly bound.
    package func waitBeforeRefresh(scope: String, kind: ConfigFetchKind) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        if let inFlight, inFlight.key == scope { return 0 }
        let now = clock.now()
        guard !mayStartLocked(scope: scope, now: now, gap: kind.gap) else { return 0 }
        var wait: TimeInterval = 0
        if let last = fetchTimes.last { wait = max(wait, kind.gap - now.timeIntervalSince(last)) }
        if fetchTimes.count >= ConfigStore.maxFetchesPerHour, let oldest = fetchTimes.first {
            wait = max(wait, 3600 - now.timeIntervalSince(oldest))
        }
        return min(3600, max(0.1, wait))
    }

    private func lifetime(of config: RemoteConfig) -> TimeInterval {
        min(ConfigStore.maxAge, TimeInterval(config.cacheSeconds))
    }

    /// The cached config for this scope, if any, and whether it is still fresh.
    package func cached(scope: String) -> (config: RemoteConfig, isFresh: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry, entry.scope == scope else { return nil }
        let age = clock.now().timeIntervalSince(entry.fetchedAt)
        return (entry.config, age >= 0 && age < lifetime(of: entry.config))
    }

    /// The last config for this scope, fresh or not.
    package func current(scope: String) -> RemoteConfig? {
        cached(scope: scope)?.config
    }

    /// How long ago this scope's config was fetched (nil without one).
    package func age(scope: String) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry, entry.scope == scope else { return nil }
        return clock.now().timeIntervalSince(entry.fetchedAt)
    }

    /// The config for the credentials' scope: the fresh cached copy, or the API's (a request
    /// within the bounds, or the one already running). Falls back to the last copy when the fetch
    /// fails or the bounds refuse it; nil when there is none. (The first open and the tour's
    /// fetch: an open with a copy asks again through `refresh`.)
    ///
    /// `placement`: the named button the open came from, sent on the request this makes (not on
    /// one it shares, nor when it makes none). `forPerson`: a fresh copy counts only when it was
    /// fetched for the same identity token and session (the check for "Is this fixed for you?":
    /// a copy fetched before a sign-in, or without the session, holds none of the person's asks).
    package func load(credentials: RequestCredentials, transport: HTTPTransporting,
                      placement: ConfigPlacement? = nil, forPerson: Bool = false) async -> RemoteConfig? {
        let scope = credentials.scope
        if forPerson { return await loadForPerson(credentials, transport: transport) }
        if let cached = cached(scope: scope), cached.isFresh { return cached.config }
        guard let task = refresh(credentials: credentials, transport: transport, placement: placement,
                                 kind: .other) else {
            return current(scope: scope)
        }
        let fetched = await task.value
        return fetched ?? current(scope: scope)
    }

    /// `load(forPerson: true)`. The person's own copy is used as `load` uses any copy (fresh, or a
    /// request within the background bounds): no request the plain path wouldn't make. A copy
    /// fetched for someone else (or none) is never theirs: a request for them (one already running
    /// is waited for first, then one of their own, within the hourly bound); nil rather than
    /// another person's copy.
    @_optimize(size)
    /// `mayFetchForPerson` is asked right before each request it would start (after each wait):
    /// false (the app turned pintiv off meanwhile) starts none.
    private func loadForPerson(_ credentials: RequestCredentials, transport: HTTPTransporting) async -> RemoteConfig? {
        let mayContinue = lock.pintivLocked { mayFetchForPerson }
        let scope = credentials.scope
        let me = Self.person(credentials)
        let mine = { [self] in lock.pintivLocked { entry?.scope == scope && entry?.person == me } }
        if mine() {
            if let kept = cached(scope: scope), kept.isFresh { return kept.config }
            guard mayContinue() else { return current(scope: scope) }
            if let task = refresh(credentials: credentials, transport: transport, kind: .other) { _ = await task.value }
            if mine() { return current(scope: scope) }
        }
        var fetched = false
        for _ in 0..<2 {
            if fetched, mine() { return current(scope: scope) }
            guard mayContinue() else { break }
            guard let task = refresh(credentials: credentials, transport: transport, kind: .person) else { break }
            _ = await task.value
            fetched = true
        }
        return mine() ? current(scope: scope) : nil
    }

    /// Whether `refresh` would ask the API now for this scope: a request already running for it
    /// (which `refresh` shares, unless `joinRunning` is false), no copy yet, or a new one within
    /// the bounds of `kind`.
    package func wouldRefresh(scope: String, joinRunning: Bool = true, kind: ConfigFetchKind = .moment) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let inFlight, inFlight.key == scope { return joinRunning }
        return mayStartLocked(scope: scope, now: clock.now(), gap: kind.gap)
    }

    /// Asks the API for the scope's config again: the request already running for the scope, or
    /// a new one when the bounds allow it (always, with no copy for the scope yet). Nil when the
    /// bounds refuse (or a request is running and `joinRunning` is false): the copy in use stays.
    /// The answer, when it's a config, replaces the copy (a `304` keeps it). `placement`: the named
    /// button the open came from (`X-Pintiv-Placement`), on a new request only: a shared one is
    /// sent already. `kind`: why it's asked, for the gap since the last request.
    package func refresh(credentials: RequestCredentials, transport: HTTPTransporting,
                         joinRunning: Bool = true, placement: ConfigPlacement? = nil,
                         kind: ConfigFetchKind = .moment) -> Task<RemoteConfig?, Never>? {
        lock.lock()
        defer { lock.unlock() }
        let key = credentials.scope
        if let inFlight, inFlight.key == key { return joinRunning ? inFlight.task : nil }
        let now = clock.now()
        guard mayStartLocked(scope: key, now: now, gap: kind.gap) else {
            PintivNetLog.debug("config request skipped: within the bounds")
            return nil
        }
        fetchTimes.append(now)
        if fetchTimes.count > ConfigStore.maxFetchesPerHour {
            fetchTimes.removeFirst(fetchTimes.count - ConfigStore.maxFetchesPerHour)
        }
        let id = UUID()
        // Conditional when the copy in use came with an `ETag` (and is this scope's).
        let etag = entry?.scope == key ? entry?.etag : nil
        let request = APIRequests.config(credentials, placement: placement, ifNoneMatch: etag)
        let timeoutWait = timeoutWait
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> RemoteConfig? in
            let result = await ConfigStore.send(request, transport: transport, timeoutWait: timeoutWait)
            guard let self else { return nil }
            var answer = Answer.failed(retryAfter: nil)
            if case .success(let response) = result {
                if response.status == 200, var config = RemoteConfig(json: response.body) {
                    // The person's updates are theirs alone: tied to the token the request carried
                    // (none without one).
                    if let token = credentials.identityToken {
                        config.appUpdates?.owner = AppUpdates.owner(of: token)
                    } else {
                        config.appUpdates = nil
                    }
                    answer = .config(config, etag: ConfigStore.validETag(response.headers["etag"]))
                } else if response.status == 304, etag != nil {
                    answer = .unchanged
                } else if response.status == 429 || response.status == 503 {
                    answer = .failed(retryAfter: RetryAfter.seconds(response.headers["retry-after"],
                                                                    now: Date()))
                }
            }
            // What was kept (without the person's updates and ask when they were forgotten
            // meanwhile) is what the observers and the caller get.
            guard let stored = self.finish(key: key, id: id, answer: answer, person: ConfigStore.person(credentials)) else {
                return nil
            }
            if case .config = answer, let config = stored.config, let number = stored.number {
                self.deliver(config, scope: key, number: number)
            } else if case .unchanged = answer, let config = stored.config {
                self.onRevalidated?(config, key)
            }
            return stored.config
        }
        inFlight = (key, id, task)
        return task
    }

    /// Whether a new request may start now (the lock held), `gap` after the last at the soonest.
    /// The config's `cacheSeconds` plays no part. Trims the request times first.
    private func mayStartLocked(scope: String, now: Date, gap: TimeInterval) -> Bool {
        // The last hour's, and none from the future (a clock set back).
        fetchTimes.removeAll { now.timeIntervalSince($0) >= 3600 || $0 > now }
        guard let entry, entry.scope == scope else { return true }
        if let last = fetchTimes.last, now.timeIntervalSince(last) < gap { return false }
        return fetchTimes.count < ConfigStore.maxFetchesPerHour
    }

    /// What a request came back with.
    private enum Answer {
        case config(RemoteConfig, etag: String?)
        /// `304 Not Modified` to a conditional request: the copy in use is still the API's.
        case unchanged
        /// No config: a network error, a timeout or another status (with its `Retry-After`, for a
        /// `429` or `503` that sent one).
        case failed(retryAfter: TimeInterval?)
    }

    /// An `ETag` worth sending back: printable ASCII, at most `maxETagLength` characters.
    static func validETag(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= maxETagLength,
              value.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else { return nil }
        return value
    }

    /// Gives `onFetched` the answer stored as `number`, unless a newer one was given already.
    /// `onFetched` runs with no lock held (it writes the app's defaults, whose change notifications
    /// run the app's code): one caller at a time delivers, and gives it each newer answer that came
    /// in meanwhile, in order, before it stops.
    private func deliver(_ config: RemoteConfig, scope: String, number: Int) {
        var next: (config: RemoteConfig, scope: String)? = deliveryLock.pintivLocked {
            guard number > deliveredCount else { return nil }
            deliveredCount = number
            guard !delivering else {
                pendingDelivery = (config, scope)
                return nil
            }
            delivering = true
            return (config, scope)
        }
        while let current = next {
            onFetched?(current.config, current.scope)
            next = deliveryLock.pintivLocked {
                let pending = pendingDelivery
                pendingDelivery = nil
                if pending == nil { delivering = false }
                return pending
            }
        }
    }

    /// The request, or `.network` once `requestTimeout` has passed (the request is cancelled then).
    private static func send(_ request: APIRequest, transport: HTTPTransporting,
                             timeoutWait: @escaping @Sendable (TimeInterval) async throws -> Void)
        async -> Result<HTTPResponse, TransportFailure> {
        let sending = Task { await transport.send(request) }
        let result: Result<HTTPResponse, TransportFailure> = await withCheckedContinuation { continuation in
            let once = ResumeOnce<Result<HTTPResponse, TransportFailure>>(continuation)
            let timer = Task {
                do {
                    try await timeoutWait(ConfigStore.requestTimeout)
                } catch {
                    return
                }
                once.resume(.failure(.network))
            }
            Task {
                let answer = await sending.value
                timer.cancel()
                once.resume(answer)
            }
        }
        // Timed out: the request is cancelled (an answer already in has no effect).
        sending.cancel()
        if case .failure(.network) = result { PintivNetLog.debug("config request failed or timed out") }
        return result
    }

    /// Stores the answer, unless the fetch was cleared meanwhile (a host switch): then it is
    /// dropped and this returns nil. Otherwise: the config the request gives its waiters (the new
    /// one, the copy a `304` kept, or nil when it failed) and, for a new config, its number (for
    /// `deliver`).
    private func finish(key: String, id: UUID, answer: Answer, person: Int) -> (config: RemoteConfig?, number: Int?)? {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight?.id == id else { return nil }
        inFlight = nil
        if case .failed(let retryAfter) = answer { lastRetryAfter = retryAfter } else { lastRetryAfter = nil }
        let forgetsAppUpdates = forgetsAppUpdatesOfRunning == id
        if forgetsAppUpdates { forgetsAppUpdatesOfRunning = nil }
        switch answer {
        case .config(var config, let etag):
            if forgetsAppUpdates {
                config.appUpdates = nil
                config.fixAsk = nil
            }
            // A copy changed here (the person's updates forgotten) asks for a whole answer next.
            // A copy stripped here is nobody's.
            entry = Entry(config: config, fetchedAt: clock.now(), scope: key, etag: forgetsAppUpdates ? nil : etag,
                          person: forgetsAppUpdates ? nil : person)
            storedCount += 1
            PintivNetLog.debug("config fetched")
            return (config, storedCount)
        case .unchanged:
            guard var kept = entry, kept.scope == key else { return (nil, nil) }
            kept.fetchedAt = clock.now()
            // The same bytes as this person's answer (the `ETag` covers its per-person parts).
            kept.person = person
            entry = kept
            PintivNetLog.debug("config unchanged")
            return (kept.config, nil)
        case .failed:
            PintivNetLog.debug("config fetch failed")
            return (nil, nil)
        }
    }

    /// The server refused a submission with `403 feedback_disabled`: the off switch is on now,
    /// whatever the cached copy said, until the next fetch.
    package func markDisabled(scope: String) {
        lock.lock()
        defer { lock.unlock() }
        // A refusal from another API (a send that finished after a host switch) never replaces the
        // config cached for the current one.
        if let entry, entry.scope != scope { return }
        var config = entry?.scope == scope ? entry?.config ?? RemoteConfig() : RemoteConfig()
        config.enabled = false
        // Changed here: no `ETag`, so the next fetch gets a whole answer.
        entry = Entry(config: config, fetchedAt: clock.now(), scope: scope, etag: nil)
    }

    /// Keeps `config` as if it had just been fetched (for tests).
    package func seedForTests(_ config: RemoteConfig, scope: String, etag: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        entry = Entry(config: config, fetchedAt: clock.now(), scope: scope, etag: etag)
    }

    /// Forgets the person's updates and "Is this fixed for you?" in the config kept
    /// (`Pintiv.reset()`, or the app identified someone else), and in the answer of a fetch still
    /// running.
    package func forgetAppUpdates() {
        lock.lock()
        defer { lock.unlock() }
        entry?.config.appUpdates = nil
        entry?.config.fixAsk = nil
        // Changed here: the next fetch gets a whole answer (a `304` would keep the copy without them).
        entry?.etag = nil
        entry?.person = nil
        forgetsAppUpdatesOfRunning = inFlight?.id
    }

    /// Forgets the request times (for tests).
    package func resetBoundsForTests() {
        lock.lock()
        defer { lock.unlock() }
        fetchTimes = []
    }

    /// Forgets the cached config and drops the answer of any fetch still running (a host switch,
    /// and tests). The request times stay: the bounds hold across a host switch.
    package func clear() {
        lock.lock()
        defer { lock.unlock() }
        entry = nil
        inFlight = nil
    }
}

/// Debug-only logging for the network layer: routes, statuses and counts, never a key, token,
/// email, comment or image. Compiled out of Release.
package enum PintivNetLog {
    package static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        NSLog("[pintiv] %@", message())
        #endif
    }
}

/// The config's `tour` (`SdkTour` in the API's contract): which of the SDK's intro tour
/// tips may show. Read leniently: a missing or malformed field takes its default.
package struct TourConfig: Sendable, Equatable {
    /// The tips on where to tap, adjusting before sending, and after the first send. True when absent.
    package var tips: Bool
    /// The tips on where to find feedback in the app. True when absent.
    package var whereToFind: Bool
    /// The tip's words for where the app's Send feedback is ("Settings › Help"): nil when absent,
    /// empty or blank. At most `maxTextLength` characters are kept.
    package var whereToFindText: String?

    package static let `default` = TourConfig()
    /// The longest `whereToFindText` kept (Unicode characters).
    package static let maxTextLength = 120

    package init(tips: Bool = true, whereToFind: Bool = true, whereToFindText: String? = nil) {
        self.tips = tips
        self.whereToFind = whereToFind
        self.whereToFindText = TourConfig.cleanText(whereToFindText)
    }

    /// `tour`: each key on its own; anything that isn't an object is the default.
    package static func parse(_ value: Any?) -> TourConfig {
        guard let object = value as? [String: Any] else { return .default }
        return TourConfig(tips: PinsJSON.bool(object["tips"]) ?? true,
                          whereToFind: PinsJSON.bool(object["whereToFind"]) ?? true,
                          whereToFindText: object["whereToFindText"] as? String)
    }

    /// The text trimmed, without control characters, cut to `maxTextLength`; nil when nothing is left.
    package static func cleanText(_ text: String?) -> String? {
        guard let text else { return nil }
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else { return nil }
        return String(kept.prefix(maxTextLength))
    }
}
