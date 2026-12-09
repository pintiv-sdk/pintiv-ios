import FeedbackNetwork
import SwiftUI
import UIKit

/// The screenshot in the composer: the app-masked JPEG as captured, the masks on it, and the
/// image with the customer's masks painted in (the one in the draft, so the one sent). Memory only.
struct ComposerScreenshot {
    /// The masked JPEG as captured (the app's masks are already in its pixels). Kept so the
    /// customer's masks can be undone in the review.
    var baseJPEG: Data
    /// `baseJPEG` decoded, for the review.
    var baseImage: UIImage
    /// The app's masks, normalized (0...1 of the image, top-left origin), to label them.
    var appMasks: [CGRect]
    /// The customer's masks, normalized.
    var customerMasks: [CGRect]
    /// `baseImage` with the customer's masks painted in: the thumbnail, and what is sent.
    var paintedImage: UIImage

    init(baseJPEG: Data, baseImage: UIImage, appMasks: [CGRect], customerMasks: [CGRect] = [], paintedImage: UIImage? = nil) {
        self.baseJPEG = baseJPEG
        self.baseImage = baseImage
        self.appMasks = appMasks
        self.customerMasks = customerMasks
        self.paintedImage = paintedImage ?? baseImage
    }
}

/// The composer's state (core states 3 to 8 and 4b): the comment, the type, the screenshot and
/// its review, sending, success and failure. One per feedback session; main thread only.
///
/// Every change goes to the in-memory draft at once, so a failed send, Close, or the app leaving
/// keeps what was written (for 24 hours, in memory only).
@MainActor
final class ComposerModel: ObservableObject {
    enum Stage: Equatable {
        case editing
        /// Sending; `still` after 10 seconds.
        case sending(still: Bool)
        /// The server answered `2xx`. Closes on its own after `successCloseAfter`.
        case success
        /// The send failed after its retries; the draft is kept.
        case failure
        /// A similar item was upvoted instead of sending (§5): the draft is gone. Closes on its own
        /// after `successCloseAfter`.
        case upvoted
    }

    enum Screen: Equatable {
        case composer
        /// State 4b: "Get updates on this".
        case signIn
    }

    enum CloseReason: Equatable {
        /// Sent: the draft is gone.
        case sent
        /// No connection: the report was saved on the device to send itself later (O2).
        case savedOffline
        /// "Close" after a failure: the draft is kept for 24 hours.
        case keptDraft
        /// The draft went away under the composer (for example `Pintiv.reset()`), or was dropped
        /// for an upvote on a similar item.
        case dropped
    }

    static let commentLimit = 2000
    static let stillSendingAfter: TimeInterval = 10
    static let successCloseAfter: TimeInterval = 1.5

    /// The comment (required), cut to `commentLimit` characters.
    @Published var comment: String = "" {
        didSet { commentDidChange() }
    }
    @Published private(set) var type: FeedbackType?
    @Published private(set) var stage: Stage = .editing
    @Published private(set) var screen: Screen = .composer
    @Published private(set) var screenshot: ComposerScreenshot?
    /// The pin, normalized, when there is a screenshot.
    @Published private(set) var pin: CGPoint?
    /// State 4 (the whole composer) rather than state 3 (title, comment and Send).
    @Published private(set) var isExpanded: Bool
    @Published private(set) var isSignedIn = false
    /// True while the customer's masks are painted into the JPEG: Send waits for it.
    @Published private(set) var isPreparingScreenshot = false
    @Published private(set) var signIn: SignInModel?
    /// Pins are on for this session. Set by the session.
    @Published var pinsOn = false
    /// The sheet is lowered to its bar (frame 8) so the pin can be moved; everything written and
    /// chosen stays as it was.
    @Published private(set) var isLowered = false
    /// The pin was moved during this lowering (`pinMovedBeforeSend` is counted once per lowering).
    private var pinMovedWhileLowered = false
    /// What the pin points at (pins on), sent as `meta.anchor` with the pin.
    private(set) var anchor: PinAnchor?
    /// Similar feedback on this screen (feature `similar`), at most 3; empty: no card.
    @Published private(set) var similarItems: [SimilarItem] = []
    /// The similar item whose upvote is being sent.
    @Published private(set) var upvotingId: String?
    /// "Powered by pintiv" shows at the bottom of the comment sheet (`branding.poweredBy`).
    let showsPoweredBy: Bool
    /// The config's statuses, for the similar items' status names.
    private let statuses: [PinStatus]
    private var similar: SimilarLookup?
    private var upvoteTask: Task<Void, Never>?

    private(set) var draftId: UUID
    let services: FeedbackServices

