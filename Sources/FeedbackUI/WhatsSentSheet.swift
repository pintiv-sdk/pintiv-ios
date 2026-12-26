import SwiftUI
import UIKit

// What's sent: the comment field's Screenshot switch opens a sheet with
// the exact image the comment uploads (the draft's masked JPEG, its masks painted in, decoded off
// the main thread for display), the pin where it is (none for a whole-screen comment), a switch to
// send text only, and Done. Its image opens the review (hide part, draw, remove), as the switch
// did before.

enum WhatsSentStrings {
    static let title = "What\u{2019}s sent"
    static let line = "With your comment: this screenshot, the screen\u{2019}s name, the app version and the device."
    static let screenshot = "Screenshot"
    static let note = "Hidden before it leaves your phone: passwords, card fields and anything the app marks private."
    /// The note at "Hide passwords and card details only": the app's private views show.
    static let noteSecureFieldsOnly = "Hidden before it leaves your phone: passwords and card fields."
    /// The note at "Hide nothing": only passwords and one-time codes are still hidden.
    static let noteNone = "Hidden before it leaves your phone: passwords and one-time codes."

    /// The note for the privacy level the screenshot was taken with.
    static func note(for hiding: ScreenshotHiding) -> String {
        switch hiding {
        case .standard: return note
        case .secureFieldsOnly: return noteSecureFieldsOnly
        case .none: return noteNone
        }
    }

    /// The line above the image: what goes with the comment, with the details of what the pin
    /// points at and the app's own details when those are sent.
    static func line(sendsPinTarget: Bool, sendsContext: Bool) -> String {
        var parts = ["this screenshot", "the screen\u{2019}s name"]
        if sendsPinTarget { parts.append("what the pin points at") }
        parts.append("the app version")
        parts.append("the device")
        if sendsContext { parts.append("details the app adds") }
        guard let last = parts.popLast() else { return line }
        return "With your comment: " + parts.joined(separator: ", ") + " and " + last + "."
    }
    static let done = "Done"
    /// VoiceOver: the image.
    static let imageLabel = "The screenshot sent with your comment"
    static let imageHint = "Opens the screenshot to hide, draw on or remove it."
    static let notSent = "Not sent"
}

/// What's sent's state: the bytes it shows, the pin, the switch. Main thread only.
@MainActor
final class WhatsSentModel: ObservableObject {
    /// The JPEG shown: the draft's bytes, as uploaded (masked as the app's Screenshot privacy
    /// setting says; at "Nothing", only password and one-time-code fields).
    let jpeg: Data
    /// The pin, normalized to the image; nil: none (a whole-screen comment).
    let pin: CGPoint?
    /// The privacy level the screenshot was taken with: the note says what it hid.
    let hiding: ScreenshotHiding
    /// The line above the image, from what goes with the comment.
    let line: String
    /// The note under the switch, for `hiding`.
    var note: String { WhatsSentStrings.note(for: hiding) }
    /// The switch: the screenshot is sent.
    @Published private(set) var isOn: Bool
    /// `jpeg` decoded (downsampled) off the main thread; nil until then.
    @Published private(set) var image: UIImage?
    /// The switch changed: the composer turns the screenshot off or back on. False: it didn't.
    var onToggle: (Bool) -> Bool
    var onDone: () -> Void
    /// The image's tap: the review (nil: not offered).
    var onOpenReview: (() -> Void)?
    private var decodeTask: Task<Void, Never>?

    /// The largest side the preview is decoded at (pixels): sharp on a 3x screen at its size.
    static let maxPreviewPixels: CGFloat = 1400

    init(jpeg: Data, pin: CGPoint?, isOn: Bool, onToggle: @escaping (Bool) -> Bool, onDone: @escaping () -> Void,
         onOpenReview: (() -> Void)?, hiding: ScreenshotHiding = .standard, sendsPinTarget: Bool = false,
         sendsContext: Bool = false) {
        self.jpeg = jpeg
        self.hiding = hiding
        self.line = WhatsSentStrings.line(sendsPinTarget: sendsPinTarget, sendsContext: sendsContext)
        self.pin = pin.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        self.isOn = isOn
        self.onToggle = onToggle
        self.onDone = onDone
        self.onOpenReview = onOpenReview
        let data = jpeg
        decodeTask = Task { [weak self] in
            let decoded = await ImageThumbnailStrip.thumbnail(from: data, maxPixel: Self.maxPreviewPixels)
            guard !Task.isCancelled else { return }
            self?.image = decoded
        }
    }

