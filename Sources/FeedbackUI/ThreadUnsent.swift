import FeedbackNetwork
import UIKit

/// What the person wrote in a thread and the server doesn't have yet, per item: the reply's text
/// and images (with the `Idempotency-Key` made at its first Send), an edit's text, and whether
/// the last reply, edit or delete failed. A thread that closes (a tap outside, the stepper,
/// another pin, a swipe, leaving the app) keeps it here, and the item's thread shows it again
/// when it reopens. Memory only.
///
/// What was only typed goes when feedback closes. What was sent and not confirmed (in flight, or
/// failed) stays until the server has it, or until `dropAll()` (a reset, a host or project switch,
/// pintiv turned off): it is never another person's. A failure that comes after its thread closed
/// is said at the bottom of the screen, in pintiv's notice or pill (`notice`).
@MainActor
final class ThreadUnsent {
    static let shared = ThreadUnsent()

    struct Entry: Equatable {
        var replyText = ""
        var replyImages: [Data] = []
        /// The reply's `Idempotency-Key` and the text and images it was made for: a retry of the
        /// same words sends it again; other words get a new one.
        var replyKey: String?
        var replyKeyText = ""
        var replyKeyImages: [Data] = []
        var replyFailed = false
        /// The reply's send is on its way (a thread reopened meanwhile shows it sending).
        var replySending = false
        /// The editor's text while it is open (nil: not editing).
        var editText: String?
        var editFailed = false
        /// The person's own reply whose last delete failed.
        var failedReplyDelete: String?
        /// The last delete of the feedback itself failed.
        var feedbackDeleteFailed = false
        /// Sends whose answer hasn't come (a reply, a save, a delete).
        var inFlight = 0
        /// The last change's order, so the oldest go first past the caps.
        var touched = 0

        /// A send was started and the server hasn't confirmed it: kept past feedback's close.
        var awaitsServer: Bool { inFlight > 0 || replyFailed || editFailed || failedReplyDelete != nil || feedbackDeleteFailed }

        var isEmpty: Bool {
            replyText.isEmpty && replyImages.isEmpty && editText == nil && !awaitsServer
        }

        /// The images kept, each once (the key's are the field's after a Send).
        var imageBytes: Int {
            let field = replyImages.reduce(0) { $0 + $1.count }
            return replyKeyImages == replyImages ? field : field + replyKeyImages.reduce(0) { $0 + $1.count }
        }
    }

    /// What a failure after its thread closed was.
    enum Failure: Equatable {
        case reply
        case edit
        case editClosed
        case delete
        case deleteClosed
    }

    /// The most items kept (the oldest go first).
    static let maxEntries = 20
    /// The most image bytes kept across items (three of the largest replies' images): past it, the
    /// oldest items' images go first (their text stays).
    static let maxImageBytes = 3 * PinThread.maxImages * 2_097_152

    private(set) var entries: [String: Entry] = [:]
    /// Bumped by `dropAll()`: an answer to a send started before it changes nothing here.
    private(set) var generation = 0
    private var clock = 0

    /// Shows a failure after its thread closed (tests replace it).
    var notice: (Failure) -> Void = ThreadUnsent.showNotice

    /// The replies the notice on show says weren't sent (their keys, oldest first): one opens its
    /// thread, several My feedback. A failure while it shows joins it; a later one starts again.
    private(set) var noticeKeys: [String] = []
    /// Those of `noticeKeys` that are the person's own feedback (My feedback lists them).
    private(set) var ownNoticeKeys: Set<String> = []
    private var noticeAt: TimeInterval?
    /// The clock for the notice's window (tests replace it).
    var now: () -> TimeInterval = { CACurrentMediaTime() }
    /// How long the notice stays: longer with VoiceOver on (tests replace it).
    var noticeWindow: () -> TimeInterval = {
        UIAccessibility.isVoiceOverRunning ? NotSentNotice.voiceOverDuration : NotSentNotice.duration
    }

