import Foundation

/// How feedback mode draws the frozen screenshot, from `GET /v1/sdk/config`'s `display`: a light
/// pintiv tint (instead of the theme's dim) and a pintiv border around the screen. Display only:
/// neither is ever in the image that is sent. Read tolerantly. The server's defaults are tint 0.06
/// and border on; here a missing or invalid tint is nil (the theme's dim then applies, as the
/// task's fallback rule says) and a missing or invalid border is on.
package struct DisplayConfig: Sendable, Equatable {
    /// The tint's opacity over the screenshot, 0...0.5 (the spec's range); nil when the config gives
    /// none, or one outside it.
    package var tint: Double?
    /// Whether the pintiv border shows around the screen.
    package var border: Bool

    /// The server's default tint (what the debug stub sends).
    package static let defaultTint = 0.06
    /// The server's defaults.
    package static let `default` = DisplayConfig(tint: defaultTint, border: true)

    package init(tint: Double? = DisplayConfig.defaultTint, border: Bool = true) {
        self.tint = tint
        self.border = border
    }

    /// The most tint the spec allows (`SdkDisplay.tint`, 0 to 0.5): above it, the tint isn't valid.
    package static let maxTint = 0.5

    /// The SDK's own defaults, for a `display` that isn't valid: the theme's dim, and the border.
    package static let fallback = DisplayConfig(tint: nil, border: true)

    /// Reads the config's `display` value. Nil when it is absent or not an object (the theme's
    /// dim and the border, as without a config). An object that isn't valid by the spec
    /// (`SdkDisplay`: a number tint from 0 to 0.5 and a boolean border, both required) gives the
    /// SDK's own defaults as a whole (`fallback`): no field of an invalid object is used.
    package static func parse(_ value: Any?) -> DisplayConfig? {
        guard let object = value as? [String: Any] else { return nil }
        // JSONSerialization gives booleans as NSNumber too: a boolean is not a tint.
        guard let tintNumber = object["tint"] as? NSNumber, CFGetTypeID(tintNumber) != CFBooleanGetTypeID(),
              let borderNumber = object["border"] as? NSNumber, CFGetTypeID(borderNumber) == CFBooleanGetTypeID()
        else { return fallback }
        let tint = tintNumber.doubleValue
        guard tint.isFinite, tint >= 0, tint <= maxTint else { return fallback }
        return DisplayConfig(tint: tint, border: borderNumber.boolValue)
    }
}
