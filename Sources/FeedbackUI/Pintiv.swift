@_exported import FeedbackCore
import FeedbackNetwork
import UIKit

/// pintiv's public entry point.
///
/// Every member can be called from any thread. Settings are only stored: nothing runs, captures
/// or touches the network until feedback opens (`open()`, or the optional floating button).
///
/// **Sign-in for updates.** People can sign in from the composer ("Get updates on this") with the
/// methods the project turns on in pintiv. Email codes need nothing from the app. Google and
/// Apple come back to the app through the scheme of the project's return URL (for example
/// `com.example.app` for `com.example.app://pintiv-auth`), which pintiv's settings give the SDK:
/// they are offered only when the app registers that scheme as one of its URL types
/// (`CFBundleURLTypes` in its Info.plist). Otherwise only the email code is offered, and debug
/// builds log a warning. (The `PintivSignInCallbackScheme` Info.plist key is no longer read.)
public enum Pintiv {

    /// Stores the project's publishable key and the pintiv API to send to. No work, network or
    /// capture happens here, so it is safe to call from
    /// `application(_:didFinishLaunchingWithOptions:)`.
    ///
    /// - Parameters:
    ///   - projectKey: the project's publishable key, from a project on `apiHost`.
    ///   - apiHost: `.production` (`https://api.pintiv.com`, the default) or `.staging`
    ///     (`https://staging.api.pintiv.com`), for example staging for internal or TestFlight
    ///     builds and production for App Store builds (see `PintivAPIHost`). Works the same in
    ///     Debug and Release builds; no other host can be set.
    ///
    /// Sessions, the unsent draft and the cached project settings are kept per host: switching
    /// hosts closes feedback if it is open, drops the old host's draft and cached settings, and
    /// uses the new host's own sign-in session (none until the user signs in there). A session
    /// kept for the other host stays in the Keychain for when the app switches back, until
    /// `reset()`.
    public static func configure(projectKey: String, apiHost: PintivAPIHost = .production) {
        PintivStore.shared.update {
            $0.projectKey = PintivLimits.clampedKey(projectKey)
            $0.apiHost = apiHost
        }
        // Only stored until the networking exists (it reads the host when it's made, on the first
        // open): nothing is set up at launch.
        guard NetworkBridge.applyConfiguredHost() else { return }
        PintivUILog.debug("api host changed")
        PintivMain.run {
            // A composer open on the old host can't send there any more: it closes, as on reset.
            FeedbackSession.shared.close(.dropped)
            FeedbackSession.shared.forgetKeptDraft()
            EntryCoordinator.shared.tearDown()
        }
    }

    /// The pintiv API the SDK sends to, as last given to `configure(projectKey:apiHost:)`
    /// (`.production` until then).
    public static var apiHost: PintivAPIHost {
        PintivStore.shared.read(\.apiHost)
    }

    /// Whether feedback can open. When false, `open()` does nothing and the floating button is
    /// hidden. Defaults to true.
    public static var isEnabled: Bool {
        get { PintivStore.shared.read(\.isEnabled) }
        set {
            PintivStore.shared.update { $0.isEnabled = newValue }
            PintivMain.run {
                // Turned off: the chooser, its Safari view or its pin go too.
                if !newValue { EntryCoordinator.shared.tearDown() }
                FloatingButtonController.shared.refresh()
            }
        }
    }

    /// Whether the floating feedback button shows (56 pt, draggable, snaps to the nearest edge,
    /// hidden on excluded screens). Off by default.
    public static var showsFloatingButton: Bool {
        get { PintivStore.shared.read(\.showsFloatingButton) }
        set {
            PintivStore.shared.update { $0.showsFloatingButton = newValue }
            PintivMain.run { FloatingButtonController.shared.refresh() }
        }
    }

    /// Names the screen on show, for excluding screens (and, later, for the feedback's context).
    /// Pass nil when no named screen is on show. Names are cut to 100 characters.
    public static func setScreen(_ name: String?) {
        PintivStore.shared.update { $0.screen = name.map(PintivLimits.clampedScreenName) }
        PintivMain.run { FloatingButtonController.shared.refresh() }
    }

    /// Screens where pintiv never takes a screenshot: feedback opened on one goes straight to the
    /// text-only sheet, and the floating button hides there. Replaces the previous list. At most
    /// 100 names are kept (the last ones given); names are cut to 100 characters.
    public static func excludeScreens(_ names: [String]) {
        let kept = Set(names.suffix(PintivLimits.maxExcludedScreens).map(PintivLimits.clampedScreenName))
        PintivStore.shared.update { $0.excludedScreens = kept }
        PintivMain.run { FloatingButtonController.shared.refresh() }
    }

