import FeedbackCore
import SafariServices
import SwiftUI
import UIKit

/// The live `EntryPresenting`: the chooser sheet and the Safari view in one overlay window (above
/// the app, excluded from capture), and the pin in a pass-through window of its own. Windows are
/// made when needed and dropped when closed.
@MainActor
final class EntryWindowPresenter: NSObject, EntryPresenting {
    static let shared = EntryWindowPresenter()

    private var chooserWindow: PintivOverlayWindow?
    /// Strong: nothing else holds the sheet until it is presented, on the next turn of the main loop.
    private var sheet: UIViewController?
    private var onDismiss: (@MainActor () -> Void)?
    private var onLinkFinish: (@MainActor () -> Void)?
    private weak var previousKeyWindow: UIWindow?
    private var pinWindow: PintivPassThroughWindow?
    private weak var scene: UIWindowScene?
    /// The link's view controller while it is up.
    private weak var linkController: UIViewController?
    /// Makes the link's view controller: a Safari view. The hosted tests give a plain one (a real
    /// Safari view makes the system's Safari service write its website data in the app's
    /// container, which the no-disk-write tests would see).
    var makeLinkController: @MainActor (URL, SFSafariViewControllerDelegate) -> UIViewController = { url, delegate in
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let safari = SFSafariViewController(url: url, configuration: configuration)
        safari.dismissButtonStyle = .close
        safari.delegate = delegate
        return safari
    }

    func showChooser(_ content: ChooserContent, scene: UIWindowScene?, theme: PintivTheme,
                     onPick: @escaping @MainActor (Int) -> Void, onDismiss: @escaping @MainActor () -> Void) -> Bool {
        guard let scene, scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else {
            return false
        }
        tearDownAll()
        self.scene = scene
        self.onDismiss = onDismiss
        let window = PintivOverlayWindow(scene: scene)
        window.accessibilityIdentifier = "pintiv.chooserWindow"
        let root = EntryRootViewController()
        window.rootViewController = root
        previousKeyWindow = scene.windows.first { $0.isKeyWindow && $0 !== window }
        window.isHidden = false
        window.makeKey()
        chooserWindow = window

        let sheet = ChooserSheetController(content: content, theme: theme)
        // One choice per sheet: the first pick, Cancel or a dismissal ends it, so a second tap during
        // the sheet's closing animation can't start another transition.
        sheet.onPick = { [weak self, weak sheet] index in
            guard let self, let sheet, self.sheet === sheet, self.onDismiss != nil else { return }
            sheet.onPick = nil
            onPick(index)
        }
        sheet.onCancel = { [weak self] in self?.userClosedSheet(animated: true) }
        sheet.modalPresentationStyle = .pageSheet
        if let presentation = sheet.sheetPresentationController {
            presentation.prefersGrabberVisible = true
            presentation.prefersScrollingExpandsWhenScrolledToEdge = true
            presentation.delegate = self
            sheet.configureDetents(presentation)
        }
        sheet.presentationController?.delegate = self
        self.sheet = sheet
        // Presented on the next turn of the main loop, once the window is on screen.
        DispatchQueue.main.async { [weak self, weak root] in
            guard let self, self.sheet === sheet else { return }
            guard let root, root.view.window != nil, root.presentedViewController == nil else {
                // It can't be presented (the window went meanwhile): close, rather than leave a
                // window that holds every touch.
                PintivUILog.debug("chooser couldn't be presented; closing")
                self.userClosedSheet(animated: false)
                return
            }
            root.present(sheet, animated: !UIAccessibility.isReduceMotionEnabled)
        }
        return true
    }

