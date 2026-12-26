import FeedbackCore
import UIKit

/// The screen pins belong to, for pin mode: the name given to
/// `Pintiv.screen`, or else the class name of the view controller on top of the app's window
/// (as Android uses the activity's). Main thread; a few pointer reads, bounded.
///
/// A presented sheet or modal is its own screen: while one is up, a name
/// counts for it only when it was given while that sheet was on top (`PresentedScreenNames`);
/// otherwise the sheet's key is the class name of the view controller on top of it. A name given
/// for the screen under a sheet never names the sheet, and comes back once the sheet is gone.
enum ScreenName {
    /// The most view controllers followed down from the window's root.
    static let maxDepth = 32

    /// The screen's key: the `Pintiv.screen` name, or else the top view controller's class name
    /// (nil: neither). A presented sheet keeps its own (see the type's notes).
    @MainActor
    static func current(appWindow: UIWindow?) -> String? {
        resolve(named: PintivStore.shared.read(\.screen), appWindow: appWindow)
    }

    /// `named` (the `Pintiv.screen` name) wins, unless a presented sheet is up that it wasn't given
    /// for: then the sheet's own name, or its top view controller's class name. Nil or empty `named`:
    /// the top view controller's class name.
    @MainActor @_optimize(size)
    static func resolve(named: String?, appWindow: UIWindow?, names: PresentedScreenNames? = nil) -> String? {
        guard let named, !named.isEmpty else { return fallback(appWindow: appWindow) }
        let names = names ?? .shared
        guard let root = appRoot(appWindow) else { return named }
        if let presented = topPresentedScreen(from: root) {
            if let own = names.name(for: presented) { return own }
            // A name given before this sheet was up (or never seen here) is the screen's under it:
            // the sheet's own key is its top view controller's (an alert or a search controller over
            // it left out): its content's when that can be told (`key(of:)`), else its class name.
            return key(of: topViewController(from: presented, followsPresented: false))
        }
        // Nothing presented: a name a sheet gave (now gone) gives way to the one given without one.
        if names.isLatest(named), names.latestWasForSheet {
            if let base = names.base, !base.isEmpty { return base }
            return fallback(appWindow: appWindow)
        }
        return named
    }

    /// The name of the screen under the presented sheet on top, when one is up and `named` isn't
    /// its own (nil: no sheet up, or the sheet named itself): what `excludedScreens` must still
    /// match, so a sheet over an excluded screen stays excluded.
    @MainActor @_optimize(size)
    static func nameUnderSheet(named: String?, appWindow: UIWindow?, names: PresentedScreenNames? = nil) -> String? {
        guard let named, !named.isEmpty else { return nil }
        let names = names ?? .shared
        guard let root = appRoot(appWindow), let presented = topPresentedScreen(from: root),
              names.name(for: presented) == nil else { return nil }
        // The nearest sheet under it with a name of its own (stacked sheets), else the base.
        var under = presented.presentingViewController
        for _ in 0..<maxDepth {
            guard let current = under else { break }
            if let own = names.name(for: current) { return own }
            under = current.presentingViewController
        }
        if names.isLatest(named), names.latestWasForSheet { return names.base }
        return named
    }

    /// Records a name just given to `Pintiv.screen` for the sheet on top now (or for no sheet).
    /// `fromNavigation`: a wrapper's navigation name (`PresentedScreenNames.recordFromNavigation`).
    @MainActor @_optimize(size)
    static func named(_ name: String?, fromNavigation: Bool = false, names: PresentedScreenNames? = nil,
                      appWindow: UIWindow? = nil) {
        let names = names ?? .shared
        let window = appWindow ?? defaultAppWindow()
        let presented = appRoot(window).flatMap(topPresentedScreen(from:))
        guard fromNavigation else {
            names.record(name, for: presented)
            return
        }
        names.recordFromNavigation(name, for: presented) {
            appRoot(appWindow ?? defaultAppWindow()).flatMap(topPresentedScreen(from:))
        }
    }

