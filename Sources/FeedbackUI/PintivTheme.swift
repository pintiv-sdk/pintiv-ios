import SwiftUI
import UIKit

/// The colors of pintiv's UI. The defaults come from the design's "pintiv SDK theme" variables
/// (light values from the design; the dark values keep the same roles readable in Dark Mode).
/// pintiv uses the system font, so text follows the app's Dynamic Type setting.
public struct PintivTheme: @unchecked Sendable {
    /// The brand color: the pin, the floating button, the main buttons and links.
    public var primary: UIColor
    /// Text and icons drawn on `primary`.
    public var onPrimary: UIColor
    /// The sheet and the overlay's buttons.
    public var surface: UIColor
    /// Text and icons drawn on `surface`.
    public var onSurface: UIColor
    /// How much the frozen screenshot is dimmed in feedback mode, from 0 (not at all) to 1 (black),
    /// when the project's settings give no tint (with one, a light pintiv tint shows instead).
    public var screenshotDim: CGFloat
    /// Tonal buttons, the selected chip and the success badge ("No screenshot", "Sending…").
    public var primaryContainer: UIColor
    /// Text and icons drawn on `primaryContainer`.
    public var onPrimaryContainer: UIColor
    /// Secondary text: hints, the footer, unselected chips.
    public var onSurfaceVariant: UIColor
    /// Text field borders.
    public var outline: UIColor
    /// Thin borders: chips, the thumbnail, outlined buttons, dividers.
    public var outlineVariant: UIColor
    /// Raised rows on the sheet ("Get updates on this").
    public var surfaceContainer: UIColor
    /// The hint pill in feedback mode ("Tap anywhere to leave feedback").
    public var inverseSurface: UIColor
    /// Text drawn on `inverseSurface`.
    public var onInverseSurface: UIColor
    /// The error banner's background.
    public var errorContainer: UIColor
    /// The error banner's text and icon.
    public var onErrorContainer: UIColor

    public init(primary: UIColor = PintivTheme.defaultPrimary,
                onPrimary: UIColor = .white,
                surface: UIColor = .systemBackground,
                onSurface: UIColor = PintivTheme.dynamic(light: 0x040838, dark: 0xE6E8F0),
                screenshotDim: CGFloat = 0.32,
                primaryContainer: UIColor = PintivTheme.dynamic(light: 0xEEEBFF, dark: 0x2A2370),
                onPrimaryContainer: UIColor = PintivTheme.dynamic(light: 0x1C00D6, dark: 0xD9D2FF),
                onSurfaceVariant: UIColor = PintivTheme.dynamic(light: 0x5A6079, dark: 0xB4B8CC),
                outline: UIColor = PintivTheme.dynamic(light: 0x8A8FA8, dark: 0x8A8FA8),
                outlineVariant: UIColor = PintivTheme.dynamic(light: 0xE6E8F0, dark: 0x3A3E52),
                surfaceContainer: UIColor = PintivTheme.dynamic(light: 0xF6F7FB, dark: 0x22242E),
                inverseSurface: UIColor = PintivTheme.dynamic(light: 0x070A2B, dark: 0xE6E8F0),
                onInverseSurface: UIColor = PintivTheme.dynamic(light: 0xF6F7FB, dark: 0x070A2B),
                errorContainer: UIColor = PintivTheme.dynamic(light: 0xF9DEDC, dark: 0x5C1A19),
                onErrorContainer: UIColor = PintivTheme.dynamic(light: 0x852221, dark: 0xF9DEDC)) {
        self.primary = primary
        self.onPrimary = onPrimary
        self.surface = surface
        self.onSurface = onSurface
        self.screenshotDim = screenshotDim
        self.primaryContainer = primaryContainer
        self.onPrimaryContainer = onPrimaryContainer
        self.onSurfaceVariant = onSurfaceVariant
        self.outline = outline
        self.outlineVariant = outlineVariant
        self.surfaceContainer = surfaceContainer
        self.inverseSurface = inverseSurface
        self.onInverseSurface = onInverseSurface
        self.errorContainer = errorContainer
        self.onErrorContainer = onErrorContainer
    }

    /// #2504FD.
    public static let defaultPrimary = UIColor(red: 0x25 / 255.0, green: 0x04 / 255.0, blue: 0xFD / 255.0, alpha: 1)

    /// The design's defaults.
    public static let `default` = PintivTheme()

    /// A color with a light and a dark value, as 0xRRGGBB.
    public static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        let lightColor = rgb(light)
        let darkColor = rgb(dark)
        return UIColor { traits in traits.userInterfaceStyle == .dark ? darkColor : lightColor }
    }

    static func rgb(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// pintiv blue as text on `surface` or `primaryContainer` (My feedback's summary line and
    /// Fixed chip): `primary` in light mode, `onPrimaryContainer` (readable on the dark surface)
    /// in dark mode.
    var brandText: UIColor {
        let primary = primary, readable = onPrimaryContainer
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? readable.resolvedColor(with: traits) : primary.resolvedColor(with: traits)
        }
    }

    /// `primary` as link text on `surface` ("Review" and "Remove" under the thumbnail): `primary`
    /// in light mode; in Dark Mode moved toward white as little as needed to read at 4.5:1.
    var readablePrimary: UIColor {
        let primary = primary
        let surface = surface
        return UIColor { traits in
            StatusChipContrast.linkColor(primary, surface: surface, style: traits.userInterfaceStyle)
        }
    }

    /// `screenshotDim`, kept within 0...0.8 so the screenshot always stays visible.
    var clampedDim: CGFloat {
        guard screenshotDim.isFinite else { return 0.32 }
        return min(0.8, max(0, screenshotDim))
    }
}
