import Foundation

/// "Where people get stuck": the API's rules for what a batch may hold (`POST
/// /v1/sdk/stuck-signals`, its `SdkStuckSignalBatch`), checked on the
/// device first. A batch with one refused field is refused whole (`400 free_text_refused`), so a
/// screen, element or version that would be refused is never counted under that name: a screen
/// is skipped, an element falls back to its view type, a version is left out.
///
/// Pure functions on strings: no UIKit, any thread.
package enum StuckSignalRules {
    /// A screen's name: 1 to this many characters (the server's `MAX_STUCK_SCREEN_CHARS`).
    package static let maxScreenChars = 200
    /// The most words (space-separated) in a screen name.
    package static let maxScreenWords = 6
    /// An element ID: 1 to this many characters (`StuckSignalElementId`).
    package static let maxElementChars = 256
    /// The most `/`-separated segments in an element ID (as a pin's anchor path).
    package static let maxElementSegments = 24

    // MARK: Screens

    /// Whether `screen` would be stored as a screen's name: letters, digits, single spaces and
    /// `’ ' _ . - / & ( ) + ,` only, no space at either end or two in a row, at most 6 words, no
    /// 5 or more digits with only spaces or punctuation between them, and no part (between spaces
    /// and `/`) that looks like data (`screenProblem` on the server).
    package static func isValidScreen(_ screen: String) -> Bool {
        // Code points, as the server's checks see the name (a combining mark after a space or a
        // `.` stays apart from it).
        let scalars = Array(screen.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= maxScreenChars, !scalars.contains("\u{0}") else { return false }
        guard scalars.allSatisfy(isScreenScalar) else { return false }
        if scalars.first == " " || scalars.last == " " { return false }
        var spaces = 0
        for index in scalars.indices where scalars[index] == " " {
            spaces += 1
            if index > 0, scalars[index - 1] == " " { return false }
        }
        if spaces + 1 > maxScreenWords { return false }
        if hasSplitNumber(scalars) { return false }
        var token = String.UnicodeScalarView()
        for scalar in scalars {
            if scalar == " " || scalar == "/" {
                if !token.isEmpty, looksLikeData(String(token)) { return false }
                token = String.UnicodeScalarView()
            } else {
                token.append(scalar)
            }
        }
        // The last part (as if a space followed).
        return token.isEmpty || !looksLikeData(String(token))
    }

    /// The punctuation a screen's name may hold: `_ . - / & ( ) ' ’ + ,` and the space.
    private static func isScreenPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "_", ".", "-", "/", "&", "(", ")", "'", "\u{2019}", "+", ",", " ": return true
        default: return false
        }
    }

    private static func isScreenScalar(_ scalar: Unicode.Scalar) -> Bool {
        isScreenPunctuation(scalar) || isLetter(scalar) || isMark(scalar) || isNumber(scalar)
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    private static func isNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    private static func isDecimalDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .decimalNumber
    }

    /// The characters allowed between the digits of a split number (`SPLIT_NUMBER`'s `[ _.,+()\-/]`).
    private static func isNumberJoiner(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case " ", "_", ".", ",", "+", "(", ")", "-", "/": return true
        default: return false
        }
    }

    /// 5 or more decimal digits (any script's) with only spaces or punctuation between them.
    private static func hasSplitNumber(_ scalars: [Unicode.Scalar]) -> Bool {
        var digits = 0
        for scalar in scalars {
            if isDecimalDigit(scalar) {
                digits += 1
                if digits >= 5 { return true }
            } else if !isNumberJoiner(scalar) {
                digits = 0
            }
        }
        return false
    }

    private static let pageExtensions = ["html", "htm", "php", "asp", "aspx", "jsp", "md"]
    private static let webEndings = ["com", "net", "org", "io", "app", "dev", "co", "me"]

    /// Whether one part of a screen name looks like data (`tokenLooksLikeData` on the server).
    package static func looksLikeData(_ token: String) -> Bool {
        let scalars = Array(token.unicodeScalars)
        func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
        let hexish = scalars.count >= 8 && scalars.allSatisfy {
            isASCIIDigit($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) || $0 == "-"
        }
        if hexish && scalars.filter(isASCIIDigit).count >= 2 { return true }
        if letterDigitSwitches(token) >= 3 { return true }
        // ASCII-only lowercasing, scalar by scalar (the server's `/i`).
        let lower = scalars.map { scalar -> Unicode.Scalar in
            ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32) ?? scalar : scalar
        }
        if lower.count >= 4, lower[0] == "w", lower[1] == "w", lower[2] == "w", lower[3] == "." { return true }
        let ending: String? = lower.lastIndex(of: ".").map { dot in
            var tail = String.UnicodeScalarView()
            tail.append(contentsOf: lower[(dot + 1)...])
            return String(tail)
        }
        if let ending, webEndings.contains(ending) { return true }
        var lowerDotLower = false
        if scalars.count >= 3 {
            for index in 1..<(scalars.count - 1) where scalars[index] == "." {
                if scalars[index - 1].properties.generalCategory == .lowercaseLetter,
                   scalars[index + 1].properties.generalCategory == .lowercaseLetter {
                    lowerDotLower = true
                    break
                }
            }
        }
        guard lowerDotLower else { return false }
        if let ending, pageExtensions.contains(ending) { return false }
        return true
    }

    /// How many times a part switches between a letter and a digit (`k3J9x` → 4).
    package static func letterDigitSwitches(_ token: String) -> Int {
        var switches = 0
        var last: Bool?
        for scalar in token.unicodeScalars {
            let isDigit: Bool
            if isDecimalDigit(scalar) { isDigit = true } else if isLetter(scalar) { isDigit = false } else { continue }
            if let last, last != isDigit { switches += 1 }
            last = isDigit
        }
        return switches
    }

    // MARK: Elements

    /// Whether `id` would be stored as an element: an identifier or a `/`-separated path of them
    /// (`anchorPathProblem` and `StuckSignalElementId`): each segment a letter or `_`, then up to 63
    /// of `A-Z a-z 0-9 _ . : -`, with an optional `[index]` of 1 to 4 digits; at most 24 segments
    /// and 256 characters; no 7 digits in a row.
    package static func isValidElement(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= maxElementChars else { return false }
        var run = 0
        for byte in id.utf8 {
            if byte >= 48 && byte <= 57 {
                run += 1
                if run >= 7 { return false }
            } else {
                run = 0
            }
        }
        let segments = id.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count <= maxElementSegments else { return false }
        return segments.allSatisfy { isValidSegment(Array($0.utf8)) }
    }

    private static func isValidSegment(_ bytes: [UInt8]) -> Bool {
        guard let first = bytes.first, isASCIILetter(first) || first == 95 else { return false }
        var index = 1
        var nameLength = 1
        while index < bytes.count, isNameByte(bytes[index]) {
            nameLength += 1
            index += 1
        }
        guard nameLength <= 64 else { return false }
        if index == bytes.count { return true }
        // An index: `[` 1 to 4 digits `]`, last.
        guard bytes[index] == 91 else { return false }
        index += 1
        var digits = 0
        while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
            digits += 1
            index += 1
        }
        guard (1...4).contains(digits), index == bytes.count - 1, bytes[index] == 93 else { return false }
        return true
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool { (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isASCIILetter(byte) || (byte >= 48 && byte <= 57) || byte == 95 || byte == 46 || byte == 58 || byte == 45
    }

    /// An element's ID from what the SDK knows of the tapped view: `id:` and its accessibility
    /// identifier (as pins on iOS name their target, so the dashboard can match the counts to
    /// feedback pinned on it) when that is a valid element; otherwise its view type (the class
    /// name without its module or generic parameters) when that is; otherwise nil (counted on
    /// the screen only). Never text the view shows.
    package static func elementID(identifier: String?, typeName: String?) -> String? {
        if let identifier, !identifier.isEmpty {
            let candidate = "id:" + identifier
            if isValidElement(candidate) { return candidate }
        }
        guard var name = typeName else { return nil }
        if let generic = name.firstIndex(of: "<") { name = String(name[..<generic]) }
        if let dot = name.lastIndex(of: ".") { name = String(name[name.index(after: dot)...]) }
        return isValidElement(name) ? name : nil
    }

    // MARK: Versions

    /// The app's version or build as a batch sends it (`StuckSignalAppVersion`): nil when absent
    /// or not a version string (`^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$`).
    @_optimize(size)
    package static func versionText(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value.utf8.count <= 64
        else { return nil }
        let bytes = Array(value.utf8)
        func alnum(_ byte: UInt8) -> Bool { isASCIILetter(byte) || (byte >= 48 && byte <= 57) }
        guard alnum(bytes[0]) else { return nil }
        return bytes.dropFirst().allSatisfy { alnum($0) || $0 == 46 || $0 == 95 || $0 == 43 || $0 == 45 } ? value : nil
    }

    /// The indices `0..<count` ordered by `isBefore`, equal ones kept in their order (an insertion
    /// sort: the lists sorted here are short). One copy for every list of this feature.
    @inline(never)
    static func sortedIndices(_ count: Int, by isBefore: (Int, Int) -> Bool) -> [Int] {
        var order = Array(0..<count)
        var index = 1
        while index < count {
            let moving = order[index]
            var slot = index
            while slot > 0, isBefore(moving, order[slot - 1]) {
                order[slot] = order[slot - 1]
                slot -= 1
            }
            order[slot] = moving
            index += 1
        }
        return order
    }

    /// The UTC day of `date`, `YYYY-MM-DD`.
    package static func utcDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// How many whole days `day` is before `today` (both `YYYY-MM-DD`, UTC); nil when one isn't a day.
    @_optimize(size)
    package static func daysBetween(_ day: String, _ today: String) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = formatter.date(from: day), let end = formatter.date(from: today) else { return nil }
        return Int((end.timeIntervalSince(start) / 86_400).rounded())
    }
}