    /// The root of an app window (nil: none, one of pintiv's, excluded, or no root or pintiv's).
    @MainActor @_optimize(size)
    static func appRoot(_ appWindow: UIWindow?) -> UIViewController? {
        guard let window = appWindow, !(window is PintivOverlayWindow), !(window is PintivPassThroughWindow),
              !window.pintivExcludedFromCapture,
              let root = window.rootViewController, !isPintiv(root) else { return nil }
        return root
    }

    /// The app's window, for recording a name: the key window of the app's scene, else its
    /// frontmost visible one with a root view controller; never pintiv's.
    @MainActor @_optimize(size)
    static func defaultAppWindow() -> UIWindow? {
        guard let scene = PintivCapture.preferredScene() else { return nil }
        let windows = scene.windows.filter { window in
            !(window is PintivOverlayWindow) && !(window is PintivPassThroughWindow) && !window.isHidden &&
                !window.pintivExcludedFromCapture && window.rootViewController != nil
        }
        return windows.first(where: \.isKeyWindow) ?? windows.last(where: { $0.windowLevel == .normal }) ?? windows.last
    }

    /// The deepest presented view controller that is a screen of its own: not pintiv's, not on its
    /// way out, not an alert or a search controller (they belong to the screen under them). Nil:
    /// none is up.
    @MainActor @_optimize(size)
    static func topPresentedScreen(from root: UIViewController) -> UIViewController? {
        var current = root
        var found: UIViewController?
        for _ in 0..<maxDepth {
            if let presented = current.presentedViewController, !presented.isBeingDismissed, !isPintiv(presented) {
                if isOwnScreen(presented) { found = presented }
                current = presented
            } else if let navigation = current as? UINavigationController, let top = navigation.topViewController {
                current = top
            } else if let tabs = current as? UITabBarController, let selected = tabs.selectedViewController {
                current = selected
            } else {
                break
            }
        }
        return found
    }

    /// A presented view controller that is a screen of its own (alerts and search aren't).
    static func isOwnScreen(_ controller: UIViewController) -> Bool {
        !(controller is UIAlertController) && !(controller is UISearchController)
    }

    /// The class name of the view controller on top of the app's window, without its module, cut
    /// to 100 characters as `Pintiv.screen` cuts names. Nil: no window, one of pintiv's, or no root.
    @MainActor
    static func fallback(appWindow: UIWindow?) -> String? {
        guard let window = appWindow, !(window is PintivOverlayWindow), !(window is PintivPassThroughWindow),
              !window.pintivExcludedFromCapture,
              let root = window.rootViewController, !isPintiv(root) else { return nil }
        let top = topViewController(from: root)
        // Only a presented sheet is keyed by its content; any other screen keeps its class name.
        guard topPresentedScreen(from: root) != nil else {
            hintIfHostingName(top)
            let name = className(of: top)
            return name.isEmpty ? nil : PintivLimits.clampedScreenName(name)
        }
        return key(of: top)
    }

    #if DEBUG
    /// Debug builds: the hint about unnamed SwiftUI screens was logged in this launch.
    static var loggedHostingHint = false
    /// How many times the hint was logged (tests read it).
    static var hostingHintCount = 0
    #endif

    /// Debug builds, once per launch: the screen's name is falling back to a SwiftUI hosting
    /// controller's class name, which every SwiftUI screen shares, so the app is told to name its
    /// screens. Release builds: nothing.
    @MainActor
    static func hintIfHostingName(_ controller: UIViewController) {
        #if DEBUG
        guard !loggedHostingHint, StuckSignalsCoordinator.isHosting(controller) else { return }
        loggedHostingHint = true
        hostingHintCount += 1
        PintivUILog.debug("this screen has no name, so its SwiftUI hosting controller's class name stands in, one name for every SwiftUI screen (pins, excluded screens and App Review can't tell them apart). Name each screen: set Pintiv.screen when it appears.")
        #endif
    }

    /// A presented sheet's key when no name was given: its content's (`SheetContentKey`: a SwiftUI
    /// sheet's content view type, a React Native `Modal`'s content identifier) in place of what its
    /// class name leaves generic, else its class name; cut to 100 characters. Nil: no name at all.
    @MainActor @_optimize(size)
    static func key(of controller: UIViewController) -> String? {
        let name = SheetContentKey.key(of: controller) ?? className(of: controller)
        return name.isEmpty ? nil : PintivLimits.clampedScreenName(name)
    }

