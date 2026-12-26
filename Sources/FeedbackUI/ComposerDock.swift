import FeedbackNetwork
import SwiftUI
import UIKit

// Commenting in the comment sheet. A tap drops the pin and the keyboard opens
// with the sheet on top of it, rounded at the top and reaching behind the keyboard: the grabber, the
// field, any image thumbnails, then the round buttons (Screenshot, Images, Draw, Updates; × and
// Send on the right). × closes the sheet and keeps the comment; pin mode stays on and the next tap
// drops the pin again. After Send, the keyboard drops, the pin
// becomes the person's own, a toast says "Sent" with Undo for 5 seconds (the upload waits until
// then), and a bottom bar keeps pin mode on.

enum DockStrings {
    static let placeholder = "Add a comment"
    static let fieldLabel = "Comment"
    static let send = "Send"
    static let sendDisabledHint = "Write a comment first."
    static let screenshot = "Screenshot"
    static let screenshotHint = "Shows what's sent with your comment."
    static let images = "Images"
    static let imagesHint = "Adds up to 3 images from your photos."
    static func imagesValue(_ count: Int, of limit: Int) -> String { "\(count) of \(limit)" }
    static let imagesLimit = "Up to 3 images."
    static let draw = "Draw"
    static let drawHint = "Opens the drawing tools. The keyboard goes down."
    /// The grab handle on top of the dock (and its VoiceOver action): the dock goes down, the pin
    /// lifts and the next tap drops it again.
    static let handle = "Close the comment, keep the text"
    static let handleHint = "Tap where to pin it again."
    /// The sheet's ×: the sheet and the keyboard go down, pin mode stays on and the comment is kept.
    static let close = "Close the comment"
    static let closeHint = "Your comment is kept."
    static let updates = "Updates"
    static let updatesOnHint = "You'll hear back when the team replies."
    static let updatesOffHint = "Sign in to hear back when the team replies."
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
    /// After Send while online, from the moment of Send (pin mode stays on; text only carries it in
    /// a window of its own); the upload runs out of sight.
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

// MARK: The comment sheet

/// The comment sheet's sizes, from the approved design.
enum DockMetrics {
    /// The sheet's top corners (square at the bottom).
    static let sheetCorner: CGFloat = 24
    static let sidePadding: CGFloat = 16
    /// From the sheet's top to the grabber.
    static let topPadding: CGFloat = 8
    /// Between the grabber, the field and the button row.
    static let gap: CGFloat = 12
    /// Between the button row and the keyboard (or the home indicator's space).
    static let bottomPadding: CGFloat = 16
    static let grabber = CGSize(width: 36, height: 5)
    static let fieldMinHeight: CGFloat = 52
    static let fieldCorner: CGFloat = 16
    static let fieldPadding = EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
    /// The field's text, in points at the default text size (it follows Dynamic Type as the body does).
    static let textSize: CGFloat = 16
    /// The round buttons, and their touch targets around them.
    static let button: CGFloat = 40
    static let target: CGFloat = 44
    static let buttonGap: CGFloat = 8
    /// The × button's ring.
    static let ringWidth: CGFloat = 1.5
    /// The Images count's badge: its height, and how far it sits above the button's top.
    static let badgeHeight: CGFloat = 16
    static let badgeRise: CGFloat = 5
    /// Send's look while the field is empty.
    static let disabledSendOpacity: CGFloat = 0.4

    /// The field's font: 16 pt at the default text size, scaled as the body is.
    static func uiFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: textSize), compatibleWith: traits)
    }
}

/// What the comment sheet shows when it's short of room above the keyboard (a phone in
/// landscape, the largest text sizes): the thumbnails give way first, then "Sounds like"; the
/// field and the buttons always stay.
enum DockRoom {
    /// The thumbnails' height in the sheet, with the gap above them.
    static let strip: CGFloat = ImageThumbnailStrip.height + DockMetrics.gap
    /// "Sounds like" before it was measured: one line of each text and its padding.
    static let bandEstimate: CGFloat = 57

