import Foundation

/// The kind of feedback the app user picked.
package enum FeedbackType: String, Sendable, Equatable {
    case idea
    case problem
}

/// Where the pin is, as a fraction of the screenshot's width and height from its top-left corner.
package struct DraftPin: Sendable, Equatable {
    package var x: Double
    package var y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// How the screenshot was taken (the submission's `meta.capture`).
package struct CaptureMetadata: Sendable, Equatable {
    package enum Orientation: String, Sendable { case portrait, landscape }
    package var width: Int
    package var height: Int
    package var orientation: Orientation
    package var scale: Double
    package var safeAreaTop: Double
    package var safeAreaBottom: Double
    package var keyboardVisible: Bool
    /// The hiding level the screenshot was masked at (`ScreenshotHidingValue`), sent as
    /// `meta.screenshotHiding` with the screenshot, for pintiv's product analytics only
    /// (`submission_received.screenshot_hiding`). Nil: not sent.
    package var screenshotHiding: String?

    package init(width: Int, height: Int, orientation: Orientation, scale: Double, safeAreaTop: Double,
                 safeAreaBottom: Double, keyboardVisible: Bool, screenshotHiding: String? = nil) {
        self.width = width
        self.height = height
        self.orientation = orientation
        self.scale = scale
        self.safeAreaTop = safeAreaTop
        self.safeAreaBottom = safeAreaBottom
        self.keyboardVisible = keyboardVisible
        self.screenshotHiding = screenshotHiding
    }
}

/// One piece of feedback being written: in memory only, never on disk.
package struct Draft: Sendable, Equatable {
    package let id: UUID
    /// Made with the draft; every send, retry and "Try again" of it uses it, until the draft is
    /// changed after a send (then it gets a new one, so the server never sees one key used for two
    /// different bodies).
    package var idempotencyKey: String
    package let createdAt: Date
    /// When it was last changed or closed: it lives 24 hours from then.
    package var touchedAt: Date
    package var comment: String = ""
    package var pin: DraftPin?
    /// About the whole screen rather than one spot: sent as `meta.target:
    /// screen`, never with a pin, an anchor or the drawing's pin (`pin` and `anchor` stay nil).
    package var wholeScreen = false
    /// What the pin points at (pins on: recorded at drop), sent as `meta.anchor` with the pin.
    package var anchor: PinAnchor?
    /// The drawing's marks, sent as `meta.annotations` with the screenshot only. "Hide" is
    /// never here: it is painted into `screenshot`.
    package var annotations: [DrawAnnotation] = []
    package var type: FeedbackType?
    /// The masked JPEG. Nil for a text-only draft.
    package var screenshot: Data?
    /// Up to 3 images the person attached (`image` parts), already shrunk to 2,048 px and
    /// re-encoded as JPEG without metadata. Memory only, like the screenshot.
    package var images: [Data] = []
    package var capture: CaptureMetadata?
    package var screenId: String?
    package var contactEmail: String?
    /// The person's own choice about update emails for this feedback (the Updates popover, when
    /// the app's identity covers them), sent as `meta.updates`: false (turned off), true (turned
    /// back on, which also lifts an earlier unsubscribe). Nil: they chose nothing, nothing is sent,
    /// and the server decides (on when it can reach them).
    package var updatesChoice: Bool?
    /// The project the draft was written for; it is never sent to another.
    package var projectKey: String?
    /// The project and API it was written for (`APIBase.scope(projectKey:)`); it is never sent to,
    /// or offered back on, another API. Nil for a draft made without one (tests).
    package var scope: String?
    /// Whose draft it is, as kept on disk: the outbox's one-way hash of the identified person
    /// (`OutboxIdentity.who`, `anon` without one; never a token), so a draft read back from disk is
    /// never offered to anyone else. Nil for a draft in memory only ("" when the file had none).
    package var sender: String?
    /// The `meta` as first sent under `idempotencyKey`, replayed as is on every retry and
    /// "Try again" (so a changed locale or app version can't alter it).
    package var sentMeta: SubmissionMeta?

    /// Whether the content the user can change differs.
    func sameContent(as other: Draft) -> Bool {
        comment == other.comment && pin == other.pin && wholeScreen == other.wholeScreen && anchor == other.anchor && annotations == other.annotations
            && type == other.type && screenshot == other.screenshot && images == other.images
            && capture == other.capture && screenId == other.screenId && contactEmail == other.contactEmail
            && updatesChoice == other.updatesChoice
    }
}

/// The one live draft, held in memory until it is sent, discarded or 24 hours old. A draft kept
/// when feedback closes before Send (`keep`) is also written to `file`, so it
/// survives the app being ended: `restoreKept()` reads it back. Reopening feedback while it lives
/// offers it back ("Continue your comment?").
package final class DraftStore: @unchecked Sendable {
    /// "Close keeps the draft for 24 hours."
    package static let lifetime: TimeInterval = 24 * 60 * 60

    private let lock = NSLock()
    private var draft: Draft?
    private let clock: PintivClock
    /// Where a kept draft is written; nil: memory only (tests, a process without a container).
    private let file: DraftFile?
    /// Bumped by every removal and discard (under `lock`): a disk read or save that started before
    /// one never brings the draft back after it (`reset()` during the read).
    private var epoch = 0

    package init(clock: PintivClock, file: DraftFile? = nil) {
        self.clock = clock
        self.file = file
    }

    /// The live draft, or else the one kept on disk (read now, then live in memory); nil when
    /// there's neither. Reads the disk: call it off the main thread.
    @_optimize(size)
    package func restoreKept() -> Draft? {
        if let current = live() { return current }
        lock.lock()
        let start = epoch
        lock.unlock()
        guard let loaded = file?.load() else { return nil }
        lock.lock()
        defer { lock.unlock() }
        // Another draft started meanwhile: it wins (the kept one stays on disk for later).
        if let current = liveLocked() { return current }
        // Removed or discarded (`reset()`) while it was read: it stays gone.
        guard epoch == start else { return nil }
        draft = loaded
        return loaded
    }

    /// Waits for the kept draft's queued writes. For tests.
    package func waitForFile() {
        file?.waitForWrites()
    }

    /// The live draft, or nil (an expired one is dropped here).
    package func live() -> Draft? {
        lock.lock()
        defer { lock.unlock() }
        return liveLocked()
    }

    private func liveLocked() -> Draft? {
        guard let current = draft else { return nil }
        let age = clock.now().timeIntervalSince(current.touchedAt)
        if age >= DraftStore.lifetime || age < -DraftStore.lifetime {
            draft = nil
            PintivNetLog.debug("draft expired")
            return nil
        }
        return current
    }

    /// Starts a new draft, replacing any other, with a new idempotency key.
    @discardableResult
    package func create(screenshot: Data?, capture: CaptureMetadata?, screenId: String?, projectKey: String? = nil,
                        scope: String? = nil) -> Draft {
        let now = clock.now()
        let new = Draft(id: UUID(), idempotencyKey: UUID().uuidString.lowercased(), createdAt: now, touchedAt: now,
                        screenshot: screenshot, capture: screenshot == nil ? nil : capture, screenId: screenId,
                        projectKey: projectKey, scope: scope)
        lock.lock()
        draft = new
        lock.unlock()
        return new
    }

    /// Changes the live draft (if it is still `id`) and restarts its 24 hours. Returns it.
    @discardableResult
    package func update(id: UUID, _ change: (inout Draft) -> Void) -> Draft? {
        lock.lock()
        defer { lock.unlock() }
        guard let before = liveLocked(), before.id == id else { return nil }
        var current = before
        change(&current)
        current.idempotencyKey = before.idempotencyKey
        current.sentMeta = before.sentMeta
        if before.sentMeta != nil, !current.sameContent(as: before) {
            // Changed after a send: a new submission as far as the server is concerned.
            current.idempotencyKey = UUID().uuidString.lowercased()
            current.sentMeta = nil
        }
        current.touchedAt = clock.now()
        draft = current
        return current
    }

    /// Records the meta first sent for the draft (kept for its retries). Returns the meta to send:
    /// the one already recorded, if any.
    package func recordSent(id: UUID, idempotencyKey: String, meta: SubmissionMeta) -> SubmissionMeta? {
        lock.lock()
        defer { lock.unlock() }
        guard var current = draft, current.id == id, current.idempotencyKey == idempotencyKey else { return nil }
        if let sent = current.sentMeta { return sent }
        current.sentMeta = meta
        draft = current
        return meta
    }

    /// Feedback closed with the draft kept: its 24 hours start now, and it is written to disk
    /// (in place of any draft kept before), so it survives the app being ended.
    /// `sender`: whose it is, worked out off the main thread when the file is written.
    package func keep(id: UUID, sender: @escaping @Sendable () -> String? = { nil }) {
        // The epoch first: a discard after this read is queued before the save, which then skips.
        lock.lock()
        let current = epoch
        lock.unlock()
        guard let kept = update(id: id, { _ in }) else { return }
        file?.save(kept, epoch: current, sender: sender)
    }

    /// Deletes the kept draft on disk once it is 24 hours old (queued, off the main thread).
    package func pruneExpired() {
        file?.deleteIfExpired()
    }

    /// Drops the draft if it is still `id` (sent, discarded), on disk too.
    package func remove(id: UUID) {
        lock.lock()
        if draft?.id == id { draft = nil }
        epoch += 1
        lock.unlock()
        file?.delete(id: id)
    }

    /// Drops any draft, on disk too (`reset()`, a host switch).
    package func discard() {
        lock.lock()
        draft = nil
        epoch += 1
        let current = epoch
        lock.unlock()
        file?.delete(id: nil, epoch: current)
    }

    /// Forgets the draft in memory only (the host the app sends to changed): one kept on disk stays,
    /// and is offered only on the host it was written for (`PintivNetwork.liveDraft` checks).
    @_optimize(size)
    package func forgetMemory() {
        lock.lock()
        draft = nil
        epoch += 1
        lock.unlock()
    }
}
