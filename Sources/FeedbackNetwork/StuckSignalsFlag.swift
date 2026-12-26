import CryptoKit
import Foundation

/// The last config's `stuckSignals`, kept in the SDK's own defaults so a launch
/// knows whether to count "Where people get stuck" without asking the API first: whether it was
/// `true`, for which project and API (as a SHA-256 of the scope, never the key itself), and the
/// UTC day it was fetched (the SDK asks again once a day). A project setting, never personal data.
/// One entry; a config for another project or API replaces it. Each read and save is a lock and
/// a few defaults values; a save that changes nothing writes nothing.
package final class StuckSignalsFlagStore: @unchecked Sendable {
    static let defaultsKey = "dev.pintiv.stuckSignals"

    package struct Entry: Sendable, Equatable {
        package var on: Bool
        /// The UTC day (`YYYY-MM-DD`) the config saying it was fetched.
        package var day: String
        /// The config's `excludedScreenIds`: never counted, also before a config is in memory.
        package var excludedScreens: Set<String> = []
    }

    /// The most excluded screens kept (the config's own cap), each at most 200 characters.
    static let maxExcluded = 500

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var loaded = false
    private var stored: [String: String]?
    private var storedExcluded: Set<String> = []
    /// The scope (as `scopeID` keeps it) a batch was last refused for, and when (in seconds since
    /// the reference date, as `Date` holds it).
    private var refusedScope: String?
    private var refusedSeconds: TimeInterval = 0

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The kept flag for `scope`; nil when none is kept, or it is another project's or API's.
    package func entry(scope: String) -> Entry? {
        let id = BrandingStore.scopeID(scope)
        return lock.pintivLocked {
            guard let fields = loadedLocked(), fields["scope"] == id, let day = fields["day"],
                  let on = fields["on"] else { return nil }
            return Entry(on: on == "1", day: day, excludedScreens: storedExcluded)
        }
    }

    /// Keeps `on` for `scope`, fetched on UTC day `day`, with the project's excluded screens
    /// (nil keeps the ones kept for that scope).
    @_optimize(size)
    package func save(on: Bool, day: String, scope: String, excludedScreens: Set<String>? = nil) {
        let id = BrandingStore.scopeID(scope)
        let value = ["scope": id, "on": on ? "1" : "0", "day": String(day.prefix(10))]
        let changed: Bool = lock.pintivLocked {
            let previous = loadedLocked()
            // Sorted first: the same as filtering first, without a set's own filter.
            let excluded = excludedScreens.map { Set($0.sorted().filter { $0.count <= 200 }.prefix(Self.maxExcluded)) }
                ?? (previous?["scope"] == id ? storedExcluded : [])
            guard previous != value || excluded != storedExcluded else { return false }
            stored = value
            storedExcluded = excluded
            return true
        }
        guard changed else { return }
        // Written with no lock held (the defaults' change notifications run the app's code): what
        // memory holds, again if another save changed it meanwhile.
        PintivSettingsWrite.settle({ lock.pintivLocked { Kept(fields: stored, excluded: storedExcluded) } }, write: { kept in
            guard let fields = kept.fields else { return }
            var written: [String: Any] = fields
            written["excluded"] = kept.excluded.sorted()
            defaults.set(written, forKey: Self.defaultsKey)
        })
    }

    /// What is kept, as memory holds it.
    private struct Kept: Equatable {
        var fields: [String: String]?
        var excluded: Set<String>
    }

    /// Turns the kept flag off for `scope` (the API refused a batch with `403`), until a config
    /// says `true` again.
    @_optimize(size)
    package func turnOff(scope: String, day: String, at date: Date) {
        let id = BrandingStore.scopeID(scope)
        lock.pintivLocked {
            refusedScope = id
            refusedSeconds = date.timeIntervalSinceReferenceDate
        }
        save(on: false, day: day, scope: scope)
    }

    /// When the API last refused a batch for `scope` with `403` in this process (memory only).
    @_optimize(size)
    package func refusedAt(scope: String) -> Date? {
        let id = BrandingStore.scopeID(scope)
        return lock.pintivLocked { refusedScope == id ? Date(timeIntervalSinceReferenceDate: refusedSeconds) : nil }
    }

    @_optimize(size)
    private func loadedLocked() -> [String: String]? {
        if loaded { return stored }
        loaded = true
        guard let dictionary = defaults.dictionary(forKey: Self.defaultsKey) else { return nil }
        func field(_ name: String) -> String? {
            guard let text = dictionary[name] as? String, text.count <= 64 else { return nil }
            return text
        }
        if let scope = field("scope"), let on = field("on"), let day = field("day") {
            stored = ["scope": scope, "on": on, "day": day]
        } else {
            stored = nil
        }
        if stored != nil, let list = dictionary["excluded"] as? [Any] {
            storedExcluded = Set(list.compactMap { $0 as? String }.filter { $0.count <= 200 }.prefix(Self.maxExcluded))
        }
        return stored
    }
}