    /// The sheet's height without the thumbnails or "Sounds like", for a field `field` tall.
    static func base(field: CGFloat) -> CGFloat {
        DockMetrics.topPadding + DockMetrics.grabber.height + DockMetrics.gap + field + DockMetrics.gap
            + DockMetrics.button + DockMetrics.bottomPadding
    }

    /// Whether the thumbnails (`strip` tall; nil: none) and "Sounds like" (`band` tall; nil: none)
    /// show in `room`.
    static func shown(base: CGFloat, strip: CGFloat?, band: CGFloat?, room: CGFloat) -> (strip: Bool, band: Bool) {
        let room = room.isNaN ? .greatestFiniteMagnitude : room
        func fits(_ parts: CGFloat...) -> Bool { base + parts.reduce(0, +) <= room }
        switch (strip, band) {
        case let (strip?, band?):
            if fits(strip, band) { return (true, true) }
            // The thumbnails give way first; when "Sounds like" doesn't fit either, they come back if they fit alone.
            if fits(band) { return (false, true) }
            return (fits(strip), false)
        case let (strip?, nil): return (fits(strip), false)
        case let (nil, band?): return (false, fits(band))
        case (nil, nil): return (false, false)
        }
    }
}

/// The comment sheet's colors: the frames' values with pintiv's own theme. A Branding accent (or an
/// app's own `PintivTheme.primary`) takes the accent's roles; an app's own `surface` takes the
/// neutral ones from the theme.
struct DockPalette {
    let sheet: UIColor
    let grabber: UIColor
    let field: UIColor
    let fieldText: UIColor
    let placeholder: UIColor
    let onFill: UIColor
    let onIcon: UIColor
    let offFill: UIColor
    let offIcon: UIColor
    let ring: UIColor
    let closeIcon: UIColor
    let send: UIColor
    let sendIcon: UIColor
    let badge: UIColor
    let badgeText: UIColor

    /// The shadow above the sheet (0, -2, blur 24): black at 10% in light, 45% in dark.
    static let shadowOpacityLight: Float = 0.10
    static let shadowOpacityDark: Float = 0.45
    static let shadowRadius: CGFloat = 12

    init(theme: PintivTheme) {
        // The frames' colors are made once (stable instances: SwiftUI sees no change as people type).
        let frames = Self.frames
        if theme.surface.isEqual(UIColor.systemBackground) {
            sheet = frames.sheet
            grabber = frames.grabber
            field = frames.field
            fieldText = frames.fieldText
            placeholder = frames.placeholder
            offFill = frames.offFill
            offIcon = frames.offIcon
        } else {
            sheet = theme.surface
            grabber = theme.outlineVariant
            field = theme.surfaceContainer
            fieldText = theme.onSurface
            placeholder = theme.outline
            offFill = theme.surfaceContainer
            offIcon = theme.onSurfaceVariant
        }
        ring = grabber
        closeIcon = fieldText
        if theme.brandOnSurface == nil, theme.primary.isEqual(PintivTheme.defaultPrimary) {
            onFill = frames.onFill
            onIcon = frames.onIcon
            send = PintivTheme.defaultPrimary
            sendIcon = .white
        } else {
            onFill = theme.primaryContainer
            onIcon = theme.brandText
            send = theme.primary
            sendIcon = theme.onPrimary
        }
        badge = send
        badgeText = sendIcon
    }

    /// The approved frames' colors, light and dark.
    private struct Frames {
        let sheet = PintivTheme.dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
        let grabber = PintivTheme.dynamic(light: 0xD0D3DC, dark: 0x48484A)
        let field = PintivTheme.dynamic(light: 0xF6F7FB, dark: 0x2C2C2E)
        let fieldText = PintivTheme.dynamic(light: 0x040838, dark: 0xF2F2F7)
        let placeholder = PintivTheme.dynamic(light: 0x8A8FA8, dark: 0x8E8E93)
        let offFill = PintivTheme.dynamic(light: 0xF1F2F6, dark: 0x2C2C2E)
        let offIcon = PintivTheme.dynamic(light: 0x5A6079, dark: 0xC7C7CC)
        let onFill = PintivTheme.dynamic(light: 0xEEEBFF, dark: 0x2A2456)
        let onIcon = PintivTheme.dynamic(light: 0x2504FD, dark: 0xBDB4FF)
    }

