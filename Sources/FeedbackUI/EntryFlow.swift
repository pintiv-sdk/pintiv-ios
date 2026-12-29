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
        /// My feedback (two speech bubbles).
        case myFeedback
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
        /// My feedback's pill on the right, "1 reply" / "N replies", when there are
        /// replies not seen yet; nil: none.
        var replyPill: String?
    }

    /// One place in the chooser's list: a server option (its index in `rows`) or My feedback.
    enum Slot: Hashable {
        case option(Int)
        case myFeedback
    }

    /// The pick My feedback's row sends (it isn't one of the server's options).
    static let myFeedbackPick = -1

    var title: String
    var subtitle: String
    var rows: [Row]
    /// "{link title} opens the community feedback board.", under the options, when there is a
    /// link option (the first one's title).
    var linkNote: String?
    /// My feedback's option, under the server's, when the feature is on; it hides on
    /// `403 feature_off` and shows a badge for new replies.
    var myFeedback: MyFeedbackModel?
    /// "Powered by pintiv" at the bottom (the config's `branding.poweredBy`).
    var showsPoweredBy = true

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

    /// My feedback's row, with the pill when an item has a new reply.
    static func myFeedbackRow(replyPill: String?) -> Row {
        Row(title: MyFeedbackStrings.optionTitle, subtitle: MyFeedbackStrings.optionSubtitle, icon: .myFeedback,
            isLink: false, accessibilityHint: MyFeedbackStrings.optionHint, replyPill: replyPill)
    }

    /// The chooser's order: the capture options, then My feedback (when shown), then the
    /// links (Explore ideas). A capture option the server lists after a link keeps its place
    /// among the options; My feedback goes just before the first link, or last without one.
    static func slots(rows: [Row], showsMyFeedback: Bool) -> [Slot] {
        var slots = rows.indices.map(Slot.option)
        guard showsMyFeedback else { return slots }
        let firstLink = rows.firstIndex(where: \.isLink) ?? rows.count
        slots.insert(.myFeedback, at: firstLink)
        return slots
    }
}

extension EntryPresenting {
    @_optimize(size) func showMyFeedbackAlone(_ model: MyFeedbackModel, scene: UIWindowScene?, theme: PintivTheme, showsPoweredBy: Bool,
                             onFinish: @escaping @MainActor () -> Void) -> Bool { false }
}

/// Something that can be cancelled: a timeout (the screenshot banner's).
@MainActor
protocol EntryCancellable: AnyObject {
    func cancel()
}

/// Shows the chooser, the pick-a-screen pin and the link's Safari view. The live one uses pintiv's
/// own windows (`EntryWindowPresenter`); tests give a fake.
@MainActor
protocol EntryPresenting: AnyObject {
    /// A fresh config's Branding while the pick-a-screen pin waits: the pin (and its hint) take the
    /// new colors at once. Nothing when no pin shows.
    func restylePin(theme: PintivTheme, animated: Bool)
    /// Shows the chooser sheet; false when it can't (no foreground scene).
    func showChooser(_ content: ChooserContent, scene: UIWindowScene?, theme: PintivTheme,
                     onPick: @escaping @MainActor (Int) -> Void, onDismiss: @escaping @MainActor () -> Void) -> Bool
    /// Closes the chooser (not reported through `onDismiss`). Without animation, its window is gone
    /// when this returns, so a capture can start at once.
    func hideChooser(animated: Bool)
    /// Closes the chooser and opens `url` in a Safari view; false when it can't.
    func openLink(_ url: URL, onFinish: @escaping @MainActor () -> Void) -> Bool
    /// Shows My feedback's sheet by itself (no chooser before it), over pintiv's own screens too, in
    /// `scene`; false when it can't. `onFinish`: the sheet closed.
    func showMyFeedbackAlone(_ model: MyFeedbackModel, scene: UIWindowScene?, theme: PintivTheme, showsPoweredBy: Bool,
                             onFinish: @escaping @MainActor () -> Void) -> Bool
    /// Closes the chooser and shows My feedback's sheet in its place; false when it can't.
    /// `onFinish`: the sheet closed (Done, a swipe down).
    func showMyFeedback(_ model: MyFeedbackModel, theme: PintivTheme, showsPoweredBy: Bool,
                        onFinish: @escaping @MainActor () -> Void) -> Bool
    /// Shows pintiv's pin at `position`, its × beside it and, when `showsHint`, the hint above
    /// it, over the app (touches elsewhere reach the app); false when it can't. `onMoved`: the
    /// person dragged the pin (or moved it with VoiceOver) and it snapped to `position`.
    func showPin(position: PickScreenPosition, showsHint: Bool, theme: PintivTheme,
                 onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void) -> Bool
    /// `showPin`, coming on screen as `entrance` says (a flight, a fade, or at once).
    func showPin(position: PickScreenPosition, showsHint: Bool, entrance: PickScreenEntrance, theme: PintivTheme,
                 onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void) -> Bool
    /// `showPin` with what shows beside the pin (`hint`: the hint in either wording, the
    /// after-send tip, or nothing). `onTourTipDone`: the after-send tip's "Got it" was tapped.
    func showPin(position: PickScreenPosition, hint: PickScreenHintKind, entrance: PickScreenEntrance,
                 theme: PintivTheme, onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void,
                 onTourTipDone: @escaping @MainActor () -> Void) -> Bool
    /// The chooser option's pin icon at `index`, in the screen's coordinate space (where the pin's
    /// flight starts); nil when it isn't on screen.
    func chooserOptionIconFrame(_ index: Int) -> CGRect?
    /// The scene the next pin goes in (`pointOut`, which shows no chooser first).
    func usePinScene(_ scene: UIWindowScene?)
    /// Whether the pin is still flying (or fading) in: a tap on it, and `open()` or `pinHere()`
    /// acting as one, are ignored meanwhile.
    var isPinArriving: Bool { get }
    func hidePin()
    /// Removes everything at once, silently.
    func tearDownAll()
}

