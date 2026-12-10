import Foundation

/// `GET /v1/sdk/config`'s `buttons` (`SdkButtons` in the API's contract): what each Send feedback
/// button does, set per project in pintiv's dashboard (Settings › General › Send feedback buttons).
/// The app's code only names a button (`Pintiv.feedback(from:placement:)`); the SDK resolves it
/// here, locally, every field on its own (`resolve`).
///
/// Read leniently, as the contract asks: `buttons` that isn't an object, or whose `default` isn't
/// a valid `{where, askFirst}`, or whose `placements` isn't an object, is not valid, and the SDK
/// uses `entry` instead (an older server sends no `buttons` at all). A placement whose name the
/// server would refuse is skipped; a placement field whose value this SDK doesn't know follows
/// the default, and the rest is kept. `boardUrl` that isn't a link the SDK may open counts as
/// none.
package struct ButtonsConfig: Sendable, Equatable {
    /// `ButtonWhere`: where a Send feedback button is.
    package enum Where: String, Sendable, Equatable, CaseIterable {
        /// On the screens people comment on: the pin drops on the screen they're on, at once.
        case here
        /// In a menu, tab bar or settings: pintiv's pin follows them to the screen they want,
        /// and they tap it there.
        case out
    }

    /// `ButtonSettings`: what a button does, every field set.
    package struct Settings: Sendable, Equatable {
        package var `where`: Where
        /// Show the short menu first (the chooser: its capture option, then the ideas board).
        package var askFirst: Bool

        package init(where: Where, askFirst: Bool) {
            self.where = `where`
            self.askFirst = askFirst
        }
    }

    /// `SdkButtonOverride`: a placement's own settings; a field left out (or one this SDK can't
    /// read) follows the default.
    package struct Override: Sendable, Equatable {
        package var `where`: Where?
        package var askFirst: Bool?

        package init(where: Where? = nil, askFirst: Bool? = nil) {
            self.where = `where`
            self.askFirst = askFirst
        }
    }

    /// Where an open comes from: an app's Send feedback button (named or not), or pintiv's own
    /// floating button or shake.
    package enum Source: Sendable, Equatable {
        /// `Pintiv.feedback(from:placement:)` (and `open()`, its no-name form). `placement`: a
        /// valid name (see `ButtonPlacement.validName`), or nil.
        case button(placement: String?)
        /// pintiv's floating button.
        case floatingButton
        /// Shaking the device.
        case shake
    }

    /// The floating button and shake: always the screen the person is on, never asking first,
    /// whatever `default` and `placements` say (the contract's `SdkButtons`).
    package static let pintivOwn = Settings(where: .here, askFirst: false)

    package var `default`: Settings
    /// Each named button's own settings, by name. At most `maxPlacements`.
    package var placements: [String: Override]
    /// The ideas board link Ask first offers ("Open your ideas board"); nil when none.
    package var boardURL: URL?

    /// The contract's `maxProperties` for `placements`.
    package static let maxPlacements = 50
    /// The most placement keys looked at, valid or not, so a huge object costs little.
    static let maxPlacementsScanned = 200

    package init(default: Settings, placements: [String: Override] = [:], boardURL: URL? = nil) {
        self.default = `default`
        self.placements = placements
        self.boardURL = boardURL
    }

    /// What a button from `source` does: for a named button with its own entry, that entry's
    /// fields, each one it leaves out following `default`; for any other button, `default`; for
    /// the floating button and shake, always `pintivOwn`.
    package func resolve(_ source: Source) -> Settings {
        switch source {
        case .floatingButton, .shake:
            return ButtonsConfig.pintivOwn
        case .button(let placement):
            guard let placement, let own = placements[placement] else { return self.default }
            return Settings(where: own.where ?? self.default.where, askFirst: own.askFirst ?? self.default.askFirst)
        }
    }

    /// Reads the config's `buttons` value (any JSON value, or nil when absent). Nil when it is
    /// absent or not valid: the SDK then uses `entry`.
    package static func parse(_ value: Any?) -> ButtonsConfig? {
        guard let object = value as? [String: Any],
              let defaultObject = object["default"] as? [String: Any],
              let whereName = defaultObject["where"] as? String, let defaultWhere = Where(rawValue: whereName),
              let askFirst = PinsJSON.bool(defaultObject["askFirst"]),
              let placementsObject = object["placements"] as? [String: Any] else { return nil }
        var placements: [String: Override] = [:]
        // In sorted order, so which ones are kept past the cap never depends on the dictionary's.
        for name in placementsObject.keys.sorted().prefix(maxPlacementsScanned) {
            guard placements.count < maxPlacements else { break }
            guard ButtonPlacement.validName(name) != nil,
                  let entry = placementsObject[name] as? [String: Any] else { continue }
            let own = Override(where: (entry["where"] as? String).flatMap(Where.init(rawValue:)),
                               askFirst: PinsJSON.bool(entry["askFirst"]))
            // Nothing this SDK can read: it follows the default entirely, as with no entry.
            guard own.where != nil || own.askFirst != nil else { continue }
            placements[name] = own
        }
        let boardURL = (object["boardUrl"] as? String).flatMap(EntryConfig.validLink)
        return ButtonsConfig(default: Settings(where: defaultWhere, askFirst: askFirst),
                             placements: placements, boardURL: boardURL)
    }
}