    private static let frames = Frames()
}

/// The comment sheet's content: the field, then the round buttons under it (Screenshot, Images,
/// Draw, Updates; × and Send on the right). The grabber above the field is the container's
/// (`DockHandleButton`); this keeps its place.
struct ComposerDockView: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme
    /// The Screenshot button: What's sent (its image opens the review: Hide, Draw, Remove).
    let onScreenshot: () -> Void
    /// The Images button: the photo picker (nil: images aren't offered).
    let onImages: (() -> Void)?
    /// The Draw button: pin mode's drawing tools (nil: drawing is off).
    let onDraw: (() -> Void)?
    /// ×: the sheet and the keyboard go down and the comment is kept (nil: no ×).
    var onClose: (() -> Void)? = nil

    @State private var fieldHeight: CGFloat = 0
    /// "Sounds like"'s height, as last measured (kept while it's hidden, to know when it fits again).
    @State private var bandHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = DockMetrics.textSize
    /// One line of the field's text (the system font's line at 16 pt), scaled as the text is.
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 19.1

    var body: some View {
        let palette = DockPalette(theme: theme)
        let shown = shownParts
        VStack(alignment: .leading, spacing: 0) {
            // "Sounds like…" is a band on top of the sheet, above its grabber: its height goes to
            // the container, which puts the grabber under it.
            if let item = model.dockSimilarItem, shown.band {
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
            VStack(alignment: .leading, spacing: DockMetrics.gap) {
                // The grabber's place (the container draws it and takes its tap and drag).
                Color.clear.frame(height: DockMetrics.grabber.height).accessibilityHidden(true)
                field(palette)
                if shown.strip {
                    ImageThumbnailStrip(images: model.imagePreviews, onRemove: { model.removeImage(at: $0) }, theme: theme)
                }
                buttonRow(palette)
            }
            .padding(.horizontal, DockMetrics.sidePadding)
            .padding(.top, DockMetrics.topPadding)
            .padding(.bottom, DockMetrics.bottomPadding)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onPreferenceChange(DockTopBandHeightKey.self) { height in
            if height.isFinite, height > 0 { bandHeight = height }
        }
        .onAppear { model.similarLineFits(similarLineFits) }
        .onChange(of: similarLineFits) { model.similarLineFits($0) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.hasScreenshot ? "pintiv.composer" : "pintiv.composer.textOnly")
    }

    /// Which of the thumbnails and "Sounds like" fit the sheet's room (`DockRoom`).
    private var shownParts: (strip: Bool, band: Bool) {
        DockRoom.shown(base: baseHeight, strip: stripHeight, band: model.dockSimilarItem == nil ? nil : bandCandidate,
                       room: model.sheetRoom)
    }

    /// Whether "Sounds like" would show if a list came now (it isn't counted as shown otherwise).
    private var similarLineFits: Bool {
        DockRoom.shown(base: baseHeight, strip: stripHeight, band: bandCandidate, room: model.sheetRoom).band
    }

    private var baseHeight: CGFloat {
        let oneLine = lineHeight + DockMetrics.fieldPadding.top + DockMetrics.fieldPadding.bottom
        return DockRoom.base(field: max(DockMetrics.fieldMinHeight, oneLine, fieldHeight))
    }

    private var stripHeight: CGFloat? { model.imagePreviews.isEmpty ? nil : DockRoom.strip }
    private var bandCandidate: CGFloat { bandHeight > 0 ? bandHeight : DockRoom.bandEstimate }

    // MARK: The field

    private func field(_ palette: DockPalette) -> some View {
        let oneLine = lineHeight + DockMetrics.fieldPadding.top + DockMetrics.fieldPadding.bottom
        return ZStack(alignment: .leading) {
            if model.comment.isEmpty {
                Text(DockStrings.placeholder)
                    .font(.system(size: textSize))
                    .foregroundColor(Color(palette.placeholder))
                    .lineLimit(1)
                    .padding(DockMetrics.fieldPadding)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            DockTextView(text: $model.comment, focusRequest: model.focusRequest, focus: model.dockFocus,
                         theme: theme, textColor: palette.fieldText, limit: ComposerModel.commentLimit, height: $fieldHeight)
                .frame(height: max(oneLine, fieldHeight))
        }
        .frame(maxWidth: .infinity, minHeight: DockMetrics.fieldMinHeight)
        .background(RoundedRectangle(cornerRadius: DockMetrics.fieldCorner).fill(Color(palette.field)))
    }

    // MARK: The buttons

    /// The four on the left scroll sideways when they don't fit (the largest text sizes on a narrow
    /// screen); × and Send stay on the right.
    private func buttonRow(_ palette: DockPalette) -> some View {
        let inset = (DockMetrics.target - DockMetrics.button) / 2
        return HStack(spacing: DockMetrics.buttonGap - 2 * inset) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DockMetrics.buttonGap - 2 * inset) { toggles(palette) }
                    // Room for the Images count's badge above its button.
                    .padding(.vertical, DockMetrics.badgeRise)
            }
            .pintivBouncesOnlyWhenScrolling()
            .frame(maxWidth: .infinity)
            .frame(height: DockMetrics.target + 2 * DockMetrics.badgeRise)
            closeButton(palette)
            sendButton(palette)
        }
        // The targets reach past the buttons' edges: the row lines up on the buttons, as drawn.
        .padding(.horizontal, -inset)
        .padding(.vertical, -inset - DockMetrics.badgeRise)
    }

    @ViewBuilder
    private func toggles(_ palette: DockPalette) -> some View {
        if model.canHaveScreenshot {
            // What's sent: also with the screenshot turned off there, to turn it back on.
            DockRoundButton(glyph: .photo, on: model.hasScreenshot, palette: palette, label: DockStrings.screenshot,
                            value: model.hasScreenshot ? DockStrings.on : DockStrings.off, hint: DockStrings.screenshotHint,
                            identifier: "pintiv.dock.screenshot") {
                model.hideUpdatesPopover()
                onScreenshot()
            }
            .disabled(!model.canPreviewScreenshot)
        }
        if onImages != nil {
            DockRoundButton(glyph: .paperclip, on: !model.images.isEmpty, palette: palette, label: DockStrings.images,
                            value: model.images.isEmpty ? nil : DockStrings.imagesValue(model.images.count, of: ComposerModel.maxImages),
                            hint: DockStrings.imagesHint, identifier: "pintiv.dock.images",
                            dimmed: model.images.count >= ComposerModel.maxImages,
                            badge: model.images.isEmpty ? nil : "\(model.images.count)") {
                model.hideUpdatesPopover()
                model.imagesTapped(open: onImages)
            }
        }
        if onDraw != nil, model.hasScreenshot {
            DockRoundButton(glyph: .pen, on: false, palette: palette, label: DockStrings.draw, value: nil,
                            hint: DockStrings.drawHint, identifier: "pintiv.dock.draw") {
                model.hideUpdatesPopover()
                onDraw?()
            }
        }
        if model.appUpdates != nil {
            // The app's identity covers the person: on by default, and a tap shows where updates go
            // (never pintiv's sign-in).
            DockRoundButton(glyph: .bell, on: model.appUpdatesOn, palette: palette, label: DockStrings.updates,
                            value: model.appUpdatesOn ? DockStrings.on : DockStrings.off,
                            hint: model.appUpdatesOn ? DockStrings.updatesByAppHint : DockStrings.updatesByAppOffHint,
                            identifier: "pintiv.composer.getUpdates") {
                model.updatesTapped()
            }
            .background(GeometryReader { geometry in
                Color.clear.preference(key: UpdatesChipFrameKey.self, value: geometry.frame(in: .global))
            })
            .onPreferenceChange(UpdatesChipFrameKey.self) { model.updatesChipFrame = $0 }
        } else {
            DockRoundButton(glyph: .bell, on: model.isSignedIn, palette: palette, label: DockStrings.updates,
                            value: model.isSignedIn ? DockStrings.on : DockStrings.off,
                            hint: model.isSignedIn ? DockStrings.updatesOnHint : DockStrings.updatesOffHint,
                            identifier: "pintiv.composer.getUpdates") {
                model.updatesTapped()
            }
        }
    }

    @ViewBuilder
    private func closeButton(_ palette: DockPalette) -> some View {
        if let onClose {
            Button(action: {
                model.hideUpdatesPopover()
                onClose()
            }) {
                DockGlyphView(glyph: .close, color: Color(palette.closeIcon))
                    .frame(width: DockMetrics.button, height: DockMetrics.button)
                    .overlay(Circle().strokeBorder(Color(palette.ring), lineWidth: DockMetrics.ringWidth))
                    .frame(width: DockMetrics.target, height: DockMetrics.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(DockStrings.close)
            .accessibilityHint(DockStrings.closeHint)
            .accessibilityIdentifier("pintiv.composer.close")
            .accessibilityShowsLargeContentViewer()
        }
    }

    private func sendButton(_ palette: DockPalette) -> some View {
        Button(action: { model.sendFromDock() }) {
            DockGlyphView(glyph: .send, color: Color(palette.sendIcon))
                .frame(width: DockMetrics.button, height: DockMetrics.button)
                .background(Circle().fill(Color(palette.send)))
                .modifier(AccentEdge(shape: Circle(), fill: palette.send, surface: palette.sheet))
                .opacity(model.canSend ? 1 : DockMetrics.disabledSendOpacity)
                .frame(width: DockMetrics.target, height: DockMetrics.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!model.canSend)
        .accessibilityLabel(DockStrings.send)
        .accessibilityHint(model.canSend ? "" : DockStrings.sendDisabledHint)
        .accessibilityIdentifier("pintiv.composer.send")
        .accessibilityShowsLargeContentViewer()
    }
}

/// One of the sheet's round switches: its icon in a 40 pt circle, tinted when on, in a 44 pt target;
/// Images' count in a badge at its top right.
struct DockRoundButton: View {
    let glyph: DockGlyph
    let on: Bool
    let palette: DockPalette
    let label: String
    /// What VoiceOver reads after the name ("On", "1 of 3"); nil: nothing.
    let value: String?
    let hint: String
    let identifier: String
    /// Looks unavailable but stays tappable (Images at 3: a tap says the limit).
    var dimmed = false
    var badge: String? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            DockGlyphView(glyph: glyph, color: Color(on ? palette.onIcon : palette.offIcon))
                .frame(width: DockMetrics.button, height: DockMetrics.button)
                .background(Circle().fill(Color(on ? palette.onFill : palette.offFill)))
                .opacity(isEnabled && !dimmed ? 1 : 0.5)
                .overlay(badgeView, alignment: .topTrailing)
                .frame(width: DockMetrics.target, height: DockMetrics.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
        .accessibilityShowsLargeContentViewer()
    }

    @ViewBuilder
    private var badgeView: some View {
        if let badge {
            Text(badge)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color(palette.badgeText))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 4)
                .frame(minWidth: DockMetrics.badgeHeight - 3, minHeight: DockMetrics.badgeHeight)
                .background(Capsule().fill(Color(palette.badge)))
                .overlay(Capsule().strokeBorder(Color(palette.sheet), lineWidth: DockMetrics.ringWidth))
                .offset(y: -DockMetrics.badgeRise)
                .accessibilityHidden(true)
        }
    }
}

