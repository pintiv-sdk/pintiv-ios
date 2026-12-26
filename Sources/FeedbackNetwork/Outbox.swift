import CryptoKit
import Foundation

/// One report saved on the device because it couldn't be sent (no network, or 408/429/5xx once
/// the retries were spent). It holds the request exactly as it would have been sent: the `meta`
/// JSON as first sent, the masked JPEG (in a file beside it), its own Idempotency-Key, and whose
/// and where it is. Never a token: whose it is is a one-way hash (`OutboxIdentity`).
package struct OutboxItem: Sendable, Equatable {
    /// The file name's stem: a random UUID made when it was saved (never the key itself).
    package var id: String
    package var idempotencyKey: String
    /// When it was saved: it lives 7 days from then.
    package var createdAt: Date
    package var projectKey: String
    /// The project and API it belongs to (`APIBase.scope(projectKey:)`).
    package var scope: String
    /// The API's address (`https://api.pintiv.com`), for the request.
    package var apiBase: String
    /// The install ID the first send used; resends use it too.
    package var installId: String
    /// `OutboxIdentity.who` at Send: `anon`, `unknown` or a SHA-256 hex digest.
    package var who: String
    /// A one-way hash of the end-user session at Send (`OutboxIdentity.sessionHash`), or nil when
    /// none was signed in.
    package var sessionHash: String?
    /// The `meta` part, byte for byte as first sent.
    package var meta: Data
    /// The screenshot's size in bytes (0 without one); the JPEG is `<id>.jpg`.
    package var screenshotBytes: Int
    /// What My feedback shows: the comment (already in `meta`), kept here so the list needn't parse.
    package var comment: String
    /// The process that saved it, and the outbox's epoch then: a reset or sign-out deletes every
    /// report saved before it (by an earlier process, or under an earlier epoch).
    package var process: String
    package var epoch: Int
    /// The attached images' sizes in bytes, in order (each in `<id>.<n>.img`, n from 1).
    /// Nil (an item saved before images) or empty: none.
    package var imageBytes: [Int]? = nil
    /// A one-way hash of the signed-in customer at Send (`OutboxIdentity.customerHash`),
    /// when the session's customer was known: a newer session of the same customer sends it
    /// too. Nil (signed out, unknown, or an item saved before it): only that session does.
    package var customerHash: String? = nil
    /// The saved format's version (`OutboxItem.currentVersion` when written; nil: an item saved
    /// before the field, version 1). Older versions are read as they are: every field added since
    /// is optional.
    package var version: Int? = nil
    /// How many times a resend of it failed with a `5xx`, `408`, `401` or `429` (nil: none).
    package var failures: Int? = nil
    /// Not tried again before this (the backoff after those failures), across launches.
    package var notBefore: Date? = nil
    /// Written by the composer's send just before it went, and not (yet) a saved report: true
    /// until that send failed and kept it. One a later flush finds still `pending` (the app ended
    /// mid-upload) is sent like any other, but isn't counted as a saved report sent.
    package var pending: Bool? = nil
    /// How many resends of it were refused for its project key (`401` `invalid_project_key`: the
    /// key was revoked or rotated) (nil: none). At
    /// `PintivNetwork.keyRefusalLimit` it is deleted, never tried again.
    package var keyRefusals: Int? = nil
    /// The person was told "Sent" (online at Send): when a flush sends it later, that's out of
    /// sight, not counted for the "saved reports sent" pill (its events still go). Nil: told it
    /// was saved.
    package var quiet: Bool? = nil
    /// Why it waits (`OutboxWait`'s raw value), when its wait can end early: no answer at all
    /// (the network coming back ends it) or a refused identity token or session (a new token or
    /// sign-in ends it). Nil: a server that couldn't take it, or no wait.
    package var waitReason: String? = nil

    /// The version this SDK writes. 1: 0.4.0 and before (no `version` field). 2: `version`,
    /// `failures` and `notBefore`.
    package static let currentVersion = 2
    /// The item's format version (1 for an item saved before the field).
    package var formatVersion: Int { version ?? 1 }

    /// The attached images' sizes, in order (empty without any).
    package var imageSizes: [Int] { imageBytes ?? [] }
    /// What it counts for the 50 MB cap.
    package var size: Int { meta.count + screenshotBytes + imageSizes.reduce(0, +) }
    package var hasScreenshot: Bool { screenshotBytes > 0 }
}

