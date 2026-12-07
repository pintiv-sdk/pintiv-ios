import FeedbackNetwork
import UIKit

/// What the chooser sheet shows, from the server's `entry`: the server's title and subtitle when
/// sent, otherwise the defaults, and one row per option in the server's order.
struct ChooserContent: Equatable {
    enum Icon: Equatable {
        /// pintiv's pin: a capture option.
        case pin
        /// The ideas board.
        case ideas
    }

    struct Row: Equatable {
        var title: String
        var subtitle: String
        var icon: Icon
        /// Opens a web page (the row shows an "open externally" arrow, not a chevron).
        var isLink: Bool
        var accessibilityHint: String
        /// The first capture option is highlighted (a pintiv-tint fill and a solid pintiv icon).
        var isHighlighted = false
    }

    var title: String
    var subtitle: String
    var rows: [Row]
    /// "{link title} opens the community feedback board.", under the options, when there is a
    /// link option (the first one's title).
    var linkNote: String?

    init(_ entry: EntryConfig) {
        title = entry.title ?? PintivStrings.chooserTitle
        subtitle = entry.subtitle ?? PintivStrings.chooserSubtitle
        rows = entry.options.prefix(EntryConfig.maxOptions).map { option in
            switch option.kind {
            case .capture:
                return Row(title: option.title ?? PintivStrings.chooserCaptureTitle,
                           subtitle: option.subtitle ?? PintivStrings.chooserCaptureSubtitle,
                           icon: .pin, isLink: false, accessibilityHint: PintivStrings.chooserCaptureHint)
            case .link(_, icon: .ideas):
                return Row(title: option.title ?? PintivStrings.chooserIdeasTitle,
                           subtitle: option.subtitle ?? PintivStrings.chooserIdeasSubtitle,
                           icon: .ideas, isLink: true, accessibilityHint: PintivStrings.chooserLinkHint)
            }
        }
        if let first = rows.firstIndex(where: { !$0.isLink }) { rows[first].isHighlighted = true }
        linkNote = rows.first(where: \.isLink).map { PintivStrings.chooserLinkNote($0.title) }
    }
}

/// Something that can be cancelled: the pin's timeout.
@MainActor
protocol EntryCancellable: AnyObject {
    func cancel()
}

/// Shows the chooser, the pick-a-screen pin and the link's Safari view. The live one uses pintiv's
/// own windows (`EntryWindowPresenter`); tests give a fake.
@MainActor
protocol EntryPresenting: AnyObject {
    /// Shows the chooser sheet; false when it can't (no foreground scene).
    func showChooser(_ content: ChooserContent, scene: UIWindowScene?, theme: PintivTheme,
                     onPick: @escaping @MainActor (Int) -> Void, onDismiss: @escaping @MainActor () -> Void) -> Bool
    /// Closes the chooser (not reported through `onDismiss`). Without animation, its window is gone
    /// when this returns, so a capture can start at once.
    func hideChooser(animated: Bool)
    /// Closes the chooser and opens `url` in a Safari view; false when it can't.
    func openLink(_ url: URL, onFinish: @escaping @MainActor () -> Void) -> Bool
    /// Shows pintiv's pin and its hint over the app (touches elsewhere reach the app); false when
    /// it can't.
    func showPin(theme: PintivTheme, onTap: @escaping @MainActor () -> Void,
                 onCancel: @escaping @MainActor () -> Void) -> Bool
    func hidePin()
    /// Removes everything at once, silently.
    func tearDownAll()
}

/// `Pintiv.open()` in the server's `choose` mode: the chooser sheet, then the pick-a-screen pin,
/// a capture on this screen, or a link in a Safari view. Main thread only; nothing exists until
/// `open()` asks for the chooser.
///
/// States: idle → chooser → (pinWaiting → idle (tap: capture; ✕, timeout or open() again)) or
/// (link → idle) or idle (dismissed, or capture on this screen).
@MainActor
final class EntryCoordinator {
    static let shared = EntryCoordinator()

    enum State: Equatable {
        case idle
        /// The chooser sheet is up.
        case chooser
        /// The link's Safari view is up.
        case link
        /// pintiv's pin waits over the app for the person to pick a screen.
        case pinWaiting
    }

    /// How long the pin waits for a tap before it goes away.
    static let pinLifetime: TimeInterval = 10 * 60

    private(set) var state: State = .idle

    // Seams for the tests. The defaults are pintiv's windows, a main-queue timer and the capture.
    var presenterProvider: @MainActor () -> EntryPresenting = { EntryWindowPresenter.shared }
    var scheduleTimeout: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> EntryCancellable = {
        delay, action in MainQueueTimeout(delay: delay, action: action)
    }
    /// Runs today's `open()` capture flow on the screen on show (no chooser).
    var startCapture: @MainActor () -> Void = { FeedbackSession.shared.startCapture() }

    private var presenter: EntryPresenting?
    private var entry: EntryConfig = .capture
    private var timeout: EntryCancellable?
    /// Bumped on every show and teardown, so a late callback from an old chooser or pin is dropped.
    private var generation = 0

    /// Whether pintiv's chooser or Safari view is up (then `open()` does nothing).
    var isShowingUI: Bool { state == .chooser || state == .link }
    /// Whether anything of the chooser flow is on screen (the floating button hides meanwhile).
    var isActive: Bool { state != .idle }

