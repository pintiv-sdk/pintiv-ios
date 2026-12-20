import FeedbackNetwork
import Foundation

// The thread's answers and trust: a fixed item's chip and update line, and
// reactions with any emoji (the long-press bar's quick six and the full picker). Pure and
// unit-tested; the views are in ThreadAnswersViews.swift.

/// Comparing the running app's version with the one a fix shipped in. Versions are numeric dot
/// parts ("6.0.3"); missing parts count as 0 ("6.0" is "6.0.0"); a suffix after the numbers
/// ("6.0.4-beta", "6.0.4 (312)") is ignored, so it equals its numbers. Anything without leading
/// numbers can't be compared.
enum FixVersion {
    /// The longest version read, in UTF-8 bytes (the spec's version limit).
    static let maxLength = 64

    /// `version`'s leading numbers ("v6.0.4-beta" is [6, 0, 4]); nil when there are none, a part
    /// is empty ("6..4") or too long, or there are too many parts (`AppVersion`'s limits).
    static func numbers(_ version: String?) -> [Int]? {
        guard let version else { return nil }
        var text = Substring(version.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !text.isEmpty, text.utf8.count <= maxLength else { return nil }
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        var numeric = text.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        // "6.0.3.beta": the dot before the suffix isn't a part.
        if numeric.count < text.count, numeric.hasSuffix(".") { numeric = numeric.dropLast() }
        return AppVersion.parts(String(numeric))
    }

    /// How `left` compares with `right`; nil when either can't be read.
    static func compare(_ left: String?, _ right: String?) -> ComparisonResult? {
        guard let a = numbers(left), let b = numbers(right) else { return nil }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Whether the running app (`running`) is older than the version the fix shipped in. False
    /// when either can't be read.
    static func isOlder(_ running: String?, than fixedIn: String?) -> Bool {
        compare(running, fixedIn) == .orderedAscending
    }
}

/// The long-press bar's six emoji, in the design's order, and the two of them that aren't among
/// the older five.
enum QuickReactions {
    static let fire = known("\u{1F525}")
    static let clap = known("\u{1F44F}")

    /// 👍 ❤️ 😂 🎉 🔥 👏.
    static let keys: [PinReactionKey] = [.thumbsUp, .heart, .joy, .tada, fire, clap]

    /// What the smiley's picker offers: the five, then 🔥 and 👏 (so every quick reaction can be
    /// taken back there too).
    static let pickerKeys: [PinReactionKey] = PinReactionKey.allCases + [fire, clap]

    /// A literal emoji's key (they are all valid; a bad one would fall back to 👍, never crash).
    static func known(_ emoji: String) -> PinReactionKey {
        PinReactionKey(emoji: emoji) ?? .thumbsUp
    }
}

/// One message's reactions by emoji: the five, and any other emoji in the order first seen. At
/// most `maxKeys` (the picker's whole list, the answers' 21 and a margin).
struct ReactionTally: Equatable {
    static let maxKeys = 256

    private(set) var byKey: [PinReactionKey: PinReaction] = [:]
    /// The other emoji (not the five), in the order first seen.
    private(set) var others: [PinReactionKey] = []

    init(_ reactions: [PinReaction] = [], skipping skipped: PinReactionKey? = nil) {
        for reaction in reactions where reaction.key != skipped {
            self[reaction.key] = PinReaction(key: reaction.key, count: max(0, reaction.count), reacted: reaction.reacted)
        }
    }

    var isEmpty: Bool { byKey.isEmpty }

    var keys: [PinReactionKey] { PinReactionKey.allCases.filter { byKey[$0] != nil } + others }

    subscript(key: PinReactionKey) -> PinReaction? {
        get { byKey[key] }
        set {
            guard let newValue else {
                byKey[key] = nil
                others.removeAll { $0 == key }
                return
            }
            if byKey[key] == nil {
                guard byKey.count < Self.maxKeys else { return }
                if !key.isLegacy { others.append(key) }
            }
            byKey[key] = newValue
        }
    }

    /// The five in the spec's order (zero counts included), then the other emoji given.
    var list: [PinReaction] {
        PinReactionKey.allCases.map { byKey[$0] ?? PinReaction(key: $0) } + others.compactMap { byKey[$0] }
    }

    /// The emoji given (a count above 0), `skipping` one (the feedback's 👍, the upvote).
    func givenCount(skipping skipped: PinReactionKey? = nil) -> Int {
        byKey.values.filter { $0.count > 0 && $0.key != skipped }.count
    }
}