private extension View {
    /// A row that fits doesn't bounce sideways (iOS 16.4 and later; before, it bounces as any scroll view).
    @ViewBuilder
    func pintivBouncesOnlyWhenScrolling() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            self
        }
    }
}

/// The Updates button's frame in window coordinates (for the popover's pointer).
private struct UpdatesChipFrameKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

// MARK: After Send: the toast and the sent pin

/// After Send online, "Sent. Tap anywhere for another." with Undo for 5 seconds, in the `.flow`
/// style (the design's: 14 pt medium, Undo as a small chip, no ×); offline at Send, "Saved on your
/// device. We'll send it when you're back online." with Undo and × (and the notices, with ×); in the
/// `.archived` style, "Archived. It's in My feedback › Archived." with Undo alone, as accent text.
final class UndoToastView: UIView {
    enum Style: Equatable {
        /// Undo as a filled button, then ×.
        case sent
        /// After Send while online: 14 pt medium text, Undo as a small chip while the
        /// send is held, no ×.
        case flow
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
        layer.cornerRadius = style == .sent ? 20 : 12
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
        } else if style == .flow {
            // The design's frames: 14 pt medium white text; Undo a 13 pt medium chip, 12% white,
            // 7 pt corners, 10 × 4 pt insets; 16 pt in on the left, 10 on the right, 8 above and
            // below; the shadow 8 pt down, 24 pt blur, 16%.
            label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
            undo = UIButton.Configuration.filled()
            undo.baseBackgroundColor = theme.onInverseSurface.withAlphaComponent(0.12)
            undo.baseForegroundColor = theme.onInverseSurface
            undo.background.cornerRadius = 7
            undo.cornerStyle = .fixed
            undo.title = DockStrings.undo
            undo.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            undo.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .medium))
                return attributes
            }
            layer.shadowColor = UIColor(red: 0x05 / 255, green: 0x08 / 255, blue: 0x38 / 255, alpha: 1).cgColor
            layer.shadowOpacity = 0.16
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: 8)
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

    /// Shows or hides Undo; the toast is sized again (text only's window has none).
    @_optimize(size)
    func setUndoShown(_ shown: Bool) {
        guard undoButton.isHidden == shown else { return }
        undoButton.isHidden = !shown
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    // MARK: The `.flow` style (the send toast, as designed)

    private static let flowInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 10)
    private static let flowGap: CGFloat = 12
    /// The text's line at 14 pt (18.2 in the frames): one line is 34 pt high, 41 with Undo.
    private static let flowLine: CGFloat = 18

    private var flowUndoSize: CGSize? {
        guard !undoButton.isHidden else { return nil }
        let fit = undoButton.sizeThatFits(CGSize(width: 200, height: 200))
        return CGSize(width: ceil(fit.width), height: max(25, ceil(fit.height)))
    }

    @_optimize(size)
    private func flowSize(_ size: CGSize) -> CGSize {
        let insets = Self.flowInsets
        let undo = flowUndoSize
        let undoWidth = undo.map { $0.width + Self.flowGap } ?? 0
        let labelWidth = max(40, size.width - insets.left - insets.right - undoWidth)
        let text = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude))
        let content = max(Self.flowLine, ceil(text.height), undo?.height ?? 0)
        return CGSize(width: min(size.width, ceil(insets.left + min(ceil(text.width), labelWidth) + undoWidth + insets.right)),
                      height: content + insets.top + insets.bottom)
    }

    @_optimize(size)
    private func layoutFlow() {
        let insets = Self.flowInsets
        if let undo = flowUndoSize {
            undoButton.frame = CGRect(x: bounds.maxX - insets.right - undo.width, y: ((bounds.height - undo.height) / 2).rounded(),
                                      width: undo.width, height: undo.height)
        }
        let right = flowUndoSize == nil ? bounds.maxX - insets.right : undoButton.frame.minX - Self.flowGap
        label.frame = CGRect(x: insets.left, y: insets.top, width: max(0, right - insets.left),
                             height: max(0, bounds.height - insets.top - insets.bottom))
    }

    /// The Undo chip is 25 pt high: a touch anywhere on the toast's right end, Undo's side of the
    /// text, takes it, so the target is the toast's whole height.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard style == .flow, hit === self, !undoButton.isHidden, undoButton.isEnabled,
              point.x >= undoButton.frame.minX - Self.flowGap / 2 else { return hit }
        return undoButton
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        if style == .flow { return flowSize(size) }
        let (undo, close) = buttonSizes
        let labelWidth = max(40, size.width - leading - 12 - undo.width - close.width - 4)
        let text = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude))
        let height = max(minHeight, ceil(text.height) + (style == .archived ? 20 : 24))
        return CGSize(width: min(size.width, ceil(leading + min(text.width, labelWidth) + 12 + undo.width + close.width + 4)),
                      height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if style == .flow {
            layoutFlow()
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
            return
        }
        let (undo, close) = buttonSizes
        closeButton.frame = CGRect(x: bounds.maxX - close.width - 4, y: (bounds.height - close.height) / 2,
                                   width: close.width, height: close.height)
        undoButton.frame = CGRect(x: closeButton.frame.minX - undo.width, y: (bounds.height - undo.height) / 2,
                                  width: undo.width, height: undo.height)
        label.frame = CGRect(x: leading, y: 0, width: max(0, undoButton.frame.minX - 12 - leading), height: bounds.height)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }
}

