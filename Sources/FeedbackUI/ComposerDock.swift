import FeedbackNetwork
import SwiftUI
import UIKit

// Commenting with no comment sheet. A tap drops the pin and the keyboard
// opens with the dock on top of it: the switches (Screenshot, Images, Draw, Updates, ⋯), any image
// thumbnails, then the one-line field with Send inside. After Send, the keyboard drops, the pin
// becomes the person's own, a toast says "Sent" with Undo for 5 seconds (the upload waits until
// then), and a bottom bar keeps pin mode on.

enum DockStrings {
    static let placeholder = "Add a comment"
    static let fieldLabel = "Comment"
    static let send = "Send"
    static let sendDisabledHint = "Write a comment first."
    static let screenshot = "Screenshot"
    static let screenshotHint = "Shows what's sent with your comment."
    static let screenshotOff = "No screenshot"
    static let images = "Images"
    static func images(_ count: Int, of limit: Int) -> String { "Images \(count)/\(limit)" }
    static let imagesHint = "Adds up to 3 images from your photos."
    static func imagesValue(_ count: Int, of limit: Int) -> String { "\(count) of \(limit)" }
    static let imagesLimit = "Up to 3 images."
    static let draw = "Draw"
    static let drawHint = "Opens the drawing tools. The keyboard goes down."
    /// The grab handle on top of the dock (and its VoiceOver action): the dock goes down, the pin
    /// lifts and the next tap drops it again.
    static let handle = "Close the comment, keep the text"
    static let handleHint = "Tap where it's wrong to drop the pin again."
    static let updates = "Updates"
    static let updatesOnHint = "You'll hear back when the team replies."
    static let updatesOffHint = "Sign in to hear back when the team replies."
    /// The switch's title while the app's identity covers the person and updates are on.
    static let updatesOnByApp = "Updates ✓"
    static let updatesByAppHint = "Shows where updates go."
    static let updatesByAppOffHint = "Turns updates back on."
    static let on = "On"
    static let off = "Off"
    static func updatesGoTo(_ email: String) -> String { "Updates go to \(email)" }
    static func updatesFromAccount(appName: String?) -> String {
        guard let appName else { return "From your account in this app. Tap to turn off." }
        return "From your \(appName) account. Tap to turn off."
    }
    static let updatesPopoverHint = "Turns updates off for this feedback."
    static let updatesOnAnnouncement = "Updates on."
    static let updatesOffAnnouncement = "Updates off for this feedback."
    static let selected = "Selected"
    static let sent = "Sent"
    /// After Send in pin mode, which stays on.
    static let sentTapAgain = "Sent. Tap anywhere for another."
    static let savedOffline = "Saved on your device. We'll send it when you're back online."
    static let undo = "Undo"
    static let undoHint = "Takes the comment back before it is sent."
    static let dismissToast = "Dismiss"
    static let undone = "Comment back for editing"
    static let yourPin = "Your comment"
    static let notSent = "Couldn't send. It's kept for the next time you open feedback."
    static let notSentGone = "Couldn't send your earlier comment."
}

// MARK: The dock

