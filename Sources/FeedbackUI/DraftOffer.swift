import FeedbackNetwork
import UIKit

// "Continue your comment?". A comment closed before Send (×, Esc, a
// call, the app going to the background or being ended) is kept for 24 hours, on disk too. The
// next time pin mode opens within them, a card offers it back: its text (never its screen's name,
// which may be one the app didn't set, such as a view controller's class name), with Discard and
// Continue. Continue puts the pin and the field back as they were (on the draft's
// own masked screenshot); on another screen it says to go back to that screen (never naming it)
// and keeps the draft. Discard deletes it. A project switch or `reset()` drops it (it is never offered there).
// Counts only: `draftOffered`, `draftRestored`, `draftDiscarded`.

enum DraftOfferStrings {
    static let title = "Continue your comment?"
    static let discard = "Discard"
    static let continueTitle = "Continue"
    static let discardHint = "Deletes the comment you didn't send."
    static let continueHint = "Puts the pin and your comment back."
    /// The card's second line, the comment's first line: “The total doesn't include my coupon.”
    /// The screen's name stays out: without a name from the app it would be a class name.
    @_optimize(size)
    static func detail(comment: String) -> String {
        let line = comment.split(whereSeparator: \.isNewline).first.map(String.init) ?? comment
        return "“\(line.trimmingCharacters(in: .whitespaces))”"
    }
    /// Continue on another screen. The screen isn't named: its name may be one the app didn't set
    /// (a view controller's class name).
    static let goBack = "Go back to the screen where you wrote it to continue"
}

/// The card at the bottom of pin mode: title, the draft's first line, Discard and Continue.
final class DraftOfferCard: UIView {
    let titleLabel = UILabel()
    let detailLabel = UILabel()
    let discardButton = UIButton(type: .system)
    let continueButton = UIButton(type: .system)
    var onDiscard: (() -> Void)?
    var onContinue: (() -> Void)?
    private let theme: PintivTheme
    static let buttonHeight: CGFloat = 44

    @_optimize(size)
    init(theme: PintivTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = theme.surface
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 6)
        titleLabel.text = DraftOfferStrings.title
        titleLabel.textColor = theme.onSurface
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        detailLabel.textColor = theme.onSurfaceVariant
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.numberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        configure(discardButton, title: DraftOfferStrings.discard, filled: false, hint: DraftOfferStrings.discardHint,
                  identifier: "pintiv.draftOffer.discard")
        configure(continueButton, title: DraftOfferStrings.continueTitle, filled: true,
                  hint: DraftOfferStrings.continueHint, identifier: "pintiv.draftOffer.continue")
        discardButton.addTarget(self, action: #selector(discardTapped), for: .touchUpInside)
        continueButton.addTarget(self, action: #selector(continueTapped), for: .touchUpInside)
        [titleLabel, detailLabel, discardButton, continueButton].forEach(addSubview)
        applyFonts()
        accessibilityIdentifier = "pintiv.draftOffer"
        accessibilityViewIsModal = false
        shouldGroupAccessibilityChildren = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @_optimize(size)
    private func configure(_ button: UIButton, title: String, filled: Bool, hint: String, identifier: String) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(filled ? theme.onPrimary : theme.onSurface, for: .normal)
        button.backgroundColor = filled ? theme.primary : theme.surface
        button.layer.cornerRadius = Self.buttonHeight / 2
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = filled ? 0 : 1
        button.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        // Filled with the accent on the card: the ink edge where it has under 3:1 there.
        if filled { AccentButtonEdge.attach(to: button, fill: theme.primary, surface: theme.surface) }
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityHint = hint
        button.accessibilityIdentifier = identifier
    }

    @_optimize(size)
    private func applyFonts() {
        titleLabel.font = UIFont.pintivSemibold(.headline, compatibleWith: traitCollection)
        detailLabel.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        let buttonFont = UIFont.pintivSemibold(.subheadline, compatibleWith: traitCollection)
        discardButton.titleLabel?.font = buttonFont
        continueButton.titleLabel?.font = buttonFont
    }

    @_optimize(size)
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyFonts()
        discardButton.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    @_optimize(size)
    func configure(comment: String) {
        detailLabel.text = DraftOfferStrings.detail(comment: comment)
        setNeedsLayout()
    }

    @objc private func discardTapped() { PintivFailSafe.run(.sheet) { onDiscard?() } }
    @objc private func continueTapped() { PintivFailSafe.run(.sheet) { onContinue?() } }

    private static let inset: CGFloat = 20
    private static let gap: CGFloat = 12

    @_optimize(size)
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = max(0, size.width - Self.inset * 2)
        let title = titleLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let detail = detailLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = Self.inset + ceil(title.height) + 6 + ceil(detail.height) + 16 + Self.buttonHeight + Self.inset - 2
        return CGSize(width: size.width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, bounds.width - Self.inset * 2)
        let title = titleLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        titleLabel.frame = CGRect(x: Self.inset, y: Self.inset, width: width, height: ceil(title.height))
        let detail = detailLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        detailLabel.frame = CGRect(x: Self.inset, y: titleLabel.frame.maxY + 6, width: width, height: ceil(detail.height))
        let buttonWidth = max(0, (width - Self.gap) / 2)
        let buttonY = detailLabel.frame.maxY + 16
        discardButton.frame = CGRect(x: Self.inset, y: buttonY, width: buttonWidth, height: Self.buttonHeight)
        continueButton.frame = CGRect(x: discardButton.frame.maxX + Self.gap, y: buttonY, width: buttonWidth,
                                      height: Self.buttonHeight)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }
}