/// A sent comment's pin on the frozen screen: the person's own pin's "Y" disc, filled with the
/// accent, its ring and "Y" in the edge color (white, or the dark ink on a light accent), as pin
/// mode draws their pins ("the pin becomes yours"). A tap on it (the overlay's) opens its thread at
/// once, before and after it lands, as any of your pins.
final class SentPinView: UIView {
    /// The pin's spot, normalized to the screenshot (moved with its content when the app scrolls
    /// under pin mode).
    var position: CGPoint
    /// Where it is (overlay points) while the app has scrolled it off the screen: hidden until a
    /// scroll brings it back. Nil: on screen.
    var awayCenter: CGPoint?
    var isScrolledAway: Bool { awayCenter != nil }
    /// What it was sent as (nil: a pin that can't open, as before).
    var record: SentPin? {
        didSet { accessibilityTraits = record == nil ? .none : .button }
    }
    /// VoiceOver's activate: the overlay opens its thread. False: nothing opened.
    var onActivate: (() -> Bool)?
    let label = UILabel()
    /// The ring's and the "Y"'s color (`PinEdge`).
    private var edgeColor: UIColor

    init(position: CGPoint, theme: PintivTheme) {
        self.position = position
        edgeColor = PinEdge.color(on: theme.primary)
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        backgroundColor = theme.primary
        layer.cornerRadius = 14
        layer.borderWidth = 2
        applyRingColor()
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        label.text = PintivStrings.yourPinMark
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = edgeColor
        label.textAlignment = .center
        label.frame = bounds
        addSubview(label)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = DockStrings.yourPin
        accessibilityIdentifier = "pintiv.sentPin"
    }

    override func accessibilityActivate() -> Bool {
        var opened = false
        PintivFailSafe.run(.pins) { opened = onActivate?() ?? false }
        return opened
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// A fresh config's Branding while it shows: the accent fill, its ring and "Y" in the new edge color.
    func apply(theme: PintivTheme) {
        edgeColor = PinEdge.color(on: theme.primary)
        backgroundColor = theme.primary
        label.textColor = edgeColor
        applyRingColor()
    }

    private func applyRingColor() {
        layer.borderColor = edgeColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
    }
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
    /// The overlay's toast this send put up ("Sent", with Undo), which a refusal's notice
    /// replaces while it is still on show (nil: none, as offline at Send).
    var toastGeneration: Int?
    /// Text only's toast in its own window (SendToastWindow), once feedback closed at commit.
    var windowToastGeneration: Int?
    /// Its pin, as it works before it lands (nil: no pin was left).
    var record: SentPin?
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

    /// The session dropped it (reset): nothing is sent, and what waited for its pin to land is told it won't.
    func drop() {
        guard !isCommitted else { return }
        record?.markDeleted()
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