/// The dock above the keyboard: the switches, the images and the field with Send.
struct ComposerDockView: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme
    /// The Screenshot switch: What's sent (its image opens the review: Hide, Draw, Remove).
    let onScreenshot: () -> Void
    /// The Images switch: the photo picker (nil: images aren't offered).
    let onImages: (() -> Void)?
    /// The Draw switch: pin mode's drawing tools (nil: drawing is off).
    let onDraw: (() -> Void)?

    @State private var fieldHeight: CGFloat = 0
    @State private var switchesWidth: CGFloat = 0
    @State private var fitCache = DockSwitchesFitCache()
    @Environment(\.sizeCategory) private var sizeCategory
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // "Sounds like…" is a band on top of the dock, above its grab handle, as the design
            // draws it: its height goes to the container, which puts the handle under it.
            if let item = model.dockSimilarItem {
                VStack(spacing: 0) {
                    DockSimilarLine(model: model, item: item, theme: theme)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    Divider()
                }
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: DockTopBandHeightKey.self, value: geometry.size.height)
                })
            }
            VStack(alignment: .leading, spacing: 10) {
                switches
                if !model.imagePreviews.isEmpty {
                    ImageThumbnailStrip(images: model.imagePreviews,
                                        canAdd: onImages != nil && model.images.count < ComposerModel.maxImages,
                                        onRemove: { model.removeImage(at: $0) }, onAdd: { onImages?() }, theme: theme)
                }
                field
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.hasScreenshot ? "pintiv.composer" : "pintiv.composer.textOnly")
    }

    // MARK: Switches

    /// The switches in order, as the design draws them: Screenshot, Images, Draw, Updates (no ⋯:
    /// the feedback's type stays at its default).
    private var chipSpecs: [DockChipSpec] {
        var specs: [DockChipSpec] = []
        if model.canHaveScreenshot {
            specs.append(DockChipSpec(kind: .screenshot,
                                      title: model.hasScreenshot ? DockStrings.screenshot : DockStrings.screenshotOff))
        }
        if onImages != nil {
            specs.append(DockChipSpec(kind: .images, title: model.images.isEmpty ? DockStrings.images
                                        : DockStrings.images(model.images.count, of: ComposerModel.maxImages)))
        }
        if onDraw != nil, model.hasScreenshot { specs.append(DockChipSpec(kind: .draw, title: DockStrings.draw)) }
        let updatesByApp = model.appUpdates != nil && model.appUpdatesOn
        specs.append(DockChipSpec(kind: .updates, title: updatesByApp ? DockStrings.updatesOnByApp : DockStrings.updates))
        return specs
    }

    /// One line: the chips are tight, and when they still don't fit the width, the words of
    /// Draw, then Updates, then Screenshot give way to their icons (VoiceOver still reads them).
    /// Past that (the largest text sizes) the row scrolls.
    private var switches: some View {
        let specs = chipSpecs
        let iconOnly = fitCache.iconOnly(specs, available: switchesWidth, category: UIContentSizeCategory(sizeCategory))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DockSwitchesFit.gap) {
                ForEach(specs) { spec in chip(spec, showsTitle: !iconOnly.contains(spec.kind)) }
            }
            .padding(.vertical, 1)
        }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: DockSwitchesWidthKey.self, value: geometry.size.width)
        })
        .onPreferenceChange(DockSwitchesWidthKey.self) { switchesWidth = $0 }
    }

    @ViewBuilder
    private func chip(_ spec: DockChipSpec, showsTitle: Bool) -> some View {
        switch spec.kind {
        case .screenshot:
            // What's sent: also with the screenshot turned off there, to turn it
            // back on.
            DockChip(title: spec.title, systemImage: "photo", on: model.hasScreenshot, theme: theme,
                     hint: DockStrings.screenshotHint, identifier: "pintiv.dock.screenshot", showsTitle: showsTitle,
                     action: { model.hideUpdatesPopover(); onScreenshot() })
                .disabled(!model.canPreviewScreenshot)
        case .images:
            DockChip(title: spec.title, systemImage: "paperclip", on: !model.images.isEmpty, theme: theme,
                     hint: DockStrings.imagesHint, identifier: "pintiv.dock.images", showsTitle: showsTitle,
                     dimmed: model.images.count >= ComposerModel.maxImages,
                     value: model.images.isEmpty ? nil : DockStrings.imagesValue(model.images.count, of: ComposerModel.maxImages),
                     action: { model.hideUpdatesPopover(); model.imagesTapped(open: onImages) })
        case .draw:
            DockChip(title: spec.title, systemImage: "pencil", on: false, theme: theme, hint: DockStrings.drawHint,
                     identifier: "pintiv.dock.draw", showsTitle: showsTitle,
                     action: { model.hideUpdatesPopover(); onDraw?() })
        case .updates:
            if model.appUpdates != nil {
                // The app's identity covers the person: on by default, outlined, and a tap shows
                // where updates go (never pintiv's sign-in).
                DockChip(title: spec.title, systemImage: "bell", on: model.appUpdatesOn, theme: theme,
                         hint: model.appUpdatesOn ? DockStrings.updatesByAppHint : DockStrings.updatesByAppOffHint,
                         identifier: "pintiv.composer.getUpdates",
                         showsTitle: showsTitle, outlined: model.appUpdatesOn, accessibilityTitle: DockStrings.updates,
                         value: model.appUpdatesOn ? DockStrings.on : DockStrings.off) {
                    model.updatesTapped()
                }
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: UpdatesChipFrameKey.self, value: geometry.frame(in: .global))
                })
                .onPreferenceChange(UpdatesChipFrameKey.self) { model.updatesChipFrame = $0 }
            } else {
                DockChip(title: spec.title, systemImage: "bell", on: model.isSignedIn, theme: theme,
                         hint: model.isSignedIn ? DockStrings.updatesOnHint : DockStrings.updatesOffHint,
                         identifier: "pintiv.composer.getUpdates", showsTitle: showsTitle) {
                    model.updatesTapped()
                }
            }
        }
    }

    // MARK: The field with Send inside

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if model.comment.isEmpty {
                    Text(DockStrings.placeholder)
                        .font(.body)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 9)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                DockTextView(text: $model.comment, focusRequest: model.focusRequest, theme: theme,
                             limit: ComposerModel.commentLimit, height: $fieldHeight)
                    .frame(height: max(lineHeight + 18, fieldHeight))
            }
            .padding(.leading, 12)
            sendButton
                .padding(.bottom, 4)
                .padding(.trailing, 4)
        }
        .background(RoundedRectangle(cornerRadius: 24).fill(Color(theme.surfaceContainer)))
    }

    private var sendButton: some View {
        Button(action: { model.sendFromDock() }) {
            Image(systemName: "arrow.up")
                .font(.body.weight(.bold))
                .foregroundColor(Color(model.canSend ? theme.onPrimary : theme.onSurfaceVariant))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color(model.canSend ? theme.primary : theme.outlineVariant)))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!model.canSend)
        .accessibilityLabel(DockStrings.send)
        .accessibilityHint(model.canSend ? "" : DockStrings.sendDisabledHint)
        .accessibilityIdentifier("pintiv.composer.send")
    }
}