    /// Called when the composer is done: the session closes the overlay.
    var onClose: ((CloseReason) -> Void)?
    /// Called after the screenshot was removed: the overlay drops it too.
    var onScreenshotRemoved: (() -> Void)?

    /// The drawing's hidden areas (pin mode's "hide"), among `customerMasks` once the screenshot is
    /// here: painted into the JPEG the same way as the review's masks.
    private(set) var drawingMasks: [CGRect] = []

    private var sendTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var paintTask: Task<Void, Never>?
    private var hasSent = false
    private var isClosed = false
    private var isApplyingComment = false
    private var closeWhenPainted = false

    /// - Parameters:
    ///   - draft: the draft this composer writes to (new, or restored).
    ///   - expanded: start in state 4 (text-only and restored drafts do).
    init(services: FeedbackServices, draft: Draft, screenshot: ComposerScreenshot?, expanded: Bool) {
        self.services = services
        self.draftId = draft.id
        self.screenshot = screenshot
        self.isExpanded = expanded
        self.type = draft.type
        if let pin = draft.pin { self.pin = CGPoint(x: pin.x, y: pin.y) }
        // The config is read from memory; nil features: every feature off, the footer shown.
        let setup = services.features?.featuresSetup()
        showsPoweredBy = PoweredBy.isShown(setup)
        statuses = setup?.statuses ?? []
        isApplyingComment = true
        comment = String(draft.comment.prefix(Self.commentLimit))
        isApplyingComment = false
        similar = SimilarLookup.make(features: services.features, setup: setup, screen: draft.screenId,
                                     clock: services.clock)
        similar?.onItems = { [weak self] items in self?.similarItems = items }
        similar?.textChanged(comment)
        let client = services.signIn
        Task { [weak self] in
            let signedIn = await client.hasSession()
            self?.isSignedIn = signedIn
        }
        // O1: the path is watched while the sheet shows (the note above Send).
        PintivReachability.shared.start("composer")
    }

    var hasScreenshot: Bool { screenshot != nil }

    /// The composer's footer: about the screenshot when there is one, about the feedback when
    /// it's text-only (opened without one, or the screenshot was removed).
    var footer: String { PintivStrings.footer(hasScreenshot: hasScreenshot) }

    var trimmedComment: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isSending: Bool {
        if case .sending = stage { return true }
        return false
    }

    /// Done: sent, or a similar item was upvoted instead. Only the closing confirmation shows.
    var isFinished: Bool { stage == .success || stage == .upvoted }

    /// An upvote is being sent (it may already have reached the server) or was added: the draft
    /// is never kept, so it can't be sent later.
    var isUpvotingOrUpvoted: Bool { upvotingId != nil || stage == .upvoted }

    /// Send (or Try again) can be tapped: a comment, no send running, the screenshot ready.
    var canSend: Bool {
        guard !trimmedComment.isEmpty, !isPreparingScreenshot, !isClosed, upvotingId == nil else { return false }
        return stage == .editing || stage == .failure
    }

    // MARK: Editing

    private func commentDidChange() {
        if comment.count > Self.commentLimit {
            comment = String(comment.prefix(Self.commentLimit))
            return
        }
        guard !isApplyingComment else { return }
        let text = comment
        services.sending.updateDraft(id: draftId) { $0.comment = text }
        if !text.isEmpty { expand() }
        similar?.textChanged(text)
    }