extension PintivNetwork {
    /// Whether "Where people get stuck" may count for the current project and API, from the
    /// newest config known: the one in memory when there is one (unless the API refused a batch
    /// with `403` since it was fetched), else the one kept from an earlier launch; and whether
    /// that answer is from today (UTC; otherwise the SDK asks again). Memory and the defaults
    /// only: cheap on any thread. False without a project key.
    package func stuckSignalsState() -> (on: Bool, fresh: Bool) {
        guard let key = projectKey else { return (false, false) }
        let scope = sessionScope(key)
        let now = clock.now()
        let today = StuckSignalRules.utcDay(now)
        if let on = configStore.current(scope: scope)?.stuckSignals, let age = configStore.age(scope: scope) {
            let fetchedAt = now.addingTimeInterval(-age)
            // Refused since: off, and asked again from the next UTC day.
            if let refused = stuckFlags.refusedAt(scope: scope), refused >= fetchedAt { return (false, StuckSignalRules.utcDay(refused) == today) }
            return (on, age >= 0 && StuckSignalRules.utcDay(fetchedAt) == today)
        }
        guard let kept = stuckFlags.entry(scope: scope) else { return (false, false) }
        return (kept.on, kept.day == today)
    }

    /// The screens the project excludes from screenshots (`excludedScreenIds` of the config in
    /// memory, else of the last one kept): never counted either. Memory and the defaults only.
    package func stuckExcludedScreens() -> Set<String> {
        guard let key = projectKey else { return [] }
        let scope = sessionScope(key)
        if let excluded = configStore.current(scope: scope)?.excludedScreenIds { return excluded }
        return stuckFlags.entry(scope: scope)?.excludedScreens ?? []
    }

    /// The current project and API as the counts keep them (a SHA-256 of the scope), or nil.
    package func stuckScopeID() -> String? {
        guard let key = projectKey else { return nil }
        return BrandingStore.scopeID(sessionScope(key))
    }

    /// The API refused a batch with `403`: counting stops until a config says `true` again, for
    /// the project and API it was sent for (`scopeID`), when they are still the current ones.
    @_optimize(size)
    package func stuckSignalsRefused(scope scopeID: String) {
        guard let key = projectKey else { return }
        let scope = sessionScope(key)
        guard BrandingStore.scopeID(scope) == scopeID else { return }
        stuckFlags.turnOff(scope: scope, day: StuckSignalRules.utcDay(clock.now()), at: clock.now())
    }

    /// Asks the API for the config once in the background (a fresh copy, or a request within the
    /// config's bounds). Off the main thread.
    package func fetchConfigForStuckSignals() async {
        // With the identity token and session, as every config request (the copy is shared).
        guard let credentials = credentials(identity: true, session: true) else { return }
        _ = await configStore.load(credentials: credentials, transport: transport)
    }
}