    deinit { decodeTask?.cancel() }

    /// The switch was flipped.
    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if onToggle(on) { isOn = on }
    }

    /// The image's width over its height (the design's screen until it is decoded).
    var aspect: CGFloat {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return 393.0 / 852.0 }
        return size.width / size.height
    }
}

/// The sheet's content, as the design draws it: title, the line, the image beside the switch and
/// its note, and Done.
struct WhatsSentSheetView: View {
    @ObservedObject var model: WhatsSentModel
    /// Set again when a fresh config changes the Branding.
    var theme: PintivTheme

    @Environment(\.sizeCategory) private var sizeCategory
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .footnote) private var lineSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var noteSize: CGFloat = 12
    @ScaledMetric(relativeTo: .subheadline) private var doneSize: CGFloat = 15

    /// The design's preview: 186 pt wide, 14 pt corners, a 1 pt edge.
    static let previewWidth: CGFloat = 186
    static let previewCorner: CGFloat = 14
    static let previewFill = PintivTheme.dynamic(light: 0xF8F8FC, dark: 0x22242E)
    static let previewEdge = PintivTheme.dynamic(light: 0xDEE0E9, dark: 0x3A3E52)
    /// The pin on the preview: the dropped pin's 32 pt at the preview's scale.
    static let pinHeight: CGFloat = 19.2

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(WhatsSentStrings.title)
                        .font(.system(size: titleSize, weight: .semibold))
                        .foregroundColor(Color(theme.onSurface))
                        .accessibilityAddTraits(.isHeader)
                    Text(model.line)
                        .font(.system(size: lineSize))
                        .lineSpacing(lineSize * 0.3)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 5)
                    content
                        .padding(.top, 16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 7)
            }
            doneButton
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        .background(Color(theme.surface).ignoresSafeArea())
        .accessibilityIdentifier("pintiv.whatsSent")
    }

    @ViewBuilder
    private var content: some View {
        if sizeCategory.isAccessibilityCategory {
            // The largest text: the switch and its note over the image.
            VStack(alignment: .leading, spacing: 16) {
                controls
                preview
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                preview
                controls
                    .padding(.top, 4)
            }
        }
    }

    private var preview: some View {
        let width = Self.previewWidth
        let height = width / model.aspect
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Self.previewCorner, style: .continuous)
                .fill(Color(Self.previewFill))
            if let image = model.image {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .accessibilityHidden(true)
            }
            if let pin = model.pin, model.image != nil {
                WhatsSentPinMark(color: theme.primary)
                    .frame(width: Self.pinHeight * PintivPinPath.designSize.width / PintivPinPath.designSize.height,
                           height: Self.pinHeight)
                    .position(x: pin.x * width, y: pin.y * height - Self.pinHeight / 2)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: Self.previewCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.previewCorner, style: .continuous)
            .strokeBorder(Color(Self.previewEdge), lineWidth: 1))
        .opacity(model.isOn ? 1 : 0.4)
        .contentShape(Rectangle())
        .onTapGesture { if model.isOn { model.onOpenReview?() } }
        .accessibilityElement()
        .accessibilityLabel(WhatsSentStrings.imageLabel)
        .accessibilityValue(model.isOn ? "" : WhatsSentStrings.notSent)
        .accessibilityHint(model.isOn && model.onOpenReview != nil ? WhatsSentStrings.imageHint : "")
        .accessibilityAddTraits(model.isOn && model.onOpenReview != nil ? [.isImage, .isButton] : .isImage)
        .accessibilityIdentifier("pintiv.whatsSent.image")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(WhatsSentStrings.screenshot)
                    .font(.system(size: labelSize, weight: .semibold))
                    .foregroundColor(Color(theme.onSurface))
                    .accessibilityHidden(true)
                Toggle(WhatsSentStrings.screenshot, isOn: Binding(get: { model.isOn }, set: { model.setOn($0) }))
                    .labelsHidden()
                    .toggleStyle(SwitchToggleStyle(tint: Color(theme.primary)))
                    // The design's 42 × 26 switch (the system's is 51 × 31).
                    .scaleEffect(42.0 / 51.0)
                    .frame(width: 42, height: 26)
                    .accessibilityLabel(WhatsSentStrings.screenshot)
                    .accessibilityIdentifier("pintiv.whatsSent.switch")
            }
            .frame(minHeight: 44, alignment: .leading)
            // The label turns it too (a bigger target than the small switch).
            .contentShape(Rectangle())
            .onTapGesture { model.setOn(!model.isOn) }
            Text(model.note)
                .font(.system(size: noteSize))
                .lineSpacing(noteSize * 0.3)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var doneButton: some View {
        Button(action: { model.onDone() }) {
            Text(WhatsSentStrings.done)
                .font(.system(size: doneSize, weight: .semibold))
                .foregroundColor(Color(theme.onPrimary))
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Capsule().fill(Color(theme.primary)))
                .modifier(AccentEdge(shape: Capsule(), fill: theme.primary, surface: theme.surface))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("pintiv.whatsSent.done")
    }
}

