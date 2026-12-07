import Foundation

/// What `Pintiv.open()` does first, from `GET /v1/sdk/config`'s `entry`: go straight to capture
/// (today's behavior, and the fallback for anything missing or malformed), or show the chooser
/// with the server's options. Read tolerantly, as the task's contract asks: an option that fails
/// validation, or has a kind or icon this SDK doesn't know, is skipped; at most 4 are kept; text
/// past the spec's lengths is cut; with nothing valid left, the mode is `capture`. (This is more
/// forgiving than the spec's "not valid → capture" for a whole entry, on purpose.)
package struct EntryConfig: Sendable, Equatable {
    package enum Mode: String, Sendable, Equatable {
        case capture
        case choose
    }

    /// Where a capture option takes the person.
    package enum CaptureBehavior: String, Sendable, Equatable {
        /// Close the chooser, show pintiv's pin over the app, and capture the screen on show when
        /// the person taps it.
        case pickScreen = "pick_screen"
        /// Capture the current screen at once.
        case thisScreen = "this_screen"
    }

    /// The link icons this SDK shows, each with its own default text. The spec
    /// (`SdkEntryLinkOption.icon`) also lists `link` and `support`; this SDK skips an option with
    /// either for now, as the spec allows for an icon an SDK doesn't know (the server sends only
    /// `ideas` today).
    package enum LinkIcon: String, Sendable, Equatable {
        case ideas
    }

    package enum OptionKind: Sendable, Equatable {
        case capture(CaptureBehavior)
        /// A validated `https` URL (see `EntryConfig.validLink`).
        case link(URL, icon: LinkIcon)
    }

    package struct Option: Sendable, Equatable {
        package var kind: OptionKind
        /// The server's text, replacing the default when sent (trimmed, never empty).
        package var title: String?
        package var subtitle: String?

        package init(kind: OptionKind, title: String? = nil, subtitle: String? = nil) {
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
        }
    }

    package var mode: Mode
    /// The options in the server's order; empty in `capture` mode, 1 to `maxOptions` in `choose`.
    package var options: [Option]
    package var title: String?
    package var subtitle: String?

    /// Today's behavior: `open()` goes straight to capture on the current screen.
    package static let capture = EntryConfig(mode: .capture, options: [])

    package static let maxOptions = 4
    /// The longest link kept, in characters (bytes: links are ASCII), inclusive.
    package static let maxLinkLength = 2048
    /// The spec's limits (`SdkEntry`, `SdkEntryCaptureOption`, `SdkEntryLinkOption`).
    package static let maxTitleLength = 120
    package static let maxSubtitleLength = 240
    /// The most array items looked at, valid or not, so a huge array costs nothing.
    static let maxOptionsScanned = 50

    package init(mode: Mode, options: [Option], title: String? = nil, subtitle: String? = nil) {
        self.mode = mode
        self.options = options
        self.title = title
        self.subtitle = subtitle
    }

    /// Reads the config's `entry` value (any JSON value, or nil when absent). Never fails: anything
    /// it can't use falls back to `capture`.
    package static func parse(_ value: Any?) -> EntryConfig {
        guard let object = value as? [String: Any],
              let modeName = object["mode"] as? String,
              let mode = Mode(rawValue: modeName), mode == .choose,
              let items = object["options"] as? [Any] else { return .capture }
        var options: [Option] = []
        for item in items.prefix(maxOptionsScanned) {
            guard options.count < maxOptions else { break }
            if let option = parseOption(item) { options.append(option) }
        }
        guard !options.isEmpty else { return .capture }
        return EntryConfig(mode: .choose, options: options,
                           title: text(object["title"], max: maxTitleLength),
                           subtitle: text(object["subtitle"], max: maxSubtitleLength))
    }

    static func parseOption(_ value: Any) -> Option? {
        guard let object = value as? [String: Any], let kind = object["kind"] as? String else { return nil }
        let optionKind: OptionKind
        switch kind {
        case "capture":
            guard let name = object["behavior"] as? String, let behavior = CaptureBehavior(rawValue: name) else {
                return nil
            }
            optionKind = .capture(behavior)
        case "link":
            guard let iconName = object["icon"] as? String, let icon = LinkIcon(rawValue: iconName),
                  let string = object["url"] as? String, let url = validLink(string) else { return nil }
            optionKind = .link(url, icon: icon)
        default:
            return nil
        }
        return Option(kind: optionKind, title: text(object["title"], max: maxTitleLength),
                      subtitle: text(object["subtitle"], max: maxSubtitleLength))
    }

    /// A link the SDK may open: `https`, with a host, at most 2,048 characters, with no user
    /// name or password, and printable ASCII only (no spaces or control characters). A non-ASCII
    /// host or path must come punycoded or percent-encoded, as URLs on the wire do: the server
    /// sends the board link encoded; an unencoded one is skipped. Nil for anything
    /// else. ASCII only also makes the answer the same on every iOS version (iOS 17 started to
    /// encode some characters URLComponents refused before) and makes characters bytes, so the
    /// length checked is the length opened.
    package static func validLink(_ string: String) -> URL? {
        guard string.utf8.count <= maxLinkLength,
              string.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
              let components = URLComponents(string: string),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url, url.scheme?.lowercased() == "https",
              url.absoluteString.utf8.count <= maxLinkLength else { return nil }
        return url
    }

    /// A server string, trimmed and cut to `max` characters; nil when absent, not a string or empty.
    static func text(_ value: Any?, max: Int) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(max))
    }
}