    func hideChooser(animated: Bool) {
        onDismiss = nil
        (sheet as? ChooserSheetController)?.onPick = nil
        guard let window = chooserWindow else { return }
        // Mid-transition (a swipe under way), UIKit would drop another dismiss and its completion:
        // the window goes at once instead.
        if animated, let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed, !sheet.isBeingPresented {
            sheet.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self, weak window] in
                guard let self, let window, self.chooserWindow === window, self.onLinkFinish == nil else { return }
                self.removeChooserWindow()
            }
        } else {
            removeChooserWindow()
        }
    }

    func openLink(_ url: URL, onFinish: @escaping @MainActor () -> Void) -> Bool {
        guard let window = chooserWindow, let root = window.rootViewController,
              url.scheme?.lowercased() == "https" else { return false }
        onDismiss = nil
        onLinkFinish = onFinish
        let safari = makeLinkController(url, self)
        linkController = safari
        // `safari` is held strongly here: nothing else keeps it until it is presented.
        let present = { [weak self, weak root] in
            guard let self, self.onLinkFinish != nil else { return }
            guard let root, root.view.window != nil, root.presentedViewController == nil else {
                // It can't be shown: close, rather than leave a window that holds every touch.
                PintivUILog.debug("link couldn't be presented; closing")
                self.linkFinished()
                return
            }
            root.present(safari, animated: !UIAccessibility.isReduceMotionEnabled)
            safari.presentationController?.delegate = self
        }
        if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed {
            sheet.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { present() }
        } else {
            present()
        }
        return true
    }

    func showPin(theme: PintivTheme, onTap: @escaping @MainActor () -> Void,
                 onCancel: @escaping @MainActor () -> Void) -> Bool {
        guard let scene = scene ?? PintivCapture.preferredScene() else { return false }
        hidePin()
        let window = PintivPassThroughWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        window.accessibilityIdentifier = "pintiv.pickScreenWindow"
        let controller = PickScreenViewController(theme: theme)
        controller.onTap = onTap
        controller.onCancel = onCancel
        window.rootViewController = controller
        window.isHidden = false
        pinWindow = window
        // VoiceOver moves to the pin once the sheet's window is gone (now, if it already is).
        if chooserWindow == nil { UIAccessibility.post(notification: .screenChanged, argument: controller.button) }
        return true
    }

    func hidePin() {
        guard let window = pinWindow else { return }
        window.isHidden = true
        window.rootViewController = nil
        pinWindow = nil
    }

    func tearDownAll() {
        (sheet as? ChooserSheetController)?.onPick = nil
        onDismiss = nil
        onLinkFinish = nil
        if let sheet, sheet.presentingViewController != nil { sheet.dismiss(animated: false) }
        removeChooserWindow()
        hidePin()
    }

    private func removeChooserWindow() {
        guard let window = chooserWindow else { return }
        if let presented = window.rootViewController?.presentedViewController { presented.dismiss(animated: false) }
        window.isHidden = true
        window.rootViewController = nil
        chooserWindow = nil
        sheet = nil
        if let previous = previousKeyWindow, !previous.isHidden { previous.makeKey() }
        previousKeyWindow = nil
        if let pin = (pinWindow?.rootViewController as? PickScreenViewController)?.button {
            UIAccessibility.post(notification: .screenChanged, argument: pin)
        }
    }

    /// Close, a tap outside, a swipe down, or the VoiceOver escape gesture.
    private func userClosedSheet(animated: Bool) {
        guard let onDismiss else { return }
        self.onDismiss = nil
        (sheet as? ChooserSheetController)?.onPick = nil
        // The window goes with the sheet, whatever the caller does next. Mid-transition, UIKit would
        // drop another dismiss and its completion: then it goes at once.
        if animated, let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed, !sheet.isBeingPresented,
           let window = chooserWindow {
            sheet.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self, weak window] in
                // A newer chooser may own the presenter by now: leave its window alone.
                if let self, let window, self.chooserWindow === window { self.removeChooserWindow() }
                onDismiss()
            }
        } else {
            removeChooserWindow()
            onDismiss()
        }
    }

    private func linkFinished() {
        guard let onLinkFinish else { return }
        self.onLinkFinish = nil
        removeChooserWindow()
        onLinkFinish()
    }
}

