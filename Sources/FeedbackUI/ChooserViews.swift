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
    /// My feedback's sheet while it is up, and what its closing calls.
    private weak var myFeedbackController: UIViewController?
    private var onMyFeedbackFinish: (@MainActor () -> Void)?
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
        window.applyPintivAppearance(theme)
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
                guard let self, let window, self.chooserWindow === window, self.onLinkFinish == nil,
                      self.onMyFeedbackFinish == nil else { return }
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

    /// My feedback by itself: its own window (above pintiv's feedback overlay, so Open on a notice
    /// shows it over pin mode too), then the sheet as from the chooser.
    @_optimize(size) func showMyFeedbackAlone(_ model: MyFeedbackModel, scene: UIWindowScene?, theme: PintivTheme, showsPoweredBy: Bool,
                             onFinish: @escaping @MainActor () -> Void) -> Bool {
        guard let scene, scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else {
            return false
        }
        tearDownAll()
        self.scene = scene
        let window = PintivOverlayWindow(scene: scene)
        window.windowLevel = Self.myFeedbackAloneLevel
        window.accessibilityIdentifier = "pintiv.myFeedbackWindow"
        window.rootViewController = EntryRootViewController()
        window.applyPintivAppearance(theme)
        previousKeyWindow = scene.windows.first { $0.isKeyWindow && $0 !== window }
        window.isHidden = false
        window.makeKey()
        chooserWindow = window
        guard showMyFeedback(model, theme: theme, showsPoweredBy: showsPoweredBy, onFinish: onFinish) else {
            removeChooserWindow()
            return false
        }
        return true
    }

    /// My feedback by itself sits above pintiv's feedback overlay (alert + 1), under the pills (alert + 3).
    static let myFeedbackAloneLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 2)

    func showMyFeedback(_ model: MyFeedbackModel, theme: PintivTheme, showsPoweredBy: Bool,
                        onFinish: @escaping @MainActor () -> Void) -> Bool {
        guard let window = chooserWindow, let root = window.rootViewController else { return false }
        onDismiss = nil
        onMyFeedbackFinish = onFinish
        let controller = MyFeedbackSheetController(model: model, theme: theme, showsPoweredBy: showsPoweredBy)
        controller.onDone = { [weak self, weak controller] in
            guard let self, let controller, self.myFeedbackController === controller else { return }
            if controller.presentingViewController != nil, !controller.isBeingDismissed, !controller.isBeingPresented {
                controller.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] in
                    self?.myFeedbackFinished()
                }
            } else {
                self.myFeedbackFinished()
            }
        }
        controller.modalPresentationStyle = .pageSheet
        if let presentation = controller.sheetPresentationController {
            // My feedback's sheet: half height, and up to full by a drag or when a thread opens.
            // At the accessibility text sizes it opens full.
            presentation.prefersGrabberVisible = true
            presentation.detents = [.medium(), .large()]
            presentation.selectedDetentIdentifier = window.traitCollection.preferredContentSizeCategory
                .isAccessibilityCategory ? .large : .medium
            presentation.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        myFeedbackController = controller
        // `controller` is held strongly here: nothing else keeps it until it is presented.
        let present = { [weak self, weak root] in
            guard let self, self.onMyFeedbackFinish != nil else { return }
            guard let root, root.view.window != nil, root.presentedViewController == nil else {
                // It can't be shown: close, rather than leave a window that holds every touch.
                PintivUILog.debug("my feedback couldn't be presented; closing")
                self.myFeedbackFinished()
                return
            }
            root.present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
            controller.presentationController?.delegate = self
        }
        if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed {
            sheet.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { present() }
        } else {
            present()
        }
        return true
    }

    func showPin(position: PickScreenPosition, showsHint: Bool, theme: PintivTheme,
                 onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void) -> Bool {
        showPin(position: position, showsHint: showsHint, entrance: .none, theme: theme,
                onTap: onTap, onCancel: onCancel, onMoved: onMoved)
    }

    func chooserOptionIconFrame(_ index: Int) -> CGRect? {
        (sheet as? ChooserSheetController)?.iconFrame(forOption: index)
    }

    /// Whether the pin can go in a scene in `state`: any connected one (not `.unattached`).
    nonisolated static func canShowPin(in state: UIScene.ActivationState) -> Bool {
        state != .unattached
    }

    /// `pointOut`: the pin goes in the scene on show now, not the scene of an earlier chooser.
    func usePinScene(_ scene: UIWindowScene?) {
        self.scene = scene
    }

    var isPinArriving: Bool {
        (pinWindow?.rootViewController as? PickScreenViewController)?.isArriving ?? false
    }

    func showPin(position: PickScreenPosition, showsHint: Bool, entrance: PickScreenEntrance, theme: PintivTheme,
                 onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void) -> Bool {
        showPin(position: position, hint: showsHint ? .navigate : .none, entrance: entrance, theme: theme,
                onTap: onTap, onCancel: onCancel, onMoved: onMoved, onTourTipDone: {})
    }

    func showPin(position: PickScreenPosition, hint: PickScreenHintKind, entrance: PickScreenEntrance,
                 theme: PintivTheme, onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void,
                 onTourTipDone: @escaping @MainActor () -> Void) -> Bool {
        // Any connected scene: the pin also comes back while the app is in the background (feedback
        // opened from it closed as the app left), to be there when it returns. pointOut checks the
        // foreground itself, as open() does, before it gets here.
        guard let scene = scene ?? PintivCapture.preferredScene(), Self.canShowPin(in: scene.activationState) else {
            return false
        }
        hidePin()
        let window = PintivPassThroughWindow(windowScene: scene)
        window.pintivPart = .open
        // While it flies in, above the chooser's sheet as it slides away; once it lands, back
        // under pintiv's sheets.
        window.windowLevel = PickScreenWindowLevel.initial(for: entrance)
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        window.accessibilityIdentifier = "pintiv.pickScreenWindow"
        let controller = PickScreenViewController(theme: theme, position: position, hintKind: hint, entrance: entrance)
        controller.onTourTipDone = onTourTipDone
        controller.onTap = onTap
        controller.onCancel = onCancel
        controller.onMoved = onMoved
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        window.isHidden = false
        pinWindow = window
        // VoiceOver moves to the pin once the sheet's window is gone (now, if it already is).
        if chooserWindow == nil { UIAccessibility.post(notification: .screenChanged, argument: controller.button) }
        return true
    }

    func restylePin(theme: PintivTheme, animated: Bool) {
        guard let window = pinWindow else { return }
        Self.restyle(window, theme: theme, animated: animated)
    }

    /// The pin's window and its controller in `theme`.
    static func restyle(_ window: UIWindow, theme: PintivTheme, animated: Bool) {
        guard let controller = window.rootViewController as? PickScreenViewController else { return }
        window.applyPintivAppearance(theme)
        // No crossfade with Reduce Motion, nor out of sight (as the floating button).
        controller.apply(theme: theme, animated: animated && LiveConfig.animates && !window.isHidden)
    }

    func hidePin() {
        guard let window = pinWindow else { return }
        window.isHidden = true
        window.rootViewController = nil
        pinWindow = nil
    }

    func tearDownAll() {
        scene = nil
        (sheet as? ChooserSheetController)?.onPick = nil
        onDismiss = nil
        onLinkFinish = nil
        onMyFeedbackFinish = nil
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

    private func myFeedbackFinished() {
        guard let onMyFeedbackFinish else { return }
        self.onMyFeedbackFinish = nil
        removeChooserWindow()
        onMyFeedbackFinish()
    }
}