    /// Sets the colors of pintiv's UI. Takes effect the next time feedback opens.
    public static func setTheme(_ theme: PintivTheme) {
        PintivStore.shared.update { $0.theme = theme }
        PintivMain.run { FloatingButtonController.shared.applyTheme() }
    }

    /// Sets the handler for pintiv's events (counts only: they carry no personal data). Replaces
    /// the previous handler; pass nil to remove it. Called on the main thread.
    public static func onEvent(_ handler: (@MainActor (PintivEvent) -> Void)?) {
        PintivStore.shared.setEventHandler(handler)
    }

    /// Opens feedback mode: takes a masked screenshot in memory and shows it in pintiv's overlay,
    /// where the user drops a pin. Does nothing when `isEnabled` is false or feedback is already
    /// open. Never throws; when there is no screenshot, the text-only sheet opens instead.
    ///
    /// When the project's "Send feedback button" setting (in pintiv's dashboard) is "Let them
    /// choose", a sheet asks first: point at something in the app (pintiv's pin waits over the app
    /// until the person taps it on the screen they mean, or capture starts on this screen), or open
    /// the project's ideas board in a Safari view. Nothing changes in the app's code.
    ///
    /// The first call (and the first after 10 minutes) asks pintiv for the project's settings
    /// first, waiting 3 seconds at most: when the project turned feedback off, nothing opens.
    public static func open() {
        PintivMain.run { FeedbackSession.shared.open() }
    }

    /// Identifies the app's signed-in user with a token your backend made for them (an HS256 JWT
    /// signed with one of the project's identity secrets, living an hour at most), so their
    /// feedback is marked verified. Sent with each submission. Pass nil when the user signs out.
    /// Kept in memory only; a value that isn't a JWT is ignored.
    public static func identify(token: String?) {
        NetworkBridge.network.identity.setIdentityToken(token)
    }

    /// Context about the app's state, as string keys and values (for example a plan or a feature
    /// flag). Replaces the previous context. Sent with each submission (`meta.context`) and shown
    /// to the app's team with the feedback. A pair with an empty key, a key or value over 100
    /// characters (Unicode code points) or a NUL character is dropped, and at most 20 pairs are
    /// kept (the first keys in sorted order); silently, never an error. Kept in memory only.
    /// Put no secrets or personal data in it.
    public static func setContext(_ context: [String: String]) {
        NetworkBridge.network.identity.setContext(context)
    }

    /// Forgets the user: clears the identity token, the context, the end-user session (also
    /// revoked on pintiv's side) and any unsent draft, and gives the installation a new random
    /// install ID for the host in use (the old one is discarded), so the next user's feedback
    /// can't be linked to this user's. Each host (`apiHost`) has its own install ID; another
    /// host's isn't changed. Call it when the user signs out of the app.
    public static func reset() {
        NetworkBridge.network.reset()
        PintivMain.run {
            // An open composer's draft is gone: it closes (a send running is cancelled above).
            FeedbackSession.shared.close(.dropped)
            FeedbackSession.shared.forgetKeptDraft()
            EntryCoordinator.shared.tearDown()
        }
    }

    #if DEBUG
    /// Debug builds only: points the SDK at another pintiv API, for example a local server at
    /// `http://127.0.0.1:8080` (plain HTTP is accepted for 127.0.0.1 and localhost only; any
    /// other address must be HTTPS). Nil goes back to the pintiv host given to
    /// `configure(projectKey:apiHost:)` (production by default). Returns false, changing nothing,
    /// for an address that isn't allowed. Not in Release builds: there, `apiHost` is the only way
    /// to pick a host.
    @_spi(PintivDebug)
    @discardableResult
    public static func setAPIBaseURL(_ url: URL?) -> Bool {
        NetworkBridge.network.setBaseURL(url)
    }
    #endif
}

/// Connects FeedbackNetwork to the public API: the project key and the API host come from
/// `configure`, and its events go to the host's `onEvent` handler on the main thread.
enum NetworkBridge {
    static let network: PintivNetwork = {
        let network = PintivNetwork.shared
        network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) }
        network.setEventSink { event in
            guard let mapped = PintivEvent(event) else { return }
            PintivMain.run { PintivStore.shared.emit(mapped) }
        }
        loadState.pintivLocked {
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            loadState.isLoaded = true
        }
        return network
    }()

    private static let loadState = LoadState()

    /// Gives the network the host `configure` stored, when the network exists already (otherwise
    /// it reads the host when it is made). Returns whether the network's host changed. Reads the
    /// stored host under the same lock as the network's creation, so whatever the order of a
    /// `configure` and the first use, the network ends up on the last host stored.
    @discardableResult
    static func applyConfiguredHost() -> Bool {
        loadState.pintivLocked {
            guard loadState.isLoaded else { return false }
            return network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
        }
    }

    private final class LoadState: @unchecked Sendable {
        private let lock = NSLock()
        /// Guarded by `lock`.
        var isLoaded = false

        func pintivLocked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }
}