extension EntryWindowPresenter: UISheetPresentationControllerDelegate, SFSafariViewControllerDelegate {
    nonisolated func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        // A swipe down started: no pick from here on (it could only race the dismissal).
        MainActor.assumeIsolated {
            if presentationController.presentedViewController === sheet {
                (sheet as? ChooserSheetController)?.onPick = nil
            }
        }
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated {
            if let link = linkController, presentationController.presentedViewController === link {
                linkFinished()
            } else if onDismiss != nil {
                userClosedSheet(animated: false)
            } else if presentationController.presentedViewController === sheet, onLinkFinish == nil {
                // The sheet went while a pick was closing it: its window goes too.
                removeChooserWindow()
            }
        }
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        MainActor.assumeIsolated { linkFinished() }
    }
}

/// The chooser window's root: clear, presenting the sheet and the Safari view.
final class EntryRootViewController: UIViewController {
    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        view = root
    }
}

/// The chooser sheet: SwiftUI content sized to fit (iOS 16 and later; half height, then full,
/// on iOS 15), full height at the accessibility text sizes.
final class ChooserSheetController: UIHostingController<ChooserView> {
    var onPick: (@MainActor (Int) -> Void)?
    var onCancel: (@MainActor () -> Void)?
    private let theme: PintivTheme
    private let heightBox: HeightBox

    init(content: ChooserContent, theme: PintivTheme) {
        self.theme = theme
        let box = HeightBox()
        heightBox = box
        var pick: ((Int) -> Void)?
        var cancel: (() -> Void)?
        var resize: ((CGFloat) -> Void)?
        super.init(rootView: ChooserView(content: content, theme: theme,
                                         onPick: { pick?($0) }, onCancel: { cancel?() },
                                         onHeightChange: { resize?($0) }))
        pick = { [weak self] index in self?.onPick?(index) }
        cancel = { [weak self] in self?.onCancel?() }
        resize = { [weak self] height in
            guard box.height != height else { return }
            box.height = height
            self?.contentHeightChanged()
        }
        view.accessibilityIdentifier = "pintiv.chooser"
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.surface
        view.maximumContentSizeCategory = .accessibilityExtraExtraExtraLarge
    }

    override func accessibilityPerformEscape() -> Bool {
        onCancel?()
        return true
    }

    func configureDetents(_ presentation: UISheetPresentationController) {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            || UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        if #available(iOS 16.0, *) {
            let box = heightBox
            let fit = UISheetPresentationController.Detent.custom(identifier: .init("pintiv.fit")) { context in
                guard box.height > 0 else { return context.maximumDetentValue * 0.5 }
                return min(context.maximumDetentValue, box.height)
            }
            presentation.detents = large ? [.large()] : [fit, .large()]
        } else {
            presentation.detents = large ? [.large()] : [.medium(), .large()]
        }
    }

    private func contentHeightChanged() {
        if #available(iOS 16.0, *), let presentation = sheetPresentationController {
            presentation.animateChanges { presentation.invalidateDetents() }
        }
    }

    /// The content's natural height, read by the fitting detent.
    private final class HeightBox {
        var height: CGFloat = 0
    }
}

/// The chooser's content (frame 46:2213): the title, the subtitle, one row per option and Cancel.
struct ChooserView: View {
    let content: ChooserContent
    let theme: PintivTheme
    let onPick: (Int) -> Void
    let onCancel: () -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(content.title)
                    .font(titleFont)
                    .foregroundColor(Color(theme.onSurface))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pintiv.chooser.title")
                Text(content.subtitle)
                    .font(.subheadline)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                VStack(spacing: 12) {
                    ForEach(Array(content.rows.enumerated()), id: \.offset) { index, row in
                        Button { onPick(index) } label: { ChooserRowView(row: row, theme: theme) }
                            .buttonStyle(ChooserRowButtonStyle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("\(row.title). \(row.subtitle)"))
                            .accessibilityHint(Text(row.accessibilityHint))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("pintiv.chooser.option.\(index)")
                    }
                }
                .padding(.top, 20)
                if let note = content.linkNote {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "info.circle")
                            .accessibilityHidden(true)
                        Text(note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .padding(.top, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("pintiv.chooser.linkNote")
                }
                Button(action: onCancel) {
                    Text(PintivStrings.chooserClose)
                        .font(.subheadline.weight(.semibold))
                        // The brand color's readable tone on the sheet, in light and dark.
                        .foregroundColor(Color(theme.onPrimaryContainer))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(PintivStrings.chooserCloseHint))
                .accessibilityIdentifier("pintiv.chooser.cancel")
                .padding(.top, 12)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: ChooserHeightKey.self, value: geometry.size.height)
            })
        }
        .onPreferenceChange(ChooserHeightKey.self) { height in onHeightChange(height) }
        .background(Color(theme.surface).ignoresSafeArea())
    }

    @Environment(\.sizeCategory) private var sizeCategory

    /// The title: 24 pt medium, scaled with Dynamic Type (larger than the title style's 22 pt).
    private var titleFont: Font {
        _ = sizeCategory   // re-evaluated when the text size changes
        return Font(UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 24, weight: .medium)))
    }
}