    /// A reply under `key` failed after its thread closed: the notice says it (with the others
    /// still on show). `own`: the thread is the person's own feedback.
    @_optimize(size)
    func replyFailedUnseen(_ key: String, own: Bool) {
        let time = now()
        if let noticeAt, time - noticeAt >= 0, time - noticeAt <= noticeWindow() {
            noticeKeys.removeAll { $0 == key }
            noticeKeys.append(key)
            noticeKeys = Array(noticeKeys.suffix(Self.maxEntries))
        } else {
            noticeKeys = [key]
            ownNoticeKeys = []
        }
        if own { ownNoticeKeys.insert(key) } else { ownNoticeKeys.remove(key) }
        // Only keys the notice still holds (the oldest go past its cap).
        if ownNoticeKeys.count >= noticeKeys.count { ownNoticeKeys = ownNoticeKeys.filter { noticeKeys.contains($0) } }
        noticeAt = time
    }

    /// The thread on show for an item while a reply sent from an earlier card of it is on its way:
    /// told how it ended (the reply, or nil for a failure), so it never shows the words as unsent.
    private struct Watcher {
        weak var owner: AnyObject?
        let ended: (PinReply?) -> Void
    }
    private var watchers: [String: Watcher] = [:]

    /// `owner` shows `key`'s thread now: it hears how a reply sent from another card ends.
    @_optimize(size)
    func watchReply(_ key: String, owner: AnyObject, _ ended: @escaping (PinReply?) -> Void) {
        watchers = watchers.filter { $0.value.owner != nil }
        watchers[key] = Watcher(owner: owner, ended: ended)
    }

    /// A reply of `key`'s sent from `sender` ended: the thread on show now (another card) hears it.
    @_optimize(size)
    func replyEnded(_ key: String, from sender: AnyObject, reply: PinReply?) {
        guard let watcher = watchers[key], let owner = watcher.owner, owner !== sender else { return }
        watcher.ended(reply)
    }

    /// The key of a feedback item's thread, and of a review pin's.
    nonisolated static func feedbackKey(_ id: String) -> String { "f:" + id }
    nonisolated static func reviewPinKey(_ id: String) -> String { "r:" + id }

    func entry(_ key: String) -> Entry? { entries[key] }

    /// Changes `key`'s entry (made if missing); an empty one goes.
    @_optimize(size)
    func update(_ key: String, _ change: (inout Entry) -> Void) {
        var entry = entries[key] ?? Entry()
        change(&entry)
        clock &+= 1
        entry.touched = clock
        if entry.isEmpty {
            entries[key] = nil
        } else {
            entries[key] = entry
            enforceCaps()
        }
    }

    /// A send started before `dropAll()` changes nothing: `generation` is the one it started in.
    @_optimize(size)
    func update(_ key: String, ifGeneration started: Int, _ change: (inout Entry) -> Void) {
        guard started == generation else { return }
        update(key, change)
    }

    /// Feedback closed: what was only typed goes; what waits for the server stays.
    @_optimize(size)
    func feedbackClosed() {
        entries = entries.filter { $0.value.awaitsServer }
    }

    /// A reset, a host or project switch, pintiv turned off: everything goes, and answers to sends
    /// started before change nothing.
    @_optimize(size)
    func dropAll() {
        entries = [:]
        watchers = [:]
        noticeKeys = []
        ownNoticeKeys = []
        noticeAt = nil
        // The notice of the last person's replies goes with them.
        OutboxPillPresenter.shared.hideNotSent()
        generation &+= 1
    }

    /// Whether a failure is one the person is told of: not a reset or a switch cutting it short,
    /// nor the feature turned off (pin mode steps back quietly then).
    nonisolated static func isTold(_ failure: APIFailure) -> Bool {
        failure != .cancelled && failure != .featureOff
    }

