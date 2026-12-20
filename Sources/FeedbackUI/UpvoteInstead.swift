import FeedbackNetwork
import UIKit

// "Sounds like…": the dock's similar line offers the top match's
// Upvote. Upvote adds the person's vote to that item instead of sending their comment: the comment
// and its pin go, and "Upvoted instead. Your text wasn't sent." shows with Undo for 5 seconds
// (Undo takes the vote back and brings the comment back as it was). After the 5 seconds (or the
// toast's ×, a new pin, the overlay closing) the comment is dropped for good. Counts only:
// `upvotedInstead`, `upvotedInsteadUndone` (never the text or the item).

/// An upvote given instead of a comment, held for Undo. The vote is asked for at once; the comment
/// (its draft) stays the live one until `finish()`, so Undo brings it back as it was.
@MainActor
final class HeldUpvote {
    let model: ComposerModel
    let itemId: String
    /// The pin's spot (nil: text only), to put it back on Undo.
    let pin: CGPoint?
    /// The drawing's marks as they were, put back on Undo (nil: no drawing tools).
    var drawing: DrawingModel?
    private let client: FeaturesClient
    private let clock: PintivClock
    private var timer: Task<Void, Never>?
    private var request: Task<Void, Never>?
    /// The vote went through (the server's answer said so).
    private(set) var isUpvoted = false
    /// The vote's request is still running.
    private(set) var isAsking = false
    private(set) var isFinished = false
    private(set) var isUndone = false
    /// Finished while the vote was still being asked for: the comment is dropped only once the vote
    /// is given (a failed vote keeps it, offered back next time).
    private var dropsWhenAnswered = false {
        didSet {
            let id = model.draftId
            Self.givingUp.removeAll { $0 == id }
            if dropsWhenAnswered { Self.givingUp.append(id) }
        }
    }
    /// Drafts given up for an upvote whose answer is still awaited: never offered back meanwhile.
    /// At most one per held upvote; emptied as each answer comes (a list: it holds one or two).
    static var givingUp: [UUID] = []
    /// The 5 seconds ran out (or `finish()` was called): the comment is gone, the toast goes.
    var onFinished: (() -> Void)?
    /// The vote couldn't be given: the comment comes back (nothing was dropped).
    var onFailed: (() -> Void)?

    @_optimize(size)
    init(model: ComposerModel, itemId: String, pin: CGPoint?, client: FeaturesClient, clock: PintivClock) {
        self.model = model
        self.itemId = itemId
        self.pin = pin
        self.client = client
        self.clock = clock
    }

