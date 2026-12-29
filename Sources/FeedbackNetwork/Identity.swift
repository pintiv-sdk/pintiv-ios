import Foundation
import Security

/// The host app's identity token and context: in memory only.
package final class IdentityStore: @unchecked Sendable {
    package static let maxContextKeys = 20
    package static let maxContextLength = 100
    /// A token longer than this isn't a token the server would take; it is ignored.
    package static let maxTokenLength = 8192

    private let lock = NSLock()
    private var token: String?
    private var context: [String: String] = [:]

    package init() {}

    package var identityToken: String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    package var currentContext: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return context
    }

    /// Keeps the token when it looks like a JWT (three base64url parts); otherwise, or for nil,
    /// clears it. The SDK can't check its signature (the host's backend signed it); the server does.
    /// Returns whether the person changed (another `sub`, or identified or not). A refreshed token
    /// for the same person (tokens live an hour) is no change.
    @discardableResult
    package func setIdentityToken(_ value: String?) -> Bool {
        let kept = value.flatMap { IdentityStore.isPlausibleJWT($0) ? $0 : nil }
        lock.lock()
        let changed = IdentityStore.personChanged(from: token, to: kept)
        token = kept
        lock.unlock()
        if value != nil && kept == nil { PintivNetLog.debug("identify: token ignored (not a JWT)") }
        return changed
    }

    /// Whether the identity token's payload says `tester: true` (pins on the screen) and its
    /// `exp` hasn't passed at `now` (the network's clock). Read, not verified: it only decides
    /// whether pin mode shows the pins UI. The server enforces `features.pins: testers` itself:
    /// it serves the pins routes only with a verified token whose `tester` claim is JSON `true`
    /// (it can't see TestFlight, debug or internal builds), and answers `403`
    /// `feedback_disabled` otherwise. False without a token or for any payload it can't read.
    /// Never logged.
    package func isTester(now: Date) -> Bool {
        identityToken.map { IdentityStore.isTesterToken($0, now: now) } ?? false
    }

    /// The longest payload part read (a token is at most `maxTokenLength` anyway).
    static let maxPayloadLength = 6144

    /// `tester == true` (a JSON boolean) in a JWT's payload (its base64url JSON), and, when `now`
    /// is given, an `exp` that hasn't passed (a non-numeric `exp` counts as passed); false for
    /// anything else.
    package static func isTesterToken(_ token: String, now: Date? = nil) -> Bool {
        guard token.utf8.count <= maxTokenLength else { return false }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[1].isEmpty, parts[1].utf8.count <= maxPayloadLength else { return false }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return false }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64),
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tester = payload["tester"] as? NSNumber,
              CFGetTypeID(tester) == CFBooleanGetTypeID(), tester.boolValue else { return false }
        if let now, let exp = payload["exp"] {
            guard let seconds = exp as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
                  seconds.doubleValue.isFinite,
                  now.timeIntervalSince1970 < seconds.doubleValue else { return false }
        }
        return true
    }

    /// Whether two identity tokens name different people: one is nil and the other isn't, or
    /// their `sub`s differ (read, not verified). Without a `sub` on either, the tokens themselves.
    package static func personChanged(from old: String?, to new: String?) -> Bool {
        guard let old, let new else { return (old == nil) != (new == nil) }
        if let before = OutboxIdentity.subject(of: old), let after = OutboxIdentity.subject(of: new) {
            return before != after
        }
        return old != new
    }

    package static func isPlausibleJWT(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= maxTokenLength else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return parts.allSatisfy { $0.unicodeScalars.allSatisfy(allowed.contains) }
    }

    /// Replaces the context (sent as `meta.context`). Pairs the server would drop are dropped here,
    /// as the spec's `SubmissionMeta.context` says: an empty key, a key or value over 100
    /// characters (Unicode code points), or a NUL in either. Of the rest, the first 20 keys in
    /// sorted order are kept. Silently: never throws.
    package func setContext(_ values: [String: String]) {
        let valid = values.filter { key, value in IdentityStore.isValidContextPair(key, value) }
        let kept = valid.keys.sorted().prefix(IdentityStore.maxContextKeys)
        var result: [String: String] = [:]
        for key in kept { result[key] = valid[key] }
        lock.lock()
        context = result
        lock.unlock()
    }

    /// Whether the server keeps this pair: a key of 1 to 100 code points, a value of at most 100,
    /// and no NUL character in either.
    package static func isValidContextPair(_ key: String, _ value: String) -> Bool {
        let keyLength = key.unicodeScalars.count
        return keyLength >= 1 && keyLength <= maxContextLength && value.unicodeScalars.count <= maxContextLength
            && !key.unicodeScalars.contains("\u{0}") && !value.unicodeScalars.contains("\u{0}")
    }

    package func clear() {
        lock.lock()
        token = nil
        context = [:]
        lock.unlock()
    }
}

