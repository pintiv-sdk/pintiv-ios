import Foundation
import UIKit

// The full emoji picker's catalog (the long-press bar's +), the same as the web SDK's picker:
// EmojiData's packed text decoded once, off the main thread, the first time the picker opens; the
// skin tones; the lookup from any emoji the picker shows (toned forms too) to its entry; and the
// search, with the web's ranking. What's typed in the search stays on the device: it's never sent,
// kept or logged. Nothing here runs at app launch, and a failure is dropped (the picker then shows
// Frequently used only).

/// The decoded emoji: every entry in the categories' order. Immutable once made, so it's shared
/// across threads freely.
final class EmojiPickerCatalog: Sendable {
    struct Entry: Sendable, Equatable {
        /// The emoji without a skin tone.
        let emoji: String
        /// Its name, such as "face with tears of joy" (VoiceOver reads it).
        let name: String
        /// Its shortcode without colons, such as "joy".
        let code: String
        /// 0: no skin tones; 1: a tone after the first code point; 2: after the first and the last.
        let tone: Int
        /// The lower-case name, shortcode and keywords, for the search.
        let hay: String
        /// Its category's index in `categories`.
        let category: Int
    }

    struct Category: Sendable, Equatable {
        let name: String
        /// Its entries' indices in `entries`.
        let range: Range<Int>
    }

    /// The skin tone modifiers, 1 to 5 (0 is the default yellow).
    static let toneMarks: [Unicode.Scalar?] = [nil, "\u{1F3FB}", "\u{1F3FC}", "\u{1F3FD}", "\u{1F3FE}", "\u{1F3FF}"]
    static let toneCount = 6
    /// The most words of a query searched (the web's 8).
    static let maxSearchWords = 8
    /// The longest decoded text taken, in bytes (EmojiData's is about 95 KB).
    static let maxPackedBytes = 512 * 1024

    let categories: [Category]
    let entries: [Entry]
    /// Every emoji shown (each toned form too) to its entry's index and tone.
    private let byEmoji: [String: (index: Int, tone: Int)]

