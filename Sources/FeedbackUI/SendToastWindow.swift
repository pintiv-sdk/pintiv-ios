import UIKit

/// Text only's "Sent. Tap anywhere for another." once feedback has closed: text only (no
/// screenshot) closes when the upload starts, so its toast stays a little longer here, in a window
/// of its own above the app (or says a refused send didn't go). Touches go through to the app, the
/// toast's own included; excluded from pintiv's captures. Main thread only. One toast at a time: a
/// newer one replaces it.
@MainActor
final class SendToastWindow {
    static let shared = SendToastWindow()

    private var window: PintivPassThroughWindow?
    private var controller: SendToastViewController?
    /// Counts the toasts shown and hidden: a send's answer changes the toast only while it is
    /// still the one that send put up.
    private(set) var generation = 0
    /// For tests (no scene): every text shown, in order, and whether one is on show.
    var shownForTests: [String]?
    private(set) var isShowingForTests = false

    /// Where pintiv's overlay was: the overlay's own level, now that it has gone.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)

    /// Shows `text` (no Undo: the send is no longer held); returns its generation.
    @discardableResult
    @_optimize(size)
    func show(_ text: String, scene: UIWindowScene? = nil) -> Int {
        hide()
        generation &+= 1
        // pintiv caught an error of its own in this launch: none of its UI shows again.
        guard !PintivFailSafe.isTripped else { return generation }
        if shownForTests != nil {
            shownForTests?.append(text)
            isShowingForTests = true
            return generation
        }
        // The session's own scene (iPad: the window feedback was in), else the preferred one.
        guard let scene = scene ?? PintivCapture.preferredScene(), scene.activationState != .unattached else { return generation }
        let theme = PintivBranding.current()
        let window = PintivPassThroughWindow(windowScene: scene)
        window.pintivPart = .upload
        window.windowLevel = Self.level
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        let controller = SendToastViewController(theme: theme, text: text)
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        window.isHidden = false
        self.window = window
        self.controller = controller
        return generation
    }

    /// Changes the toast `generation` put up, if it is still on show: its new generation (the old
    /// one's timers no longer hide it), else nil.
    @discardableResult
    @_optimize(size)
    func update(generation: Int, text: String, announce: Bool) -> Int? {
        guard self.generation == generation else { return nil }
        // pintiv caught an error of its own meanwhile: no new words (the shutdown hid it).
        guard !PintivFailSafe.isTripped else {
            hide()
            return nil
        }
        if shownForTests != nil {
            guard isShowingForTests else { return nil }
            shownForTests?.append(text)
        } else {
            guard let controller else { return nil }
            controller.setText(text)
        }
        if announce { PintivAccessibility.announce(text) }
        self.generation &+= 1
        return self.generation
    }

    /// Hides the toast `generation` put up, if it is still on show.
    @_optimize(size)
    func hide(generation: Int) {
        guard self.generation == generation else { return }
        hide()
    }

    /// The window while its toast shows, for the saved pill to keep clear of it.
    var visibleWindow: UIWindow? { window.flatMap { $0.isHidden ? nil : $0 } }

    /// Hides whatever toast is on show (a new feedback session's overlay takes the screen).
    @_optimize(size)
    func hide() {
        let wasShowing = window != nil || isShowingForTests
        isShowingForTests = false
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        controller = nil
        if wasShowing { generation &+= 1 }
    }
}

/// The toast at the bottom, centred, 12 pt above the safe area: where the overlay drew it.
private final class SendToastViewController: UIViewController {
    let toast: UndoToastView

    init(theme: PintivTheme, text: String) {
        toast = UndoToastView(theme: theme, style: .flow)
        super.init(nibName: nil, bundle: nil)
        toast.configure(text: text)
        toast.setUndoShown(false)
        // Touches go through, the toast's own included (nothing on it to tap).
        toast.isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(toast)
    }

    @_optimize(size)
    func setText(_ text: String) {
        toast.configure(text: text)
        view.setNeedsLayout()
    }

    @_optimize(size)
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        let size = toast.sizeThatFits(CGSize(width: max(0, safe.width - 32), height: .greatestFiniteMagnitude))
        toast.frame = CGRect(x: (view.bounds.midX - size.width / 2).rounded(), y: (safe.maxY - 12 - size.height).rounded(),
                             width: size.width, height: size.height)
    }
}
