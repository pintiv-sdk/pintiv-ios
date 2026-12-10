import FeedbackNetwork
import UIKit

// pintiv's UI follows the project's Branding settings (the config's `branding`), read when
// feedback opens. `branding.theme` forces pintiv's own windows light or dark (never the app's);
// each theme's accent color replaces pintiv's blue in that style. Text on the accent is white or
// near-black, whichever reads better (WCAG contrast), and the accent drawn as text is moved toward
// white or black, as little as needed, until it reads at 4.5:1. Pure math, unit-tested; done once
// an open, on the main thread, in well under a millisecond.

enum PintivBranding {
    typealias RGB = StatusChipContrast.RGB

    /// The dark text on a light accent: the dashboard's Branding preview uses the same.
    static let nearBlack: UInt32 = 0x0A1A1A
    /// How strongly the accent tints `primaryContainer` over `surface`, light and dark (pintiv's
    /// own containers are close to these over its blue).
    static let containerAlphaLight: CGFloat = 0.12
    static let containerAlphaDark: CGFloat = 0.32

    static let lightTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .light),
                                                            UITraitCollection(userInterfaceLevel: .base)])
    static let darkTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                           UITraitCollection(userInterfaceLevel: .base)])
    static let darkElevatedTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                                   UITraitCollection(userInterfaceLevel: .elevated)])
    static let lightElevatedTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .light),
                                                                    UITraitCollection(userInterfaceLevel: .elevated)])

    /// The style pintiv's windows take for `theme`.
    static func interfaceStyle(_ theme: BrandingTheme) -> UIUserInterfaceStyle {
        switch theme {
        case .light: return .light
        case .dark: return .dark
        case .auto: return .unspecified
        }
    }

    /// White or near-black, whichever has the higher WCAG contrast on `accent` (white on a tie).
    static func onAccent(_ accent: RGB) -> RGB {
        let dark = RGB(PintivTheme.rgb(nearBlack), traits: lightTraits)
        return StatusChipContrast.contrast(.white, accent) >= StatusChipContrast.contrast(dark, accent) ? .white : dark
    }

    /// The app's theme (`Pintiv.setTheme`, or pintiv's defaults) with `branding` applied: the style
    /// to force, and, for each theme that has an accent color, the accent and the colors that go
    /// with it. A theme without one keeps the app's colors (pintiv's blue by default).
    static func apply(_ branding: BrandingConfig, to host: PintivTheme) -> PintivTheme {
        var theme = host
        theme.interfaceStyle = interfaceStyle(branding.theme)
        let lightAccent = BrandingConfig.rgb(branding.accentColor)
        let darkAccent = BrandingConfig.rgb(branding.accentColorDark)
        guard lightAccent != nil || darkAccent != nil else { return theme }
        let light = Tones(accent: lightAccent, host: host, traits: lightTraits, elevated: lightElevatedTraits,
                          containerAlpha: containerAlphaLight)
        let dark = Tones(accent: darkAccent, host: host, traits: darkTraits, elevated: darkElevatedTraits,
                         containerAlpha: containerAlphaDark)
        theme.primary = pair(light.primary, dark.primary)
        theme.onPrimary = pair(light.onPrimary, dark.onPrimary)
        theme.primaryContainer = pair(light.container, dark.container)
        theme.onPrimaryContainer = pair(light.onContainer, dark.onContainer)
        theme.accentOnSurface = pair(light.onSurface, dark.onSurface)
        theme.brandOnSurface = pair(light.brandText, dark.brandText)
        theme.selectedIconOnAccent = pair(light.selectedIcon, dark.selectedIcon)
        theme.accentOnInverse = pair(light.onInverse, dark.onInverse)
        theme.accentOnWhite = pair(light.onWhite, dark.onWhite)
        return theme
    }

    /// The current open's theme: the app's, with the cached config's branding; before any config
    /// in this launch, the branding kept from the last one (none without either). Reads memory
    /// and the SDK's defaults only.
    @MainActor static func current() -> PintivTheme {
        let host = PintivStore.shared.read(\.theme)
        guard let features = FeedbackSession.shared.servicesProvider().features else { return host }
        return apply(features.keptBranding() ?? features.featuresSetup().branding, to: host)
    }

    /// One style's colors: the app's own where the style has no accent.
    struct Tones {
        let primary: UIColor
        let onPrimary: UIColor
        let container: UIColor
        let onContainer: UIColor
        /// The accent as text on surface (`accentText`).
        let onSurface: UIColor
        /// `brandText`: the same with Branding; pintiv's readable tone in dark without.
        let brandText: UIColor
        /// The drawing tools' icon on the selected accent; clear (keep the icon's own colors)
        /// in a style without an accent.
        let selectedIcon: UIColor
        let onInverse: UIColor
        let onWhite: UIColor

        init(accent: UInt32?, host: PintivTheme, traits: UITraitCollection, elevated: UITraitCollection,
             containerAlpha: CGFloat) {
            guard let accent else {
                primary = host.primary.resolvedColor(with: traits)
                onPrimary = host.onPrimary.resolvedColor(with: traits)
                container = host.primaryContainer.resolvedColor(with: traits)
                onContainer = host.onPrimaryContainer.resolvedColor(with: traits)
                // As without Branding: `accentText` is the accent itself; `brandText` is the accent
                // in light and the readable tone in dark.
                onSurface = host.primary.resolvedColor(with: traits)
                brandText = (traits.userInterfaceStyle == .dark ? host.onPrimaryContainer : host.primary)
                    .resolvedColor(with: traits)
                selectedIcon = .clear
                onInverse = PintivTheme.dynamic(light: 0xBCBFFF, dark: 0x2504FD).resolvedColor(with: traits)
                onWhite = host.primary.resolvedColor(with: traits)
                return
            }
            let color = RGB(PintivTheme.rgb(accent), traits: traits)
            let surfaces = [RGB(host.surface, traits: traits), RGB(host.surface, traits: elevated)]
            let containerRGB = StatusChipContrast.blend(color, alpha: containerAlpha, over: surfaces[0])
            primary = color.uiColor
            onPrimary = PintivBranding.onAccent(color).uiColor
            container = containerRGB.uiColor
            onContainer = StatusChipContrast.readable(color, on: [containerRGB]).uiColor
            onSurface = StatusChipContrast.readable(color, on: surfaces + [containerRGB]).uiColor
            brandText = onSurface
            selectedIcon = onPrimary
            onInverse = StatusChipContrast.readable(color, on: [RGB(host.inverseSurface, traits: traits)]).uiColor
            onWhite = StatusChipContrast.readable(color, on: [.white]).uiColor
        }
    }

    /// A color that is `light` in light mode and `dark` in dark mode.
    static func pair(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }
}

extension UIWindow {
    /// pintiv's own windows take the branding's style (`.unspecified` follows the app, as
    /// before) and its accent as their tint (system alerts, menus and text cursors in them). The
    /// root view controller gets the style too, so a host that styles every window can't undo it.
    /// Never called on the app's windows.
    func applyPintivAppearance(_ theme: PintivTheme) {
        let style = theme.interfaceStyle
        // "Match the app" leaves the window's style alone (whatever the app set on it stays), except
        // to undo a style Branding forced earlier (the reused floating button and outbox windows).
        let wasForced: Bool
        if let window = self as? PintivOverlayWindow {
            wasForced = window.pintivForcedStyle != .unspecified
            if style != .unspecified || wasForced { window.pintivForcedStyle = style }
        } else if let window = self as? PintivPassThroughWindow {
            wasForced = window.pintivForcedStyle != .unspecified
            if style != .unspecified || wasForced { window.pintivForcedStyle = style }
        } else {
            wasForced = false
            if style != .unspecified { overrideUserInterfaceStyle = style }
        }
        if style != .unspecified || wasForced { rootViewController?.overrideUserInterfaceStyle = style }
        // The tint colors system text (alert buttons, menus): the accent made readable.
        tintColor = theme.accentText
    }
}