    /// `open()` in `choose` mode: shows the chooser. A waiting pin is removed first (open() again
    /// shows the sheet again). Does nothing while the chooser or the Safari view is up.
    func open(_ entry: EntryConfig, scene: UIWindowScene?) {
        guard entry.mode == .choose, !entry.options.isEmpty else { return }
        if state == .pinWaiting { removePin() }
        guard state == .idle else { return }
        let presenter = presenterProvider()
        generation += 1
        let session = generation
        let shown = presenter.showChooser(ChooserContent(entry), scene: scene, theme: PintivStore.shared.read(\.theme),
                                          onPick: { [weak self] index in self?.pick(index, session: session) },
                                          onDismiss: { [weak self] in self?.chooserDismissed(session: session) })
        guard shown else {
            PintivUILog.debug("chooser not shown: no foreground scene")
            return
        }
        self.presenter = presenter
        self.entry = entry
        state = .chooser
        observeSceneDisconnect(scene)
        FloatingButtonController.shared.refresh()
        PintivStore.shared.emit(.chooserShown)
    }

    /// `open()` in `capture` mode while the pin waits: the pin goes, then capture runs as today.
    func removePinIfWaiting() {
        guard state == .pinWaiting else { return }
        removePin()
    }

    /// Removes everything without a word (`reset()`, a host switch, `isEnabled = false`).
    func tearDown() {
        guard state != .idle || presenter != nil else { return }
        stopObservingScene()
        generation += 1
        timeout?.cancel()
        timeout = nil
        presenter?.tearDownAll()
        presenter = nil
        state = .idle
        FloatingButtonController.shared.refresh()
    }

    // MARK: The chooser

    private func pick(_ index: Int, session: Int) {
        guard session == generation, state == .chooser, entry.options.indices.contains(index) else { return }
        switch entry.options[index].kind {
        case .capture(.thisScreen):
            PintivStore.shared.emit(.chooserCaptureChosen)
            // The sheet's window goes at once, so the capture starts now, on the screen on show.
            presenter?.hideChooser(animated: false)
            finish()
            startCapture()
        case .capture(.pickScreen):
            PintivStore.shared.emit(.chooserCaptureChosen)
            presenter?.hideChooser(animated: true)
            let shown = presenter?.showPin(theme: PintivStore.shared.read(\.theme),
                                           onTap: { [weak self] in self?.pinTapped(session: session) },
                                           onCancel: { [weak self] in self?.pinCancelled(session: session) }) ?? false
            guard shown else {
                finish()
                return
            }
            state = .pinWaiting
            timeout = scheduleTimeout(Self.pinLifetime) { [weak self] in self?.pinCancelled(session: session) }
            PintivStore.shared.emit(.pickScreenShown)
        case .link(let url, _):
            state = .link
            let opened = presenter?.openLink(url, onFinish: { [weak self] in self?.linkFinished(session: session) }) ?? false
            guard opened else {
                presenter?.hideChooser(animated: false)
                finish()
                return
            }
            PintivStore.shared.emit(.chooserLinkOpened)
        }
    }

    private func chooserDismissed(session: Int) {
        guard session == generation, state == .chooser else { return }
        presenter?.hideChooser(animated: false)
        finish()
        PintivStore.shared.emit(.chooserDismissed)
    }

    private func linkFinished(session: Int) {
        guard session == generation, state == .link else { return }
        finish()
    }

    // MARK: The pin

    private func pinTapped(session: Int) {
        guard session == generation, state == .pinWaiting else { return }
        removePin()
        startCapture()
    }

    /// ✕, or 10 minutes without a tap.
    private func pinCancelled(session: Int) {
        guard session == generation, state == .pinWaiting else { return }
        removePin()
        PintivStore.shared.emit(.pickScreenCancelled)
    }

    private func removePin() {
        presenter?.hidePin()
        finish()
    }

    /// Back to idle: the timer stops and late callbacks are dropped.
    private func finish() {
        stopObservingScene()
        generation += 1
        timeout?.cancel()
        timeout = nil
        presenter = nil
        state = .idle
        FloatingButtonController.shared.refresh()
    }

    // MARK: The scene going away

    private var sceneObserver: NSObjectProtocol?

    /// The chooser's scene disconnecting (an iPad window closed, or iOS freeing a background scene)
    /// takes the chooser, the Safari view and the pin with it; nothing would call back otherwise.
    private func observeSceneDisconnect(_ scene: UIWindowScene?) {
        stopObservingScene()
        guard let scene else { return }
        sceneObserver = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification,
                                                               object: scene, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                PintivUILog.debug("chooser scene disconnected; closing")
                self?.tearDown()
            }
        }
    }

    private func stopObservingScene() {
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
        sceneObserver = nil
    }

    /// Back to the defaults. For tests.
    func resetForTests() {
        tearDown()
        presenterProvider = { EntryWindowPresenter.shared }
        scheduleTimeout = { delay, action in MainQueueTimeout(delay: delay, action: action) }
        startCapture = { FeedbackSession.shared.startCapture() }
    }
}

/// A one-shot timer on the main queue, on the wall clock: time asleep counts, so "10 minutes"
/// means 10 minutes since the pin showed (it fires on the first chance after that).
@MainActor
final class MainQueueTimeout: EntryCancellable {
    private var work: DispatchWorkItem?

    init(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        self.work = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: work)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}
