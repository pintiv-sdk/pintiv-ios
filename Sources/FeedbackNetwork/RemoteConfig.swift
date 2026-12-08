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
    package var accentColor: String?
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
    /// What `open()` does first (`entry`): capture at once, or the chooser.
    package var entry: EntryConfig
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

    package static let defaultMaxUploadBytes = 5_242_880
    static let maxExcludedScreens = 500
    static let maxScreenIdLength = 200

    package init(enabled: Bool = true, accentColor: String? = nil, logoURL: URL? = nil,
                 excludedScreenIds: Set<String> = [], maxUploadBytes: Int = RemoteConfig.defaultMaxUploadBytes,
                 allowedTypes: [String] = ["image/jpeg", "image/png"], signInMethods: [SignInMethod] = [],
                 callbackScheme: String? = nil, cacheSeconds: Int = 600, entry: EntryConfig = .capture,
                 display: DisplayConfig? = nil) {
        self.enabled = enabled
        self.accentColor = accentColor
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
        if let branding = object["branding"] as? [String: Any] {
            if let color = branding["accentColor"] as? String, color.count == 7, color.hasPrefix("#") {
                accentColor = color
            }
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
        display = DisplayConfig.parse(object["display"])
        pins = PinsFeature.parse(object["features"])
        statuses = PinStatus.parseList(object["statuses"])
        features = FeatureLevels.parse(object["features"])
        poweredBy = PoweredByFlag.parse(object["branding"])
        tour = TourConfig.parse(object["tour"])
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

/// What `Pintiv.open()` should do, from the config.
package enum OpenDecision: Sendable, Equatable {
    /// Open, with these screens excluded by the server (on top of the app's own), going first
    /// where `entry` says (capture at once unless the server asks for the chooser).
    /// `display` is the config's, nil without one.
    case open(excludedScreenIds: Set<String>, entry: EntryConfig = .capture, display: DisplayConfig? = nil)
    /// The remote off switch is on: open nothing, say nothing.
    case disabled
}

/// `GET /v1/sdk/config`, fetched on the first `open()` (never at launch) and kept in memory for
/// 10 minutes (or `cacheSeconds`, when shorter). A failed fetch keeps using the last copy; with
/// no copy at all, feedback opens with the app's own settings. One fetch at a time.
///
/// Kept per scope (`APIBase.scope(projectKey:)`: the project key for production, the host and
/// key for any other API), so a config fetched from one host is never used with another.
package final class ConfigStore: @unchecked Sendable {
    /// The longest the SDK keeps a config before asking again.
    package static let maxAge: TimeInterval = 600

    private struct Entry {
        var config: RemoteConfig
        var fetchedAt: Date
        var scope: String
    }

    private let lock = NSLock()
    private var entry: Entry?
    private var inFlight: (key: String, id: UUID, task: Task<RemoteConfig?, Never>)?
    private let clock: PintivClock

    package init(clock: PintivClock) {
        self.clock = clock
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

    /// The config for the credentials' scope (their key and API): the fresh cached copy, or a new
    /// fetch from that API (shared with any fetch already running for the scope). Falls back to
    /// the last copy when the fetch fails; nil when there is none.
    package func load(credentials: RequestCredentials, transport: HTTPTransporting) async -> RemoteConfig? {
        let scope = credentials.scope
        if let cached = cached(scope: scope), cached.isFresh { return cached.config }
        let task = fetchTask(credentials: credentials, transport: transport)
        let fetched = await task.value
        return fetched ?? current(scope: scope)
    }

    private func fetchTask(credentials: RequestCredentials, transport: HTTPTransporting) -> Task<RemoteConfig?, Never> {
        lock.lock()
        defer { lock.unlock() }
        let key = credentials.scope
        if let inFlight, inFlight.key == key { return inFlight.task }
        let id = UUID()
        let task = Task.detached(priority: .utility) { [weak self] () -> RemoteConfig? in
            let result = await transport.send(APIRequests.config(credentials))
            guard let self else { return nil }
            var config: RemoteConfig?
            if case .success(let response) = result, response.status == 200 {
                config = RemoteConfig(json: response.body)
            }
            return self.finish(key: key, id: id, config: config) ? config : nil
        }
        inFlight = (key, id, task)
        return task
    }

    /// Stores the fetched config, unless the fetch was cleared meanwhile (a host switch): then
    /// its answer is dropped and this returns false.
    private func finish(key: String, id: UUID, config: RemoteConfig?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight?.id == id else { return false }
        inFlight = nil
        if let config { entry = Entry(config: config, fetchedAt: clock.now(), scope: key) }
        PintivNetLog.debug(config == nil ? "config fetch failed" : "config fetched")
        return true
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
        entry = Entry(config: config, fetchedAt: clock.now(), scope: scope)
    }

    /// Keeps `config` as if it had just been fetched (for tests).
    package func seedForTests(_ config: RemoteConfig, scope: String) {
        lock.lock()
        defer { lock.unlock() }
        entry = Entry(config: config, fetchedAt: clock.now(), scope: scope)
    }

    /// Forgets the cached config and drops the answer of any fetch still running (a host switch,
    /// and tests).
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
    /// T2 to T4 (where to tap, adjust before sending, after the first send). True when absent.
    package var tips: Bool
    /// T1 and T1b (where to find feedback in the app). True when absent.
    package var whereToFind: Bool
    /// T1b's words for where the app's Send feedback is ("Settings › Help"): nil when absent,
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
