import FeedbackNetwork
import Foundation

// My feedback's pure logic: comparing app versions for "Update the app to get it", what each
// row shows, the session's `feature_off` record and the events. Unit-tested.

/// App versions as numeric dot parts ("2.10.1"). Anything else can't be compared, and then the
/// running app is never called older.
enum AppVersion {
    /// The most parts read ("1.2.3.4" is 4).
    static let maxParts = 8
    /// The most digits in one part (keeps every part well inside `Int`).
    static let maxDigits = 9

    /// The running app's `CFBundleShortVersionString` (nil without one).
    static var running: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// `version`'s numbers, or nil when it isn't 1 to `maxParts` parts of 1 to `maxDigits` ASCII
    /// digits each, split by dots (spaces around it are ignored).
    static func parts(_ version: String?) -> [Int]? {
        guard let version else { return nil }
        let trimmed = version.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxParts * (maxDigits + 1) else { return nil }
        let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= maxParts else { return nil }
        var numbers: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.utf8.count <= maxDigits,
                  piece.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let number = Int(piece) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    /// Whether `running` is an older version than `shipped`. Missing parts count as 0 ("1.2" is
    /// "1.2.0"). False when either can't be read.
    static func isOlder(_ running: String?, than shipped: String?) -> Bool {
        guard let left = parts(running), let right = parts(shipped) else { return false }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b }
        }
        return false
    }
}

/// What one card of My feedback shows, worked out from the item, the config's statuses,
/// the running app's version and the time: the thumbnail, a chip (the status, or "Fixed in …" for a
/// shipped fix) with a date, the comment and one summary line.
struct MyFeedbackRowInfo: Equatable {
    /// The chip at the top of the card.
    enum Chip: Equatable {
        /// The config's status for the item's `statusId`.
        case status(PinStatus)
        /// "Fixed in {shippedVersion}" (pintiv blue), for a fix that shipped.
        case fixed(String)
    }

    /// The one line under the comment, the first that holds of: new team replies, a fix in a
    /// later version than the running one, upvotes.
    enum Summary: Equatable {
        /// "● N new reply from the team" (pintiv blue); nil count: "New reply from the team".
        case newReplies(Int?)
        /// "Update the app to get it" (pintiv blue).
        case updateTheApp
        /// "▲ N upvotes" (pintiv blue).
        case upvotes(Int)
    }

    var preview: String
    /// Nil (no chip) when the status is unknown and no fix shipped.
    var chip: Chip?
    /// Beside the chip: the fix's date ("Nov 28") for a shipped fix that has one, else the item's
    /// age ("2 days ago", "last week"); nil when unknown.
    var date: String?
    var summary: Summary?
    /// The person's own screenshot's thumbnail, when the server sends one.
    var thumbnailURL: URL?
    var hasNewReply: Bool

    /// "Fixed in …" when a fix shipped (kept for the accessibility label and tests).
    var fixedIn: String? {
        if case .fixed(let text) = chip { return text }
        return nil
    }

    /// "Update the app to get it": a fix shipped in a later version than the running one.
    var showsUpdateHint: Bool { summary == .updateTheApp }

    init(_ item: MyFeedbackItem, statuses: [PinStatus], runningVersion: String?, now: Date = Date()) {
        preview = item.preview
        thumbnailURL = item.thumbnailURL
        hasNewReply = item.hasNewReply
        let shipped = item.shippedVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = item.statusId.flatMap { id in statuses.first { $0.id == id } }
        var olderThanFix = false
        if let shipped, !shipped.isEmpty {
            chip = .fixed(MyFeedbackStrings.fixedIn(shipped))
            olderThanFix = AppVersion.isOlder(runningVersion, than: shipped)
            date = item.shippedAt.map { MyFeedbackDates.day($0, now: now) }
                ?? item.createdAt.map { MyFeedbackDates.age($0, now: now) }
        } else {
            chip = status.map(Chip.status)
            date = item.createdAt.map { MyFeedbackDates.age($0, now: now) }
        }
        if item.hasNewReply {
            summary = .newReplies(item.newReplyCount.flatMap { $0 > 0 ? $0 : nil })
        } else if olderThanFix {
            summary = .updateTheApp
        } else if item.upvotes > 0 {
            summary = .upvotes(item.upvotes)
        } else {
            summary = nil
        }
    }

    /// The summary line's words.
    var summaryText: String? {
        switch summary {
        case .newReplies(let count): return MyFeedbackStrings.newReplies(count)
        case .updateTheApp: return MyFeedbackStrings.updateTheApp
        case .upvotes(let count): return MyFeedbackStrings.upvotes(count)
        case nil: return nil
        }
    }
}

/// The dates My feedback shows, in English (as the rest of its words).
enum MyFeedbackDates {
    private static let locale = Locale(identifier: "en_US")

    /// "2 days ago", "yesterday", "last week", "3 months ago"; "just now" under a minute (and for a
    /// date ahead of `now`, a clock skew).
    static func age(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return MyFeedbackStrings.justNow }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "Nov 28", with the year when it isn't `now`'s ("Nov 28, 2025").
    static func day(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdyyyy")
        return formatter.string(from: date)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}

/// A My feedback call answered `403 feature_off`: the chooser's option stays hidden for the app's
/// session (memory only), as pins keep theirs. A new project, host or config level asks again.
@MainActor
final class MyFeedbackSessionState {
    static let shared = MyFeedbackSessionState()

    struct FeatureOff: Equatable {
        var projectKey: String?
        var apiHost: PintivAPIHost
        var level: FeatureLevel
    }

    private(set) var featureOff: FeatureOff?

    func recordFeatureOff(projectKey: String?, apiHost: PintivAPIHost, level: FeatureLevel) {
        featureOff = FeatureOff(projectKey: projectKey, apiHost: apiHost, level: level)
    }

    /// Whether the option stays hidden: a `feature_off` was recorded for this project and host
    /// under the same level. Otherwise the record is cleared.
    func isFeatureOff(projectKey: String?, apiHost: PintivAPIHost, level: FeatureLevel) -> Bool {
        guard let featureOff else { return false }
        if featureOff == FeatureOff(projectKey: projectKey, apiHost: apiHost, level: level) { return true }
        self.featureOff = nil
        return false
    }

    /// `Pintiv.reset()`, and tests.
    func clear() {
        featureOff = nil
    }

    /// Whether My feedback can open for this install, as the chooser decides it: on under `setup`
    /// and not found off this session for this project, host and level. Nil `setup`: off.
    func isOn(_ setup: FeaturesSetup?,
              gate: (PintivFeature, FeaturesSetup) -> Bool = { FeatureGate.isOn($0, $1) }) -> Bool {
        guard let setup, gate(.myFeedback, setup) else { return false }
        let store = PintivStore.shared
        return !isFeatureOff(projectKey: store.read(\.projectKey), apiHost: store.read(\.apiHost),
                             level: setup.levels.myFeedback)
    }
}

/// My feedback's events, counts only: no IDs, text or versions.
enum MyFeedbackUIEvent: Equatable {
    /// The sheet opened from the chooser.
    case opened
    /// An item's thread opened.
    case itemOpened
}

@MainActor
enum MyFeedbackEvents {
    static func emit(_ event: MyFeedbackUIEvent) {
        let (name, properties) = mapped(event)
        PintivStore.shared.emit(name, properties: properties)
    }

    nonisolated static func mapped(_ event: MyFeedbackUIEvent) -> (PintivEvent, PintivEventProperties) {
        switch event {
        case .opened: return (.myFeedbackOpened, .none)
        case .itemOpened: return (.myFeedbackItemOpened, .none)
        }
    }
}
