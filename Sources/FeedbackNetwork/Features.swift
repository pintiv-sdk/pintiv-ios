import Foundation

// The config's per-feature switches beyond pins (`features.drawing`, `features.similar`,
// `features.myFeedback`, `features.screenshotPrompt`, `features.shake`) and
// `branding.poweredBy`. Each feature level is `off`, `testers` or `everyone`, read the way
// `features.pins` is: an unknown or missing value is `off`.

/// A feature's level from the config. The same three values as `features.pins`.
package typealias FeatureLevel = PinsFeature

/// The levels of the drawing, similar, My feedback, screenshot prompt and shake features, from
/// `features` in `GET /v1/sdk/config`.
package struct FeatureLevels: Sendable, Equatable {
    /// `features.drawing`: the drawing tools in pin mode.
    package var drawing: FeatureLevel
    /// `features.similar`: similar feedback in the comment sheet.
    package var similar: FeatureLevel
    /// `features.myFeedback`: the chooser's "My feedback" option and sheet.
    package var myFeedback: FeatureLevel
    /// `features.screenshotPrompt`: the banner after a system screenshot.
    package var screenshotPrompt: FeatureLevel
    /// `features.shake`: shaking opens feedback.
    package var shake: FeatureLevel

    package static let allOff = FeatureLevels()

    package init(drawing: FeatureLevel = .off, similar: FeatureLevel = .off, myFeedback: FeatureLevel = .off,
                 screenshotPrompt: FeatureLevel = .off, shake: FeatureLevel = .off) {
        self.drawing = drawing
        self.similar = similar
        self.myFeedback = myFeedback
        self.screenshotPrompt = screenshotPrompt
        self.shake = shake
    }

    /// `features`: each key read on its own; an unknown or missing value (or no `features`) is `off`.
    package static func parse(_ features: Any?) -> FeatureLevels {
        guard let object = features as? [String: Any] else { return FeatureLevels() }
        func level(_ key: String) -> FeatureLevel {
            (object[key] as? String).flatMap(FeatureLevel.init(rawValue:)) ?? .off
        }
        return FeatureLevels(drawing: level("drawing"), similar: level("similar"), myFeedback: level("myFeedback"),
                             screenshotPrompt: level("screenshotPrompt"), shake: level("shake"))
    }
}

/// `branding.poweredBy`: true or absent shows the "Powered by pintiv" footer; only `false` hides it.
package enum PoweredByFlag {
    package static func parse(_ branding: Any?) -> Bool {
        guard let object = branding as? [String: Any], let value = object["poweredBy"] as? Bool else { return true }
        return value
    }
}

/// What those features need from the config and the identity, read when they are about to show.
package struct FeaturesSetup: Sendable, Equatable {
    package var levels: FeatureLevels
    /// `branding.poweredBy` (true when absent).
    package var poweredBy: Bool
    /// The config's `statuses` (for My feedback's and similar feedback's status names).
    package var statuses: [PinStatus]
    /// The identity token (`Pintiv.identify`) says `tester: true`.
    package var identityIsTester: Bool
    /// The config's `tour`; nil without a config (or with feedback off).
    package var tour: TourConfig?
    /// The cached config turned feedback off (`enabled: false`).
    package var remoteOff: Bool
    /// `branding`'s theme and accent colors (pintiv's own without a config).
    package var branding: BrandingConfig
    /// `screenshotHiding` (`ScreenshotHidingValue`): what capture hides; `standard` without a
    /// config.
    package var screenshotHiding: String
    /// The config's `sandboxSamples`: false without a config.
    package var sandboxSamples: Bool
    /// The config's `appName`: nil without a config or one.
    package var appName: String?

    package init(levels: FeatureLevels = .allOff, poweredBy: Bool = true, statuses: [PinStatus] = [],
                 identityIsTester: Bool = false, tour: TourConfig? = nil, remoteOff: Bool = false,
                 branding: BrandingConfig = .none, screenshotHiding: String = ScreenshotHidingValue.standard,
                 sandboxSamples: Bool = false, appName: String? = nil) {
        self.sandboxSamples = sandboxSamples
        self.appName = appName
        self.branding = branding
        self.screenshotHiding = ScreenshotHidingValue.parse(screenshotHiding)
        self.levels = levels
        self.poweredBy = poweredBy
        self.statuses = statuses
        self.identityIsTester = identityIsTester
        self.tour = tour
        self.remoteOff = remoteOff
    }
}