    /// The key an unnamed sheet's pins were kept under before sheets were keyed by their content
    /// (the class name alone, which every unnamed SwiftUI sheet, or every unnamed React Native
    /// `Modal`, shared). Nil when the screen on show isn't such a sheet, or it has a name of its own:
    /// there's no older key to look under then.
    @MainActor @_optimize(size)
    static func sharedClassKey(named: String?, appWindow: UIWindow?, names: PresentedScreenNames? = nil) -> String? {
        guard let root = appRoot(appWindow) else { return nil }
        let names = names ?? .shared
        let hasName = !(named?.isEmpty ?? true)
        let top: UIViewController
        if let presented = topPresentedScreen(from: root) {
            if hasName, names.name(for: presented) != nil { return nil }
            top = hasName ? topViewController(from: presented, followsPresented: false) : topViewController(from: root)
        } else {
            // Nothing presented: the screen keeps its class name, as before.
            return nil
        }
        guard SheetContentKey.key(of: top) != nil else { return nil }
        let name = className(of: top)
        return name.isEmpty ? nil : PintivLimits.clampedScreenName(name)
    }

    /// The view of the presented sheet on top (nil: none is up): pin mode places pins in it alone.
    @MainActor @_optimize(size)
    static func topSheetView(appWindow: UIWindow?) -> UIView? {
        guard let root = appRoot(appWindow), let presented = topPresentedScreen(from: root),
              let view = presented.viewIfLoaded, view.window === appWindow else { return nil }
        return view
    }

    /// The view controller showing on top: presented ones (not pintiv's, not on their way out),
    /// a navigation controller's top, a tab bar controller's selected one, followed down.
    /// `followsPresented` false: presented ones are left out (the view controller on top inside one).
    @MainActor
    static func topViewController(from root: UIViewController, followsPresented: Bool = true) -> UIViewController {
        var current = root
        for _ in 0..<maxDepth {
            if followsPresented, let presented = current.presentedViewController, !presented.isBeingDismissed,
               !isPintiv(presented) {
                current = presented
            } else if let navigation = current as? UINavigationController, let top = navigation.topViewController {
                current = top
            } else if let tabs = current as? UITabBarController, let selected = tabs.selectedViewController {
                current = selected
            } else {
                break
            }
        }
        return current
    }

    /// The type's name alone: `CheckoutViewController`, not `MyApp.CheckoutViewController`.
    static func className(of controller: UIViewController) -> String {
        String(describing: type(of: controller))
    }

    /// pintiv's own view controllers (its module's types, or hosting its views).
    static func isPintiv(_ controller: UIViewController) -> Bool {
        let name = String(reflecting: type(of: controller))
        return name.hasPrefix(ownModule + ".") || name.contains("<" + ownModule + ".")
    }

    /// This module's name, as Swift reflects it.
    private static let ownModule: String = {
        let full = String(reflecting: ScreenName.self)
        return full.split(separator: ".").first.map(String.init) ?? full
    }()
}

/// Which sheet each `Pintiv.screen` name was given for: the name given while a
/// presented sheet was on top is that sheet's; one given with none up is the screen's under every
/// sheet (`base`). Sheets are held weakly; at most `maxSheets` are remembered (the oldest dropped
/// first). Main thread only.
///
/// A wrapper SDK's navigation names (React Native's `usePintivScreenTracking`) can reach the SDK
/// just before the native modal their route presents is up: such a name (`recordFromNavigation`)
/// is looked at again `navigationGrace` seconds later and, still the latest, is moved to a sheet
/// that came up in between and has no name of its own.
@MainActor
final class PresentedScreenNames {
    static let shared = PresentedScreenNames()

    /// The most sheets remembered.
    static let maxSheets = 16
    /// How long after a navigation name a sheet that comes up takes it.
    static let navigationGrace: TimeInterval = 0.6

    private struct Entry {
        weak var sheet: UIViewController?
        let name: String
    }