    /// The reply's key for `text` and `images`: the one made for the same words (a retry), else a
    /// new one, kept with them.
    @_optimize(size)
    func replyKey(_ key: String, text: String, images: [Data]) -> String {
        if let entry = entries[key], let made = entry.replyKey, entry.replyKeyText == text,
           entry.replyKeyImages == images {
            return made
        }
        let made = APIRequests.newIdempotencyKey()
        update(key) {
            $0.replyKey = made
            $0.replyKeyText = text
            $0.replyKeyImages = images
        }
        return made
    }

    @_optimize(size)
    private func enforceCaps() {
        if entries.count > Self.maxEntries {
            // Only typed first, then the oldest.
            let order = entries.sorted { a, b in
                a.value.awaitsServer == b.value.awaitsServer ? a.value.touched < b.value.touched : !a.value.awaitsServer
            }
            for (key, _) in order.prefix(entries.count - Self.maxEntries) { entries[key] = nil }
        }
        var bytes = entries.values.reduce(0) { $0 + $1.imageBytes }
        guard bytes > Self.maxImageBytes else { return }
        // Only typed first, then (the last resort) those waiting for the server; the oldest first.
        let order = entries.sorted { a, b in
            a.value.awaitsServer == b.value.awaitsServer ? a.value.touched < b.value.touched : !a.value.awaitsServer
        }
        for (key, entry) in order where bytes > Self.maxImageBytes {
            guard entry.imageBytes > 0 else { continue }
            bytes -= entry.imageBytes
            entries[key]?.replyImages = []
            entries[key]?.replyKeyImages = []
            // Other images than the key was made for: the next send makes a new key.
            entries[key]?.replyKey = nil
            if entries[key]?.isEmpty == true { entries[key] = nil }
        }
    }

    /// The words, the same with feedback open (the notice at the bottom) or closed (the pill): the
    /// words stay in the item's thread, to send again when it reopens.
    @_optimize(size)
    static func text(_ failure: Failure, feedbackOpen: Bool) -> String {
        switch failure {
        case .reply: return PinsStrings.replyNotSentKept
        case .edit: return OwnFeedbackStrings.editNotSavedKept
        case .editClosed: return OwnFeedbackStrings.editClosed
        case .delete: return OwnFeedbackStrings.deleteFailedOpenIt
        case .deleteClosed: return OwnFeedbackStrings.replyEditClosed
        }
    }

    /// In feedback: the notice at the bottom (only announced while a newer comment's Undo shows).
    /// Feedback closed: the pill over the app. Nothing while pintiv is off, or while the app holds
    /// pintiv's prompts with feedback closed (the words stay for the thread).
    @_optimize(size)
    static func showNotice(_ failure: Failure) {
        guard PintivStore.shared.read(\.isEnabled) else { return }
        let session = FeedbackSession.shared
        if failure == .reply, showReplyNotice() { return }
        if session.isOpen, let overlay = session.overlayController {
            PintivUILog.debug("thread: a send failed after its thread closed; said in feedback")
            Haptics.sendFailed()
            overlay.showNoticeToast(text(failure, feedbackOpen: true))
            return
        }
        guard !PintivStore.shared.read(\.holdsPrompts) else { return }
        PintivUILog.debug("thread: a send failed after feedback closed; said in the pill")
        Haptics.sendFailed()
        OutboxPillPresenter.shared.show(.threadNotSent(text(failure, feedbackOpen: false)))
    }
}