// The item's file: the JSON its synthesized `Codable` wrote with `JSONEncoder` (dates as
// milliseconds since 1970, `meta` as Base64, nil fields left out), read and written by hand.
extension OutboxItem {
    /// The item in `data`, nil when it isn't one (a field missing or of another type).
    package init?(storedJSON data: Data) {
        guard var json = StoredJSONReader(data) else { return nil }
        self.init(id: json.string("id"), idempotencyKey: json.string("idempotencyKey"),
                  createdAt: json.millisecondsDate("createdAt"), projectKey: json.string("projectKey"),
                  scope: json.string("scope"), apiBase: json.string("apiBase"), installId: json.string("installId"),
                  who: json.string("who"), sessionHash: json.optionalString("sessionHash"), meta: json.data("meta"),
                  screenshotBytes: json.int("screenshotBytes"), comment: json.string("comment"),
                  process: json.string("process"), epoch: json.int("epoch"),
                  imageBytes: json.optionalIntArray("imageBytes"), customerHash: json.optionalString("customerHash"),
                  version: json.optionalInt("version"), failures: json.optionalInt("failures"),
                  notBefore: json.optionalMillisecondsDate("notBefore"), pending: json.optionalBool("pending"),
                  keyRefusals: json.optionalInt("keyRefusals"), quiet: json.optionalBool("quiet"),
                  waitReason: json.optionalString("waitReason"))
        if json.failed { return nil }
    }

    /// The item's file, as `init(storedJSON:)` reads it.
    package func storedJSON() throws -> Data {
        var object: [String: Any] = [
            "id": id, "idempotencyKey": idempotencyKey, "createdAt": try StoredJSONWriter.millisecondsDate(createdAt),
            "projectKey": projectKey, "scope": scope, "apiBase": apiBase, "installId": installId, "who": who,
            "meta": meta.base64EncodedString(), "screenshotBytes": screenshotBytes, "comment": comment,
            "process": process, "epoch": epoch,
        ]
        if let sessionHash { object["sessionHash"] = sessionHash }
        if let imageBytes { object["imageBytes"] = imageBytes }
        if let customerHash { object["customerHash"] = customerHash }
        if let version { object["version"] = version }
        if let failures { object["failures"] = failures }
        if let notBefore { object["notBefore"] = try StoredJSONWriter.millisecondsDate(notBefore) }
        if let pending { object["pending"] = pending }
        if let keyRefusals { object["keyRefusals"] = keyRefusals }
        if let quiet { object["quiet"] = quiet }
        if let waitReason { object["waitReason"] = waitReason }
        return try StoredJSONWriter.data(object)
    }
}

/// What a saved report's wait is for, when something outside the timer can end it early.
package enum OutboxWait: String, Sendable, CaseIterable {
    /// No answer at all (offline, a timeout, DNS, TLS, Low Data Mode): the network coming back
    /// (or leaving Low Data Mode) ends the wait.
    case network
    /// The identity token or the pintiv session was refused (`401`): a new token or a sign-in
    /// ends the wait.
    case auth
}

/// How a send from the composer ended.
package enum SubmitOutcome: Sendable, Equatable {
    /// The server took it (`2xx`), with the submission's ID when the body had one.
    case sent(String?)
    /// No connection: saved in the outbox, to send itself when the connection is back.
    case saved
    /// Online, but the server couldn't take it now (`429`, `5xx` or `408` once the retries were
    /// spent): saved in the outbox, to send itself later (after the server's `Retry-After` for a
    /// `429`). Never told as "back online".
    case savedRetryLater
    /// Refused, or failed and not saved.
    case failed(APIFailure)
}