    /// From state 3 to state 4 (the comment field got focus, or text came in).
    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
    }

    /// Chooses a type chip; choosing the chosen one again clears it.
    func choose(_ newType: FeedbackType) {
        guard !isSending, !isFinished else { return }
        let chosen: FeedbackType? = type == newType ? nil : newType
        type = chosen
        services.sending.updateDraft(id: draftId) { $0.type = chosen }
        if chosen != nil { PintivStore.shared.emit(.typeChosen) }
    }

    /// The pin moved (or was placed) on the canvas. Removing it drops its anchor too.
    func setPin(_ position: CGPoint?) {
        pin = position
        if position == nil { anchor = nil }
        // Without the JPEG yet, the pin joins the draft with it (`attachScreenshot`).
        guard screenshot != nil else { return }
        services.sending.updateDraft(id: draftId) { draft in
            draft.pin = position.map { DraftPin(x: Double($0.x), y: Double($0.y)) }
            if position == nil { draft.anchor = nil }
        }
    }

    /// What the pin points at (pins on: captured at drop and at each move's end); nil clears it.
    func setAnchor(_ newAnchor: PinAnchor?) {
        anchor = pin == nil ? nil : newAnchor
        let value = anchor
        // Without the JPEG yet, it joins the draft with the pin (`attachScreenshot`).
        guard screenshot != nil else { return }
        services.sending.updateDraft(id: draftId) { $0.anchor = value }
    }

    // MARK: Lowering (frame 8)

    /// The sheet can be lowered to its bar: there is a screenshot to move the pin on, and the
    /// feedback is still being written (not sending, failed, done or signing in).
    var canLower: Bool {
        hasScreenshot && stage == .editing && screen == .composer && !isClosed && upvotingId == nil
            && !isPreparingScreenshot
    }

    /// Lowers the sheet to its bar. The comment, the type, the screenshot, the drawing and the
    /// sign-in are kept as they are. False when it can't be lowered now.
    @discardableResult
    func lower() -> Bool {
        guard !isLowered, canLower else { return false }
        isLowered = true
        pinMovedWhileLowered = false
        ComposerSheetEvents.emit(.lowered)
        return true
    }

    /// Back to the full sheet (Continue, a tap on the bar, or a drag up), as it was.
    @discardableResult
    func restore() -> Bool {
        guard isLowered else { return false }
        isLowered = false
        if !isClosed { ComposerSheetEvents.emit(.restored) }
        return true
    }

    /// The pin moved while the sheet was lowered: counted once per lowering.
    func pinMovedBeforeSend() {
        guard isLowered, !pinMovedWhileLowered else { return }
        pinMovedWhileLowered = true
        ComposerSheetEvents.emit(.pinMovedBeforeSend)
    }

    /// The one line the lowered bar shows.
    var loweredPreview: String { ComposerSheetStrings.preview(comment) }

    // MARK: Review (state 5)

    func reviewOpened() {
        PintivStore.shared.emit(.reviewOpened)
    }

    /// The review's Done: the customer's masks are painted into the JPEG (off the main thread),
    /// which then replaces the draft's screenshot. Send waits until it is done.
    func applyReview(customerMasks: [CGRect], completion: (() -> Void)? = nil) {
        guard var current = screenshot else {
            completion?()
            return
        }
        let masks = CustomerMaskPainter.capped(customerMasks)
        guard masks != current.customerMasks else {
            completion?()
            return
        }
        isPreparingScreenshot = true
        paintTask?.cancel()
        let base = current.baseJPEG
        paintTask = Task { [weak self] in
            let painted = await CustomerMaskPainter.paint(jpeg: base, masks: masks)
            guard let self, !Task.isCancelled else { return }
            defer {
                self.isPreparingScreenshot = false
                completion?()
                if self.closeWhenPainted {
                    self.closeWhenPainted = false
                    self.closeKeepingDraft()
                }
            }
            guard self.screenshot != nil, let painted else {
                // Painting failed: never send an image without the customer's masks. Drop it.
                PintivUILog.debug("customer masks could not be painted; screenshot dropped")
                self.removeScreenshot(emit: false)
                return
            }
            current.customerMasks = masks
            current.paintedImage = UIImage(cgImage: painted.image)
            self.screenshot = current
            let data = painted.jpeg
            self.services.sending.updateDraft(id: self.draftId) { $0.screenshot = data }
        }
    }

    /// One area was hidden in the review (counted once per area).
    func areaHidden() {
        PintivStore.shared.emit(.areaHidden)
    }

    /// "Remove screenshot": the draft goes on without it (and without the pin).
    func removeScreenshot() {
        removeScreenshot(emit: true)
    }

    /// The masked JPEG finished encoding after the composer opened (the pin was placed while it
    /// was still being encoded): it joins the draft now. With hidden areas from the drawing, the
    /// draft gets it only once they are painted in (Send waits for it meanwhile).
    func attachScreenshot(_ attached: ComposerScreenshot, capture: CaptureMetadata?) {
        guard screenshot == nil, !hasSent else { return }
        screenshot = attached
        let masks = drawingMasks
        let data: Data? = masks.isEmpty ? attached.baseJPEG : nil
        let position = pin
        let anchor = position == nil ? nil : self.anchor
        services.sending.updateDraft(id: draftId) { draft in
            draft.screenshot = data
            draft.capture = capture
            draft.pin = position.map { DraftPin(x: Double($0.x), y: Double($0.y)) }
            draft.anchor = anchor
        }
        if !masks.isEmpty { applyReview(customerMasks: masks) }
    }

    // MARK: Drawing (pin mode's tools)

    /// The drawing's marks and hidden areas, at Next (or when a pin is dropped after drawing).
    /// The marks go on the draft (sent as `meta.annotations` with the screenshot only); the hidden
    /// areas are painted black into the JPEG off the main thread, with the review's masks, and
    /// never sent as anything else. Without the screenshot yet, they are painted when it comes.
    func setDrawing(_ output: DrawingOutput) {
        guard !isClosed, !isSending, !isFinished else { return }
        let annotations = Array(output.annotations.prefix(DrawingModel.maxMarks))
        services.sending.updateDraft(id: draftId) { $0.annotations = annotations }
        let hides = CustomerMaskPainter.capped(output.hideRects)
        guard let current = screenshot else {
            drawingMasks = hides
            return
        }
        // The review's own masks stay; the drawing's are replaced by its current ones (first, so
        // the cap never drops one).
        let previous = drawingMasks
        let reviewOnly = current.customerMasks.filter { !previous.contains($0) }
        drawingMasks = hides
        applyReview(customerMasks: hides + reviewOnly)
    }

    /// A restored draft's screenshot, decoded after the composer opened. The draft already holds
    /// its JPEG (with the customer's masks): nothing is written back.
    func restoreScreenshot(_ restored: ComposerScreenshot) {
        guard screenshot == nil, !isClosed else { return }
        screenshot = restored
    }

    /// The comment sheet's "Remove" under the thumbnail (every mode, frame 6b): the feedback goes on without
    /// the screenshot. Emits pins' `screenshotRemoved` instead of the review's, so the public
    /// `screenshotRemoved` is sent once.
    func removeScreenshotFromComposer() {
        guard screenshot != nil, !isSending, !isFinished, !isClosed else { return }
        removeScreenshot(emit: false)
        PinsEventLog.emit(.screenshotRemoved)
    }

    /// "No screenshot" (or the overlay lost it): like Remove, without the review's event.
    func dropScreenshot() {
        removeScreenshot(emit: false)
    }

    private func removeScreenshot(emit: Bool) {
        // Without the screenshot there is no pin to move: the full sheet comes back.
        isLowered = false
        guard screenshot != nil else {
            pin = nil
            anchor = nil
            drawingMasks = []
            isExpanded = true
            return
        }
        paintTask?.cancel()
        isPreparingScreenshot = false
        screenshot = nil
        pin = nil
        anchor = nil
        drawingMasks = []
        isExpanded = true
        services.sending.updateDraft(id: draftId) { draft in
            draft.screenshot = nil
            draft.capture = nil
            draft.pin = nil
            draft.anchor = nil
            draft.annotations = []
        }
        if emit { PintivStore.shared.emit(.screenshotRemoved) }
        PintivAccessibility.announce(PintivStrings.screenshotRemovedAnnouncement)
        onScreenshotRemoved?()
    }

    // MARK: Sign-in (state 4b)

    /// "Get updates on this": the sign-in sheet. Sending never waits on it. `codeFor` reopens its
    /// code step (the person left the app to read the email).
    func openSignIn(resumingCodeFor codeFor: String? = nil) {
        guard screen == .composer, !isSending, !isFinished, !isSignedIn else { return }
        let model = SignInModel(client: services.signIn) { [weak self] signedIn in
            self?.finishSignIn(signedIn: signedIn)
        }
        if let codeFor { model.resumeCode(for: codeFor) }
        signIn = model
        screen = .signIn
        PintivStore.shared.emit(.signInShown)
    }

    func finishSignIn(signedIn: Bool) {
        guard screen == .signIn else { return }
        screen = .composer
        signIn = nil
        if signedIn {
            isSignedIn = true
            PintivAccessibility.announce(PintivStrings.signedInAnnouncement)
        } else {
            PintivStore.shared.emit(.signInSkipped)
            // "Not now" during a verify may come after the server already signed the person in.
            let client = services.signIn
            Task { [weak self] in
                let signedIn = await client.hasSession()
                guard let self, signedIn, !self.isClosed else { return }
                self.isSignedIn = true
            }
        }
    }

    // MARK: Similar feedback (§5)

    /// `Pintiv.configure` with another project key (on the same host): another project's similar
    /// items leave the card at once, not only on the next keystroke or tap.
    func dropSimilarIfProjectChanged() {
        _ = similar?.isStillInScope()
    }

    /// The status name of a similar item, from the config's statuses; nil without one.
    func statusName(of item: SimilarItem) -> String? {
        guard let id = item.statusId else { return nil }
        return statuses.first { $0.id == id }?.name
    }

    /// A similar item's upvote: adds the person's vote (`PUT …/upvote`) instead of sending. On
    /// success the draft is dropped, as Cancel would, "Upvoted" shows, and the sheet closes. A
    /// failure stays quiet and the sheet stays open. Send still sends if tapped instead.
    func upvoteSimilar(_ id: String) {
        guard let client = services.features, upvotingId == nil, stage == .editing, sendTask == nil, !isClosed,
              similarItems.contains(where: { $0.id == id }), similar?.isStillInScope() == true else { return }
        upvotingId = id
        upvoteTask = Task { [weak self] in
            let result = await client.setUpvote(feedbackId: id, on: true)
            guard !Task.isCancelled else { return }
            self?.finishUpvote(result)
        }
    }

    private func finishUpvote(_ result: Result<UpvoteState, APIFailure>) {
        upvoteTask = nil
        upvotingId = nil
        guard !isClosed, stage == .editing, sendTask == nil else { return }
        guard case .success = result else {
            PintivUILog.debug("similar upvote failed")
            return
        }
        similar?.stop()
        services.sending.removeDraft(id: draftId)
        stage = .upvoted
        screen = .composer
        signIn = nil
        SimilarEvents.emit(.upvoted)
        Haptics.similarUpvoted()
        PintivAccessibility.announce(SimilarStrings.upvotedAnnouncement)
        let clock = services.clock
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            do {
                try await clock.sleep(seconds: Self.successCloseAfter)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.finish(.dropped)
        }
    }

    // MARK: Sending (states 6 to 8)

    /// Send, or Try again after a failure: the same draft, so the same idempotency key. Taps
    /// while a send runs are ignored.
    func send() {
        guard canSend, sendTask == nil else { return }
        PintivStore.shared.emit(hasSent ? .tryAgainTapped : .sendTapped)
        hasSent = true
        // Sent: the list can't be acted on any more (the card shows only while editing), so the
        // draft text is not asked about again and no list is counted.
        similar?.stop()
        stage = .sending(still: false)
        PintivAccessibility.announce(PintivStrings.sending)
        let id = draftId
        let clock = services.clock
        let sending = services.sending
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            do {
                try await clock.sleep(seconds: Self.stillSendingAfter)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.stage == .sending(still: false) else { return }
            self.stage = .sending(still: true)
            PintivAccessibility.announce(PintivStrings.stillSending)
        }
        sendTask = Task { [weak self] in
            let result = await sending.submitOrSave(draftId: id)
            self?.finishSend(result)
        }
    }

    private func finishSend(_ result: SubmitOutcome) {
        sendTask = nil
        timerTask?.cancel()
        timerTask = nil
        guard !isClosed else { return }
        switch result {
        case .saved:
            // O2: the sheet closes as it does when sent, and the pill says it was saved.
            stage = .success
            Haptics.feedbackSent()
            finish(.savedOffline)
        case .sent:
            stage = .success
            screen = .composer
            signIn = nil
            Haptics.feedbackSent()
            PintivAccessibility.announce("\(PintivStrings.successTitle) \(PintivStrings.successBody)")
            let clock = services.clock
            timerTask = Task { [weak self] in
                do {
                    try await clock.sleep(seconds: Self.successCloseAfter)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.finish(.sent)
            }
        case .failed(.cancelled):
            finish(.dropped)
        case .failed:
            stage = .failure
            Haptics.sendFailed()
            PintivAccessibility.announce(PintivStrings.failure)
        }
    }

    /// "Close" after a failure: the draft is kept for 24 hours (memory only). While the review's
    /// masks are still being painted, it waits for them (a kept draft never lacks one).
    func closeKeepingDraft() {
        guard !isSending, !isClosed else { return }
        if isPreparingScreenshot {
            closeWhenPainted = true
            return
        }
        services.sending.keepDraft(id: draftId)
        finish(.keptDraft)
    }

    private func finish(_ reason: CloseReason) {
        guard !isClosed else { return }
        onClose?(reason)
    }

    /// The session closed (any way): timers stop and late results are dropped. A send already
    /// running carries on in the network layer (it can't be taken back), but nothing is shown.
    func invalidate() {
        if !isClosed { PintivReachability.shared.stop("composer") }
        isClosed = true
        isLowered = false
        // The images go at once (a kept draft's JPEG stays in the draft, in memory).
        screenshot = nil
        timerTask?.cancel()
        timerTask = nil
        paintTask?.cancel()
        paintTask = nil
        signIn?.cancel()
        similar?.stop()
        upvoteTask?.cancel()
        upvoteTask = nil
    }
}

/// VoiceOver announcements.
@MainActor
enum PintivAccessibility {
    /// Test hook: every announcement, in order.
    static var announcementsForTests: [String]?

    static func announce(_ text: String) {
        announcementsForTests?.append(text)
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}