/// One of the dock's switches: an icon and a word in a capsule, tinted when on.
struct DockChip: View {
    let title: String
    let systemImage: String
    let on: Bool
    let theme: PintivTheme
    let hint: String
    let identifier: String
    var showsTitle = true
    /// Looks unavailable but stays tappable (Images at 3: a tap says the limit).
    var dimmed = false
    /// An accent outline around the capsule (Updates covered by the app's identity).
    var outlined = false
    /// What VoiceOver reads when it differs from `title` ("Updates" for "Updates ✓").
    var accessibilityTitle: String? = nil
    var value: String? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    /// The dock's chips: 13 pt medium text, a 13 pt icon, 8 pt sides, 30 pt tall in a 44 pt target.
    /// SwiftUI's `.footnote` at `category` (13 pt at the default size), medium.
    static func uiFont(_ category: UIContentSizeCategory = .large) -> UIFont {
        let size = UIFont.preferredFont(forTextStyle: .footnote,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
        return .systemFont(ofSize: size, weight: .medium)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DockSwitchesFit.iconGap) {
                Image(systemName: systemImage).font(.footnote.weight(.semibold)).accessibilityHidden(true)
                if showsTitle { Text(title).font(.footnote.weight(.medium)).lineLimit(1).fixedSize() }
            }
            .foregroundColor(Color(on ? theme.brandText : theme.onSurfaceVariant))
            .padding(.horizontal, DockSwitchesFit.sidePadding)
            .frame(minWidth: 30, minHeight: 30)
            .background(Capsule().fill(Color(on ? theme.primaryContainer : theme.surfaceContainer)))
            .overlay(Capsule().strokeBorder(Color(theme.accentText), lineWidth: outlined ? 1 : 0))
            .opacity(isEnabled && !dimmed ? 1 : 0.5)
            .frame(minWidth: DockSwitchesFit.minTarget, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(value ?? (on ? DockStrings.selected : ""))
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
    }
}

/// One of the dock's switches, for the fit.
struct DockChipSpec: Identifiable, Equatable {
    enum Kind: Hashable { case screenshot, images, draw, updates }
    let kind: Kind
    let title: String
    var id: Kind { kind }

