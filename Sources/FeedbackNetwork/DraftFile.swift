import Foundation

/// The one kept draft on disk ("Continue your comment?"), so a comment closed
/// before Send survives the app being ended: `Application Support/pintiv/draft`, excluded from
/// backup, each file with the app's default data protection (never forced by the SDK), as the
/// outbox's reports are. `draft.json` (the draft's fields), its JPEG `draft.jpg` (masked as the
/// app's Screenshot privacy setting says, so at "Nothing" only password and one-time-code fields,
/// with the drawing's hidden areas already painted in), and its attached images `draft.<n>.img` (n from 1, at most 3, already shrunk and stripped).
/// One draft at most; it lives 24 hours from its last change, as in memory.
///
/// Writes are queued in order on a serial queue (never on the main thread); `load()` waits for
/// them, so call it off the main thread. Failures are dropped (logged in debug builds), never
/// thrown.
package final class DraftFile: @unchecked Sendable {
    /// The format of `draft.json`.
    static let version = 1
    /// A `draft.json` above this isn't read (it can't be one of ours), and none above it is ever
    /// written. The drawing is kept thinned as the upload sends it (at most
    /// `DrawAnnotations.maxPoints` points), so a full drawing with the longest comment fits well
    /// within it.
    static let maxMetaBytes = 256 * 1024
    /// The screenshot's largest size kept (the API's own limit is lower).
    static let maxScreenshotBytes = 10 * 1024 * 1024

    package let directory: URL
    private let clock: PintivClock
    private let fileManager = FileManager()
    private let queue = DispatchQueue(label: "pintiv.draft.file", qos: .utility)
    /// The newest discard (`DraftStore`'s epoch) queued: a save made before it is never written
    /// after it. Read and written on `queue` only.
    private var discardedEpoch = 0

    @_optimize(size)
    package init(directory: URL, clock: PintivClock) {
        self.directory = directory
        self.clock = clock
    }

    /// `Application Support/pintiv/draft` in the app's container (nil if there's none).
    @_optimize(size)
    package static func defaultDirectory() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("pintiv", isDirectory: true).appendingPathComponent("draft", isDirectory: true)
    }

    private var jsonURL: URL { directory.appendingPathComponent("draft.json") }
    private var screenshotURL: URL { directory.appendingPathComponent("draft.jpg") }
    @_optimize(size)
    private func imageURL(_ index: Int) -> URL { directory.appendingPathComponent("draft.\(index).img") }

    // MARK: Writing (queued)

    /// Saves `draft` in place of any other (queued; returns at once). `epoch`: the store's discard
    /// count when it was kept; a discard queued since wins (the save is skipped).
    @_optimize(size)
    package func save(_ draft: Draft, epoch: Int = 0, sender: @escaping @Sendable () -> String? = { nil }) {
        queue.async { [self] in
            guard epoch >= discardedEpoch else { return }
            var draft = draft
            draft.sender = sender()
            writeNow(draft)
        }
    }

    /// Deletes the kept draft when it is 24 hours old (or dated in the future, or unreadable as
    /// ours). Queued; returns at once.
    package func deleteIfExpired() {
        queue.async { [self] in
            guard fileManager.fileExists(atPath: jsonURL.path) else { return }
            _ = readNow()
        }
    }

    /// Deletes the kept draft when it is `id` (nil: whatever it is). Queued; returns at once.
    /// `epoch` (a discard's): saves kept before it are skipped from now on.
    @_optimize(size)
    package func delete(id: UUID?, epoch: Int? = nil) {
        queue.async { [self] in
            if let epoch { discardedEpoch = max(discardedEpoch, epoch) }
            // Another draft's (readable, another ID): it stays. One that can't be read now goes
            // too: there's one draft at most, and a sent or discarded one must never come back.
            if let id, let onDisk = readId(), onDisk != id { return }
            removeAll()
        }
    }

    /// Waits until every queued write is done. For tests.
    @_optimize(size)
    package func waitForWrites() {
        queue.sync {}
    }

    // MARK: Reading

    /// The kept draft, after the writes queued before this call; nil when there's none, or it is
    /// 24 hours old (then it is deleted), or its files don't match (deleted too). Blocks: call it
    /// off the main thread.
    @_optimize(size)
    package func load() -> Draft? {
        queue.sync { [self] in readNow() }
    }

    // MARK: On the queue

    @_optimize(size)
    private func writeNow(_ draft: Draft) {
        guard draft.images.count <= APIRequests.maxImages,
              (draft.screenshot?.count ?? 0) <= Self.maxScreenshotBytes,
              draft.images.allSatisfy({ !$0.isEmpty && $0.count <= Self.maxScreenshotBytes }),
              prepareDirectory() else {
            PintivNetLog.debug("draft: not saved")
            removeAll()
            return
        }
        // The old JSON goes first: a write cut short leaves no draft rather than a mixed one.
        try? fileManager.removeItem(at: jsonURL)
        do {
            if let screenshot = draft.screenshot {
                try screenshot.write(to: screenshotURL, options: .atomic)
            } else {
                try? fileManager.removeItem(at: screenshotURL)
            }
            for (offset, image) in draft.images.enumerated() {
                try image.write(to: imageURL(offset + 1), options: .atomic)
            }
            // Never a range like 4...3: with 3 images there's nothing left to remove.
            for index in stride(from: draft.images.count + 1, through: APIRequests.maxImages, by: 1) {
                try? fileManager.removeItem(at: imageURL(index))
            }
            guard let json = Self.encodedJSON(draft) else {
                PintivNetLog.debug("draft: too large, not saved")
                removeAll()
                return
            }
            try json.write(to: jsonURL, options: .atomic)
        } catch {
            PintivNetLog.debug("draft: not saved")
            removeAll()
        }
    }

    @_optimize(size)
    private func readNow() -> Draft? {
        guard fileManager.fileExists(atPath: jsonURL.path) else { return nil }
        guard let data = try? Data(contentsOf: jsonURL) else {
            // There but unreadable now (before the first unlock): left for later.
            return nil
        }
        guard data.count <= Self.maxMetaBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var draft = Self.draft(from: object) else {
            PintivNetLog.debug("draft: unreadable, deleted")
            removeAll()
            return nil
        }
        let age = clock.now().timeIntervalSince(draft.touchedAt)
        guard age < DraftStore.lifetime, age > -DraftStore.lifetime else {
            PintivNetLog.debug("draft expired")
            removeAll()
            return nil
        }
        if let bytes = object["screenshotBytes"] as? Int, bytes > 0 {
            guard let screenshot = try? Data(contentsOf: screenshotURL), screenshot.count == bytes else {
                removeAll()
                return nil
            }
            draft.screenshot = screenshot
        }
        let sizes = (object["imageBytes"] as? [Int]) ?? []
        guard sizes.count <= APIRequests.maxImages else {
            removeAll()
            return nil
        }
        var images: [Data] = []
        for (offset, size) in sizes.enumerated() {
            guard let image = try? Data(contentsOf: imageURL(offset + 1)), image.count == size else {
                removeAll()
                return nil
            }
            images.append(image)
        }
        draft.images = images
        return draft
    }

    @_optimize(size)
    private func readId() -> UUID? {
        guard let data = try? Data(contentsOf: jsonURL), data.count <= Self.maxMetaBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (object["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return id
    }

    @_optimize(size)
    private func removeAll() {
        try? fileManager.removeItem(at: jsonURL)
        try? fileManager.removeItem(at: screenshotURL)
        for index in 1...APIRequests.maxImages { try? fileManager.removeItem(at: imageURL(index)) }
    }

    /// Makes the folder, excluded from backup with its parent `pintiv` folder.
    @_optimize(size)
    private func prepareDirectory() -> Bool {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try folder.setResourceValues(values)
            var parent = directory.deletingLastPathComponent()
            if parent.lastPathComponent == "pintiv" { try? parent.setResourceValues(values) }
            return true
        } catch {
            return false
        }
    }

    // MARK: The JSON

    /// `draft.json`'s bytes, never more than `maxMetaBytes` (which the reader would reject): nil
    /// when even without its drawing the draft is over it.
    @_optimize(size)
    static func encodedJSON(_ draft: Draft) -> Data? {
        if let json = try? JSONSerialization.data(withJSONObject: jsonObject(draft)), json.count <= maxMetaBytes {
            return json
        }
        // Over the limit (it can't be with the thinned drawing): the text is kept without the drawing.
        var plain = draft
        plain.annotations = []
        guard let json = try? JSONSerialization.data(withJSONObject: jsonObject(plain)),
              json.count <= maxMetaBytes else { return nil }
        return json
    }

    /// The draft's fields (its screenshot and images go in their own files, by size here). The
    /// drawing is stored thinned, as the upload sends it.
    @_optimize(size)
    static func jsonObject(_ draft: Draft) -> [String: Any] {
        var object: [String: Any] = [
            "v": version,
            "id": draft.id.uuidString,
            "key": draft.idempotencyKey,
            "createdAt": draft.createdAt.timeIntervalSince1970,
            "touchedAt": draft.touchedAt.timeIntervalSince1970,
            "comment": draft.comment,
            "screenshotBytes": draft.screenshot?.count ?? 0,
            "imageBytes": draft.images.map(\.count),
            // A draft sent once (and failed) gets a new key when it comes back: its first `meta`
            // isn't kept here, and one key must never carry two bodies.
            "wasSent": draft.sentMeta != nil,
        ]
        if let pin = draft.pin { object["pin"] = [pin.x, pin.y] }
        if draft.wholeScreen { object["wholeScreen"] = true }
        if let anchor = draft.anchor { object["anchor"] = anchor.jsonObject() }
        let annotations = DrawAnnotations.sendable(draft.annotations)
        if !annotations.isEmpty { object["annotations"] = annotations.map { $0.jsonObject() } }
        if let type = draft.type { object["type"] = type.rawValue }
        if let capture = draft.capture {
            var value: [String: Any] = [
                "width": capture.width, "height": capture.height, "orientation": capture.orientation.rawValue,
                "scale": capture.scale, "safeAreaTop": capture.safeAreaTop, "safeAreaBottom": capture.safeAreaBottom,
                "keyboardVisible": capture.keyboardVisible,
            ]
            if let hiding = capture.screenshotHiding { value["screenshotHiding"] = hiding }
            object["capture"] = value
        }
        if let screenId = draft.screenId { object["screenId"] = screenId }
        if let email = draft.contactEmail { object["contactEmail"] = email }
        if let choice = draft.updatesChoice { object["updatesChoice"] = choice }
        if let key = draft.projectKey { object["projectKey"] = key }
        if let scope = draft.scope { object["scope"] = scope }
        if let sender = draft.sender { object["sender"] = sender }
        return object
    }

    /// The draft from its JSON (without its screenshot and images); nil when it isn't one of ours.
    @_optimize(size)
    static func draft(from object: [String: Any]) -> Draft? {
        guard (object["v"] as? Int) == version,
              let id = (object["id"] as? String).flatMap(UUID.init(uuidString:)),
              var key = object["key"] as? String, !key.isEmpty, key.count <= 64,
              let created = number(object["createdAt"]), let touched = number(object["touchedAt"]),
              let comment = object["comment"] as? String else { return nil }
        if (object["wasSent"] as? Bool) == true { key = UUID().uuidString.lowercased() }
        var draft = Draft(id: id, idempotencyKey: key, createdAt: Date(timeIntervalSince1970: created),
                          touchedAt: Date(timeIntervalSince1970: touched))
        draft.comment = comment
        if let pin = object["pin"] as? [Any], pin.count == 2, let x = number(pin[0]), let y = number(pin[1]),
           (0...1).contains(x), (0...1).contains(y) {
            draft.pin = DraftPin(x: x, y: y)
        }
        draft.anchor = PinAnchor.parse(object["anchor"])
        // A whole-screen draft never has a pin (one with both keeps the pin, as an older file would).
        draft.wholeScreen = (object["wholeScreen"] as? Bool) == true && draft.pin == nil
        if draft.wholeScreen { draft.anchor = nil }
        draft.annotations = (object["annotations"] as? [Any] ?? []).compactMap(annotation)
        draft.type = (object["type"] as? String).flatMap(FeedbackType.init(rawValue:))
        if let capture = object["capture"] as? [String: Any], let width = capture["width"] as? Int,
           let height = capture["height"] as? Int,
           let orientation = (capture["orientation"] as? String).flatMap(CaptureMetadata.Orientation.init(rawValue:)) {
            draft.capture = CaptureMetadata(width: width, height: height, orientation: orientation,
                                            scale: number(capture["scale"]) ?? 1,
                                            safeAreaTop: number(capture["safeAreaTop"]) ?? 0,
                                            safeAreaBottom: number(capture["safeAreaBottom"]) ?? 0,
                                            keyboardVisible: capture["keyboardVisible"] as? Bool ?? false,
                                            screenshotHiding: capture["screenshotHiding"] as? String)
        }
        draft.screenId = object["screenId"] as? String
        draft.contactEmail = object["contactEmail"] as? String
        draft.updatesChoice = object["updatesChoice"] as? Bool
        draft.projectKey = object["projectKey"] as? String
        draft.scope = object["scope"] as? String
        // Read back from disk: whose it is ("" when unknown, which matches no one).
        draft.sender = object["sender"] as? String ?? ""
        return draft
    }

    @_optimize(size)
    private static func annotation(_ value: Any) -> DrawAnnotation? {
        guard let object = value as? [String: Any],
              let kind = (object["kind"] as? String).flatMap(DrawAnnotation.Kind.init(rawValue:)),
              let color = (object["color"] as? String).flatMap(DrawAnnotation.Color.init(rawValue:)),
              let points = object["points"] as? [Any] else { return nil }
        let parsed = points.compactMap { point -> DrawPoint? in
            guard let pair = point as? [Any], pair.count == 2, let x = number(pair[0]), let y = number(pair[1]) else { return nil }
            return DrawPoint(x: x, y: y)
        }
        guard !parsed.isEmpty else { return nil }
        return DrawAnnotation(kind: kind, color: color, points: parsed)
    }

    @_optimize(size)
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}
