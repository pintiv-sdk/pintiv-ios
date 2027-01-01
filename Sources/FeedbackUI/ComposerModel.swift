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

/// The screenshot as it was when What's sent turned it off: the masked JPEG the draft held (its
/// masks painted in) and what went with it. Memory only, while the composer lives.
struct TurnedOffScreenshot {
    var screenshot: ComposerScreenshot
    var jpeg: Data
    var capture: CaptureMetadata?
    var annotations: [DrawAnnotation]
    var drawingMasks: [CGRect]
}

/// The composer's state: the comment, the type, the screenshot and its review, and sign-in. One
/// per feedback session; main thread only.
///
/// The comment is written in the dock on the keyboard: one line that grows, Send inside, type
/// under ⋯. Send hands the draft to the session, which holds it 5 seconds for Undo.
///
/// Similar feedback (as on the web): one line above the field with the top match and its upvote,
/// once there's a match, from 3 words. Its Upvote takes the place of the comment (with Undo). The draft text is asked about only while the line
/// can show (editing in the dock); Send pauses the lookup and Undo resumes it.
///
/// Every change goes to the in-memory draft at once, so a failed send or the app leaving keeps
/// what was written (for 24 hours, in memory only).
@MainActor
final class ComposerModel: ObservableObject {
    enum Screen: Equatable {
        case composer
        /// "Get updates on this": sign-in.
        case signIn
    }

    static let commentLimit = 2000

    /// The comment (required), cut to `commentLimit` characters.
    @Published var comment: String = "" {
        didSet { commentDidChange() }
    }
    @Published private(set) var type: FeedbackType?
    @Published private(set) var screen: Screen = .composer
    @Published private(set) var screenshot: ComposerScreenshot? {
        didSet { if screenshot != nil, !canHaveScreenshot { canHaveScreenshot = true } }
    }
    /// The pin, normalized, when there is a screenshot.
    @Published private(set) var pin: CGPoint?
    /// The comment is about the whole screen ("Comment on the whole screen"): no pin and no
    /// anchor, sent as `meta.target: screen`. A pin dropped meanwhile makes it a pinned comment.
    @Published private(set) var wholeScreen = false
    /// What's sent turned the screenshot off: the draft is text only (as after Remove), and these
    /// are the masked bytes and what went with them, in memory only, to turn it back on.
    private var turnedOff: TurnedOffScreenshot?
    /// What's sent's switch is off (the Screenshot switch reads "No screenshot").
    @Published private(set) var isScreenshotOff = false
    @Published private(set) var isSignedIn = false
    /// The app's identity covers the person's update emails (the config's `updates`, `via`
    /// `app`): Updates starts on, its popover says where they go, and pintiv's own sign-in never
    /// shows. Nil: pintiv's own sign-in, as before. Read when the composer opens, and again on a
    /// tap of Updates (the app may have identified someone else meanwhile).
    @Published private(set) var appUpdates: AppUpdates?
    /// With `appUpdates`: update emails are on for this feedback (on by default; the popover turns
    /// them off and on again). The choice is kept in the draft (`updatesChoice`), sent as
    /// `meta.updates`.
    @Published private(set) var appUpdatesOn = true
    /// The Updates popover ("Updates go to …") shows above the dock.
    @Published private(set) var showsUpdatesPopover = false
    /// This comment's own number, never another's in this launch (an object's identity can be
    /// reused once it is freed): the sheet gives each comment a dock of its own by it.
    let sheetIdentity: Int = ComposerModel.nextSheetIdentity()
    private static var lastSheetIdentity = 0
    private static func nextSheetIdentity() -> Int {
        lastSheetIdentity &+= 1
        return lastSheetIdentity
    }
    /// The Updates switch's frame in window coordinates, from the dock (for the popover's pointer).
    var updatesChipFrame: CGRect? {
        didSet { if updatesChipFrame != oldValue { onUpdatesChipMoved?() } }
    }
    /// The Updates switch moved: the overlay lays the popover out again.
    var onUpdatesChipMoved: (() -> Void)?
    /// True while the customer's masks are painted into the JPEG: Send waits for it.
    @Published private(set) var isPreparingScreenshot = false
    @Published private(set) var signIn: SignInModel?
    /// Pins are on for this session. Set by the session.
    @Published var pinsOn = false
    /// What the pin points at (pins on), sent as `meta.anchor` with the pin.
    private(set) var anchor: PinAnchor?
    /// Similar feedback on this screen (feature `similar`), at most 3; empty: no line.
    @Published private(set) var similarItems: [SimilarItem] = []
    /// The config's statuses, for the similar items' status names.
    private(set) var statuses: [PinStatus]
    private var similar: SimilarLookup?
    /// The similar items as the lookup gave them, before the votes given here are marked.
    private var serverSimilarItems: [SimilarItem] = []