extension EntryPresenting {
    func restylePin(theme: PintivTheme, animated: Bool) {}
}

extension EntryPresenting {
    /// Presenters without an entrance (the tests' fakes) show the pin at once.
    func showPin(position: PickScreenPosition, showsHint: Bool, entrance: PickScreenEntrance, theme: PintivTheme,
                 onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void) -> Bool {
        showPin(position: position, showsHint: showsHint, theme: theme, onTap: onTap, onCancel: onCancel, onMoved: onMoved)
    }

    /// Presenters without the hint's kinds (the tests' fakes) show the hint for the two wordings.
    func showPin(position: PickScreenPosition, hint: PickScreenHintKind, entrance: PickScreenEntrance,
                 theme: PintivTheme, onTap: @escaping @MainActor () -> Void, onCancel: @escaping @MainActor () -> Void,
                 onMoved: @escaping @MainActor (PickScreenPosition) -> Void,
                 onTourTipDone: @escaping @MainActor () -> Void) -> Bool {
        showPin(position: position, showsHint: hint == .navigate, entrance: entrance, theme: theme,
                onTap: onTap, onCancel: onCancel, onMoved: onMoved)
    }

    func chooserOptionIconFrame(_ index: Int) -> CGRect? { nil }
    func usePinScene(_ scene: UIWindowScene?) {}
    var isPinArriving: Bool { false }

    /// Presenters without My feedback (the tests' fakes) can't show it.
    func showMyFeedback(_ model: MyFeedbackModel, theme: PintivTheme, showsPoweredBy: Bool,
                        onFinish: @escaping @MainActor () -> Void) -> Bool { false }
}