/// A Send feedback button's name (its placement), as the app's code gives it, and the headers an
/// open from a named button adds to its config request.
package enum ButtonPlacement {
    /// `ButtonPlacementName`: 1 to 40 of letters, digits, `_`, `-` and `.`.
    package static let maxNameLength = 40
    /// `X-Pintiv-Screen`'s limits: 200 characters (Unicode code points, as the server counts)
    /// decoded, and 2,400 as sent.
    package static let maxScreenLength = 200
    package static let maxScreenHeaderLength = 2400

    package static let placementHeader = "X-Pintiv-Placement"
    package static let screenHeader = "X-Pintiv-Screen"

    /// `name` when the server would take it (`^[A-Za-z0-9_.-]{1,40}$`, ASCII only); nil otherwise.
    /// An invalid name is never sent: its button follows the default.
    package static func validName(_ name: String?) -> String? {
        guard let name else { return nil }
        let scalars = name.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxNameLength,
              scalars.allSatisfy({ scalar in
                  ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                      || scalar == "_" || scalar == "-" || scalar == "."
              }) else { return nil }
        return name
    }

    /// `X-Pintiv-Screen`'s value for `screen` (the app's `setScreen` name): percent-encoded as
    /// UTF-8, as `encodeURIComponent` does. Nil when there is no screen, or one the server would
    /// ignore (empty, over 200 code points or 2,400 characters encoded, or with a control, bidi or
    /// zero-width character).
    package static func screenHeaderValue(_ screen: String?) -> String? {
        guard let screen, !screen.isEmpty, screen.unicodeScalars.count <= maxScreenLength,
              !screen.unicodeScalars.contains(where: isRefused),
              let encoded = screen.addingPercentEncoding(withAllowedCharacters: uriComponentAllowed),
              encoded.utf8.count <= maxScreenHeaderLength else { return nil }
        return encoded
    }

    /// The characters `encodeURIComponent` leaves as they are: `A–Z a–z 0–9 - _ . ! ~ * ' ( )`.
    static let uriComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    /// Control characters and the bidi and zero-width format characters the server refuses.
    static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value < 0x20 || (0x7F...0x9F).contains(value) || (0x200B...0x200F).contains(value)
            || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) || value == 0xFEFF
    }
}

/// The placement an open's config request names (`X-Pintiv-Placement`, and `X-Pintiv-Screen`
/// with it). Only ever made from a valid name.
package struct ConfigPlacement: Sendable, Equatable {
    package let name: String
    /// Already encoded for the header; nil: no screen sent.
    package let screenHeader: String?

    /// Nil for a name the server would refuse (never sent).
    package init?(name: String?, screen: String?) {
        guard let name = ButtonPlacement.validName(name) else { return nil }
        self.name = name
        screenHeader = ButtonPlacement.screenHeaderValue(screen)
    }

    package var headers: [String: String] {
        var headers = [ButtonPlacement.placementHeader: name]
        if let screenHeader { headers[ButtonPlacement.screenHeader] = screenHeader }
        return headers
    }
}