private struct ChooserHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One option: its icon, title and subtitle, and a chevron (or the "open externally" arrow). At
/// the accessibility text sizes the icon and the arrow go above the text, so the text keeps the
/// row's whole width.
struct ChooserRowView: View {
    let row: ChooserContent.Row
    let theme: PintivTheme
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var scaledIconSize: CGFloat = 44

    /// 44 pt, growing with the text up to 64 pt.
    private var iconSize: CGFloat { min(64, max(44, scaledIconSize)) }

    var body: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        icon
                        Spacer(minLength: 8)
                        arrow
                    }
                    texts
                }
            } else {
                HStack(alignment: .center, spacing: 16) {
                    icon
                    texts
                    arrow
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// White with a hairline border; the highlighted row has the pintiv tint and no border.
    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if row.isHighlighted {
            shape.fill(Color(theme.primaryContainer))
        } else {
            shape.fill(Color(theme.surface))
                .overlay(shape.strokeBorder(Color(theme.outlineVariant), lineWidth: 1 / max(1, displayScale)))
        }
    }

    /// A rounded square (12 pt radius): solid pintiv with a white pin on the highlighted row, the
    /// light tint with a pintiv glyph on the others (a lightbulb for the ideas board).
    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(row.isHighlighted ? theme.primary : theme.primaryContainer))
            let glyph = row.isHighlighted ? theme.onPrimary : theme.onPrimaryContainer
            switch row.icon {
            case .pin:
                PinShape()
                    .fill(Color(glyph), style: FillStyle(eoFill: true))
                    .aspectRatio(PintivPinPath.designSize.width / PintivPinPath.designSize.height, contentMode: .fit)
                    .frame(width: iconSize * 0.4)
            case .ideas:
                Image(systemName: "lightbulb")
                    .font(.system(size: iconSize * 0.42, weight: .medium))
                    .foregroundColor(Color(glyph))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .accessibilityHidden(true)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title)
                .font(.body.weight(.medium))
                .foregroundColor(Color(theme.onSurface))
                .fixedSize(horizontal: false, vertical: true)
            Text(row.subtitle)
                .font(.subheadline)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var arrow: some View {
        Image(systemName: row.isLink ? "arrow.up.right" : "chevron.right")
            .font(.body.weight(.semibold))
            .foregroundColor(Color(theme.onSurfaceVariant))
            .accessibilityHidden(true)
    }
}

private struct ChooserRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: The pick-a-screen pin (frame 47:1931)

/// pintiv's pin (the floating button's look) and its hint bubble, in a pass-through window: every
/// touch outside them reaches the app. Tapping the pin captures the screen on show; ✕ removes it.
final class PickScreenViewController: FloatingButtonViewController {
    var onTap: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
    let hint = PickScreenHintView()

    init(theme: PintivTheme) {
        super.init(theme: theme, relativeCenter: CGPoint(x: 1, y: 0.82), allowsDragging: false)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityExtraLarge
        button.accessibilityLabel = PintivStrings.pickScreenPin
        button.accessibilityHint = PintivStrings.pickScreenPinHint
        button.largeContentTitle = PintivStrings.pickScreenPin
        button.accessibilityIdentifier = "pintiv.pickScreen.pin"
        hint.configure(theme: theme)
        hint.closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(hint)
    }