    var systemImage: String {
        switch kind {
        case .screenshot: return "photo"
        case .images: return "paperclip"
        case .draw: return "pencil"
        case .updates: return "bell"
        }
    }
}

/// Fitting the dock's switches on one line.
enum DockSwitchesFit {
    static let gap: CGFloat = 6
    static let sidePadding: CGFloat = 8
    static let iconGap: CGFloat = 4
    /// The touch target's least width (an icon-only chip's capsule is narrower inside it).
    static let minTarget: CGFloat = 44
    /// Which words give way to icons, in this order, until the row fits.
    static let giveWayOrder: [DockChipSpec.Kind] = [.draw, .updates, .screenshot]

    /// A symbol's width at the chips' text size (semibold, as drawn).
    static func symbolWidth(_ name: String, font: UIFont) -> CGFloat {
        let semibold = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: semibold))?.size.width
            ?? font.pointSize * 1.3
    }

    static func width(_ spec: DockChipSpec, showsTitle: Bool, font: UIFont) -> CGFloat {
        var width = sidePadding * 2 + ceil(symbolWidth(spec.systemImage, font: font))
        if showsTitle {
            width += iconGap + ceil((spec.title as NSString).size(withAttributes: [.font: font]).width)
        }
        return max(minTarget, width)
    }

    static func rowWidth(_ specs: [DockChipSpec], iconOnly: Set<DockChipSpec.Kind>, font: UIFont) -> CGFloat {
        let chips = specs.reduce(CGFloat(0)) { $0 + width($1, showsTitle: !iconOnly.contains($1.kind), font: font) }
        return chips + gap * CGFloat(max(0, specs.count - 1))
    }

    /// The chips that show their icon only so the row fits `available` (none when it fits, or
    /// before the width is known).
    static func iconOnly(_ specs: [DockChipSpec], available: CGFloat, font: UIFont) -> Set<DockChipSpec.Kind> {
        guard available > 0 else { return [] }
        var hidden: Set<DockChipSpec.Kind> = []
        for kind in giveWayOrder {
            if rowWidth(specs, iconOnly: hidden, font: font) <= available { return hidden }
            if specs.contains(where: { $0.kind == kind }) { hidden.insert(kind) }
        }
        return hidden
    }
}

/// The last fit, so typing (which redraws the dock) doesn't measure the chips again.
final class DockSwitchesFitCache {
    private var key: (titles: [String], width: CGFloat, category: UIContentSizeCategory)?
    private var value: Set<DockChipSpec.Kind> = []
    private(set) var computations = 0

    func iconOnly(_ specs: [DockChipSpec], available: CGFloat, category: UIContentSizeCategory) -> Set<DockChipSpec.Kind> {
        let titles = specs.map(\.title)
        if let key, key.titles == titles, key.width == available, key.category == category { return value }
        computations += 1
        let font = DockChip.uiFont(category)
        value = DockSwitchesFit.iconOnly(specs, available: available, font: font)
        key = (titles, available, category)
        return value
    }
}

/// The Updates switch's frame in window coordinates (for the popover's pointer).
private struct UpdatesChipFrameKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

private struct DockSwitchesWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: After Send: the toast and the sent pin

/// "Sent" (or "Saved on your device. We'll send it when you're back online.") with Undo and ×,
/// for 5 seconds; or, in the `.archived` style, "Archived. It's in My feedback › Archived." with
/// Undo alone, as accent text.
final class UndoToastView: UIView {
    enum Style: Equatable {
        /// After Send: Undo as a filled button, then ×.
        case sent
        /// After Archive: one line in the dark bar, Undo as accent-colored text on the
        /// right, no ×.
        case archived
    }

    let style: Style
    let label = UILabel()
    let undoButton = UIButton(type: .system)
    let closeButton = UIButton(type: .system)
    var onUndo: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// The × shows (the "Sent" toast's). The "Archived" toast has Undo alone.
    var showsClose = true {
        didSet {
            closeButton.isHidden = !showsClose
            setNeedsLayout()
            // Its width changes: the overlay sizes it again.
            superview?.setNeedsLayout()
        }
    }

