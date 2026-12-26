import CryptoKit
import Foundation

// The config's `branding` as pintiv's UI uses it: the theme (light, dark, or follow the
// app) and the accent color of each theme. Set in the dashboard's Branding card; the SDK reads it
// from the config it fetches when feedback opens, so a change applies on the next open. The last
// one is kept between launches (`BrandingStore`), so the floating button is on brand from launch.

/// `branding.theme`: the style pintiv's own UI takes.
package enum BrandingTheme: String, Sendable, Equatable {
    /// pintiv's UI is light, whatever the app or the phone uses.
    case light
    /// pintiv's UI is dark, whatever the app or the phone uses.
    case dark
    /// pintiv's UI follows the app (as before Branding). Also what an absent or unknown value means.
    case auto
}

/// The config's `branding` colors and theme. Every field falls back on its own: an absent,
/// unknown or malformed value reads as `auto` or as no color (pintiv's own).
package struct BrandingConfig: Sendable, Equatable {
    package var theme: BrandingTheme
    /// `branding.accentColor`: the light theme's accent, `#RRGGBB`; nil for pintiv's.
    package var accentColor: String?
    /// `branding.accentColorDark`: the dark theme's accent, `#RRGGBB`; nil for pintiv's (it never
    /// falls back on `accentColor`: the spec gives each theme its own).
    package var accentColorDark: String?

    package static let none = BrandingConfig()

    package init(theme: BrandingTheme = .auto, accentColor: String? = nil, accentColorDark: String? = nil) {
        self.theme = theme
        self.accentColor = accentColor.flatMap(BrandingConfig.validColor)
        self.accentColorDark = accentColorDark.flatMap(BrandingConfig.validColor)
    }

    /// Reads `branding` leniently, field by field.
    package static func parse(_ branding: Any?) -> BrandingConfig {
        guard let object = branding as? [String: Any] else { return .none }
        let theme = (object["theme"] as? String).flatMap(BrandingTheme.init(rawValue:)) ?? .auto
        return BrandingConfig(theme: theme, accentColor: object["accentColor"] as? String,
                              accentColorDark: object["accentColorDark"] as? String)
    }

    /// The color when it matches the spec's `^#[0-9A-Fa-f]{6}$`, else nil.
    package static func validColor(_ value: String) -> String? {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 7, scalars[0] == "#" else { return nil }
        for scalar in scalars.dropFirst() {
            switch scalar {
            case "0"..."9", "a"..."f", "A"..."F": continue
            default: return nil
            }
        }
        return value
    }

    /// A valid `#RRGGBB` as 0xRRGGBB; nil for anything else.
    package static func rgb(_ value: String?) -> UInt32? {
        guard let value, let color = validColor(value) else { return nil }
        return UInt32(color.dropFirst(), radix: 16)
    }
}

/// The last fetched config's Branding (its theme and accent colors), kept in the SDK's own
/// defaults (beside the install ID) so pintiv's floating button is on brand from launch, before
/// feedback first opens in that launch. Project settings, never personal data. One entry at most,
/// for one project and API (its scope is kept as a SHA-256, never the project key itself): a config
/// fetched for another project or API replaces it, and a config without Branding colors or theme
/// removes it. `Pintiv.reset()` clears it. Each save and read is a lock and a few defaults values;
/// a save that changes nothing writes nothing.
package final class BrandingStore: @unchecked Sendable {
    static let defaultsKey = "dev.pintiv.branding"
    /// The longest value kept for any field (a SHA-256 in hex is 64; a color 7; a theme 5).
    static let maxFieldLength = 64

    private let lock = NSLock()
    private let defaults: UserDefaults
    /// The memory copy of the stored entry, once read (`loaded`): saves and reads use it.
    private var loaded = false
    private var entry: [String: String]?

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The Branding kept for `scope`; nil when none is kept, or the kept one is another
    /// project's or API's.
    package func branding(scope: String) -> BrandingConfig? {
        let id = BrandingStore.scopeID(scope)
        return lock.pintivLocked {
            guard let entry = loadedLocked(), entry["scope"] == id else { return nil }
            let theme = entry["theme"].flatMap(BrandingTheme.init(rawValue:)) ?? .auto
            return BrandingConfig(theme: theme, accentColor: entry["accentColor"], accentColorDark: entry["accentColorDark"])
        }
    }

    /// Keeps `branding` for `scope`, replacing whatever was kept. A Branding with no colors and
    /// the theme `auto` (pintiv's own look) keeps nothing.
    package func save(_ branding: BrandingConfig, scope: String) {
        var value: [String: String]?
        if branding != .none {
            var fields = ["scope": BrandingStore.scopeID(scope), "theme": branding.theme.rawValue]
            fields["accentColor"] = branding.accentColor
            fields["accentColorDark"] = branding.accentColorDark
            value = fields
        }
        let changed: Bool = lock.pintivLocked {
            guard loadedLocked() != value else { return false }
            entry = value
            return true
        }
        if changed { store() }
    }

    /// Forgets the kept Branding (`Pintiv.reset()`).
    package func clear() {
        forgetInMemory()
        store()
    }

    /// `clear()`'s memory part (callable under other locks): `store()` then removes the stored
    /// entry, once no lock is held.
    package func forgetInMemory() {
        lock.pintivLocked {
            loaded = true
            entry = nil
        }
    }

    /// Writes the memory copy to the defaults with no lock held (the defaults' change
    /// notifications run the app's code).
    package func store() {
        PintivSettingsWrite.settle({ lock.pintivLocked { entry } }, write: { value in
            if let value { defaults.set(value, forKey: BrandingStore.defaultsKey) } else {
                defaults.removeObject(forKey: BrandingStore.defaultsKey)
            }
        })
    }

    /// The stored entry (read from the defaults once), the lock held. Anything malformed reads as
    /// none.
    private func loadedLocked() -> [String: String]? {
        if loaded { return entry }
        loaded = true
        guard let stored = defaults.dictionary(forKey: BrandingStore.defaultsKey) else { return nil }
        var fields: [String: String] = [:]
        for name in ["scope", "theme", "accentColor", "accentColorDark"] {
            guard let text = stored[name] as? String, text.count <= BrandingStore.maxFieldLength else { continue }
            fields[name] = text
        }
        entry = fields["scope"] == nil ? nil : fields
        return entry
    }

    /// The scope as kept: its SHA-256 in lowercase hex.
    static func scopeID(_ scope: String) -> String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
