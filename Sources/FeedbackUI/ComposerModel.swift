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
    }

    enum Screen: Equatable {
        case composer
        /// State 4b: "Get updates on this".
        case signIn
    }

    enum CloseReason: Equatable {
        /// Sent: the draft is gone.
        case sent
        /// "Close" after a failure: the draft is kept for 24 hours.
        case keptDraft
        /// The draft went away under the composer (for example `Pintiv.reset()`).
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

    private(set) var draftId: UUID
    let services: FeedbackServices

    /// Called when the composer is done: the session closes the overlay.
    var onClose: ((CloseReason) -> Void)?
    /// Called after the screenshot was removed: the overlay drops it too.
    var onScreenshotRemoved: (() -> Void)?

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
        isApplyingComment = true
        comment = String(draft.comment.prefix(Self.commentLimit))
        isApplyingComment = false
        let client = services.signIn
        Task { [weak self] in
            let signedIn = await client.hasSession()
            self?.isSignedIn = signedIn
        }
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

    /// Send (or Try again) can be tapped: a comment, no send running, the screenshot ready.
    var canSend: Bool {
        guard !trimmedComment.isEmpty, !isPreparingScreenshot, !isClosed else { return false }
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
    }

    /// From state 3 to state 4 (the comment field got focus, or text came in).
    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
    }

    /// Chooses a type chip; choosing the chosen one again clears it.
    func choose(_ newType: FeedbackType) {
        guard !isSending, stage != .success else { return }
        let chosen: FeedbackType? = type == newType ? nil : newType
        type = chosen
        services.sending.updateDraft(id: draftId) { $0.type = chosen }
        if chosen != nil { PintivStore.shared.emit(.typeChosen) }
    }

    /// The pin moved (or was placed) on the canvas.
    func setPin(_ position: CGPoint?) {
        pin = position
        // Without the JPEG yet, the pin joins the draft with it (`attachScreenshot`).
        guard screenshot != nil else { return }
        services.sending.updateDraft(id: draftId) { draft in
            draft.pin = position.map { DraftPin(x: Double($0.x), y: Double($0.y)) }
        }
    }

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
    /// was still being encoded): it joins the draft now.
    func attachScreenshot(_ attached: ComposerScreenshot, capture: CaptureMetadata?) {
        guard screenshot == nil, !hasSent else { return }
        screenshot = attached
        let data = attached.baseJPEG
        let position = pin
        services.sending.updateDraft(id: draftId) { draft in
            draft.screenshot = data
            draft.capture = capture
            draft.pin = position.map { DraftPin(x: Double($0.x), y: Double($0.y)) }
        }
    }

    /// A restored draft's screenshot, decoded after the composer opened. The draft already holds
    /// its JPEG (with the customer's masks): nothing is written back.
    func restoreScreenshot(_ restored: ComposerScreenshot) {
        guard screenshot == nil, !isClosed else { return }
        screenshot = restored
    }

    /// "No screenshot" (or the overlay lost it): like Remove, without the review's event.
    func dropScreenshot() {
        removeScreenshot(emit: false)
    }

    private func removeScreenshot(emit: Bool) {
        guard screenshot != nil else {
            pin = nil
            isExpanded = true
            return
        }
        paintTask?.cancel()
        isPreparingScreenshot = false
        screenshot = nil
        pin = nil
        isExpanded = true
        services.sending.updateDraft(id: draftId) { draft in
            draft.screenshot = nil
            draft.capture = nil
            draft.pin = nil
        }
        if emit { PintivStore.shared.emit(.screenshotRemoved) }
        PintivAccessibility.announce(PintivStrings.screenshotRemovedAnnouncement)
        onScreenshotRemoved?()
    }

    // MARK: Sign-in (state 4b)

    /// "Get updates on this": the sign-in sheet. Sending never waits on it. `codeFor` reopens its
    /// code step (the person left the app to read the email).
    func openSignIn(resumingCodeFor codeFor: String? = nil) {
        guard screen == .composer, !isSending, stage != .success, !isSignedIn else { return }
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

    // MARK: Sending (states 6 to 8)

    /// Send, or Try again after a failure: the same draft, so the same idempotency key. Taps
    /// while a send runs are ignored.
    func send() {
        guard canSend, sendTask == nil else { return }
        PintivStore.shared.emit(hasSent ? .tryAgainTapped : .sendTapped)
        hasSent = true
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
            let result = await sending.submit(draftId: id)
            self?.finishSend(result)
        }
    }

    private func finishSend(_ result: Result<String?, APIFailure>) {
        sendTask = nil
        timerTask?.cancel()
        timerTask = nil
        guard !isClosed else { return }
        switch result {
        case .success:
            stage = .success
            screen = .composer
            signIn = nil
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
        case .failure(.cancelled):
            finish(.dropped)
        case .failure:
            stage = .failure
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
        isClosed = true
        // The images go at once (a kept draft's JPEG stays in the draft, in memory).
        screenshot = nil
        timerTask?.cancel()
        timerTask = nil
        paintTask?.cancel()
        paintTask = nil
        signIn?.cancel()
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