extension EntryWindowPresenter: UISheetPresentationControllerDelegate, SFSafariViewControllerDelegate {
    nonisolated func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        // A swipe down started: no pick from here on (it could only race the dismissal).
        PintivFailSafe.run(.open) { MainActor.assumeIsolated {
            if presentationController.presentedViewController === sheet {
                (sheet as? ChooserSheetController)?.onPick = nil
            }
        } }
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        PintivFailSafe.run(.open) { MainActor.assumeIsolated {
            if let link = linkController, presentationController.presentedViewController === link {
                linkFinished()
            } else if let mine = myFeedbackController, presentationController.presentedViewController === mine {
                myFeedbackFinished()
            } else if onDismiss != nil {
                userClosedSheet(animated: false)
            } else if presentationController.presentedViewController === sheet, onLinkFinish == nil,
                      onMyFeedbackFinish == nil {
                // The sheet went while a pick was closing it: its window goes too.
                removeChooserWindow()
            }
        } }
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        PintivFailSafe.run(.open) { MainActor.assumeIsolated { linkFinished() } }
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
    /// Each option's pin icon, in the hosting view's coordinates (SwiftUI's global space), as last
    /// laid out.
    private let iconFrames = IconFrames()

    init(content: ChooserContent, theme: PintivTheme) {
        self.theme = theme
        let box = HeightBox()
        heightBox = box
        let frames = iconFrames
        var pick: ((Int) -> Void)?
        var cancel: (() -> Void)?
        var resize: ((CGFloat) -> Void)?
        super.init(rootView: ChooserView(content: content, theme: theme,
                                         onPick: { pick?($0) }, onCancel: { cancel?() },
                                         onHeightChange: { resize?($0) },
                                         onIconFrames: { frames.frames = $0 }))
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
        PintivFailSafe.value(.open, fallback: false) {
            onCancel?()
            return true
        }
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

    private final class IconFrames {
        var frames: [Int: CGRect] = [:]
    }

    /// The pin icon of the option at `index`, in the screen's coordinate space; nil when it isn't
    /// laid out or the sheet isn't in a window.
    func iconFrame(forOption index: Int) -> CGRect? {
        guard let frame = iconFrames.frames[index], let window = view.window else { return nil }
        let converted = view.convert(frame, to: window.screen.coordinateSpace)
        return PickScreenFlight.isUsable(converted) ? converted : nil
    }
}

/// The chooser's content: the title, the subtitle, one row per option and Cancel.
struct ChooserView: View {
    let content: ChooserContent
    let theme: PintivTheme
    let onPick: (Int) -> Void
    let onCancel: () -> Void
    let onHeightChange: (CGFloat) -> Void
    /// The options' pin icons, where the pin's flight starts.
    var onIconFrames: ([Int: CGRect]) -> Void = { _ in }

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
                // The chooser's order: Point at the app, My feedback, Explore ideas.
                VStack(spacing: 12) {
                    ForEach(ChooserContent.slots(rows: content.rows, showsMyFeedback: content.myFeedback != nil),
                            id: \.self) { slot in
                        switch slot {
                        case .option(let index):
                            let row = content.rows[index]
                            Button { onPick(index) } label: { ChooserRowView(row: row, theme: theme, option: index) }
                                .buttonStyle(ChooserRowButtonStyle())
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("\(row.title). \(row.subtitle)"))
                                .accessibilityHint(Text(row.accessibilityHint))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("pintiv.chooser.option.\(index)")
                        case .myFeedback:
                            if let myFeedback = content.myFeedback {
                                MyFeedbackChooserOption(model: myFeedback, theme: theme) {
                                    onPick(ChooserContent.myFeedbackPick)
                                }
                            }
                        }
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
                if content.showsPoweredBy {
                    PoweredByFooter(theme: theme)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: ChooserHeightKey.self, value: geometry.size.height)
            })
        }
        .onPreferenceChange(ChooserHeightKey.self) { height in onHeightChange(height) }
        .onPreferenceChange(ChooserIconFramesKey.self) { frames in onIconFrames(frames) }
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