/// pintiv's events. Counts only: no screenshot, text, user or device data. New events are added
/// as pintiv grows, so a `switch` over them should have a `default` case.
public enum PintivEvent: String, Sendable, CaseIterable {
    /// The overlay opened (with a screenshot or text-only).
    case opened
    /// A pin was placed on the screenshot (moving it doesn't count again).
    case pinPlaced
    /// The user cancelled; the overlay closed and the screenshot was freed.
    case cancelled
    /// A submission reached pintiv (the server answered with success).
    case submitted
    /// A submission failed after its retries, or was refused.
    case submitFailed
    /// A submission is being tried again (once per retry).
    case retried
    /// A sign-in started (an email code requested, or Google or Apple opened).
    case signInStarted
    /// The user signed in.
    case signInCompleted
    /// A sign-in step failed or was cancelled.
    case signInFailed
    /// The composer showed (with a screenshot or text-only; once per session).
    case composerShown
    /// A feedback type chip was chosen.
    case typeChosen
    /// The screenshot review opened.
    case reviewOpened
    /// The user hid an area of the screenshot (once per area).
    case areaHidden
    /// The user removed the screenshot from their feedback.
    case screenshotRemoved
    /// Send was tapped (the first time for this feedback; "Try again" is `tryAgainTapped`).
    case sendTapped
    /// "Try again" was tapped after a failed send.
    case tryAgainTapped
    /// Feedback reopened with the unsent draft from before.
    case draftRestored
    /// The sign-in sheet ("Get updates on this") showed.
    case signInShown
    /// The sign-in sheet was left without signing in ("Not now").
    case signInSkipped
    /// The chooser sheet showed (the project lets people choose).
    case chooserShown
    /// A capture option ("Point out something") was chosen in the chooser.
    case chooserCaptureChosen
    /// A link option (the ideas board) was chosen and opened in a Safari view.
    case chooserLinkOpened
    /// The chooser was closed without a choice (Close, a tap outside, or a swipe down).
    case chooserDismissed
    /// pintiv's pin showed over the app, waiting for the person to pick a screen.
    case pickScreenShown
    /// The waiting pin went away without a tap (its ✕, or 10 minutes without a tap).
    case pickScreenCancelled

    init?(_ event: NetworkEvent) {
        switch event {
        case .submitted: self = .submitted
        case .submitFailed: self = .submitFailed
        case .retried: self = .retried
        case .signInStarted: self = .signInStarted
        case .signInCompleted: self = .signInCompleted
        case .signInFailed: self = .signInFailed
        }
    }
}

/// Caps on what the SDK stores.
enum PintivLimits {
    static let maxScreenNameLength = 100
    static let maxExcludedScreens = 100
    static let maxKeyLength = 200

    static func clampedScreenName(_ name: String) -> String { String(name.prefix(maxScreenNameLength)) }
    static func clampedKey(_ key: String) -> String { String(key.prefix(maxKeyLength)) }
}

/// Runs work on the main thread: at once when already there, otherwise asynchronously.
enum PintivMain {
    static func run(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
        }
    }
}

/// The stored settings, behind a lock so any thread can read and write them.
final class PintivStore: @unchecked Sendable {
    struct Settings {
        var projectKey: String?
        var isEnabled = true
        var showsFloatingButton = false
        var screen: String?
        var excludedScreens: Set<String> = []
        var theme = PintivTheme.default
        var apiHost = PintivAPIHost.production

        /// Whether the screen on show is excluded from capture.
        var isCurrentScreenExcluded: Bool {
            guard let screen else { return false }
            return excludedScreens.contains(screen)
        }
    }

    static let shared = PintivStore()

    private let lock = NSLock()
    private var settings = Settings()
    private var eventHandler: (@MainActor (PintivEvent) -> Void)?

    func read<T>(_ keyPath: KeyPath<Settings, T>) -> T {
        lock.lock()
        defer { lock.unlock() }
        return settings[keyPath: keyPath]
    }

    var snapshot: Settings {
        lock.lock()
        defer { lock.unlock() }
        return settings
    }

    func update(_ change: (inout Settings) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&settings)
    }

    func setEventHandler(_ handler: (@MainActor (PintivEvent) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        eventHandler = handler
    }

    /// Sends an event to the host's handler, on the main thread.
    @MainActor
    func emit(_ event: PintivEvent) {
        lock.lock()
        let handler = eventHandler
        lock.unlock()
        PintivUILog.debug("event \(event.rawValue)")
        handler?(event)
    }

    /// Back to defaults. For tests.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        settings = Settings()
        eventHandler = nil
    }
}

/// Debug-only logging: events, states and counts, never image content or user data.
enum PintivUILog {
    static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        NSLog("[pintiv] %@", message())
        #endif
    }
}