    init(theme: PintivTheme, style: Style = .sent) {
        self.style = style
        super.init(frame: .zero)
        backgroundColor = theme.inverseSurface
        layer.cornerRadius = style == .archived ? 12 : 20
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
        label.font = UIFont.preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = theme.onInverseSurface
        label.numberOfLines = 0
        label.accessibilityIdentifier = "pintiv.toast.text"
        var undo = UIButton.Configuration.filled()
        undo.baseBackgroundColor = theme.onInverseSurface.withAlphaComponent(0.12)
        undo.baseForegroundColor = theme.onInverseSurface
        undo.cornerStyle = .medium
        undo.title = DockStrings.undo
        undo.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .body)
            return attributes
        }
        if style == .archived {
            // 14 pt text, on one line at a phone's width at the default text size; it wraps
            // (never cut off) when it doesn't fit. Undo as the accent's text.
            label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14))
            undo = UIButton.Configuration.plain()
            undo.baseForegroundColor = theme.tipAction
            undo.title = DockStrings.undo
            undo.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
            undo.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFontMetrics(forTextStyle: .subheadline)
                    .scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
                return attributes
            }
            showsClose = false
            closeButton.isHidden = true
        }
        undoButton.configuration = undo
        undoButton.accessibilityHint = DockStrings.undoHint
        undoButton.accessibilityIdentifier = "pintiv.toast.undo"
        undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        var close = UIButton.Configuration.plain()
        close.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium))
        close.baseForegroundColor = theme.onInverseSurface.withAlphaComponent(0.8)
        closeButton.configuration = close
        closeButton.accessibilityLabel = DockStrings.dismissToast
        closeButton.accessibilityIdentifier = "pintiv.toast.close"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        [label, undoButton, closeButton].forEach(addSubview)
        accessibilityIdentifier = "pintiv.toast"
        shouldGroupAccessibilityChildren = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(text: String) {
        label.text = text
        setNeedsLayout()
    }

    @objc private func undoTapped() { onUndo?() }
    @objc private func closeTapped() { onDismiss?() }

    /// The text's left inset, and the bar's least height.
    private var leading: CGFloat { style == .archived ? 16 : 24 }
    private var minHeight: CGFloat { style == .archived ? 44 : 52 }

    private var buttonSizes: (CGSize, CGSize) {
        let undo = undoButton.sizeThatFits(CGSize(width: 200, height: 200))
        return (CGSize(width: max(44, ceil(undo.width)), height: max(36, ceil(undo.height))),
                CGSize(width: showsClose ? 44 : (style == .archived ? 4 : 12), height: 44))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let (undo, close) = buttonSizes
        let labelWidth = max(40, size.width - leading - 12 - undo.width - close.width - 4)
        let text = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude))
        let height = max(minHeight, ceil(text.height) + (style == .archived ? 20 : 24))
        return CGSize(width: min(size.width, ceil(leading + min(text.width, labelWidth) + 12 + undo.width + close.width + 4)),
                      height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let (undo, close) = buttonSizes
        closeButton.frame = CGRect(x: bounds.maxX - close.width - 4, y: (bounds.height - close.height) / 2,
                                   width: close.width, height: close.height)
        undoButton.frame = CGRect(x: closeButton.frame.minX - undo.width, y: (bounds.height - undo.height) / 2,
                                  width: undo.width, height: undo.height)
        label.frame = CGRect(x: leading, y: 0, width: max(0, undoButton.frame.minX - 12 - leading), height: bounds.height)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }
}

/// A sent comment's pin on the frozen screen: the person's own pin's "Y" disc, filled with a
/// white ring, as pin mode draws their pins ("the pin becomes yours"). Not interactive: its
/// thread opens once the server has it.
final class SentPinView: UIView {
    /// The pin's spot, normalized to the screenshot.
    let position: CGPoint
    let label = UILabel()

