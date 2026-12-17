import Foundation

/// One element's counts on a screen (an accessibility identifier as `id:…`, or a view type).
package struct StuckElementCounts: Sendable, Equatable {
    package var rageTaps = 0
    package var deadTaps = 0

    package init(rageTaps: Int = 0, deadTaps: Int = 0) {
        self.rageTaps = rageTaps
        self.deadTaps = deadTaps
    }

    var total: Int { rageTaps + deadTaps }
}

/// One screen's counts for a day.
package struct StuckScreenCounts: Sendable {
    package var rageTaps = 0
    package var deadTaps = 0
    package var backAndForth = 0
    package var sessions = 0
    package var elements: [String: StuckElementCounts] = [:]

    package init() {}

    var activity: Int { rageTaps + deadTaps + backAndForth }
}

/// One UTC day's counts for one app version and build: what one batch sends. Counts only: no
/// time of day, position, order of screens, text, user, install or device.
package struct StuckDayCounts: Sendable {
    /// The project and API the counts belong to: a SHA-256 of the scope (`APIBase.scope`), never
    /// the key itself. A day is sent only with that project's key, to that API.
    package var scope: String?
    package var day: String
    package var appVersion: String?
    package var appBuild: String?
    package var sessions = 0
    package var screens: [String: StuckScreenCounts] = [:]
    /// Sends that got `429` or a `5xx` (nothing stored), and when the next may go.
    package var failures = 0
    package var notBefore: Date? {
        get { notBeforeSeconds.map { Date(timeIntervalSinceReferenceDate: $0) } }
        set { notBeforeSeconds = newValue?.timeIntervalSinceReferenceDate }
    }
    /// `notBefore` in seconds since the reference date, as `Date` holds it (exactly): a field of
    /// a size known when compiling (unlike `Date`'s), so copies of a day stay simple.
    fileprivate var notBeforeSeconds: Double?
    /// Set just before its request goes, and kept until the answer: a batch found with it set
    /// (the app ended mid-send) is dropped, never sent twice.
    package var sending = false

    package init(day: String, appVersion: String?, appBuild: String?, scope: String? = nil) {
        self.scope = scope
        self.day = day
        self.appVersion = appVersion
        self.appBuild = appBuild
    }

    @inline(never)
    func isFor(day: String, appVersion: String?, appBuild: String?, scope: String?) -> Bool {
        self.day == day && self.appVersion == appVersion && self.appBuild == appBuild && self.scope == scope
    }

    /// Whether it may be sent at `now`: no `notBefore`, or not after `now`.
    func mayGo(at now: Date) -> Bool {
        (notBeforeSeconds ?? Date.distantPast.timeIntervalSinceReferenceDate) <= now.timeIntervalSinceReferenceDate
    }

    func isSame(_ other: StuckDayCounts) -> Bool {
        isFor(day: other.day, appVersion: other.appVersion, appBuild: other.appBuild, scope: other.scope)
    }
}

// MARK: The file

/// The counts file's format: what `JSONEncoder` wrote for these types when they were `Codable`
/// (and still reads the same). An array of days; each day an object with every count, `screens`
/// (by name) and `sending`, and `scope`, `appVersion`, `appBuild` and `notBefore` only when set;
/// `notBefore` as seconds since the reference date (2001-01-01). Anything else in it is ignored.
/// A day that doesn't read (a count missing, a value of the wrong type) drops the whole file.
extension StuckDayCounts {
    /// The days in a counts file, or nil when it doesn't read.
    @_optimize(size)
    package static func days(fromFile data: Data) -> [StuckDayCounts]? {
        guard let list = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [Any] else { return nil }
        var days: [StuckDayCounts] = []
        days.reserveCapacity(list.count)
        for item in list {
            guard let day = StuckDayCounts(file: item) else { return nil }
            days.append(day)
        }
        return days
    }

    /// `days` as a counts file, or nil when they can't be written.
    @_optimize(size)
    package static func fileData(_ days: [StuckDayCounts]) -> Data? {
        let list = NSArray(array: days.map { $0.fileObject })
        guard JSONSerialization.isValidJSONObject(list) else { return nil }
        return try? JSONSerialization.data(withJSONObject: list, options: [])
    }