    /// The catalog of `text` (EmojiData's format: a category per line, `name<TAB>records`); nil
    /// when there's no usable category.
    init?(packedText text: String) {
        var categories: [Category] = []
        var entries: [Entry] = []
        var byEmoji: [String: (index: Int, tone: Int)] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty else { continue }
            let start = entries.count
            let category = categories.count
            for record in parts[1].split(separator: "|") {
                let fields = record.split(separator: "~", omittingEmptySubsequences: false)
                guard fields.count == 5, !fields[0].isEmpty, !fields[3].isEmpty else { continue }
                let emoji = String(fields[0])
                guard byEmoji[emoji] == nil else { continue }
                let name = String(fields[3])
                let code = fields[2].isEmpty ? Self.snake(name) : String(fields[2])
                let tone = fields[1] == "2" ? 2 : fields[1] == "1" ? 1 : 0
                let keywords = fields[4].split(separator: ";").joined(separator: " ")
                let entry = Entry(emoji: emoji, name: name, code: code, tone: tone,
                                  hay: "\(name.lowercased()) \(code) \(keywords)", category: category)
                let index = entries.count
                entries.append(entry)
                byEmoji[emoji] = (index, 0)
                if tone > 0 {
                    for shade in 1..<Self.toneCount { byEmoji[Self.toned(entry, shade)] = (index, shade) }
                }
            }
            guard entries.count > start else { continue }
            categories.append(Category(name: String(parts[0]), range: start..<entries.count))
        }
        guard !categories.isEmpty else { return nil }
        self.categories = categories
        self.entries = entries
        self.byEmoji = byEmoji
    }

    /// EmojiData's catalog; nil when it can't be decoded.
    static func decodeBundled() -> EmojiPickerCatalog? {
        decode(EmojiData.packed, expectedBytes: EmojiData.packedBytes)
    }

    /// The catalog of `encoded` (base 32 over `alphabet`, LZMA-compressed); nil, never a throw,
    /// when anything about it is wrong.
    static func decode(_ encoded: String, expectedBytes: Int) -> EmojiPickerCatalog? {
        guard expectedBytes > 0, expectedBytes <= maxPackedBytes, let compressed = base32(encoded),
              let inflated = try? (compressed as NSData).decompressed(using: .lzma) as Data,
              inflated.count == expectedBytes, let text = String(data: inflated, encoding: .utf8) else { return nil }
        return EmojiPickerCatalog(packedText: text)
    }

    /// The generator's 32 characters (emoji-data.py's ALPHABET): no letters, which the release
    /// scan would read as words and codes.
    static let alphabet = Array("0123456789!#$%&()*+,-/;<=>?@[]^_".utf8)

    /// The bytes of `text`, base 32 over `alphabet` (5 bits a character, most significant first);
    /// line breaks and spaces are skipped, anything else outside the alphabet is nil.
    static func base32(_ text: String) -> Data? {
        var values = [UInt8](repeating: 0xFF, count: 256)
        for (value, character) in alphabet.enumerated() { values[Int(character)] = UInt8(value) }
        var out = Data()
        out.reserveCapacity(text.utf8.count * 5 / 8 + 1)
        var accumulator: UInt32 = 0
        var bits = 0
        for character in text.utf8 {
            if character == 0x0A || character == 0x20 || character == 0x0D { continue }
            let value = values[Int(character)]
            guard value != 0xFF else { return nil }
            accumulator = (accumulator << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: accumulator >> UInt32(bits)))
            }
            accumulator &= (1 << UInt32(bits)) - 1
        }
        return out.isEmpty ? nil : out
    }

    /// The emoji of `entry` in skin tone `tone` (0 to 5), or as it is when it takes no tone.
    static func toned(_ entry: Entry, _ tone: Int) -> String {
        guard entry.tone > 0, tone > 0, tone < toneMarks.count, let mark = toneMarks[tone] else { return entry.emoji }
        var scalars = Array(entry.emoji.unicodeScalars)
        guard let first = scalars.first else { return entry.emoji }
        scalars.removeFirst()
        if scalars.first == "\u{FE0F}" { scalars.removeFirst() }
        var out = String.UnicodeScalarView()
        out.append(first)
        out.append(mark)
        out.append(contentsOf: scalars)
        if entry.tone == 2 { out.append(mark) }
        return String(out)
    }

    func toned(_ index: Int, _ tone: Int) -> String {
        guard entries.indices.contains(index) else { return "" }
        return Self.toned(entries[index], tone)
    }

    /// The entry index and tone of an emoji the picker shows; nil for one it doesn't know.
    func lookup(_ emoji: String) -> (index: Int, tone: Int)? {
        byEmoji[emoji]
    }

    /// The name of an emoji the picker shows (toned ones have their base's), or nil.
    func name(of emoji: String) -> String? {
        lookup(emoji).map { entries[$0.index].name }
    }

    /// The entries (indices) whose name, shortcode or keywords contain every word of `query`
    /// (case-insensitive, colons ignored, the first 8 words), best first: the name or shortcode
    /// exactly, then a name or shortcode that starts with the query, then the rest, each in the
    /// categories' order. An empty query finds nothing. The web's `searchEmoji`.
    func search(_ query: String) -> [Int] {
        let q = query.lowercased().replacingOccurrences(of: ":", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let words = q.split(whereSeparator: { $0.isWhitespace }).prefix(Self.maxSearchWords).map(String.init)
        let qs = Self.snake(q)
        var ranks: [[Int]] = [[], [], []]
        for (index, entry) in entries.enumerated() where words.allSatisfy({ entry.hay.contains($0) }) {
            let name = entry.name.lowercased()
            let rank: Int
            if name == q || entry.code == q || entry.code == qs {
                rank = 0
            } else if name.hasPrefix(q) || entry.code.hasPrefix(q) || (!qs.isEmpty && entry.code.hasPrefix(qs)) {
                rank = 1
            } else {
                rank = 2
            }
            ranks[rank].append(index)
        }
        return ranks.flatMap { $0 }
    }

    /// Lower case, every run of characters other than a-z and 0-9 one "_", none at either end (the
    /// web's `snake`).
    static func snake(_ text: String) -> String {
        var out = ""
        var pendingUnderscore = false
        for scalar in text.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                if pendingUnderscore, !out.isEmpty { out.append("_") }
                pendingUnderscore = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingUnderscore = true
            }
        }
        return out
    }
}

/// The catalog, decoded once off the main thread when the picker first opens and kept in memory
/// while the app runs, until `Pintiv.reset()` or a memory warning drops it (the next open decodes
/// it again, in a few milliseconds).
@MainActor
enum EmojiPickerData {
    private static var cached: EmojiPickerCatalog?
    /// Waiting for the decode running now.
    private static var waiting: [@MainActor (EmojiPickerCatalog?) -> Void]?
    private static var observesMemoryWarnings = false
    /// Bumped by `release()`: a decode that started before it isn't kept (still handed to whoever
    /// waits for it).
    private static var generation = 0
    /// The decoder (tests give a failing one); EmojiData's by default.
    static var decoder: @Sendable () -> EmojiPickerCatalog? = { EmojiPickerCatalog.decodeBundled() }

    /// The catalog when it's decoded already.
    static var current: EmojiPickerCatalog? { cached }