/// The options' pin icons in SwiftUI's global space, by option index.
private struct ChooserIconFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// One option: its icon, title and subtitle, and a chevron (or the "open externally" arrow). At
/// the accessibility text sizes the icon and the arrow go above the text, so the text keeps the
/// row's whole width.
struct ChooserRowView: View {
    let row: ChooserContent.Row
    let theme: PintivTheme
    /// The server option this row shows (its pin icon's frame is reported for the flight); nil
    /// for My feedback.
    var option: Int?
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
                        if let pill = row.replyPill { ReplyPill(text: pill, theme: theme) }
                        arrow
                    }
                    texts
                }
            } else {
                HStack(alignment: .center, spacing: 16) {
                    icon
                    texts
                    if let pill = row.replyPill { ReplyPill(text: pill, theme: theme) }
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
            case .myFeedback:
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: iconSize * 0.36, weight: .medium))
                    .foregroundColor(Color(glyph))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ChooserIconFramesKey.self,
                                   value: option.map { row.icon == .pin ? [$0: geometry.frame(in: .global)] : [:] } ?? [:])
        })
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

// The pick-a-screen pin, its × and its hint: PickScreenViews.swift.

/// A button whose tap area reaches 44 × 44 pt around a smaller drawing (the waiting pin's ×).
final class WideTapButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = min(0, (bounds.width - 44) / 2), dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }
}