// MARK: The session

extension FeedbackSession {
    /// Pin mode is on screen: once the kept draft is read (off the main thread), the card offers it,
    /// unless the person started something meanwhile (a pin, the drawing tools, a toast).
    @_optimize(size)
    func offerKeptDraft(_ lookup: Task<Draft?, Never>, session: Int) {
        Task { @MainActor [weak self] in
            let found = await lookup.value
            guard let self, self.generation == session else { return }
            PintivFailSafe.run(.sheet) { self.offer(found) }
        }
    }

    @_optimize(size)
    private func offer(_ found: Draft?) {
        guard let draft = found, phase == .screenshot, composer == nil, heldSend == nil, heldUpvote == nil,
              let controller = overlayController, !controller.pin.isPlaced, controller.drawing?.isOpen != true,
              controller.pendingRedrop == nil else { return }
        let services = servicesProvider()
        guard !services.sending.isSubmitting(draftId: draft.id), !HeldUpvote.givingUp.contains(draft.id),
              !draft.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let session = generation
        let id = draft.id
        controller.showDraftOffer(comment: draft.comment, onDiscard: { [weak self] in
            guard let self, self.generation == session else { return }
            self.discardOffered(id, services: services)
        }, onContinue: { [weak self] in
            guard let self, self.generation == session else { return }
            self.continueOffered(id, services: services)
        })
        PintivStore.shared.emit(.draftOffered)
    }

    @_optimize(size)
    private func discardOffered(_ id: UUID, services: FeedbackServices) {
        overlayController?.hideDraftOffer()
        services.sending.removeDraft(id: id)
        forgetKeptDraft()
        PintivStore.shared.emit(.draftDiscarded)
        PintivAccessibility.announce(DraftOfferStrings.discard)
    }

    @_optimize(size)
    private func continueOffered(_ id: UUID, services: FeedbackServices) {
        guard let controller = overlayController, phase == .screenshot, composer == nil else { return }
        // The draft is read again: it may have gone meanwhile (a reset, its 24 hours).
        guard let draft = services.sending.liveDraft(), draft.id == id else {
            controller.hideDraftOffer()
            return
        }
        let here = ScreenName.current(appWindow: appWindowForDraft())
        if let screen = draft.screenId, !screen.isEmpty, let here, here != screen {
            // Another screen: it says where, and the draft stays for the next time.
            controller.hideDraftOffer()
            controller.showNoticeToast(DraftOfferStrings.goBack)
            return
        }
        PintivStore.shared.emit(.draftRestored)
        guard let painted = draft.screenshot else {
            // Text only (no screenshot): the comment comes back in the field, as before.
            controller.hideDraftOffer()
            restoreTextOnly(draft, services: services, kept: keptScreenshotState(for: draft.id))
            return
        }
        // Taken once here, and handed down (the sign-in code step, the masks still undoable).
        let kept = keptScreenshotState(for: draft.id)
        let base = kept?.baseJPEG ?? painted
        let session = generation
        let decoder = decoder
        controller.hideDraftOffer()
        Task { @MainActor [weak self] in
            let paintedImage = await decoder(painted)
            let baseImage = base == painted ? paintedImage : await decoder(base)
            guard let self, self.generation == session, self.phase == .screenshot, self.composer == nil else { return }
            PintivFailSafe.run(.capture) {
                guard let paintedImage, let baseImage, let cgImage = paintedImage.cgImage else {
                    // Its image can't be shown: the comment comes back without pin mode's pin.
                    self.restoreTextOnly(draft, services: services, kept: kept)
                    return
                }
                let masks = base == painted ? [] : (kept?.customerMasks ?? [])
                let screenshot = ComposerScreenshot(baseJPEG: base, baseImage: baseImage, appMasks: kept?.appMasks ?? [],
                                                    customerMasks: masks, paintedImage: paintedImage)
                self.restoreInPinMode(draft, screenshot: screenshot, image: paintedImage,
                                      pixelSize: CGSize(width: cgImage.width, height: cgImage.height), services: services,
                                      kept: kept)
            }
        }
    }
}