/// The pin on What's sent's image (the review's pin, decorative).
struct WhatsSentPinMark: UIViewRepresentable {
    let color: UIColor

    func makeUIView(context: Context) -> ReviewPinView {
        let view = ReviewPinView()
        view.color = color
        return view
    }

    func updateUIView(_ view: ReviewPinView, context: Context) {
        view.color = color
    }
}

/// How the overlay presents and dismisses What's sent (tests replace it).
struct WhatsSentPresentation {
    var present: @MainActor (UIViewController, WhatsSentHostingController) -> Void
    var dismiss: @MainActor (WhatsSentHostingController, @escaping () -> Void) -> Void

    /// A page sheet, animated unless Reduce Motion is on.
    @MainActor static var live: WhatsSentPresentation {
        WhatsSentPresentation(
            present: { presenter, host in presenter.present(host, animated: !UIAccessibility.isReduceMotionEnabled) },
            dismiss: { host, completion in
                host.dismiss(animated: !UIAccessibility.isReduceMotionEnabled, completion: completion)
            })
    }
}

/// What's sent's host: VoiceOver's escape closes it (never the session), as Done; a swipe down
/// closes it the same way.
final class WhatsSentHostingController: UIHostingController<WhatsSentSheetView>, UIAdaptivePresentationControllerDelegate {
    let model: WhatsSentModel
    /// The sheet went (Done, escape or a swipe down).
    var onClosed: (() -> Void)?

    /// The sheet's height with the design's content (the image 403 pt tall), above the home
    /// indicator.
    static let fittingHeight: CGFloat = 570
    static let detent = "pintiv.whatsSent"

    init(model: WhatsSentModel, theme: PintivTheme) {
        self.model = model
        super.init(rootView: WhatsSentSheetView(model: model, theme: theme))
        view.backgroundColor = theme.surface
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            if #available(iOS 16.0, *) {
                let fits = UISheetPresentationController.Detent.custom(identifier: .init(Self.detent)) { context in
                    min(Self.fittingHeight, context.maximumDetentValue)
                }
                sheet.detents = [fits, .large()]
            } else {
                sheet.detents = [.large()]
            }
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 22
        }
        presentationController?.delegate = self
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { nil }

    /// A fresh config's Branding while the sheet shows: its pin, switch and Done take the new
    /// colors at once.
    func apply(theme: PintivTheme) {
        var root = rootView
        root.theme = theme
        rootView = root
        view.backgroundColor = theme.surface
    }

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            model.onDone()
            return true
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        PintivFailSafe.run(.sheet) { onClosed?() }
    }
}