    init(position: CGPoint, theme: PintivTheme) {
        self.position = position
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        backgroundColor = theme.primary
        layer.cornerRadius = 14
        layer.borderWidth = 2
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        label.text = PintivStrings.yourPinMark
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = theme.onPrimary
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = DockStrings.yourPin
        accessibilityIdentifier = "pintiv.sentPin"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

// MARK: The held send (5 seconds of Undo)

/// A comment held for Undo: the upload waits `delay` seconds, then sends (or saves offline).
/// `commit()` sends at once (a new pin, Done, the app leaving); `undo()` takes it back while it
/// still waits. The draft stays the live one until the send has read it.
@MainActor
final class HeldSend {
    static var delay: TimeInterval = 5

    let draftId: UUID
    /// The pin's spot (nil: text only), to put it back on Undo.
    let pin: CGPoint?
    let model: ComposerModel
    let showedOffline: Bool
    private let services: FeedbackServices
    private var timer: Task<Void, Never>?
    /// The drawing's marks when it was sent, put back on Undo (nil: no drawing tools).
    var drawing: DrawingModel?
    /// Whether Send left a "your comment" pin on the screen (false for a comment with no pin).
    var addedPin = false
    private(set) var isCommitted = false
    private(set) var isUndone = false
    /// The send's outcome, once known.
    var onResult: ((SubmitOutcome) -> Void)?
    /// The 5 seconds ran out (or commit was called): the toast goes.
    var onCommitted: (() -> Void)?

    init(model: ComposerModel, pin: CGPoint?, showedOffline: Bool, services: FeedbackServices) {
        self.model = model
        self.draftId = model.draftId
        self.pin = pin
        self.showedOffline = showedOffline
        self.services = services
    }

    func start() {
        let clock = services.clock
        var delay = Self.delay
        #if DEBUG
        // UI tests: `-pintivDebugUndoSeconds 15` gives XCUITest time to find Undo. Debug only.
        let debugDelay = UserDefaults.standard.double(forKey: "pintivDebugUndoSeconds")
        if debugDelay > 0 { delay = debugDelay }
        #endif
        // Told "Sent" from now: a reset before the upload keeps it for its sender.
        services.sending.setHeld(draftId: draftId, held: true)
        timer = Task { [weak self] in
            do {
                try await clock.sleep(seconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.commit()
        }
    }

    /// Sends now (once). The send reads the draft before this returns, so a new draft can follow.
    func commit() {
        guard !isCommitted, !isUndone else { return }
        isCommitted = true
        timer?.cancel()
        timer = nil
        // Still held until the send has its copy on the device or ends (the network clears it):
        // a reset in between keeps it for its sender.
        // Background time for the whole send, so it finishes (or is saved) when the app leaves
        // the front mid-upload. The report is also on the device before it goes
        // (`PintivNetwork.submitOrSave`): if iOS ends the time first, a later flush sends it.
        let hold = BackgroundHold(HeldSend.backgroundTasks, name: "pintiv.send")
        let task = services.sending.beginSubmitOrSave(draftId: draftId)
        onCommitted?()
        // Holds itself until the result comes back, so the outcome is handled (kept on failure,
        // the outbox told, the composer invalidated) even after the session let go of it.
        Task {
            let outcome = await task.value
            self.onResult?(outcome)
            self.onResult = nil
            self.onCommitted = nil
            hold.end()
        }
    }

    /// iOS's background time for a send (tests give a fake).
    static var backgroundTasks: OutboxBackgroundTasks = UIKitBackgroundTasks()


    /// Takes the comment back while it still waits. False once it was sent.
    @discardableResult
    func undo() -> Bool {
        guard !isCommitted, !isUndone else { return false }
        isUndone = true
        timer?.cancel()
        timer = nil
        services.sending.setHeld(draftId: draftId, held: false)
        return true
    }

    /// The session dropped it (reset): nothing is sent.
    func drop() {
        guard !isCommitted else { return }
        isUndone = true
        timer?.cancel()
        timer = nil
        services.sending.setHeld(draftId: draftId, held: false)
    }
}


/// One stretch of background time from iOS, ended once: by `end()`, or when iOS says the time
/// is up (then at once, or iOS would end the app).
@MainActor
final class BackgroundHold {
    private let tasks: OutboxBackgroundTasks
    private var task: UIBackgroundTaskIdentifier = .invalid

    init(_ tasks: OutboxBackgroundTasks, name: String) {
        self.tasks = tasks
        task = tasks.begin(name: name) { [weak self] in
            PintivFailSafe.onMain(.upload) { self?.end() }
        }
    }

    func end() {
        guard task != .invalid else { return }
        let ending = task
        task = .invalid
        tasks.end(ending)
    }
}