    private(set) var draftId: UUID
    let services: FeedbackServices

    /// Called after the screenshot was removed: the overlay drops it too.
    var onScreenshotRemoved: (() -> Void)?

    /// The drawing's hidden areas (pin mode's "hide"), among `customerMasks` once the screenshot is
    /// here: painted into the JPEG the same way as the review's masks.
    private(set) var drawingMasks: [CGRect] = []

    private var paintTask: Task<Void, Never>?
    private var hasSent = false
    /// Brought back by Undo after a scroll: the screen's new screenshot is taken when it comes.
    private var retaking = false
    private(set) var isClosed = false

    // MARK: The dock

    /// The dock's similar line: the top match, while the dock is being written in; nil: no line.
    var dockSimilarItem: SimilarItem? {
        guard !isClosed else { return nil }
        return similarItems.first
    }
    /// The similar item whose upvote instead of this comment is being sent (the session sets it).
    @Published var dockUpvotingId: String?
    /// The votes given from the dock (ID: count), so a list shown again keeps them. Bounded by
    /// the items ever shown (3 per list, `SimilarLookup.maxRemembered` lists).
    private var dockVotes: [String: Int] = [:]
    /// Up to 3 images, already shrunk and stripped; the draft holds the same.
    @Published private(set) var images: [Data] = []
    /// Small previews of `images`, decoded off the main thread.
    @Published private(set) var imagePreviews: [UIImage] = []
    /// The comment sheet's room above the keyboard, in points (the overlay sets it as it lays the
    /// sheet out): on a short screen the thumbnails give way first, then "Sounds like".
    @Published var sheetRoom: CGFloat = .greatestFiniteMagnitude

    /// The dock: whether "Sounds like" has room now (a list is counted as shown only then).
    func similarLineFits(_ fits: Bool) {
        similar?.canShow = fits
    }
    static let maxImages = 3
    /// Bumped to put the keyboard back on the field (after Undo, or the review closed).
    @Published private(set) var focusRequest = 0
    /// Whether this comment had a screenshot (the Screenshot switch shows, on or off).
    @Published private(set) var canHaveScreenshot = false
    /// The dock's Send: the session holds the draft for Undo, then sends it.
    var onSendRequested: (() -> Void)?
    /// The similar line's Upvote: the session upvotes that item instead of sending this comment.
    var onUpvoteInsteadRequested: ((SimilarItem) -> Void)?
    private var previewTask: Task<Void, Never>?
    /// `Pintiv.identify(token:)` named another person (or none), posted on the main thread.
    static let identityChanged = Notification.Name("dev.pintiv.identityChanged")
    private var identityObserver: NSObjectProtocol?
    /// The masks of the paint still running (nil when none runs).
    private var requestedMasks: [CGRect]?
    /// This composer's hold on the connection watch (the dock keeps a sent comment's composer for
    /// Undo while the next one is open: each holds its own).
    private var reachabilityUser: String { "composer.\(draftId.uuidString)" }

    /// The dock field showing this composer, for `cancelFocus()`. Main thread only.
    let dockFocus = DockFocus()

    /// Puts the keyboard back on the dock's field.
    func requestFocus() { focusRequest &+= 1 }

    /// The keyboard is sent down (or the person moved on): a keyboard request still waiting for the
    /// field (one that couldn't be met at once) is dropped, so it never comes back up by itself.
    func cancelFocus() { dockFocus.cancel(through: focusRequest) }