    /// Calls `completion` on the main thread with the catalog (nil when it can't be decoded); at
    /// once when it's in memory, else after a decode on a background queue.
    static func load(_ completion: @escaping @MainActor (EmojiPickerCatalog?) -> Void) {
        if let cached { return completion(cached) }
        if waiting != nil {
            waiting?.append(completion)
            return
        }
        waiting = [completion]
        observeMemoryWarnings()
        let decoder = decoder
        let started = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let catalog = PintivFailSafe.value(.pins, fallback: nil) { decoder() }
            PintivFailSafe.onMain(.pins) { finish(catalog, started: started) }
        }
    }

    private static func finish(_ catalog: EmojiPickerCatalog?, started: Int) {
        // A reset or memory warning came while it decoded: the open picker gets it, memory doesn't keep it.
        if started == generation { cached = catalog }
        let callbacks = waiting ?? []
        waiting = nil
        for callback in callbacks { PintivFailSafe.onMain(.pins) { callback(catalog) } }
    }

    /// Drops the catalog from memory (an open picker keeps its own until it closes).
    static func release() {
        cached = nil
        generation &+= 1
    }

    private static func observeMemoryWarnings() {
        guard !observesMemoryWarnings else { return }
        observesMemoryWarnings = true
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                               queue: .main) { _ in
            PintivFailSafe.onMain(.pins) { release() }
        }
    }
}

/// What the picker remembers (the app's user defaults, pintiv's own keys, like the waiting pin's
/// side): the last picks (Frequently used: at most 16, most recent first) and the skin tone. Read
/// when the picker first opens, never at launch; written off the main thread; every value checked
/// when read (anything unexpected is ignored). `Pintiv.reset()` removes both, as the web's reset
/// does.
@MainActor
final class EmojiPickerStore {
    static let shared = EmojiPickerStore()
    nonisolated static let frequentKey = "dev.pintiv.emoji.frequent"
    nonisolated static let toneKey = "dev.pintiv.emoji.tone"
    nonisolated static let frequentMax = 16
    /// Frequently used before any pick (the web's).
    nonisolated static let frequentDefault = ["👍", "❤️", "😂", "🔥", "👀", "🎉", "🙏", "✅", "🚀"]
    /// Longer than any emoji the picker shows, in UTF-8 bytes: such a stored value is ignored.
    nonisolated static let maxEmojiBytes = 64
    private nonisolated static let queue = DispatchQueue(label: "pintiv.emoji.store", qos: .utility)

    /// The suite's name; nil: the app's standard defaults (tests use their own suite).
    private let suiteName: String?
    private var picks: [String]?
    private var storedTone: Int?

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private nonisolated static func defaults(_ suiteName: String?) -> UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// Only emoji `knows` takes, once each, at most 16.
    nonisolated static func clean(_ list: [Any], knows: (String) -> Bool) -> [String] {
        var out: [String] = []
        for value in list {
            guard let emoji = value as? String, !emoji.isEmpty, emoji.utf8.count <= maxEmojiBytes,
                  !out.contains(emoji), knows(emoji) else { continue }
            out.append(emoji)
            if out.count >= frequentMax { break }
        }
        return out
    }

    /// The stored picks as read (cleaned with `knows`; the catalog's lookup once it's decoded).
    private func storedPicks(knows: (String) -> Bool) -> [String] {
        if let picks { return Self.clean(picks, knows: knows) }
        let list = Self.defaults(suiteName).array(forKey: Self.frequentKey) ?? []
        let read = Self.clean(Array(list.prefix(Self.frequentMax * 4)), knows: knows)
        picks = read
        return read
    }

    /// Frequently used: the stored picks, most recent first, or the defaults before any pick (or
    /// when nothing stored is usable). `knows`: whether the picker has the emoji (before the
    /// catalog is decoded, any one emoji).
    func frequent(knows: (String) -> Bool) -> [String] {
        let list = storedPicks(knows: knows)
        return list.isEmpty ? Self.frequentDefault.filter(knows) : list
    }

    /// Puts `emoji` first in Frequently used (moved up when it's there already) and stores it;
    /// returns the new list.
    @discardableResult
    func record(_ emoji: String, knows: (String) -> Bool) -> [String] {
        let list = Self.clean([emoji] + frequent(knows: knows), knows: knows)
        picks = list
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).set(list, forKey: Self.frequentKey) }
        return list
    }

    /// The skin tone chosen, 0 (default) to 5.
    var tone: Int {
        if let storedTone { return storedTone }
        let raw = Self.defaults(suiteName).object(forKey: Self.toneKey)
        let value = (raw as? Int).flatMap { (0..<EmojiPickerCatalog.toneCount).contains($0) ? $0 : nil } ?? 0
        storedTone = value
        return value
    }

    func setTone(_ tone: Int) {
        guard (0..<EmojiPickerCatalog.toneCount).contains(tone) else { return }
        storedTone = tone
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).set(tone, forKey: Self.toneKey) }
    }

    /// Forgets the picks and the tone (`Pintiv.reset()`).
    func clear() {
        picks = nil
        storedTone = nil
        let suiteName = suiteName
        Self.queue.async {
            let defaults = Self.defaults(suiteName)
            defaults.removeObject(forKey: Self.frequentKey)
            defaults.removeObject(forKey: Self.toneKey)
        }
    }

    /// Waits for the writes queued so far (tests).
    nonisolated static func flush() {
        queue.sync {}
    }
}
