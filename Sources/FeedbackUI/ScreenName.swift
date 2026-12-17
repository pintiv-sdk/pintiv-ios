import FeedbackCore
import UIKit

/// The screen pins belong to, for pin mode: the name given to
/// `Pintiv.screen`, or else the class name of the view controller on top of the app's window
/// (as Android uses the activity's). Main thread; a few pointer reads, bounded.
enum ScreenName {
    /// The most view controllers followed down from the window's root.
    static let maxDepth = 32

    /// The `Pintiv.screen` name, or else the top view controller's class name (nil: neither).
    @MainActor
    static func current(appWindow: UIWindow?) -> String? {
        resolve(named: PintivStore.shared.read(\.screen), appWindow: appWindow)
    }

    /// `named` (the `Pintiv.screen` name) wins; nil or empty: the top view controller's class name.
    @MainActor
    static func resolve(named: String?, appWindow: UIWindow?) -> String? {
        if let named, !named.isEmpty { return named }
        return fallback(appWindow: appWindow)
    }

    /// The class name of the view controller on top of the app's window, without its module, cut
    /// to 100 characters as `Pintiv.screen` cuts names. Nil: no window, one of pintiv's, or no root.
    @MainActor
    static func fallback(appWindow: UIWindow?) -> String? {
        guard let window = appWindow, !(window is PintivOverlayWindow), !(window is PintivPassThroughWindow),
              !window.pintivExcludedFromCapture,
              let root = window.rootViewController, !isPintiv(root) else { return nil }
        let name = className(of: topViewController(from: root))
        return name.isEmpty ? nil : PintivLimits.clampedScreenName(name)
    }

    /// The view controller showing on top: presented ones (not pintiv's, not on their way out),
    /// a navigation controller's top, a tab bar controller's selected one, followed down.
    @MainActor
    static func topViewController(from root: UIViewController) -> UIViewController {
        var current = root
        for _ in 0..<maxDepth {
            if let presented = current.presentedViewController, !presented.isBeingDismissed, !isPintiv(presented) {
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