    /// Adds images (in order) up to the limit of 3; the draft gets them too.
    func addImages(_ added: [Data]) {
        guard !isClosed, !added.isEmpty else { return }
        let room = Self.maxImages - images.count
        // More than fit: the rest are refused (counted once per pick).
        if added.count > room { CommentEvents.imageLimitReached() }
        guard room > 0 else { return }
        images += added.prefix(room)
        syncImages()
        CommentEvents.imagesAttached(count: min(room, added.count))
    }

    /// The dock's Images switch: the picker while there's room; at 3, the limit is said (and
    /// counted) instead.
    func imagesTapped(open: (() -> Void)?) {
        guard images.count >= Self.maxImages else {
            open?()
            return
        }
        CommentEvents.imageLimitReached()
        PintivAccessibility.announce(DockStrings.imagesLimit)
    }

    func removeImage(at index: Int) {
        guard images.indices.contains(index) else { return }
        images.remove(at: index)
        syncImages()
        CommentEvents.imageRemoved()
    }

    private func syncImages() {
        let current = images
        services.sending.updateDraft(id: draftId) { $0.images = current }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            var previews: [UIImage] = []
            for data in current {
                if let preview = await ImageThumbnailStrip.thumbnail(from: data, maxPixel: 168) { previews.append(preview) }
            }
            guard let self, !Task.isCancelled, self.images == current else { return }
            self.imagePreviews = previews
        }
    }

    /// The dock's Send: the session holds it for Undo, then sends.
    func sendFromDock() {
        guard canSend else { return }
        showsUpdatesPopover = false
        PintivStore.shared.emit(.sendTapped)
        // Held for Undo: the line can't show, so nothing more is asked (Undo resumes it).
        similar?.pause()
        hasSent = true
        onSendRequested?()
    }

    /// Undo brought this comment back into the dock: similar feedback looks the text up again
    /// (a remembered answer shows at once). The session calls it after the dock is back.
    func resumeSimilarAfterUndo() {
        guard !isClosed else { return }
        similar?.resume(comment)
    }
    private var isApplyingComment = false

    /// - Parameters:
    ///   - draft: the draft this composer writes to (new, or restored).
    init(services: FeedbackServices, draft: Draft, screenshot: ComposerScreenshot?) {
        self.services = services
        self.draftId = draft.id
        self.screenshot = screenshot
        self.type = draft.type
        // A kept whole-screen draft comes back about the whole screen (never with a pin).
        self.wholeScreen = draft.wholeScreen
        if let pin = draft.pin, !draft.wholeScreen { self.pin = CGPoint(x: pin.x, y: pin.y) }
        // A kept draft's element stays its own (What's sent turned off and on again keeps it).
        anchor = draft.anchor
        // The config is read from memory; nil features: every feature off.
        let setup = services.features?.featuresSetup()
        statuses = setup?.statuses ?? []
        isApplyingComment = true
        comment = String(draft.comment.prefix(Self.commentLimit))
        isApplyingComment = false
        similar = SimilarLookup.make(features: services.features, setup: setup, screen: draft.screenId,
                                     clock: services.clock)
        similar?.onItems = { [weak self] items in self?.showSimilar(items) }
        similar?.textChanged(comment)
        canHaveScreenshot = screenshot != nil || draft.screenshot != nil
        if !draft.images.isEmpty {
            images = Array(draft.images.prefix(Self.maxImages))
            syncImages()
        }
        let client = services.signIn
        appUpdates = client.appUpdates
        appUpdatesOn = draft.updatesChoice != false
        if appUpdates == nil, draft.updatesChoice != nil {
            // A kept draft's choice was made under the app's identity: without it, the server
            // decides again.
            appUpdatesOn = true
            services.sending.updateDraft(id: draft.id) { $0.updatesChoice = nil }
        }
        Task { [weak self] in
            let signedIn = await client.hasSession()
            self?.isSignedIn = signedIn
        }
        identityObserver = NotificationCenter.default.addObserver(forName: Self.identityChanged, object: nil,
                                                                  queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.identity) { self?.identityDidChange() }
        }
        // The path is watched while the composer shows, so Send knows whether it is offline.
        PintivReachability.shared.start(reachabilityUser)
    }

    var hasScreenshot: Bool { screenshot != nil }

    /// Update emails are on for this feedback: covered by the app's identity and left on, or
    /// signed in to pintiv.
    var getsUpdates: Bool { appUpdates != nil ? appUpdatesOn : isSignedIn }

    var trimmedComment: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Send can be tapped: a comment, the composer still open, the screenshot ready.
    var canSend: Bool {
        !trimmedComment.isEmpty && !isPreparingScreenshot && !isClosed
    }

    // MARK: Editing

    private func commentDidChange() {
        if comment.count > Self.commentLimit {
            comment = String(comment.prefix(Self.commentLimit))
            return
        }
        guard !isApplyingComment else { return }
        // Typing closes the Updates popover.
        hideUpdatesPopover()
        let text = comment
        services.sending.updateDraft(id: draftId) { $0.comment = text }
        similar?.textChanged(text)
    }

    /// Chooses a type; choosing the chosen one again clears it.
    func choose(_ newType: FeedbackType) {
        let chosen: FeedbackType? = type == newType ? nil : newType
        type = chosen
        services.sending.updateDraft(id: draftId) { $0.type = chosen }
        if chosen != nil { PintivStore.shared.emit(.typeChosen) }
    }

    /// The pin moved (or was placed) on the canvas. Removing it drops its anchor too. A pin on a
    /// whole-screen comment makes it a pinned comment.
    func setPin(_ position: CGPoint?) {
        pin = position
        if position == nil { anchor = nil }
        if position != nil, wholeScreen { setWholeScreen(false) }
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

    // MARK: Review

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
        requestedMasks = masks
        let base = current.baseJPEG
        paintTask = Task { [weak self] in
            let painted = await CustomerMaskPainter.paint(jpeg: base, masks: masks)
            guard let self, !Task.isCancelled else { return }
            defer {
                self.requestedMasks = nil
                self.isPreparingScreenshot = false
                completion?()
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

    // MARK: What's sent and the whole screen

    /// The draft if it is still this composer's.
    private var liveDraft: Draft? {
        services.sending.liveDraft().flatMap { $0.id == draftId ? $0 : nil }
    }

    /// What's sent can open: the screenshot is in the draft (its masks painted), or turned off
    /// there and still in memory.
    var canPreviewScreenshot: Bool {
        !isClosed && ((hasScreenshot && !isPreparingScreenshot) || isScreenshotOff)
    }

    /// The masked JPEG What's sent shows: the very bytes the draft uploads (its masks painted in),
    /// or, with the switch off, the ones it would upload turned back on. Nil: nothing to show.
    func sentScreenshotData() -> Data? {
        guard canPreviewScreenshot else { return nil }
        if let turnedOff { return turnedOff.jpeg }
        return liveDraft?.screenshot
    }

    /// The privacy level the screenshot What's sent shows was taken with (the project's setting
    /// at capture; `standard` when it wasn't recorded, as the capture reads a missing value).
    func sentScreenshotHiding() -> ScreenshotHiding {
        let capture = turnedOff.map(\.capture) ?? liveDraft?.capture
        return ScreenshotHiding(serverValue: capture?.screenshotHiding)
    }

    /// Whether the comment sends the details of what its pin points at (its anchor).
    var sendsPinTarget: Bool { !wholeScreen && liveDraft?.anchor != nil }

    /// What's sent's switch. Off: the draft is text only, as after Remove (no screenshot, capture,
    /// pin, anchor or marks; `commentSent` says `removed`), and `screenshotTurnedOff` is counted;
    /// pin mode and the pin on screen stay. On: all of it comes back from memory (the pin where it
    /// is now). False when nothing changed.
    @_optimize(size)
    @discardableResult
    func setScreenshotSent(_ on: Bool) -> Bool {
        guard !isClosed else { return false }
        if on {
            guard let stash = turnedOff else { return false }
            turnedOff = nil
            isScreenshotOff = false
            screenshot = stash.screenshot
            drawingMasks = stash.drawingMasks
            let position = wholeScreen ? nil : pin
            let anchor = position == nil ? nil : self.anchor
            services.sending.updateDraft(id: draftId) { draft in
                draft.screenshot = stash.jpeg
                draft.capture = stash.capture
                draft.pin = position.map { DraftPin(x: Double($0.x), y: Double($0.y)) }
                draft.anchor = anchor
                draft.annotations = stash.annotations
            }
            return true
        }
        guard let current = screenshot, !isPreparingScreenshot, let draft = liveDraft, let jpeg = draft.screenshot
        else { return false }
        turnedOff = TurnedOffScreenshot(screenshot: current, jpeg: jpeg, capture: draft.capture,
                                        annotations: draft.annotations, drawingMasks: drawingMasks)
        isScreenshotOff = true
        screenshot = nil
        drawingMasks = []
        services.sending.updateDraft(id: draftId) { draft in
            draft.screenshot = nil
            draft.capture = nil
            draft.pin = nil
            draft.anchor = nil
            draft.annotations = []
        }
        AnswersEvents.screenshotTurnedOffFromPreview()
        return true
    }

    /// "Comment on the whole screen" (on), or a pin dropped on it (off). On: no pin and no
    /// anchor; the draft is sent as `meta.target: screen`.
    func setWholeScreen(_ on: Bool) {
        guard !isClosed else { return }
        wholeScreen = on
        if on {
            pin = nil
            anchor = nil
        }
        services.sending.updateDraft(id: draftId) { draft in
            draft.wholeScreen = on
            if on {
                draft.pin = nil
                draft.anchor = nil
            }
        }
    }

    /// The masked JPEG finished encoding after the composer opened (the pin was placed while it
    /// was still being encoded): it joins the draft now. With hidden areas from the drawing, the
    /// draft gets it only once they are painted in (Send waits for it meanwhile).
    @_optimize(size)
    func attachScreenshot(_ attached: ComposerScreenshot, capture: CaptureMetadata?) {
        guard screenshot == nil, !hasSent || retaking, turnedOff == nil else { return }
        retaking = false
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
        guard !isClosed else { return }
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
        // The masks last asked for (a paint may still be running, e.g. the areas hidden for an
        // earlier comment): never the painted ones only, or that paint's areas would be dropped.
        let reviewOnly = (requestedMasks ?? current.customerMasks).filter { !previous.contains($0) }
        drawingMasks = hides
        applyReview(customerMasks: hides + reviewOnly)
    }

    /// The screen froze again after a scroll (its comment brought back by Undo): its screenshot is
    /// the new one, its pin and anchor the caller's next. Nothing else changes.
    /// Whether it has a screenshot, or one turned off in What's sent.
    var holdsScreenshot: Bool { screenshot != nil || turnedOff != nil }

    /// Turned off in What's sent, it stays off, the new capture behind the switch (never the old one).
    @_optimize(size)
    func retakeScreenshot(_ attached: ComposerScreenshot, capture: CaptureMetadata?) {
        guard !isClosed else { return }
        paintTask?.cancel()
        isPreparingScreenshot = false
        if turnedOff != nil {
            turnedOff = TurnedOffScreenshot(screenshot: attached, jpeg: attached.baseJPEG, capture: capture,
                                            annotations: [], drawingMasks: [])
            return
        }
        screenshot = nil
        retaking = true
        attachScreenshot(attached, capture: capture)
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

    @_optimize(size)
    private func removeScreenshot(emit: Bool) {
        guard screenshot != nil else {
            pin = nil
            anchor = nil
            drawingMasks = []
            // Turned off in What's sent: it can't come back any more.
            turnedOff = nil
            isScreenshotOff = false
            return
        }
        paintTask?.cancel()
        isPreparingScreenshot = false
        screenshot = nil
        pin = nil
        anchor = nil
        drawingMasks = []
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

    // MARK: Updates

    /// The dock's Updates switch. When the app's identity covers the person: while updates are on,
    /// the popover shows (or goes, on a second tap); while they're off, the tap turns them back on
    /// and shows the popover. Never pintiv's sign-in. Otherwise, as before: sign-in when not
    /// signed in, nothing when signed in.
    func updatesTapped() {
        guard !isClosed else { return }
        syncAppUpdates()
        guard appUpdates != nil else {
            if !isSignedIn { openSignIn() }
            return
        }
        if !appUpdatesOn {
            // One announcement, so the popover's words don't cut "Updates on." off.
            setAppUpdates(on: true, announce: false)
            showUpdatesPopover(prefix: DockStrings.updatesOnAnnouncement + " ")
            return
        }
        if showsUpdatesPopover {
            showsUpdatesPopover = false
        } else {
            showUpdatesPopover()
        }
    }

    private func showUpdatesPopover(prefix: String = "") {
        showsUpdatesPopover = true
        PintivStore.shared.emit(.updatesPopoverShown)
        PintivAccessibility.announce(prefix + updatesPopoverTitle + " " + updatesPopoverDetail)
    }

    /// Turns update emails on or off for this feedback: the choice goes in the draft (sent as
    /// `meta.updates`), counted as `updatesToggled` (`via` `app`).
    private func setAppUpdates(on: Bool, announce: Bool = true) {
        appUpdatesOn = on
        services.sending.updateDraft(id: draftId) { $0.updatesChoice = on }
        PintivStore.shared.emit(.updatesToggled, properties: PintivEventProperties(via: UpdatesVia.app, on: on))
        if announce {
            PintivAccessibility.announce(on ? DockStrings.updatesOnAnnouncement : DockStrings.updatesOffAnnouncement)
        }
    }

    /// A tap in the sheet at `point` (window coordinates): anywhere but the Updates switch (which
    /// toggles it itself) closes the popover.
    func sheetTapped(at point: CGPoint) {
        guard showsUpdatesPopover else { return }
        if let chip = updatesChipFrame, chip.insetBy(dx: -4, dy: -8).contains(point) { return }
        hideUpdatesPopover()
    }

    /// The popover closes without a change: a tap outside it, another switch, or typing.
    func hideUpdatesPopover() {
        if showsUpdatesPopover { showsUpdatesPopover = false }
    }

    /// The app identified someone else (or no one) while the composer is open.
    private func identityDidChange() {
        guard !isClosed else { return }
        syncAppUpdates()
    }

    deinit {
        if let identityObserver { NotificationCenter.default.removeObserver(identityObserver) }
    }

    /// A tap on the popover ("Tap to turn off"): update emails off for this feedback; the popover
    /// closes and the switch shows plain "Updates". A tap on the switch turns them back on.
    func updatesPopoverTapped() {
        guard !isClosed, showsUpdatesPopover else { return }
        syncAppUpdates()
        // Another person since it showed: the popover went, and nothing is toggled for them.
        guard appUpdates != nil, showsUpdatesPopover, appUpdatesOn else { return }
        showsUpdatesPopover = false
        setAppUpdates(on: false)
    }

    /// Follows the app's identity: when it no longer covers the person (signed out of the app, or
    /// someone else identified since the composer opened), the popover goes and a choice made
    /// under it is dropped (the server decides again; pintiv's own sign-in is offered). When the
    /// person is now covered, Updates is on.
    private func syncAppUpdates() {
        let covered = services.signIn.appUpdates
        guard covered != appUpdates else { return }
        let wasCovered = appUpdates != nil
        appUpdates = covered
        if covered == nil || wasCovered {
            showsUpdatesPopover = false
            appUpdatesOn = true
            services.sending.updateDraft(id: draftId) { $0.updatesChoice = nil }
        }
    }

    /// The popover's first line: "Updates go to <email>" (it shows only while updates are on).
    var updatesPopoverTitle: String {
        guard let appUpdates else { return "" }
        return DockStrings.updatesGoTo(appUpdates.email)
    }

    /// The popover's second line: "From your <app> account. Tap to turn off."
    var updatesPopoverDetail: String {
        DockStrings.updatesFromAccount(appName: Self.appName())
    }

    /// The app's name as people see it: its display name, else its bundle name; nil without one.
    static func appName(bundle: Bundle = .main) -> String? {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = (bundle.object(forInfoDictionaryKey: key) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return String(name.prefix(60))
            }
        }
        return nil
    }

    // MARK: Sign-in

    /// "Get updates on this": sign-in, in its own container. Sending never waits on it. `codeFor`
    /// reopens its code step (the person left the app to read the email). Never for a person the
    /// app's identity covers.
    func openSignIn(resumingCodeFor codeFor: String? = nil) {
        guard screen == .composer, !isSignedIn, appUpdates == nil, services.signIn.appUpdates == nil else { return }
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
            PintivStore.shared.emit(.updatesToggled, properties: PintivEventProperties(via: UpdatesVia.pintiv, on: true))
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

    // MARK: Similar feedback

    /// `Pintiv.configure` with another project key (on the same host): another project's similar
    /// items leave the card at once, not only on the next keystroke or tap.
    func dropSimilarIfProjectChanged() {
        _ = similar?.isStillInScope()
    }

    private func showSimilar(_ items: [SimilarItem]) {
        // As the server sent them: a vote taken back (Undo) shows the item as it was.
        serverSimilarItems = items
        guard !dockVotes.isEmpty else {
            similarItems = items
            return
        }
        similarItems = items.map { item in
            guard let count = dockVotes[item.id] else { return item }
            var voted = item
            voted.upvoted = true
            voted.upvotes = max(count, item.upvotes)
            return voted
        }
    }

    /// A fresh config's statuses (the similar items' status names redraw).
    func apply(statuses: [PinStatus]) {
        guard statuses != self.statuses else { return }
        objectWillChange.send()
        self.statuses = statuses
    }

    /// The status name of a similar item, from the config's statuses; nil without one.
    func statusName(of item: SimilarItem) -> String? {
        guard let id = item.statusId else { return nil }
        return statuses.first { $0.id == id }?.name
    }

    /// The dock's Upvote on the similar line ("Sounds like…"): the person's vote
    /// goes to that item instead of this comment. The session takes it from here: the comment and
    /// its pin are dropped, and "Upvoted instead. Your text wasn't sent." shows with Undo for 5
    /// seconds. An item already upvoted, or a line from another project, does nothing.
    func upvoteSimilar(_ id: String) {
        guard services.features != nil, dockUpvotingId == nil, !isClosed,
              let item = similarItems.first(where: { $0.id == id }), !item.upvoted,
              similar?.isStillInScope() == true else { return }
        showsUpdatesPopover = false
        // Held for Undo: the line can't show, so nothing more is asked (Undo resumes it).
        similar?.pause()
        onUpvoteInsteadRequested?(item)
    }

    /// The upvote instead of this comment was taken back (Undo, or it failed): the item shows as
    /// it was.
    func upvoteInsteadUndone() {
        guard !isClosed else { return }
        showSimilar(serverSimilarItems)
    }

    /// The upvote instead of this comment went through: the item keeps the vote's mark if the
    /// comment comes back (Undo then takes the vote back, and clears it).
    func noteUpvoteInstead(_ id: String, upvotes: Int?) {
        guard !isClosed else { return }
        if let upvotes {
            if dockVotes.count >= SimilarLookup.maxRemembered * SimilarItem.maxItems { dockVotes = [:] }
            dockVotes[id] = max(0, upvotes)
        } else {
            dockVotes[id] = nil
        }
        showSimilar(serverSimilarItems)
    }

    /// The session closed (any way): tasks stop and late results are dropped. A send already
    /// running carries on in the network layer (it can't be taken back), but nothing is shown.
    func invalidate() {
        if !isClosed { PintivReachability.shared.stop(reachabilityUser) }
        isClosed = true
        // The images go at once (a kept draft's JPEG stays in the draft, in memory).
        screenshot = nil
        turnedOff = nil
        paintTask?.cancel()
        paintTask = nil
        previewTask?.cancel()
        previewTask = nil
        imagePreviews = []
        showsUpdatesPopover = false
        signIn?.cancel()
        similar?.stop()
        dockUpvotingId = nil
    }
}

/// `via` on `updatesToggled`.
enum UpdatesVia {
    /// The app's identity covers the person's update emails (the Updates popover).
    static let app = "app"
    /// pintiv's own sign-in.
    static let pintiv = "pintiv"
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