/// What the outbox did, for the app's events (counts and reasons only).
package enum OutboxEvent: Sendable, Equatable {
    /// A report was saved on the device to send later.
    case saved
    /// A saved report was sent, `waitSeconds` after it was saved.
    case sent(waitSeconds: Int)
    /// The saved report just sent was a comment on the whole screen (`meta.target: screen`),
    /// right after its `sent`.
    case wholeScreenSent
    /// A flush sent `count` saved reports (more than 0).
    case flushed(count: Int)
    /// The person discarded a saved report.
    case discarded
    /// `count` saved reports were deleted unsent.
    case expired(OutboxExpiry, count: Int)
}

/// Why saved reports were deleted unsent (`savedReportExpired`'s `reason`).
package enum OutboxExpiry: String, Sendable, Equatable {
    /// Older than 7 days.
    case age
    /// The outbox was full (10 items or 50 MB): the oldest went.
    case limit
    /// `reset()` or the end-user signing out.
    case signOut
    /// The app switched API hosts.
    case hostChange
    /// The server refused it when it was sent again (a `4xx` other than `408`, `429` or `401`), or
    /// refused its project key `PintivNetwork.keyRefusalLimit` times.
    case refused
    /// Deleted unread: its file couldn't be decoded, had a name the outbox never makes, or its
    /// screenshot or an image was gone or not the size saved.
    case unreadable
    /// Older than 7 days, and never sendable in that time: it was made by an identified user who
    /// wasn't identified again on this install (another user, or none, was).
    case userChanged
}

/// Whose a saved report is, as one-way hashes the outbox can keep (never the tokens): HMAC-SHA256
/// with a random per-install key kept in the Keychain, so a hash on disk can't be matched against
/// guessed user IDs off the device.
package enum OutboxIdentity {
    package static let anonymous = "anon"
    package static let unknown = "unknown"

    /// `anon` without an identity token; otherwise the lowercase hex HMAC of
    /// `"<projectKey>:<sub>"`, the token's `sub` read (not verified) from its payload, as the web
    /// SDK picks the user; `unknown` when the token has no `sub` (such a report is never resent).
    package static func who(projectKey: String, identityToken: String?, key: Data) -> String {
        guard let token = identityToken else { return anonymous }
        guard let sub = subject(of: token) else { return unknown }
        return hmacHex("\(projectKey):\(sub)", key: key)
    }

    /// The lowercase hex HMAC of `"<scope>:session:<token>"`; nil without a session.
    package static func sessionHash(scope: String, sessionToken: String?, key: Data) -> String? {
        guard let token = sessionToken, !token.isEmpty else { return nil }
        return hmacHex("\(scope):session:\(token)", key: key)
    }

    /// The lowercase hex HMAC of `"<scope>:customer:<email>"` (the address trimmed and
    /// lowercased); nil without an address. The address itself is never kept.
    package static func customerHash(scope: String, email: String?, key: Data) -> String? {
        guard let address = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !address.isEmpty else { return nil }
        return hmacHex("\(scope):customer:\(address)", key: key)
    }

    static func subject(of token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].count <= IdentityStore.maxTokenLength else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64),
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sub = payload["sub"] as? String, !sub.isEmpty else { return nil }
        return sub
    }

    static func hmacHex(_ value: String, key: Data) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key))
        return code.map { String(format: "%02x", $0) }.joined()
    }
}

/// A saved report's screenshot, as read from the disk.
package enum OutboxScreenshot: Equatable {
    /// The report has none.
    case none
    case data(Data)
    /// The file is gone or cut short: it can't be sent as saved.
    case missing
    /// The file is there but can't be read now (before the first unlock): later.
    case unreadable
}