    /// Asks for the vote and starts the 5 seconds of Undo.
    @_optimize(size)
    func start() {
        let client = client
        let id = itemId
        isAsking = true
        // Holds itself until the answer, so the comment is dropped (or kept, on a failure) even
        // after the overlay let go of it.
        request = Task {
            let result = await client.setUpvote(feedbackId: id, on: true)
            self.answered(result)
        }
        let clock = clock
        var delay = HeldSend.delay
        #if DEBUG
        // UI tests and screenshots: `-pintivDebugUndoSeconds 15` keeps Undo up longer. Debug only.
        let debugDelay = UserDefaults.standard.double(forKey: "pintivDebugUndoSeconds")
        if debugDelay > 0 { delay = debugDelay }
        #endif
        timer = Task { [weak self] in
            do {
                try await clock.sleep(seconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.finish()
        }
    }

    @_optimize(size)
    private func answered(_ result: Result<UpvoteState, APIFailure>) {
        isAsking = false
        let upvoted: UpvoteState?
        if case .success(let state) = result, state.upvoted { upvoted = state } else { upvoted = nil }
        guard let upvoted else {
            PintivUILog.debug("upvote instead failed")
            if dropsWhenAnswered {
                // The toast went already: the comment isn't lost, it is kept for the next open.
                dropsWhenAnswered = false
                // As a close keeps it: a screenshot whose new masks are still being painted is never
                // kept without them.
                if model.isPreparingScreenshot {
                    model.services.sending.updateDraft(id: model.draftId) { draft in
                        draft.screenshot = nil
                        draft.capture = nil
                        draft.pin = nil
                        draft.anchor = nil
                    }
                }
                model.services.sending.keepDraft(id: model.draftId)
                model.invalidate()
                return
            }
            // Undone meanwhile: nothing to take back. Still held: the comment comes back.
            if !isUndone, !isFinished { onFailed?() }
            return
        }
        isUpvoted = true
        if dropsWhenAnswered {
            dropsWhenAnswered = false
            drop()
        }
        SimilarEvents.emit(.upvoted)
        // The vote was added: one light tap (none when it failed, or after Undo).
        if !isUndone { Haptics.similarUpvoted() }
        if isUndone {
            // Undo came first: the vote is taken back now.
            takeBack()
            return
        }
        model.noteUpvoteInstead(itemId, upvotes: upvoted.upvotes)
    }

    /// The comment is dropped for good (once): the 5 seconds ran out, the toast's ×, a new pin, the
    /// overlay closing.
    @_optimize(size)
    func finish() {
        guard !isFinished, !isUndone else { return }
        isFinished = true
        timer?.cancel()
        timer = nil
        // The vote isn't known yet: the comment is dropped only once it is given.
        if isAsking {
            dropsWhenAnswered = true
        } else {
            drop()
        }
        onFinished?()
        onFinished = nil
        onFailed = nil
    }

    /// The comment goes for good (its draft too).
    @_optimize(size)
    private func drop() {
        model.services.sending.removeDraft(id: model.draftId)
        model.invalidate()
    }

    /// Takes the vote back and keeps the comment, while Undo is still offered. False once the
    /// comment was dropped.
    @discardableResult
    @_optimize(size)
    func undo() -> Bool {
        guard !isFinished, !isUndone else { return false }
        isUndone = true
        timer?.cancel()
        timer = nil
        onFinished = nil
        onFailed = nil
        // A vote still being asked for is taken back once it's given (`answered`).
        if isUpvoted { takeBack() }
        model.noteUpvoteInstead(itemId, upvotes: nil)
        return true
    }

    /// Removes the vote this upvote gave. A failure stays quiet (logged in debug builds).
    @_optimize(size)
    private func takeBack() {
        let client = client
        let id = itemId
        Task {
            if case .failure = await client.setUpvote(feedbackId: id, on: false) {
                PintivUILog.debug("upvote instead: undo failed")
            }
        }
    }
}

extension FeedbackSession {
    /// The similar line's Upvote: the vote goes to that item, the comment and its pin go (held 5
    /// seconds for Undo), and the toast says so. A comment held after Send sends now.
    @_optimize(size)
    func upvoteInstead(_ model: ComposerModel, item: SimilarItem) {
        guard isOpen, let controller = overlayController, composer === model,
              let client = model.services.features else { return }
        heldSend?.commit()
        heldUpvote?.finish()
        let held = HeldUpvote(model: model, itemId: item.id, pin: phase == .screenshot ? model.pin : nil,
                              client: client, clock: model.services.clock)
        let session = generation
        held.onFinished = { [weak self, weak held] in
            guard let self, let held, self.generation == session, self.heldUpvote === held else { return }
            self.heldUpvote = nil
            self.overlayController?.hideUndoToast()
            self.overlayController?.pinsMode?.highlightPin(id: nil)
            // Text only: nothing more to point at; feedback closes.
            if case .textOnly = self.phase { self.close(.sent) }
        }
        held.onFailed = { [weak self, weak held] in
            guard let self, let held, self.generation == session, self.heldUpvote === held else { return }
            self.bringBack(held, undone: false)
        }
        heldUpvote = held
        composer = nil
        let dropped = controller.commentSent(toast: SimilarStrings.upvotedInstead, leavesPin: false)
        held.drawing = dropped.drawing
        // As the design draws it: the toast has Undo and no ×, and the item's pin (when it is on
        // this screen) shows with a halo while it is up.
        controller.undoToast?.showsClose = false
        controller.pinsMode?.highlightPin(id: item.id)
        PintivStore.shared.emit(.upvotedInstead)
        held.start()
    }

    /// Undo after "Upvoted instead" (or the vote failed): the vote is taken back and the comment
    /// comes back as it was, its pin where it was, with the keyboard.
    @_optimize(size)
    func bringBack(_ held: HeldUpvote, undone: Bool) {
        guard let controller = overlayController, composer == nil, held.undo() else { return }
        heldUpvote = nil
        controller.pinsMode?.highlightPin(id: nil)
        if undone { PintivStore.shared.emit(.upvotedInsteadUndone) }
        CommentEvents.fieldOpened()
        composer = held.model
        held.model.upvoteInsteadUndone()
        held.model.resumeSimilarAfterUndo()
        controller.commentUndone(held.model, pin: held.pin, addedPin: false, drawing: held.drawing)
    }
}