/// `Pintiv.open()` in the server's `choose` mode: the chooser sheet, then the pick-a-screen pin,
/// a capture on this screen, or a link in a Safari view. Main thread only; nothing exists until
/// `open()` asks for the chooser.
///
/// States: idle → chooser → (pinWaiting ⇄ pinFeedback (a tap captures; the session's close brings
/// the pin back), until the pin's × → idle) or (link → idle) or idle (dismissed, or capture on
/// this screen). Only the × ends "Go to the screen" (a teardown also removes it, silently).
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
        /// My feedback's sheet is up.
        case myFeedback
        /// Feedback opened from the waiting pin is up; the pin comes back when it closes.
        case pinFeedback
    }

    private(set) var state: State = .idle

    // Seams for the tests. The defaults are pintiv's windows, the capture and the saved position.
    var presenterProvider: @MainActor () -> EntryPresenting = { EntryWindowPresenter.shared }
    /// Runs today's `open()` capture flow on the screen on show (no chooser).
    var startCapture: @MainActor () -> Void = { FeedbackSession.shared.startCapture() }
    /// Whether the feedback session opened (or waits for its config) after `startCapture`.
    var feedbackIsOpen: @MainActor () -> Bool = {
        FeedbackSession.shared.isOpen || FeedbackSession.shared.isWaitingForConfig
    }
    /// Whether `open()` waits for the first config (then a tap on the pin is ignored).
    var feedbackIsWaitingForConfig: @MainActor () -> Bool = { FeedbackSession.shared.isWaitingForConfig }
    /// Keeps the pin's side and height for the next opening.
    var positionStore: @MainActor () -> PickScreenPositionStoring = { PickScreenPositionStore.shared }
    /// The features' and pins' clients (My feedback, the footer). Nil: My feedback stays off.
    var servicesProvider: @MainActor () -> FeedbackServices? = { FeedbackSession.shared.servicesProvider() }
    /// Whether a feature is on under a setup (tests fix the tester environment).
    var featureGate: @MainActor (PintivFeature, FeaturesSetup) -> Bool = { FeatureGate.isOn($0, $1) }

    private var presenter: EntryPresenting?
    private var entry: EntryConfig = .capture
    /// "Go to the screen" while it is open: the sends and the hint.
    private(set) var pickScreen = PickScreenState()
    /// Where the waiting pin sits (read from the store when the state opens).
    private(set) var pinPosition = PickScreenPosition.default
    /// My feedback for the chooser on show (nil when the feature is off).
    private(set) var myFeedback: MyFeedbackModel?
    /// How the chooser flow or "Go to the screen" on show was opened (a capture from its pin or
    /// its "this screen" option reports it as `opened`'s `entry`).
    private(set) var flowEntry: FeedbackEntry = .open
    /// How the last pin came on screen. For tests.
    private(set) var lastPinEntrance: PickScreenEntrance?
    /// What showed beside the last pin. For tests.
    private(set) var lastPinHint: PickScreenHintKind?
    /// The tour (the after-send tip beside the pin after the first send).
    var tour: @MainActor () -> TourCoordinator = { TourCoordinator.shared }
    /// Bumped on every show and teardown, so a late callback from an old chooser or pin is dropped.
    private var generation = 0

    /// Whether pintiv's chooser or Safari view is up (then `open()` does nothing).
    var isShowingUI: Bool { state == .chooser || state == .link || state == .myFeedback }
    /// Whether anything of the chooser flow is on screen (the floating button hides meanwhile).
    var isActive: Bool { state != .idle }
    /// Whether "Go to the screen" is open (its pin waits, or feedback opened from it is up).
    var isPickingScreen: Bool { state == .pinWaiting || state == .pinFeedback }

    /// `open()` in `choose` mode: shows the chooser. Does nothing while the chooser, the Safari
    /// view or "Go to the screen" is open (only its × ends that; see `openFromWaitingPin`).
    func open(_ entry: EntryConfig, scene: UIWindowScene?, entry opening: FeedbackEntry = .open) {
        guard entry.mode == .choose, !entry.options.isEmpty else { return }
        guard state == .idle else { return }
        let presenter = presenterProvider()
        generation += 1
        let session = generation
        var content = ChooserContent(entry)
        let services = servicesProvider()
        // The cached config only: memory, no network.
        let setup = services?.features?.featuresSetup()
        content.showsPoweredBy = PoweredBy.isShown(setup)
        let myFeedback = makeMyFeedback(services: services, setup: setup)
        content.myFeedback = myFeedback
        let shown = presenter.showChooser(content, scene: scene, theme: brandedTheme(),
                                          onPick: { [weak self] index in self?.pick(index, session: session) },
                                          onDismiss: { [weak self] in self?.chooserDismissed(session: session) })
        guard shown else {
            myFeedback?.close()
            PintivUILog.debug("chooser not shown: no foreground scene")
            return
        }
        self.presenter = presenter
        self.entry = entry
        self.myFeedback = myFeedback
        flowEntry = opening
        state = .chooser
        // For the badge: the answer comes back while the chooser is up (off the main thread).
        myFeedback?.load()
        observeSceneDisconnect(scene)
        FloatingButtonController.shared.refresh()
        PintivStore.shared.emit(.chooserShown, properties: PintivEventProperties(placementNamed: opening == .placement))
    }

    /// `Pintiv.pointOut(from:)` (or a Send feedback button set to `out`): "Go to the screen"
    /// straight away, with no sheet. The pin flies from `origin` (the app's button, in the
    /// screen's coordinate space) to its spot, or fades in there without one. Does nothing unless
    /// idle. `opening`: how it was opened (`pickScreenShown`'s and the capture's `entry`).
    func pointOut(from origin: CGRect?, scene: UIWindowScene?, entry opening: FeedbackEntry = .pointOut) {
        guard state == .idle else { return }
        let presenter = presenterProvider()
        presenter.usePinScene(scene)
        self.presenter = presenter
        flowEntry = opening
        pickScreen = PickScreenState()
        pinPosition = positionStore().load() ?? .default
        state = .pinWaiting
        let entrance: PickScreenEntrance = origin.map { .flight(from: $0) } ?? .fadeIn
        guard showPin(emitsShown: true, entrance: entrance) else {
            PintivUILog.debug("point out: no foreground scene")
            finish()
            return
        }
        observeSceneDisconnect(scene)
        FloatingButtonController.shared.refresh()
    }

    /// `open()` while the pin waits (in either mode): the same as tapping the pin, so the state
    /// stays open. True when the pin was waiting.
    func openFromWaitingPin() -> Bool {
        guard state == .pinWaiting else { return false }
        // Still flying in: ignored, as a tap on it would be.
        if presenter?.isPinArriving == true { return true }
        pinTapped(session: generation)
        return true
    }

    /// A feedback session closed: when it was opened from the pin, the pin comes back (with the
    /// hint until something was sent). Send, cancel and closing pin mode leave the state open.
    /// `appLeft`: it closed because the app left the foreground, so the hint is counted only
    /// once the scene is active again (when someone can see it).
    func feedbackClosed(sent: Bool, appLeft: Bool = false) {
        guard state == .pinFeedback else { return }
        pickScreen.feedbackClosed(sent: sent)
        state = .pinWaiting
        guard showPin(defersHintShown: appLeft) else {
            // Nothing to come back to (no foreground scene): the state ends without a word.
            presenter?.hidePin()
            finish()
            return
        }
    }

    /// Removes everything without a word (`reset()`, a host switch, `isEnabled = false`).
    func tearDown() {
        guard state != .idle || presenter != nil else { return }
        myFeedback?.close()
        myFeedback = nil
        stopObservingScene()
        stopWaitingForActive()
        generation += 1
        presenter?.tearDownAll()
        presenter = nil
        state = .idle
        FloatingButtonController.shared.refresh()
    }

    /// The app was configured for another project (or host): a chooser or My feedback sheet
    /// showing the old project's list goes without a word.
    func dropMyFeedbackIfProjectChanged() {
        guard let myFeedback, myFeedback.dropIfProjectChanged() else { return }
        tearDown()
    }

    // MARK: The chooser

    private func pick(_ index: Int, session: Int) {
        if index == ChooserContent.myFeedbackPick {
            openMyFeedback(session: session)
            return
        }
        guard session == generation, state == .chooser, entry.options.indices.contains(index) else { return }
        // Leaving the chooser for a capture, the pin or a link: My feedback's fetch is dropped.
        myFeedback?.close()
        myFeedback = nil
        switch entry.options[index].kind {
        case .capture(.thisScreen):
            PintivStore.shared.emit(.chooserCaptureChosen)
            // The sheet's window goes at once, so the capture starts now, on the screen on show.
            presenter?.hideChooser(animated: false)
            finish()
            startCapture()
        case .capture(.pickScreen):
            PintivStore.shared.emit(.chooserCaptureChosen)
            // The flight starts on the row's pin icon, read before the sheet starts to close.
            let iconFrame = presenter?.chooserOptionIconFrame(index)
            presenter?.hideChooser(animated: true)
            pickScreen = PickScreenState()
            pinPosition = positionStore().load() ?? .default
            state = .pinWaiting
            let entrance: PickScreenEntrance = iconFrame.map { .flight(from: $0) } ?? .fadeIn
            guard showPin(emitsShown: true, entrance: entrance) else {
                finish()
                return
            }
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

    // MARK: My feedback

    /// My feedback's model when the feature is on for this install, there is a features client,
    /// and no `feature_off` was recorded this session for this project, host and level.
    private func makeMyFeedback(services: FeedbackServices?, setup: FeaturesSetup?) -> MyFeedbackModel? {
        guard let features = services?.features, let setup, featureGate(.myFeedback, setup) else { return nil }
        let store = PintivStore.shared
        let projectKey = store.read(\.projectKey), apiHost = store.read(\.apiHost)
        let level = setup.levels.myFeedback
        guard !MyFeedbackSessionState.shared.isFeatureOff(projectKey: projectKey, apiHost: apiHost, level: level) else {
            return nil
        }
        let model = MyFeedbackModel(setup: setup, client: features, pins: services?.pins)
        model.onFeatureOff = {
            MyFeedbackSessionState.shared.recordFeatureOff(projectKey: projectKey, apiHost: apiHost, level: level)
        }
        return model
    }

    private func openMyFeedback(session: Int) {
        guard session == generation, state == .chooser, let model = myFeedback, !model.isFeatureOff else { return }
        state = .myFeedback
        let shown = presenter?.showMyFeedback(model, theme: brandedTheme(),
                                              showsPoweredBy: PoweredBy.isShown(model.setup),
                                              onFinish: { [weak self] in self?.myFeedbackFinished(session: session) }) ?? false
        guard shown else {
            presenter?.hideChooser(animated: false)
            finish()
            return
        }
        MyFeedbackEvents.emit(.opened)
    }

    /// Whether `openMyFeedback(threadId:)` can show My feedback now: nothing of the chooser flow is
    /// up and the feature is on for this install. Memory only.
    var canOpenMyFeedback: Bool {
        guard state == .idle else { return false }
        let services = servicesProvider()
        guard let features = services?.features else { return false }
        let setup = features.featuresSetup()
        guard featureGate(.myFeedback, setup) else { return false }
        let store = PintivStore.shared
        return !MyFeedbackSessionState.shared.isFeatureOff(projectKey: store.read(\.projectKey), apiHost: store.read(\.apiHost),
                                                           level: setup.levels.myFeedback)
    }

    /// Open on the notice that a reply wasn't sent: My feedback's sheet by itself, opening the
    /// thread of the person's feedback `threadId` once the list is in (the words kept in it show in
    /// its field), or the list with no id. False when it can't show now.
    @discardableResult
    @_optimize(size) func openMyFeedback(threadId: String?, scene given: UIWindowScene? = nil) -> Bool {
        guard state == .idle else { return false }
        let scene = given ?? PintivCapture.preferredScene()
        let services = servicesProvider()
        let setup = services?.features?.featuresSetup()
        guard let model = makeMyFeedback(services: services, setup: setup) else { return false }
        let presenter = presenterProvider()
        generation += 1
        let session = generation
        model.opensThread = threadId
        let shown = presenter.showMyFeedbackAlone(model, scene: scene, theme: brandedTheme(),
                                                  showsPoweredBy: PoweredBy.isShown(setup),
                                                  onFinish: { [weak self] in self?.myFeedbackFinished(session: session) })
        guard shown else {
            model.close()
            return false
        }
        self.presenter = presenter
        myFeedback = model
        state = .myFeedback
        observeSceneDisconnect(scene)
        model.load()
        FloatingButtonController.shared.refresh()
        MyFeedbackEvents.emit(.opened)
        return true
    }

    private func myFeedbackFinished(session: Int) {
        guard session == generation, state == .myFeedback else { return }
        finish()
    }

    /// A fetched config changed what shows (`LiveConfig`): the waiting pin takes its Branding now,
    /// like every other pin.
    func freshConfig(animated: Bool) {
        presenter?.restylePin(theme: brandedTheme(), animated: animated)
    }

    /// The app's theme with the cached config's branding, from memory only.
    private func brandedTheme() -> PintivTheme {
        PintivBranding.apply(servicesProvider()?.features?.featuresSetup().branding ?? .none,
                             to: PintivStore.shared.read(\.theme))
    }

    // MARK: The pin

    /// Shows the waiting pin where it was left, with the hint until something was sent. The
    /// callbacks belong to this showing: a later one (or a teardown) drops them.
    @discardableResult
    private func showPin(emitsShown: Bool = false, defersHintShown: Bool = false,
                         entrance: PickScreenEntrance = .none) -> Bool {
        stopWaitingForActive()
        generation += 1
        let session = generation
        let tour = tour()
        let hint = pickScreen.hintKind(afterSendTip: tour.shouldShow(.afterSend))
        let showsHint = hint == .navigate
        lastPinEntrance = entrance
        lastPinHint = hint
        let shown = presenter?.showPin(position: pinPosition, hint: hint, entrance: entrance,
                                       theme: brandedTheme(),
                                       onTap: { [weak self] in self?.pinTapped(session: session) },
                                       onCancel: { [weak self] in self?.pinCancelled(session: session) },
                                       onMoved: { [weak self] in self?.pinMoved($0, session: session) },
                                       onTourTipDone: { [weak self] in
                                           guard let self, session == self.generation else { return }
                                           self.tour().done(.afterSend)
                                       }) ?? false
        guard shown else { return false }
        if emitsShown { PickScreenEvents.emit(.shown(flowEntry)) }
        if hint == .afterSend { tour.markShown(.afterSend) }
        if showsHint {
            if defersHintShown {
                emitHintShownWhenActive(session: session)
            } else {
                PickScreenEvents.emit(.hintShown)
            }
        }
        return true
    }

    private var activeObserver: NSObjectProtocol?

    /// The pin came back while the app was in the background: `pickScreenHintShown` waits for a
    /// scene to be active again, and is dropped if this pin is gone by then.
    private func emitHintShownWhenActive(session: Int) {
        activeObserver = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.open) {
                guard let self else { return }
                self.stopWaitingForActive()
                guard session == self.generation, self.state == .pinWaiting else { return }
                PickScreenEvents.emit(.hintShown)
            }
        }
    }

    private func stopWaitingForActive() {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    /// The pin was tapped: it hides while feedback is open on the screen on show, and comes back
    /// when that closes (`feedbackClosed`).
    private func pinTapped(session: Int) {
        guard session == generation, state == .pinWaiting else { return }
        // `open()` is waiting for the config: it acts as a tap on this pin when the answer comes,
        // so a tap now is ignored (the pin stays).
        guard !feedbackIsWaitingForConfig() else { return }
        generation += 1
        presenter?.hidePin()
        state = .pinFeedback
        startCapture()
        // Nothing opened (feedback off, the scene in the background): the pin comes back at once.
        if state == .pinFeedback, !feedbackIsOpen() { feedbackClosed(sent: false) }
    }

    /// The ×: the only thing that ends "Go to the screen".
    private func pinCancelled(session: Int) {
        guard session == generation, state == .pinWaiting else { return }
        let sent = pickScreen.sent
        removePin()
        PickScreenEvents.emit(.closed(sent: sent))
    }

    /// The pin snapped to a side after a drag (or a VoiceOver action): kept for the next opening.
    private func pinMoved(_ position: PickScreenPosition, session: Int) {
        guard session == generation, state == .pinWaiting else { return }
        pinPosition = position
        positionStore().save(position)
        PickScreenEvents.emit(.moved(position.side))
    }

    private func removePin() {
        presenter?.hidePin()
        finish()
    }

    /// Back to idle: late callbacks are dropped.
    private func finish() {
        myFeedback?.close()
        myFeedback = nil
        stopObservingScene()
        stopWaitingForActive()
        generation += 1
        pickScreen = PickScreenState()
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
            PintivFailSafe.onMain(.open) {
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
        startCapture = { FeedbackSession.shared.startCapture() }
        feedbackIsOpen = { FeedbackSession.shared.isOpen || FeedbackSession.shared.isWaitingForConfig }
        feedbackIsWaitingForConfig = { FeedbackSession.shared.isWaitingForConfig }
        positionStore = { PickScreenPositionStore.shared }
        pinPosition = .default
        flowEntry = .open
        lastPinEntrance = nil
        lastPinHint = nil
        tour = { TourCoordinator.shared }
        servicesProvider = { FeedbackSession.shared.servicesProvider() }
        featureGate = { FeatureGate.isOn($0, $1) }
    }
}

/// A one-shot timer on the main queue, on the wall clock: time asleep counts (it fires on the
/// first chance after the delay).
@MainActor
final class MainQueueTimeout: EntryCancellable {
    private var work: DispatchWorkItem?

    /// `part`, `file`, `function` and `line`: the caller's, for a report when `action` fails.
    init(delay: TimeInterval, part: DiagnosticsPart = .other, file: String = #fileID, function: String = #function,
         line: Int = #line, action: @escaping @MainActor () -> Void) {
        let work = DispatchWorkItem {
            PintivFailSafe.onMain(part, file: file, function: function, line: line) { action() }
        }
        self.work = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: work)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}