/// A saved report's attached images, as read from the disk.
package enum OutboxImages: Equatable {
    /// The report has none.
    case none
    /// Every one, in order.
    case data([Data])
    /// One is gone or cut short: it can't be sent as saved.
    case missing
    /// One is there but can't be read now (before the first unlock): later.
    case unreadable
}

/// The reports waiting to be sent, on disk: `Application Support/pintiv/outbox`, excluded from
/// backup, each file with the app's default data protection (the app's entitlement, or iOS's
/// default, `completeUntilFirstUserAuthentication`; never forced by the SDK). One
/// `<id>.json` (the item), with a screenshot one `<id>.jpg`, and with attached images one
/// `<id>.<n>.img` each (n from 1, at most 3), per report. At most 10 reports or 50 MB, images
/// counted (the oldest goes first), and 7 days each.
///
/// Every member does file work: call it off the main thread. Members are serialised by a lock;
/// failures are dropped (logged in debug builds), never thrown.
package final class OutboxStore: @unchecked Sendable {
    package static let maxItems = 10
    package static let maxBytes = 50 * 1024 * 1024
    package static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    /// A single item's `meta` above this isn't read back (it can't be one of ours).
    static let maxMetaBytes = 256 * 1024

    package let directory: URL
    private let clock: PintivClock
    private let fileManager = FileManager()
    private let lock = NSLock()
    /// Reports deleted unread since the last `takeDroppedUnread()` (guarded by `lock`).
    private var droppedUnread = 0

    package init(directory: URL, clock: PintivClock) {
        self.directory = directory
        self.clock = clock
    }

    /// `Application Support/pintiv/outbox` in the app's container (nil if there's none).
    package static func defaultDirectory() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("pintiv", isDirectory: true).appendingPathComponent("outbox", isDirectory: true)
    }

    // MARK: Reading

    /// Every item, oldest first. Unreadable files are deleted. Doesn't expire anything.
    package func items() -> [OutboxItem] {
        lock.pintivLocked { itemsLocked() }
    }

    /// Whether anything waits, by listing the folder only (cheap: no file is read).
    package var isEmpty: Bool {
        lock.pintivLocked {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return true }
            return !names.contains { $0.hasSuffix(".json") }
        }
    }

    /// The saved masked JPEG of `item`, if it has one.
    package func screenshot(for item: OutboxItem) -> OutboxScreenshot {
        guard item.hasScreenshot else { return .none }
        return lock.pintivLocked {
            let url = imageURL(item.id)
            guard fileManager.fileExists(atPath: url.path) else { return .missing }
            guard let data = try? Data(contentsOf: url) else { return .unreadable }
            return data.count == item.screenshotBytes ? .data(data) : .missing
        }
    }

    /// The saved images of `item`, in order (`.none` without any). Any one gone or cut short
    /// makes it `.missing`: the report can't be sent as it was.
    package func images(for item: OutboxItem) -> OutboxImages {
        let sizes = item.imageSizes
        guard !sizes.isEmpty, OutboxStore.isSafeName(item.id) else { return .none }
        return lock.pintivLocked {
            var images: [Data] = []
            for (index, size) in sizes.enumerated() {
                let url = attachmentURL(item.id, index: index + 1)
                guard fileManager.fileExists(atPath: url.path) else { return .missing }
                guard let data = try? Data(contentsOf: url) else { return .unreadable }
                guard data.count == size else { return .missing }
                images.append(data)
            }
            return .data(images)
        }
    }

    /// How many reports were deleted unread (undecodable, a name the outbox never makes, a
    /// screenshot or image gone or of the wrong size) since the last call; counts them once.
    package func takeDroppedUnread() -> Int {
        lock.pintivLocked {
            let count = droppedUnread
            droppedUnread = 0
            return count
        }
    }

    /// The item `id` as it is on disk now (nil when it's gone or can't be read).
    package func item(id: String) -> OutboxItem? {
        guard OutboxStore.isSafeName(id) else { return nil }
        return lock.pintivLocked {
            guard let data = try? Data(contentsOf: itemURL(id)) else { return nil }
            return decode(data, stem: id)
        }
    }

    // MARK: Writing

    /// Saves `item` (with its screenshot and attached images), then keeps the outbox within 10
    /// items and 50 MB by deleting the oldest others. Returns whether it was saved, and the items
    /// deleted for room. `keeping`: items never deleted for room (the one a flush is sending).
    /// More than 3 images, or an empty or oversized one, saves nothing. `makeRoom` false: nothing
    /// else is deleted; when it doesn't fit beside the others, nothing is saved.
    @discardableResult
    package func add(_ item: OutboxItem, screenshot: Data?, images: [Data] = [],
                     keeping: Set<String> = [], makeRoom: Bool = true) -> (saved: Bool, dropped: [OutboxItem]) {
        lock.pintivLocked {
            var item = item
            item.version = OutboxItem.currentVersion
            item.screenshotBytes = screenshot?.count ?? 0
            item.imageBytes = images.isEmpty ? nil : images.map(\.count)
            guard OutboxStore.isValidImageSizes(item.imageBytes) else { return (false, []) }
            guard item.size <= OutboxStore.maxBytes, OutboxStore.isSafeName(item.id) else { return (false, []) }
            guard prepareDirectory() else { return (false, []) }
            do {
                // The app's default data protection (no option forces one), in a folder excluded
                // from backup.
                if let screenshot, !screenshot.isEmpty {
                    try screenshot.write(to: imageURL(item.id), options: [.atomic])
                }
                for (index, image) in images.enumerated() {
                    try image.write(to: attachmentURL(item.id, index: index + 1), options: [.atomic])
                }
                try writeItemLocked(item)
            } catch {
                PintivNetLog.debug("outbox: couldn't save a report")
                removeFilesLocked(item.id)
                return (false, [])
            }
            // Room: the oldest others go first until it fits.
            var kept = itemsLocked()
            var dropped: [OutboxItem] = []
            if !makeRoom {
                let fits = kept.count <= OutboxStore.maxItems && kept.reduce(0, { $0 + $1.size }) <= OutboxStore.maxBytes
                if !fits { removeFilesLocked(item.id) }
                return (fits, [])
            }
            while kept.count > OutboxStore.maxItems || kept.reduce(0, { $0 + $1.size }) > OutboxStore.maxBytes {
                guard let oldest = kept.first(where: { $0.id != item.id && !keeping.contains($0.id) }) else { break }
                removeFilesLocked(oldest.id)
                kept.removeAll { $0.id == oldest.id }
                dropped.append(oldest)
            }
            return (true, dropped)
        }
    }

    /// Records a failed resend of `id` on disk (its `failures` and `notBefore`), so the backoff
    /// holds across launches. Nothing when it's gone or can't be read.
    package func recordFailure(id: String, failures: Int, notBefore: Date, waitReason: String? = nil) {
        update(id: id) {
            $0.failures = failures
            $0.notBefore = notBefore
            $0.waitReason = waitReason
        }
    }

    /// Rewrites the item `id` with `change` (its files stay). False when it's gone or can't be
    /// read or written.
    @discardableResult
    package func update(id: String, _ change: (inout OutboxItem) -> Void) -> Bool {
        guard OutboxStore.isSafeName(id) else { return false }
        return lock.pintivLocked {
            guard let data = try? Data(contentsOf: itemURL(id)), var item = decode(data, stem: id) else { return false }
            change(&item)
            item.version = OutboxItem.currentVersion
            do {
                try writeItemLocked(item)
                return true
            } catch {
                PintivNetLog.debug("outbox: couldn't update a report")
                return false
            }
        }
    }

    /// Whether the item `id`'s file is there (read or not).
    package func exists(id: String) -> Bool {
        guard OutboxStore.isSafeName(id) else { return false }
        return lock.pintivLocked { fileManager.fileExists(atPath: itemURL(id).path) }
    }

    /// Whether any report waits other than `excluding`, by listing the folder only.
    package func hasItems(excluding: Set<String>) -> Bool {
        lock.pintivLocked {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return false }
            return names.contains { $0.hasSuffix(".json") && !excluding.contains(String($0.dropLast(5))) }
        }
    }

    private func writeItemLocked(_ item: OutboxItem) throws {
        let data = try item.storedJSON()
        try data.write(to: itemURL(item.id), options: [.atomic])
    }

    /// Deletes the item `id`; returns it if it was there.
    @discardableResult
    package func remove(id: String) -> OutboxItem? {
        lock.pintivLocked {
            let found = itemsLocked().first { $0.id == id }
            removeFilesLocked(id)
            return found
        }
    }

    /// Deletes the items older than 7 days (or dated in the future by more than that); returns them.
    package func removeExpired() -> [OutboxItem] {
        lock.pintivLocked {
            let now = clock.now()
            let expired = itemsLocked().filter { OutboxStore.isExpired($0, now: now) }
            expired.forEach { removeFilesLocked($0.id) }
            return expired
        }
    }

    /// Deletes the items `matching` says; returns how many went.
    @discardableResult
    package func removeAll(where matching: (OutboxItem) -> Bool) -> Int {
        lock.pintivLocked {
            let gone = itemsLocked().filter(matching)
            gone.forEach { removeFilesLocked($0.id) }
            return gone.count
        }
    }

    /// Deletes every item and anything else in the folder; returns how many items there were.
    @discardableResult
    package func removeAll() -> Int {
        lock.pintivLocked {
            let count = itemsLocked().count
            if fileManager.fileExists(atPath: directory.path) {
                do {
                    try fileManager.removeItem(at: directory)
                } catch {
                    let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
                    for name in names { try? fileManager.removeItem(at: directory.appendingPathComponent(name)) }
                }
            }
            return count
        }
    }

    package static func isExpired(_ item: OutboxItem, now: Date) -> Bool {
        let age = now.timeIntervalSince(item.createdAt)
        return age > maxAge || age < -maxAge
    }

    // MARK: Files

    private func itemURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }
    private func imageURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).jpg") }
    /// An attached image's file (`index` from 1).
    private func attachmentURL(_ id: String, index: Int) -> URL { directory.appendingPathComponent("\(id).\(index).img") }

    /// Only names the store made (a UUID's characters).
    static func isSafeName(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// The item a file other than `<id>.json` belongs to: `<id>.jpg` or `<id>.<1...3>.img`
    /// ("" for anything else).
    static func stem(ofFile name: String) -> String {
        if name.hasSuffix(".jpg") { return String(name.dropLast(4)) }
        guard name.hasSuffix(".img") else { return "" }
        let base = name.dropLast(4)
        guard let dot = base.lastIndex(of: "."), let index = Int(base[base.index(after: dot)...]),
              (1...APIRequests.maxImages).contains(index) else { return "" }
        return String(base[base.startIndex..<dot])
    }

    /// At most 3 sizes, each 1 byte to 2 MB (nil is none).
    static func isValidImageSizes(_ sizes: [Int]?) -> Bool {
        guard let sizes else { return true }
        return sizes.count <= APIRequests.maxImages && sizes.allSatisfy { (1...APIRequests.maxImageBytes).contains($0) }
    }

    private func decode(_ data: Data, stem: String) -> OutboxItem? {
        // Sizes are checked before they are added up (a file that isn't ours can't overflow them).
        guard data.count <= OutboxStore.maxMetaBytes * 2, let item = OutboxItem(storedJSON: data),
              item.id == stem, item.meta.count <= OutboxStore.maxMetaBytes,
              (0...OutboxStore.maxBytes).contains(item.screenshotBytes),
              OutboxStore.isValidImageSizes(item.imageBytes) else { return nil }
        return item
    }

    private func itemsLocked() -> [OutboxItem] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        var found: [OutboxItem] = []
        var stems = Set<String>()
        var unreadable = Set<String>()
        for name in names where name.hasSuffix(".json") {
            let stem = String(name.dropLast(5))
            let url = directory.appendingPathComponent(name)
            guard OutboxStore.isSafeName(stem) else {
                // A name the outbox never makes: deleted unread.
                try? fileManager.removeItem(at: url)
                droppedUnread += 1
                continue
            }
            guard let data = try? Data(contentsOf: url) else {
                // Can't be read now (before the first unlock, or a passing error): kept as is.
                unreadable.insert(stem)
                continue
            }
            guard let item = decode(data, stem: stem) else {
                // Read, but not one of ours (or cut short): it can never be sent.
                removeFilesLocked(stem)
                droppedUnread += 1
                continue
            }
            if item.hasScreenshot {
                // The size only (no timestamp is read: none is needed, and none is declared).
                let size = (try? imageURL(stem).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                guard size == item.screenshotBytes else {
                    // Its screenshot is gone or cut short: it can't be sent as it was.
                    removeFilesLocked(stem)
                    droppedUnread += 1
                    continue
                }
            }
            let imagesIntact = item.imageSizes.enumerated().allSatisfy { index, expected in
                (try? attachmentURL(stem, index: index + 1).resourceValues(forKeys: [.fileSizeKey]))?.fileSize == expected
            }
            guard imagesIntact else {
                // An image is gone or cut short: likewise.
                removeFilesLocked(stem)
                droppedUnread += 1
                continue
            }
            stems.insert(stem)
            found.append(item)
        }
        // Anything else: a screenshot or image whose item is gone (a save cut short), an image
        // the item doesn't list, or what an atomic write cut short left behind.
        for name in names where !name.hasSuffix(".json") {
            let stem = OutboxStore.stem(ofFile: name)
            if unreadable.contains(stem) { continue }
            if stems.contains(stem), let item = found.first(where: { $0.id == stem }), listed(name, in: item) { continue }
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        return found.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Whether `name` is one of `item`'s own files.
    private func listed(_ name: String, in item: OutboxItem) -> Bool {
        if name == "\(item.id).jpg" { return item.hasScreenshot }
        return (0..<item.imageSizes.count).contains { name == "\(item.id).\($0 + 1).img" }
    }

    private func removeFilesLocked(_ id: String) {
        guard OutboxStore.isSafeName(id) else { return }
        try? fileManager.removeItem(at: itemURL(id))
        try? fileManager.removeItem(at: imageURL(id))
        for index in 1...APIRequests.maxImages { try? fileManager.removeItem(at: attachmentURL(id, index: index)) }
    }

    /// Gives the folder (and its `pintiv` parent) the protection class of the folder above them
    /// (Application Support: the app's default), when they differ. Best effort.
    private func inheritContainerProtection() {
        let parent = directory.deletingLastPathComponent()
        let container = parent.lastPathComponent == "pintiv" ? parent.deletingLastPathComponent() : parent
        guard let wanted = (try? fileManager.attributesOfItem(atPath: container.path))?[.protectionKey] as? FileProtectionType
        else { return }
        for folder in [directory, parent] where folder != container {
            let current = (try? fileManager.attributesOfItem(atPath: folder.path))?[.protectionKey] as? FileProtectionType
            if current != wanted { try? fileManager.setAttributes([.protectionKey: wanted], ofItemAtPath: folder.path) }
        }
    }

    /// Makes the folder (with the app's default data protection, and excluded from backup with
    /// its parent `pintiv` folder). A folder an earlier version made with a forced class
    /// (`completeUntilFirstUserAuthentication`, which new files would inherit) gets its container's
    /// class instead.
    private func prepareDirectory() -> Bool {
        do {
            let existed = fileManager.fileExists(atPath: directory.path)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            if existed { inheritContainerProtection() }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try folder.setResourceValues(values)
            var parent = directory.deletingLastPathComponent()
            if parent.lastPathComponent == "pintiv" { try? parent.setResourceValues(values) }
            return true
        } catch {
            PintivNetLog.debug("outbox: no folder")
            return false
        }
    }
}

// MARK: Reports withdrawn from a just-sent pin

/// A report the person deleted from their just-sent pin before it landed: never sent again (after
/// a relaunch too), and deleted on the server once it lands anyway (`feedbackId`, known from the
/// answer). Keys only: no text.
package struct WithdrawnReport: Equatable, Sendable {
    package var key: String
    /// The feedback it landed as, while its delete on the server is still to do.
    package var feedbackId: String?
}

extension OutboxStore {
    /// At most this many withdrawn keys are kept.
    package static let maxWithdrawn = 50

    /// Beside the outbox's folder (`outbox.withdrawn/`), so the folder's own clean-up never sees it:
    /// one file per key, named by it, holding the feedback ID it landed as (empty until then).
    private static func withdrawnFolder(_ directory: URL) -> URL {
        directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".withdrawn",
                                                                     isDirectory: true)
    }

    /// The person deleted the report sent under `key` before it landed: the key is kept, and every
    /// saved report with it is deleted but those in `keeping` (being sent now: their send ends
    /// and checks the key).
    package func withdraw(key: String, keeping: Set<String>) {
        guard OutboxStore.isSafeName(key) else { return }
        lock.pintivLocked {
            let folder = Self.withdrawnFolder(directory)
            guard prepareDirectory(), (try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
            else { return }
            try? Data().write(to: folder.appendingPathComponent(key), options: [.atomic])
            let items = itemsLocked()
            for item in items where item.idempotencyKey == key && !keeping.contains(item.id) {
                removeFilesLocked(item.id)
            }
            // Bounded: past `maxWithdrawn`, the keys with no delete waiting on the server go (their
            // saved copies were deleted with them): never this one.
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            guard names.count > OutboxStore.maxWithdrawn else { return }
            for name in names where name != key {
                let file = folder.appendingPathComponent(name)
                if (try? Data(contentsOf: file))?.isEmpty != false { try? fileManager.removeItem(at: file) }
            }
        }
    }

    /// Whether the report sent under `key` was withdrawn.
    package func isWithdrawn(_ key: String) -> Bool {
        OutboxStore.isSafeName(key)
            && fileManager.fileExists(atPath: Self.withdrawnFolder(directory).appendingPathComponent(key).path)
    }

    /// A withdrawn report landed as `feedbackId` (nil: deleted on the server, its key is no longer
    /// needed).
    package func withdrawnLanded(key: String, feedbackId: String?) {
        guard isWithdrawn(key) else { return }
        let file = Self.withdrawnFolder(directory).appendingPathComponent(key)
        if let feedbackId { try? Data(feedbackId.utf8).write(to: file, options: [.atomic]) } else { try? fileManager.removeItem(at: file) }
    }

    /// The withdrawn reports that landed and still wait for their delete on the server.
    package func withdrawnToDelete() -> [WithdrawnReport] {
        Self.landedWithdrawn(directory)
    }

    /// Whether a withdrawn report that landed waits for its delete on the server, by reading the
    /// folder beside `outboxDirectory` alone (the outbox's look before a flush). Off the main thread.
    package static func withdrawnWaitsForDelete(outboxDirectory directory: URL) -> Bool {
        !landedWithdrawn(directory).isEmpty
    }

    private static func landedWithdrawn(_ directory: URL) -> [WithdrawnReport] {
        let folder = withdrawnFolder(directory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).prefix(maxWithdrawn).compactMap { key in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(key)), (1...128).contains(data.count) else {
                return nil
            }
            return WithdrawnReport(key: key, feedbackId: String(decoding: data, as: UTF8.self))
        }
    }
}