    private var entries: [Entry] = []
    /// The last name given with no sheet up (nil: none, or cleared).
    private(set) var base: String?
    /// The last name given, and whether a sheet was up for it.
    private(set) var latest: String?
    private(set) var latestWasForSheet = false
    /// Bumped by every name, so a navigation name's second look sees it was replaced.
    private var generation = 0

    /// Runs `body` after `delay` seconds on the main queue (a seam for tests).
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { body() } }
    }

    /// The name given while `sheet` was on top (nil: none, or it was cleared there).
    @_optimize(size)
    func name(for sheet: UIViewController) -> String? {
        entries.first { $0.sheet === sheet }?.name
    }

    /// Whether `name` is the last name recorded.
    @_optimize(size)
    func isLatest(_ name: String?) -> Bool { latest == name }

    /// `name` was given with `sheet` on top (nil: no sheet up). A nil or empty name clears the
    /// sheet's (or the base) name.
    @_optimize(size)
    func record(_ name: String?, for sheet: UIViewController?) {
        generation &+= 1
        let name = (name?.isEmpty ?? true) ? nil : name
        latest = name
        latestWasForSheet = sheet != nil
        guard let sheet else {
            base = name
            return
        }
        entries.removeAll { $0.sheet == nil || $0.sheet === sheet }
        if let name {
            entries.append(Entry(sheet: sheet, name: name))
            if entries.count > Self.maxSheets { entries.removeFirst(entries.count - Self.maxSheets) }
        }
    }

    /// A wrapper's navigation name: recorded at once for the sheet on top now (`sheet`), as `record`
    /// does, then looked at again after `navigationGrace` seconds, when the native modal its route
    /// presents or dismisses has had time to come up or start going: a navigation name is the name
    /// of whatever is on top once the navigation settled. Then, when no other name came since and
    /// `current()` gives another top sheet (or none), the first record is undone (the sheet's
    /// earlier name, or none, put back) and the name is recorded for the one on top now. A sheet
    /// that came up with none up before takes the name only when navigation presented it
    /// (`isNavigationModal`), and the base goes back to what it was.
    @_optimize(size)
    func recordFromNavigation(_ name: String?, for sheet: UIViewController?,
                              current: @escaping @MainActor () -> UIViewController?) {
        let previous = sheet.flatMap { self.name(for: $0) }
        let previousBase = base
        record(name, for: sheet)
        let given = generation
        weak let before = sheet
        let hadSheet = sheet != nil
        // A name given while a sheet navigation didn't present was on top (a React Native `Modal`
        // naming itself once it's on show) is that sheet's, whatever comes up or goes next.
        let hadOtherSheet = sheet.map { !Self.isNavigationModal($0) } ?? false
        after(Self.navigationGrace) { [weak self] in
            guard let self, self.generation == given, !hadOtherSheet else { return }
            let now = current()
            if hadSheet {
                // Still the same sheet on top: kept.
                if let before, let now, before === now { return }
            } else if now == nil {
                return
            }
            // A sheet that came up is the route's only when navigation presented it (a native-stack
            // modal); any other (a React Native `Modal`, a native sheet) takes no name of the route's.
            if let now, !Self.isNavigationModal(now) { return }
            if let before { self.restore(previous, for: before) }
            // The route's modal came up: the screen under it keeps the name it had.
            if !hadSheet { self.base = previousBase }
            self.record(name, for: now)
        }
    }

    /// The view controller class name prefixes of modals a wrapper's navigation presents for a
    /// route: react-native-screens' (`RNSScreen`, `RNSNavigationController`), which React
    /// Navigation's native stack and Expo Router use.
    static let navigationModalPrefixes = ["RNS"]

    /// Whether `controller` is a modal a navigation library presented for a route.
    static func isNavigationModal(_ controller: UIViewController) -> Bool {
        let name = String(describing: type(of: controller))
        return navigationModalPrefixes.contains { name.hasPrefix($0) }
    }

    /// Puts `name` back as `sheet`'s (nil: it has none), leaving the latest name as it is.
    @_optimize(size)
    private func restore(_ name: String?, for sheet: UIViewController) {
        entries.removeAll { $0.sheet == nil || $0.sheet === sheet }
        if let name { entries.append(Entry(sheet: sheet, name: name)) }
    }
}