extension ThreadUnsent {
    /// A reply that failed after its thread closed: the notice with Open, at the bottom over the app
    /// or over pin mode ("2 replies weren't sent. …" for several). False when it isn't shown here (a
    /// newer comment's Undo shows: only announced, as before; or the app holds pintiv's prompts).
    @_optimize(size)
    static func showReplyNotice() -> Bool {
        let session = FeedbackSession.shared
        let keys = shared.noticeKeys
        let text = PinsStrings.repliesNotSentKept(keys.count)
        if session.isOpen {
            // A newer comment's Undo is on show: the notice is only announced.
            if let overlay = session.overlayController, overlay.showsUndoChip {
                PintivUILog.debug("thread: a reply failed after its thread closed; announced in feedback")
                Haptics.sendFailed()
                PintivAccessibility.announce(text)
                return true
            }
        } else if PintivStore.shared.read(\.holdsPrompts) {
            return true
        }
        PintivUILog.debug("thread: a reply failed after its thread closed; said in the notice")
        Haptics.sendFailed()
        let own = shared.ownNoticeKeys
        let opens = canOpen(keys, own: own)
        // Open belongs to this person's notice: after a reset or a switch it does nothing.
        let started = shared.generation
        OutboxPillPresenter.shared.showNotSent(text, many: keys.count > 1, onOpen: opens ? {
            guard shared.generation == started else {
                OutboxPillPresenter.shared.hideNotSent()
                return
            }
            // Open never leads nowhere: when it can't open anything now (the pin left the screen
            // and the thread isn't the person's own, or My feedback can't show), the notice stays
            // and its Open goes. Nothing is counted.
            if !open(keys, own: own) { OutboxPillPresenter.shared.dropNotSentOpen() }
        } : nil)
        return true
    }

    /// Pin mode ended (feedback closed, or text only or pins turned off inside it) while the notice
    /// shows: Open goes when it can no longer open anything (a reply on someone else's pin keeps no Open once pin mode is closed).
    @_optimize(size)
    static func refreshNoticeOpen() {
        guard OutboxPillPresenter.shared.notSentOffersOpen, !canOpen(shared.noticeKeys, own: shared.ownNoticeKeys) else {
            return
        }
        OutboxPillPresenter.shared.dropNotSentOpen()
    }

    /// Whether Open can do something for `keys`: the one thread's pin is on this screen in pin
    /// mode, or My feedback can show it (the person's own feedback: My feedback lists nobody
    /// else's), or, for several, My feedback can show the list with at least one of them.
    @_optimize(size)
    static func canOpen(_ keys: [String], own: Set<String>) -> Bool {
        if keys.count == 1, let key = keys.first, FeedbackSession.shared.isOpen,
           FeedbackSession.shared.overlayController?.pinsMode?.hasKeptThreadPin(key) == true {
            return true
        }
        guard keys.contains(where: own.contains) else { return false }
        return EntryCoordinator.shared.canOpenMyFeedback
    }

    /// Open: the one thread in place when its pin is on this screen in pin mode; else My feedback,
    /// at that feedback's thread (the person's own), or its list for several. Only once something
    /// opened is the tap counted and the notice taken down; false when nothing could open.
    @_optimize(size)
    @discardableResult
    static func open(_ keys: [String], own: Set<String>) -> Bool {
        var opened = false
        if keys.count == 1, let key = keys.first {
            if FeedbackSession.shared.isOpen,
               FeedbackSession.shared.overlayController?.pinsMode?.openKeptThread(key) == true {
                opened = true
            } else if own.contains(key), key.hasPrefix("f:") {
                opened = openInMyFeedback(String(key.dropFirst(2)))
            }
        } else if keys.contains(where: own.contains) {
            opened = openInMyFeedback(nil)
        }
        guard opened else { return false }
        PintivStore.shared.emit(.replyNotSentOpenTapped)
        OutboxPillPresenter.shared.hide()
        return true
    }

    /// My feedback, at `threadId` (tests replace it); false when it can't show now.
    static var openInMyFeedback: (_ threadId: String?) -> Bool = { EntryCoordinator.shared.openMyFeedback(threadId: $0) }
}

extension Result where Failure == APIFailure {
    /// The failure, or nil for a success.
    var failureValue: APIFailure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }

    /// The value, or nil for a failure.
    var successValue: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
}