    private var fileObject: NSDictionary {
        let screenObjects = NSMutableDictionary()
        for (name, screen) in screens {
            let elementObjects = NSMutableDictionary()
            for (id, element) in screen.elements {
                let object = NSMutableDictionary()
                JSONFields.put(element.rageTaps, "rageTaps", object)
                JSONFields.put(element.deadTaps, "deadTaps", object)
                elementObjects.setObject(object, forKey: id as NSString)
            }
            let object = NSMutableDictionary()
            JSONFields.put(screen.rageTaps, "rageTaps", object)
            JSONFields.put(screen.deadTaps, "deadTaps", object)
            JSONFields.put(screen.backAndForth, "backAndForth", object)
            JSONFields.put(screen.sessions, "sessions", object)
            object.setObject(elementObjects, forKey: "elements" as NSString)
            screenObjects.setObject(object, forKey: name as NSString)
        }
        let object = NSMutableDictionary()
        JSONFields.put(scope, "scope", object)
        JSONFields.put(day, "day", object)
        JSONFields.put(appVersion, "appVersion", object)
        JSONFields.put(appBuild, "appBuild", object)
        JSONFields.put(sessions, "sessions", object)
        object.setObject(screenObjects, forKey: "screens" as NSString)
        JSONFields.put(failures, "failures", object)
        if let notBeforeSeconds { object.setObject(NSNumber(value: notBeforeSeconds), forKey: "notBefore" as NSString) }
        object.setObject(NSNumber(value: sending), forKey: "sending" as NSString)
        return object
    }

    @_optimize(size)
    private init?(file: Any) {
        var reader = FileReader()
        guard let object = file as? NSDictionary else { return nil }
        let day = reader.string(object, "day")
        self.init(day: day, appVersion: reader.optionalString(object, "appVersion"),
                  appBuild: reader.optionalString(object, "appBuild"), scope: reader.optionalString(object, "scope"))
        sessions = reader.int(object, "sessions")
        failures = reader.int(object, "failures")
        notBeforeSeconds = reader.optionalSeconds(object, "notBefore")
        sending = reader.bool(object, "sending")
        guard let screenObjects = reader.dictionary(object, "screens"), !reader.failed else { return nil }
        for (key, value) in screenObjects {
            guard let name = key as? String, let screen = value as? NSDictionary else { return nil }
            var counts = StuckScreenCounts()
            counts.rageTaps = reader.int(screen, "rageTaps")
            counts.deadTaps = reader.int(screen, "deadTaps")
            counts.backAndForth = reader.int(screen, "backAndForth")
            counts.sessions = reader.int(screen, "sessions")
            guard let elementObjects = reader.dictionary(screen, "elements") else { return nil }
            for (key, value) in elementObjects {
                guard let id = key as? String, let element = value as? NSDictionary else { return nil }
                counts.elements[id] = StuckElementCounts(rageTaps: reader.int(element, "rageTaps"),
                                                         deadTaps: reader.int(element, "deadTaps"))
            }
            guard !reader.failed else { return nil }
            screens[name] = counts
        }
    }
}

/// Sets a JSON object's values (an optional one only when set): for the counts file and the batch.
private enum JSONFields {
    @inline(never)
    static func put(_ value: Int, _ key: String, _ object: NSMutableDictionary) {
        object.setObject(NSNumber(value: value), forKey: key as NSString)
    }

    @inline(never)
    static func put(_ value: String?, _ key: String, _ object: NSMutableDictionary) {
        if let value { object.setObject(value, forKey: key as NSString) }
    }
}

/// Reads a counts file's values as `JSONDecoder` read them: a number is never a `Bool`, nor a
/// `Bool` a number, an `Int` only when whole, and a key that may be left out may also be `null`.
/// A value that doesn't read sets `failed` (and reads as zero, false or nil).
private struct FileReader {
    private(set) var failed = false

    @inline(never)
    private func number(_ object: NSDictionary, _ key: String) -> NSNumber? {
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    @inline(never)
    private func isNil(_ object: NSDictionary, _ key: String) -> Bool {
        guard let value = object[key] else { return true }
        return value is NSNull
    }

    @inline(never)
    mutating func int(_ object: NSDictionary, _ key: String) -> Int {
        guard let number = number(object, key), let int = number as? Int else {
            failed = true
            return 0
        }
        return int
    }

    @inline(never)
    mutating func bool(_ object: NSDictionary, _ key: String) -> Bool {
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            failed = true
            return false
        }
        return number.boolValue
    }