/// Where secrets live. The real one is the Keychain; tests may use a fake.
package protocol SecureStoring: Sendable {
    func read(account: String) -> String?
    @discardableResult func write(_ value: String, account: String) -> Bool
    @discardableResult func delete(account: String) -> Bool
    /// The value, or `.failed` when the store couldn't be read (as opposed to holding nothing).
    func readResult(account: String) -> SecureReadResult
    /// Deletes every item whose account starts with `prefix`.
    func deleteAll(prefix: String)
}

package enum SecureReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    /// The store couldn't be read now (for example the device is locked): try again later.
    case failed
}

extension SecureStoring {
    package func readResult(account: String) -> SecureReadResult {
        read(account: account).map(SecureReadResult.found) ?? .notFound
    }

    package func deleteAll(prefix: String) {}
}

/// Keychain items for this app only (no access group, never synced) that stay on this device and
/// can be read after the first unlock (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
/// Blocking: call it off the main thread.
package struct KeychainStore: SecureStoring {
    package let service: String

    /// - Parameter service: the items' service; by default one per app (`dev.pintiv.sdk.<bundle ID>`),
    ///   so another app sharing a Keychain group with this one never looks up its items.
    package init(service: String? = nil) {
        self.service = service ?? "dev.pintiv.sdk." + (Bundle.main.bundleIdentifier ?? "app")
    }

    private func baseQuery(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        // The app's own group (team ID and bundle ID), never a group it shares with other apps.
        if let group = KeychainStore.appGroup.value { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// The app's own access group, `<team ID>.<bundle ID>`, found once from a probe item (the
    /// default group of a new item carries the team ID). Nil when it can't be found (for example
    /// an unsigned test bundle): items then go to the default group.
    static let appGroup = AppGroupBox()

    final class AppGroupBox: @unchecked Sendable {
        enum Resolution: Equatable {
            /// The app's own group.
            case group(String)
            /// There is none to find (no bundle ID, an unsigned build, no team prefix): the
            /// default group is the app's own.
            case none
            /// The probe failed for now (a locked device, another probe at the same moment):
            /// nothing is written until it is known.
            case unknown
        }

        private let lock = NSLock()
        private var resolved: Resolution?

        var resolution: Resolution {
            lock.lock()
            defer { lock.unlock() }
            if let resolved { return resolved }
            let found = AppGroupBox.probe()
            if found != .unknown { resolved = found }
            return found
        }

        var value: String? {
            if case .group(let group) = resolution { return group }
            return nil
        }

        private static func probe() -> Resolution {
            guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else { return .none }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "dev.pintiv.sdk.probe",
                kSecAttrAccount as String: "probe." + UUID().uuidString,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
            var add = query
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecReturnAttributes as String] = kCFBooleanTrue
            var item: CFTypeRef?
            let status = SecItemAdd(add as CFDictionary, &item)
            SecItemDelete(query as CFDictionary)
            if status == errSecMissingEntitlement { return .none }
            guard status == errSecSuccess, let attributes = item as? [String: Any] else { return .unknown }
            guard let defaultGroup = attributes[kSecAttrAccessGroup as String] as? String,
                  let dot = defaultGroup.firstIndex(of: "."), dot != defaultGroup.startIndex else { return .none }
            let team = defaultGroup[defaultGroup.startIndex..<dot]
            guard team.count == 10, team.allSatisfy({ $0.isLetter || $0.isNumber }) else { return .none }
            return .group("\(team).\(bundleId)")
        }
    }

    package func read(account: String) -> String? {
        if case .found(let value) = readResult(account: account) { return value }
        return nil
    }

    package func readResult(account: String) -> SecureReadResult {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else { return .notFound }
            return .found(value)
        case errSecItemNotFound:
            return .notFound
        default:
            PintivNetLog.debug("keychain read failed: \(status)")
            return .failed
        }
    }

    package func deleteAll(prefix: String) {
        var query = baseQuery(account: nil)
        query[kSecReturnAttributes as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return }
        for attributes in list {
            if let account = attributes[kSecAttrAccount as String] as? String, account.hasPrefix(prefix) {
                delete(account: account)
            }
        }
    }

    @discardableResult
    package func write(_ value: String, account: String) -> Bool {
        // Never into a group that might be shared: with the app's group unknown for now, the
        // session stays in memory for this run.
        guard KeychainStore.appGroup.resolution != .unknown else { return false }
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else {
            PintivNetLog.debug("keychain update failed: \(status)")
            return false
        }
        var add = query
        add.merge(attributes) { _, new in new }
        let added = SecItemAdd(add as CFDictionary, nil)
        if added != errSecSuccess { PintivNetLog.debug("keychain add failed: \(added)") }
        return added == errSecSuccess
    }

    @discardableResult
    package func delete(account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// The item's accessibility attribute, for the tests.
    package func accessibility(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }
}

/// The end-user session token (`pses_…`), one per project key, in the Keychain, with a copy in
/// memory so it is read from the Keychain once.
package final class SessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: String?] = [:]
    /// The memory copy of each session's customer fingerprint (`customer(projectKey:)`).
    private var customerCache: [String: String?] = [:]
    private var clearMarks: [String: UUID] = [:]
    private var currentEpoch = 0
    /// Set by `markAllCleared` until `removeAll(ifEpoch:)` has run: meanwhile the Keychain still
    /// holds the reset user's sessions, so a scope not in memory (another key or host) is not
    /// read back from it.
    private var wipePending = false
    /// Held around each Keychain change (and the check before it), so saves, clears and the
    /// reset's clean-up apply in order. Never held on the main thread.
    private let storeLock = NSLock()
    private let secureStore: SecureStoring

    package init(secureStore: SecureStoring) {
        self.secureStore = secureStore
    }

    static func account(for projectKey: String) -> String {
        "session." + projectKey
    }

    /// Where the session's customer fingerprint is kept (beside the session, so every delete of
    /// `session.*` takes it too).
    static func customerAccount(for projectKey: String) -> String {
        "session." + projectKey + ".customer"
    }

    /// A customer fingerprint as the store keeps it: a lowercase hex HMAC-SHA256 (64 characters).
    package static func isValidCustomer(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The fingerprint of the customer the current session belongs to (a keyed one-way hash of
    /// their address, saved with the session at sign-in; never the address), or nil without a
    /// session or when none was saved with it. May read the Keychain: not on the main thread.
    package func customer(projectKey: String) -> String? {
        guard token(projectKey: projectKey) != nil else { return nil }
        lock.lock()
        if let cached = customerCache[projectKey] {
            lock.unlock()
            return cached
        }
        let readEpoch = currentEpoch
        lock.unlock()
        let result = secureStore.readResult(account: SessionStore.customerAccount(for: projectKey))
        var stored: String?
        if case .found(let value) = result, SessionStore.isValidCustomer(value) { stored = value }
        lock.lock()
        defer { lock.unlock() }
        if let cached = customerCache[projectKey] { return cached }
        if currentEpoch != readEpoch || cache[projectKey] == .some(nil) { return nil }
        if result != .failed { customerCache[projectKey] = .some(stored) }
        return stored
    }

    /// The session and its customer fingerprint, as one pair: the fingerprint is the one kept
    /// with that very token (a sign-in or sign-out landing between the reads never pairs one
    /// customer's fingerprint with another's session). The fingerprint is nil without a session,
    /// without one saved, or when the session kept changes under every try (then the newest
    /// token comes with none: strict). May read the Keychain: not on the main thread.
    package func sessionAndCustomer(projectKey: String) -> (token: String?, customer: String?) {
        for _ in 0..<3 {
            guard let token = token(projectKey: projectKey) else { return (nil, nil) }
            enum Step { case done(String?), changed, read(epoch: Int) }
            let step: Step = lock.pintivLocked {
                guard (cache[projectKey] ?? nil) == token else { return .changed }
                if let cached = customerCache[projectKey] { return .done(cached) }
                return .read(epoch: currentEpoch)
            }
            let readEpoch: Int
            switch step {
            case .done(let customer): return (token, customer)
            case .changed: continue
            case .read(let epoch): readEpoch = epoch
            }
            let result = secureStore.readResult(account: SessionStore.customerAccount(for: projectKey))
            var stored: String?
            if case .found(let value) = result, SessionStore.isValidCustomer(value) { stored = value }
            let settled: String?? = lock.pintivLocked {
                // The session changed during the read (a sign-in, sign-out or reset): try again.
                guard currentEpoch == readEpoch, (cache[projectKey] ?? nil) == token else { return .none }
                if let cached = customerCache[projectKey] { return .some(cached) }
                if result != .failed { customerCache[projectKey] = .some(stored) }
                return .some(stored)
            }
            if let customer = settled { return (token, customer) }
        }
        return (lock.pintivLocked { cache[projectKey] ?? nil }, nil)
    }

    package static func isValidToken(_ token: String) -> Bool {
        token.range(of: "^pses_[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
    }

    /// The session for this project when it is in memory (never reads the Keychain): cheap on
    /// any thread.
    package func cachedToken(projectKey: String) -> String? {
        lock.pintivLocked { cache[projectKey] ?? nil }
    }

    /// The session for this project, if any. May read the Keychain: not on the main thread.
    package func token(projectKey: String) -> String? {
        lock.lock()
        if let cached = cache[projectKey] {
            lock.unlock()
            return cached
        }
        if wipePending {
            lock.unlock()
            return nil
        }
        let readEpoch = currentEpoch
        lock.unlock()
        let result = secureStore.readResult(account: SessionStore.account(for: projectKey))
        var stored: String?
        if case .found(let value) = result, SessionStore.isValidToken(value) { stored = value }
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[projectKey] { return cached }
        // A reset came during the read: what was read is the old user's, being deleted. Neither
        // kept nor returned.
        if currentEpoch != readEpoch { return nil }
        // A failed read (a locked device) isn't "no session": ask the Keychain again next time.
        if result != .failed { cache[projectKey] = .some(stored) }
        return stored
    }

    /// Bumped by `markCleared` (a reset): a sign-in that started before it doesn't save.
    package var epoch: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentEpoch
    }

    /// Saves the session, unless a reset came after `epoch` (then nothing is saved and it
    /// returns false). The check and the save happen under the reset's lock. `customer`: the
    /// fingerprint of whose session it is (`OutboxIdentity.customerHash`), kept beside it; nil
    /// keeps none (a fingerprint of an earlier session never stays with this one).
    @discardableResult
    package func save(_ token: String, projectKey: String, epoch: Int? = nil, customer: String? = nil) -> Bool {
        guard SessionStore.isValidToken(token) else { return false }
        let fingerprint = customer.flatMap { SessionStore.isValidCustomer($0) ? $0 : nil }
        return storeLock.pintivLocked {
            let accepted: Bool = lock.pintivLocked {
                if let epoch, epoch != currentEpoch { return false }
                cache[projectKey] = .some(token)
                customerCache[projectKey] = .some(fingerprint)
                clearMarks[projectKey] = nil
                return true
            }
            if accepted {
                // The old fingerprint goes first: if a write fails, the session has none (strict).
                secureStore.delete(account: SessionStore.customerAccount(for: projectKey))
                secureStore.write(token, account: SessionStore.account(for: projectKey))
                if let fingerprint { secureStore.write(fingerprint, account: SessionStore.customerAccount(for: projectKey)) }
            }
            return accepted
        }
    }

    /// Clears the session (and its customer fingerprint) if it is still `token` (or any
    /// session, for nil).
    package func clear(projectKey: String, ifToken token: String? = nil) {
        storeLock.pintivLocked {
            let cleared: Bool = lock.pintivLocked {
                if let token, let cached = cache[projectKey], cached != token { return false }
                cache[projectKey] = .some(nil)
                customerCache[projectKey] = .some(nil)
                return true
            }
            if cleared {
                secureStore.delete(account: SessionStore.account(for: projectKey))
                secureStore.delete(account: SessionStore.customerAccount(for: projectKey))
            }
        }
    }

    /// Marks the session gone in memory at once (no Keychain access, so any thread may call it).
    /// Returns a mark for `removeStored`.
    package func markCleared(projectKey: String) -> (mark: UUID, token: String?) {
        let mark = UUID()
        lock.lock()
        defer { lock.unlock() }
        let token = cache[projectKey] ?? nil
        cache[projectKey] = .some(nil)
        customerCache[projectKey] = .some(nil)
        clearMarks[projectKey] = mark
        currentEpoch += 1
        return (mark, token)
    }

    /// Deletes every stored session (a reset with no project key configured). Reads the
    /// Keychain: not on the main thread.
    package func removeAll() {
        removeAll(ifEpoch: markAllCleared())
    }

    /// Marks every session gone in memory at once (no Keychain access). Returns the epoch for
    /// `removeAll(ifEpoch:)`.
    package func markAllCleared() -> Int {
        lock.lock()
        defer { lock.unlock() }
        for key in cache.keys { cache[key] = .some(nil) }
        for key in customerCache.keys { customerCache[key] = .some(nil) }
        currentEpoch += 1
        wipePending = true
        return currentEpoch
    }

    /// Deletes every stored session, unless a sign-in saved one since `epoch` (it is the new
    /// user's: kept). Reads the Keychain: not on the main thread.
    package func removeAll(ifEpoch epoch: Int) {
        storeLock.pintivLocked {
            let unchanged = lock.pintivLocked { currentEpoch == epoch && !cache.values.contains { $0 != nil } }
            if unchanged { secureStore.deleteAll(prefix: "session.") }
            // The latest wipe is done (or a newer one will clear this flag itself).
            lock.pintivLocked { if currentEpoch == epoch { wipePending = false } }
        }
    }

    /// Deletes the stored session after `markCleared` and returns it (to revoke it on the
    /// server), unless a new session was saved since. The check and the delete happen under the
    /// same lock as `save`, so a sign-in finishing meanwhile is never deleted. Reads the
    /// Keychain: not on the main thread.
    package func removeStored(projectKey: String, cleared mark: UUID) -> String? {
        storeLock.pintivLocked {
            let stillCleared = lock.pintivLocked { clearMarks[projectKey] == mark }
            guard stillCleared else { return nil }
            let stored = secureStore.read(account: SessionStore.account(for: projectKey))
            secureStore.delete(account: SessionStore.account(for: projectKey))
            secureStore.delete(account: SessionStore.customerAccount(for: projectKey))
            return stored.flatMap { SessionStore.isValidToken($0) ? $0 : nil }
        }
    }

    /// Forgets the memory copy (for tests that read the Keychain again).
    package func forgetCache() {
        lock.lock()
        cache = [:]
        customerCache = [:]
        lock.unlock()
    }
}

/// The installation's random ID (`X-Install-Id`), one per API host: made on first use, kept in
/// the app's user defaults (not a device or advertising identifier, and not a secret). Each host
/// has its own, so a device's records on production and on staging can't be joined by it.
/// Production keeps the key it had before IDs were per host, so an existing ID survives the
/// upgrade; any other host (staging, or a debug base) has its own key.
package final class InstallIDStore: @unchecked Sendable {
    /// Production's key (the only key before IDs were per host).
    static let defaultsKey = "dev.pintiv.installId"
    private let lock = NSLock()
    /// The memory copy, by defaults key: one entry per host used in this process.
    private var cached: [String: String] = [:]
    /// After a reset forgot every host but this one (for the rest of the process, or until the next
    /// reset): any other host's stored ID counts as gone (a host used again gets a new ID, then
    /// cached). Guarded by `lock`.
    private var keepOnly: String?
    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    package static func isValid(_ value: String) -> Bool {
        (1...128).contains(value.count) && value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    /// Where `base`'s ID is kept: production's existing key, or that key with the host and port
    /// (as the session scope names them) for any other base.
    static func defaultsKey(for base: APIBase) -> String {
        guard base != .production else { return defaultsKey }
        return defaultsKey + "." + base.host + ":" + (base.port.map(String.init) ?? "443")
    }

    /// The install ID for `base`, made and kept on first use.
    package func installId(for base: APIBase) -> String {
        let key = InstallIDStore.defaultsKey(for: base)
        let (id, made): (String, Bool) = lock.pintivLocked {
            if let id = cached[key] { return (id, false) }
            let forgotten = keepOnly.map { $0 != key } ?? false
            if !forgotten, let stored = defaults.string(forKey: key), InstallIDStore.isValid(stored) {
                cached[key] = stored
                return (stored, false)
            }
            let made = InstallIDStore.makeID()
            cached[key] = made
            return (made, true)
        }
        // Stored with no lock held: the defaults' change notifications run the app's code.
        if made { store(key: key) }
        return id
    }

    /// Writes the memory copy of `key`'s ID to the defaults, no lock held. It's only called once an
    /// ID is in memory, so memory without one means a reset forgot that host meanwhile: the stored
    /// ID is removed then, so a write that lands after the reset's own removal never brings it back.
    private func store(key: String) {
        PintivSettingsWrite.settle({ lock.pintivLocked { cached[key] } }, write: { id in
            if let id { defaults.set(id, forKey: key) } else { defaults.removeObject(forKey: key) }
        })
    }

    /// A new random install ID (a lowercase UUID).
    package static func makeID() -> String { UUID().uuidString.lowercased() }

    /// Forgets the install ID of every host but `base` (`Pintiv.reset()`): another host used
    /// again gets a new one, so nothing of the person before can be listed or linked there. The
    /// app's defaults are in memory: a pass over their keys, only at a reset.
    /// Memory only (callable under other locks): the stored IDs go in `removeForgottenHosts()`.
    package func forgetOtherHosts(than base: APIBase) {
        let keep = InstallIDStore.defaultsKey(for: base)
        lock.pintivLocked {
            for key in cached.keys where key != keep { cached[key] = nil }
            keepOnly = keep
        }
    }

    /// Removes the stored IDs `forgetOtherHosts` forgot (a pass over the defaults' keys), with
    /// no lock held while the defaults run (their change notifications run the app's code).
    package func removeForgottenHosts() {
        guard let keep = lock.pintivLocked({ keepOnly }) else { return }
        let prefix = InstallIDStore.defaultsKey + "."
        var stale = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && $0 != keep }
        if keep != InstallIDStore.defaultsKey { stale.append(InstallIDStore.defaultsKey) }
        var removed: [String] = []
        for key in stale {
            // Only one not made again since, looked at just before its removal: each removal runs the
            // app's observers of the defaults, which may use that host again (a new ID, stored).
            guard lock.pintivLocked({ cached[key] == nil }) else { continue }
            defaults.removeObject(forKey: key)
            removed.append(key)
        }
        // A host used again while its stored ID was being removed (on another thread, or by an
        // observer of that very removal): its new ID is written again, so the ID in use is stored.
        for key in removed where lock.pintivLocked({ cached[key] != nil }) { store(key: key) }
        // `keepOnly` stays set (until the next reset sets its own): a forgotten host never reads a
        // stored ID back, so neither an overlapping reset ending first nor a write that lands late
        // can hand the previous person's ID to the next one; a forgotten host used again gets a new
        // ID, which is then cached.
    }

    /// Replaces `base`'s install ID with a new random one (`Pintiv.reset()`: the next user's
    /// feedback can't be linked to this user's) and returns the one it replaced, for revoking the
    /// old session; nil when there was none yet. The old ID is kept nowhere else. Other hosts'
    /// IDs don't change.
    @discardableResult
    package func rotate(for base: APIBase) -> String? {
        let previous = rotateInMemory(for: base)
        storeRotated(for: base)
        return previous
    }

    /// `rotate(for:)`'s memory part (callable under other locks): from now on `installId(for:)`
    /// returns the new ID. `storeRotated(for:)` then keeps it, once no lock is held.
    package func rotateInMemory(for base: APIBase) -> String? {
        let key = InstallIDStore.defaultsKey(for: base)
        return lock.pintivLocked {
            let stored = defaults.string(forKey: key).flatMap { InstallIDStore.isValid($0) ? $0 : nil }
            let previous = cached[key] ?? stored
            cached[key] = InstallIDStore.makeID()
            return previous
        }
    }

    /// Keeps `base`'s current ID in the defaults (after `rotateInMemory(for:)`), no lock held.
    package func storeRotated(for base: APIBase) {
        store(key: InstallIDStore.defaultsKey(for: base))
    }
}

/// Whether anything about a person was set since the last `Pintiv.reset()`: an identity token,
/// context or a pintiv sign-in session. One bool in the app's user defaults, so it holds across
/// launches (a session outlives the process; an identity or context set in an earlier launch
/// was sent with that launch's install ID). Absent (a new install, or an upgrade from before it):
/// not clean, so the first `reset()` always forgets everything.
package final class ResetMarker: @unchecked Sendable {
    static let defaultsKey = "dev.pintiv.resetClean"
    private let lock = NSLock()
    /// The memory copy (nil: not read yet).
    private var cached: Bool?
    /// Bumped by every `markSet()`: a reset's `markClean(ticket:)` writes "clean" only when
    /// nothing was set since its ticket.
    private var sets = 0
    private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// True only after a `reset()` with nothing set since.
    package var isClean: Bool {
        lock.pintivLocked {
            if let cached { return cached }
            let stored = defaults.bool(forKey: ResetMarker.defaultsKey)
            cached = stored
            return stored
        }
    }

    /// Something about a person was set: the next `reset()` forgets everything. Writes only when
    /// it changes.
    package func markSet() {
        let write: Bool = lock.pintivLocked {
            sets += 1
            if cached == false { return false }
            cached = false
            return true
        }
        // Outside the lock: the defaults' change notifications run code of the app's.
        if write { defaults.set(false, forKey: ResetMarker.defaultsKey) }
    }

    /// Taken by a reset before it clears anything (see `markClean(ticket:)`).
    package func ticket() -> Int {
        lock.pintivLocked { sets }
    }

    /// A `reset()` forgot everything (its Keychain work included): nothing is set now, unless
    /// something was set since `ticket` (then it stays set).
    package func markClean(ticket: Int) {
        let write: Bool = lock.pintivLocked {
            guard sets == ticket else { return false }
            cached = true
            return true
        }
        guard write else { return }
        defaults.set(true, forKey: ResetMarker.defaultsKey)
        // Something set while it was written: it stays set.
        let changed: Bool = lock.pintivLocked { sets != ticket }
        if changed { defaults.set(false, forKey: ResetMarker.defaultsKey) }
    }
}