    override func didTap() { onTap?() }

    @objc private func closeTapped() { onCancel?() }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let area = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 16, dy: 0)
        let width = min(PickScreenHintView.maxWidth, max(120, area.width))
        let size = hint.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                withHorizontalFittingPriority: .fittingSizeLevel,
                                                verticalFittingPriority: .fittingSizeLevel)
        let hintWidth = min(width, ceil(size.width))
        let hintHeight = ceil(hint.systemLayoutSizeFitting(CGSize(width: hintWidth, height: 0),
                                                           withHorizontalFittingPriority: .required,
                                                           verticalFittingPriority: .fittingSizeLevel).height)
        let maxX = min(button.frame.maxX, area.maxX)
        let x = max(area.minX, maxX - hintWidth)
        let y = max(view.safeAreaInsets.top, button.frame.minY - PickScreenHintView.pointerHeight - 4 - hintHeight)
        hint.frame = CGRect(x: x, y: y, width: hintWidth, height: hintHeight + PickScreenHintView.pointerHeight)
        hint.pointerCenterX = button.frame.midX - x
    }
}

/// The hint bubble: "Go to the screen you mean, then tap here", ✕, and a pointer to the pin.
final class PickScreenHintView: UIView {
    static let maxWidth: CGFloat = 260
    static let pointerHeight: CGFloat = 8

    let label = UILabel()
    let closeButton = WideTapButton(type: .custom)
    private let bubble = UIView()
    private let pointer = CAShapeLayer()
    private var theme = PintivTheme.default
    var pointerCenterX: CGFloat = 0 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        bubble.layer.cornerRadius = 12
        bubble.layer.cornerCurve = .continuous
        bubble.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubble)
        layer.addSublayer(pointer)

        label.text = PintivStrings.pickScreenHint
        label.numberOfLines = 0
        label.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isAccessibilityElement = true
        label.accessibilityIdentifier = "pintiv.pickScreen.hint"
        bubble.addSubview(label)

        closeButton.setTitle("✕", for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        closeButton.layer.cornerRadius = 14
        closeButton.accessibilityLabel = PintivStrings.pickScreenClose
        closeButton.accessibilityHint = PintivStrings.pickScreenCloseHint
        closeButton.accessibilityIdentifier = "pintiv.pickScreen.close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(closeButton)

        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: topAnchor),
            bubble.leadingAnchor.constraint(equalTo: leadingAnchor),
            bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.pointerHeight),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 14),
            closeButton.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            closeButton.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: bubble.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
            bubble.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        accessibilityElements = [label, closeButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    /// Hit-testing that ignores the pointer's empty corners: only the bubble takes touches.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bubble.frame.contains(point)
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        // The bubble alone (the caller adds the pointer).
        let size = bubble.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal,
                                                  verticalFittingPriority: vertical)
        return size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = min(max(pointerCenterX, 14 + 7), bounds.width - 14 - 7)
        let top = bounds.height - Self.pointerHeight
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x - 7, y: top))
        path.addLine(to: CGPoint(x: x + 7, y: top))
        path.addLine(to: CGPoint(x: x, y: bounds.height))
        path.closeSubpath()
        pointer.path = path
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    private func applyColors() {
        bubble.backgroundColor = theme.inverseSurface
        label.textColor = theme.onInverseSurface
        closeButton.setTitleColor(theme.onInverseSurface, for: .normal)
        closeButton.backgroundColor = theme.onInverseSurface.withAlphaComponent(0.16)
        pointer.fillColor = theme.inverseSurface.resolvedColor(with: traitCollection).cgColor
    }
}

/// A button whose tap area reaches 44 × 44 pt around a smaller drawing (the hint's ✕).
final class WideTapButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = min(0, (bounds.width - 44) / 2), dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }
}