    @inline(never)
    mutating func string(_ object: NSDictionary, _ key: String) -> String {
        guard let text = object[key] as? String else {
            failed = true
            return ""
        }
        return text
    }

    @inline(never)
    func dictionary(_ object: NSDictionary, _ key: String) -> NSDictionary? {
        object[key] as? NSDictionary
    }

    /// Nil when absent or `null`.
    @inline(never)
    mutating func optionalString(_ object: NSDictionary, _ key: String) -> String? {
        isNil(object, key) ? nil : string(object, key)
    }

    @inline(never)
    mutating func optionalSeconds(_ object: NSDictionary, _ key: String) -> Double? {
        if isNil(object, key) { return nil }
        guard let number = number(object, key) else {
            failed = true
            return nil
        }
        return number.doubleValue
    }
}

/// The day's counts for "Where people get stuck", kept on the device until sent: in memory while
/// counting (each signal is a lock and a few additions), written to one small file
/// (`Application Support/pintiv/stuck-signals/counts.json`, excluded from backup, the app's
/// default data protection) off the main thread when asked (`save()`), and read once
/// (`load()`), off the main thread.
///
/// Bounded: at most `maxDays` days (oldest first out), `maxScreens` screens a day (a new screen
/// past it isn't counted), `maxElements` elements a screen (the one with the fewest taps goes),
/// and every count at most `maxCount` (the API's). Nothing is kept past the API's 7 days.
package final class StuckSignalsStore: @unchecked Sendable {
    package static let maxDays = 8
    package static let maxScreens = 100
    package static let maxElements = 20
    package static let maxElementsSent = 5
    package static let maxCount = 100_000
    /// The API takes a day this many days old at most.
    package static let maxDayAge = 7
    /// The largest file read back (a full store is far below it).
    static let maxFileBytes = 1024 * 1024

    /// Held across each disk read or write (taken before, never under, `lock`): one at a time,
    /// so a write never lands after a later one, nor a read after a drop.
    private let ioLock = NSLock()
    private let lock = NSLock()
    /// Guarded by `lock`, as is everything below.
    private var days: [StuckDayCounts] = []
    private var loaded = false
    private var dirty = false
    /// Bumped by `dropAll()`: a read that started before it brings nothing back.
    private var drops = 0
    /// Last: a `URL`'s size is only known at run time, and the fields before it keep fixed offsets.
    private let fileURL: URL?

    /// - Parameter directory: the folder for the file; nil keeps the counts in memory only.
    package init(directory: URL?) {
        fileURL = directory?.appendingPathComponent("counts.json", isDirectory: false)
    }

    /// `Application Support/pintiv/stuck-signals` in the app's container (nil if there's none).
    @_optimize(size)
    package static func defaultDirectory() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("pintiv", isDirectory: true)
            .appendingPathComponent("stuck-signals", isDirectory: true)
    }

    // MARK: Disk (off the main thread)

    /// Reads the file once (later calls do nothing). Counts recorded before are kept beside what
    /// was read. A day found mid-send (the app ended while it was sending) is dropped: it may
    /// have been stored already. Off the main thread.
    @_optimize(size)
    package func load() {
        ioLock.lock()
        defer { ioLock.unlock() }
        let (alreadyLoaded, dropsBefore) = lock.pintivLocked { () -> (Bool, Int) in
            defer { loaded = true }
            return (loaded, drops)
        }
        guard !alreadyLoaded, let fileURL else { return }
        var read: [StuckDayCounts] = []
        if let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), data.count <= Self.maxFileBytes {
            read = StuckDayCounts.days(fromFile: data) ?? []
        }
        let found = read.count
        read = read.filter { !$0.sending }
        lock.pintivLocked {
            // Dropped meanwhile (consent withdrawn, another project): what was read goes too.
            guard drops == dropsBefore else {
                dirty = true
                return
            }
            for var day in read {
                day.sending = false
                if let index = days.firstIndex(where: { $0.isSame(day) }) {
                    days[index] = Self.merged(day, days[index])
                } else {
                    days.append(day)
                }
            }
            trimLocked()
            if read.count != found { dirty = true }
        }
        if read.count != found { PintivNetLog.debug("stuck signals: dropped \(found - read.count) day(s) found mid-send") }
    }

    /// Writes the counts when they changed since the last write (or deletes the file when none
    /// are left). Off the main thread. Returns false when the file couldn't be written (the
    /// counts stay in memory, to be written next time); true otherwise (also with no file).
    @_optimize(size)
    @discardableResult
    package func save() -> Bool {
        guard let fileURL else { return true }
        ioLock.lock()
        defer { ioLock.unlock() }
        let snapshot: [StuckDayCounts]? = lock.pintivLocked {
            guard dirty else { return nil }
            dirty = false
            return days
        }
        guard let snapshot else { return true }
        let fileManager = FileManager()
        if snapshot.isEmpty {
            if fileManager.fileExists(atPath: fileURL.path) {
                do {
                    try fileManager.removeItem(at: fileURL)
                } catch {
                    lock.pintivLocked { dirty = true }
                    return false
                }
            }
            return true
        }
        do {
            let folder = fileURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(values)
            guard let data = StuckDayCounts.fileData(snapshot) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: fileURL, options: [.atomic])
            return true
        } catch {
            lock.pintivLocked { dirty = true }
            PintivNetLog.debug("stuck signals: counts not written")
            return false
        }
    }

    // MARK: Counting (cheap: any thread)

    /// Adds `signals` to the day's counts for this app version and build, and this project and
    /// API (`scope`, as `scopeID` keeps it).
    package func record(_ signals: [StuckSignal], day: String, appVersion: String?, appBuild: String?, scope: String? = nil) {
        guard !signals.isEmpty else { return }
        lock.pintivLocked {
            let index: Int
            if let found = days.firstIndex(where: { $0.isFor(day: day, appVersion: appVersion, appBuild: appBuild, scope: scope) && !$0.sending }) {
                index = found
            } else {
                days.append(StuckDayCounts(day: day, appVersion: appVersion, appBuild: appBuild, scope: scope))
                trimLocked()
                guard let added = days.firstIndex(where: { $0.isFor(day: day, appVersion: appVersion, appBuild: appBuild, scope: scope) && !$0.sending })
                else { return }
                index = added
            }
            for signal in signals { Self.apply(signal, to: &days[index]) }
            dirty = true
        }
    }

    private static func bump(_ value: inout Int) { value = min(maxCount, value + 1) }

    private static func apply(_ signal: StuckSignal, to day: inout StuckDayCounts) {
        // Which screen, which of its counts, and which element (rage and dead taps only).
        let screen: String
        let element: String?
        let kind: Int
        switch signal {
        case .session:
            bump(&day.sessions)
            return
        case .screenSession(let name):
            (screen, element, kind) = (name, nil, 0)
        case .rageTap(let name, let id):
            (screen, element, kind) = (name, id, 1)
        case .deadTap(let name, let id):
            (screen, element, kind) = (name, id, 2)
        case .backAndForth(let name):
            (screen, element, kind) = (name, nil, 3)
        }
        guard StuckSignalRules.isValidScreen(screen) else { return }
        var counts: StuckScreenCounts
        if let found = day.screens[screen] {
            counts = found
        } else {
            guard day.screens.count < maxScreens else { return }
            counts = StuckScreenCounts()
        }
        switch kind {
        case 0: bump(&counts.sessions)
        case 1: bump(&counts.rageTaps)
        case 2: bump(&counts.deadTaps)
        default: bump(&counts.backAndForth)
        }
        if let element, kind == 1 || kind == 2, StuckSignalRules.isValidElement(element) {
            var tapped: StuckElementCounts
            if let found = counts.elements[element] {
                tapped = found
            } else {
                if counts.elements.count >= maxElements, let smallest = smallestElement(counts.elements) {
                    counts.elements[smallest] = nil
                }
                tapped = StuckElementCounts()
            }
            if kind == 1 { bump(&tapped.rageTaps) } else { bump(&tapped.deadTaps) }
            counts.elements[element] = tapped
        }
        day.screens[screen] = counts
    }

    /// The element with the fewest taps (then the first ID in order): the one that goes when a
    /// screen has too many.
    private static func smallestElement(_ elements: [String: StuckElementCounts]) -> String? {
        var smallest: (total: Int, id: String)?
        for (id, counts) in elements {
            if let current = smallest, (current.total, current.id) <= (counts.total, id) { continue }
            smallest = (counts.total, id)
        }
        return smallest?.id
    }

    /// Two copies of one day's counts added up (the file's and this launch's).
    @_optimize(size)
    static func merged(_ a: StuckDayCounts, _ b: StuckDayCounts) -> StuckDayCounts {
        var out = a
        out.sessions = min(maxCount, a.sessions + b.sessions)
        for (name, screen) in b.screens {
            guard var mine = out.screens[name] ?? (out.screens.count < maxScreens ? StuckScreenCounts() : nil) else { continue }
            mine.rageTaps = min(maxCount, mine.rageTaps + screen.rageTaps)
            mine.deadTaps = min(maxCount, mine.deadTaps + screen.deadTaps)
            mine.backAndForth = min(maxCount, mine.backAndForth + screen.backAndForth)
            mine.sessions = min(maxCount, mine.sessions + screen.sessions)
            for (id, element) in screen.elements {
                var counts = mine.elements[id] ?? StuckElementCounts()
                counts.rageTaps = min(maxCount, counts.rageTaps + element.rageTaps)
                counts.deadTaps = min(maxCount, counts.deadTaps + element.deadTaps)
                mine.elements[id] = counts
            }
            while mine.elements.count > maxElements, let smallest = smallestElement(mine.elements) {
                mine.elements[smallest] = nil
            }
            out.screens[name] = mine
        }
        out.failures = max(a.failures, b.failures)
        if let later = b.notBeforeSeconds, a.notBeforeSeconds.map({ $0 < later }) ?? true { out.notBeforeSeconds = later }
        return out
    }

    /// At most `maxDays`, the oldest out first (the lock held).
    @_optimize(size)
    private func trimLocked() {
        guard days.count > Self.maxDays else { return }
        let sorted = days
        days = StuckSignalRules.sortedIndices(sorted.count) { i, j in
            let a = sorted[i], b = sorted[j]
            return (a.day, a.appVersion ?? "", a.appBuild ?? "", a.scope ?? "") < (b.day, b.appVersion ?? "", b.appBuild ?? "", b.scope ?? "")
        }.map { sorted[$0] }
        days.removeFirst(days.count - Self.maxDays)
        dirty = true
    }

    // MARK: Sending

    /// Drops every day the API would no longer take (more than 7 days before `today`), and
    /// returns the days ready to send: before `today` (UTC), not backing off at `now`, not
    /// sending. Each returned day is marked as sending (save before the request goes).
    package func claimDue(today: String, now: Date, scope: String?) -> [StuckDayCounts] {
        lock.pintivLocked {
            var kept: [StuckDayCounts] = []
            var due: [StuckDayCounts] = []
            for var day in days {
                // Another project's or API's (or a file from before days had one): never sent here.
                guard day.scope == scope, let age = StuckSignalRules.daysBetween(day.day, today), age <= Self.maxDayAge else {
                    dirty = true
                    continue
                }
                if age >= 1, !day.sending, (day.notBeforeSeconds.map { $0 <= now.timeIntervalSinceReferenceDate } ?? true) {
                    day.sending = true
                    due.append(day)
                    dirty = true
                }
                kept.append(day)
            }
            days = kept
            return due
        }
    }

    /// What became of a claimed day's send.
    package enum Outcome: Sendable, Equatable {
        /// Stored (or refused for good, or lost: never sent again).
        case done
        /// Nothing was stored (`429`, a `5xx`): it may go again after `notBefore`.
        case again(notBefore: Date)
        /// Not sent at all (Low Data Mode, offline, no key): as it was, nothing counted against it.
        case notSent
    }

    /// The most sends of one day that got `429` or a `5xx`: past it, the day is dropped.
    package static let maxFailures = 5

    /// Drops every day kept for another project or API than `scope` (they can't be sent here).
    package func keepOnly(scope: String) {
        lock.pintivLocked {
            let before = days.count
            days = days.filter { $0.scope == scope || $0.sending }
            if days.count != before { dirty = true }
        }
    }

    /// Whether `day` is still claimed (a drop since takes it back: it isn't sent then).
    package func isClaimed(_ day: StuckDayCounts) -> Bool {
        lock.pintivLocked { claimedIndex(day) != nil }
    }

    /// Ends a claimed day's send.
    package func finish(_ day: StuckDayCounts, _ outcome: Outcome) {
        lock.pintivLocked {
            guard let index = claimedIndex(day) else { return }
            switch outcome {
            case .done:
                days.remove(at: index)
            case .again(let notBefore):
                days[index].sending = false
                days[index].failures += 1
                days[index].notBefore = notBefore
                if days[index].failures >= Self.maxFailures { days.remove(at: index) }
            case .notSent:
                days[index].sending = false
            }
            dirty = true
        }
    }

    /// Where `day` is kept, claimed (the lock held).
    private func claimedIndex(_ day: StuckDayCounts) -> Int? {
        days.firstIndex { $0.sending && $0.isSame(day) }
    }

    /// Drops every count (consent withdrawn, the config said `false`, another project or API).
    package func dropAll() {
        lock.pintivLocked {
            drops += 1
            // Written (the file deleted) by the next save, whatever a save in progress wrote.
            dirty = true
            days = []
            // A file not read yet is dropped too: nothing read later brings it back.
            if !loaded { loaded = true }
        }
    }

    /// The days kept (tests and the coordinator's checks).
    package var snapshot: [StuckDayCounts] { lock.pintivLocked { days } }

    /// Whether the file has been read.
    package var isLoaded: Bool { lock.pintivLocked { loaded } }

    // MARK: The batch

    /// The day's batch (`SdkStuckSignalBatch`) as JSON, or nil when it has no screen to send (it
    /// is then dropped). Screens with the most activity (then the most sessions) first, at most
    /// 100; per screen, the 5 elements with the most taps (an element with none is left out);
    /// `sessions` at least any screen's.
    @_optimize(size)
    package static func batchBody(_ day: StuckDayCounts, consent: (usageAnalytics: Bool, isEnabled: Bool),
                                  excluding excluded: Set<String> = []) -> Data? {
        var names: [String] = []
        var counted: [StuckScreenCounts] = []
        for (name, counts) in day.screens where StuckSignalRules.isValidScreen(name) && !excluded.contains(name) {
            names.append(name)
            counted.append(counts)
        }
        guard !names.isEmpty else { return nil }
        let order = StuckSignalRules.sortedIndices(names.count) { i, j in
            (counted[i].activity, counted[i].sessions, names[j]) > (counted[j].activity, counted[j].sessions, names[i])
        }
        var busiest = 0
        let screenObjects = NSMutableArray()
        for index in order.prefix(maxScreens) {
            let counts = counted[index]
            busiest = max(busiest, min(maxCount, counts.sessions))
            let object = NSMutableDictionary()
            JSONFields.put(names[index], "screen", object)
            JSONFields.put(min(maxCount, counts.rageTaps), "rageTaps", object)
            JSONFields.put(min(maxCount, counts.deadTaps), "deadTaps", object)
            JSONFields.put(min(maxCount, counts.backAndForth), "backAndForth", object)
            JSONFields.put(min(maxCount, counts.sessions), "sessions", object)
            var ids: [String] = []
            var taps: [StuckElementCounts] = []
            for (id, element) in counts.elements where element.total > 0 && StuckSignalRules.isValidElement(id) {
                ids.append(id)
                taps.append(element)
            }
            let busiestFirst = StuckSignalRules.sortedIndices(ids.count) { i, j in
                (taps[i].total, ids[j]) > (taps[j].total, ids[i])
            }
            let elements = NSMutableArray()
            for i in busiestFirst.prefix(maxElementsSent) {
                let element = NSMutableDictionary()
                JSONFields.put(ids[i], "id", element)
                JSONFields.put(min(maxCount, taps[i].rageTaps), "rageTaps", element)
                JSONFields.put(min(maxCount, taps[i].deadTaps), "deadTaps", element)
                elements.add(element)
            }
            if elements.count > 0 { object.setObject(elements, forKey: "elements" as NSString) }
            screenObjects.add(object)
        }
        let body = NSMutableDictionary()
        JSONFields.put(day.day, "day", body)
        JSONFields.put(min(maxCount, max(day.sessions, busiest)), "sessions", body)
        let consentObject = NSMutableDictionary()
        consentObject.setObject(NSNumber(value: consent.usageAnalytics), forKey: "usageAnalytics" as NSString)
        consentObject.setObject(NSNumber(value: consent.isEnabled), forKey: "isEnabled" as NSString)
        body.setObject(consentObject, forKey: "consent" as NSString)
        body.setObject(screenObjects, forKey: "screens" as NSString)
        JSONFields.put(StuckSignalRules.versionText(day.appVersion), "appVersion", body)
        JSONFields.put(StuckSignalRules.versionText(day.appBuild), "appBuild", body)
        guard JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              data.count <= 64 * 1024 else { return nil }
        return data
    }
}
