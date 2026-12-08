import Foundation

// Lenient, bounded parsing of the pins routes' answers and the config's pins fields, and
// `meta.anchor`'s JSON. A malformed item is dropped, never an error; every list and string is
// capped, so a misbehaving server can't make the SDK hold or draw more than it should.

enum PinsJSON {
    /// A finite number that isn't a JSON boolean (`JSONSerialization` reads both as `NSNumber`).
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A whole number that isn't a boolean, clamped to `range`.
    static func integer(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let double = number(value), double.rounded() == double else { return nil }
        if double <= Double(range.lowerBound) { return range.lowerBound }
        if double >= Double(range.upperBound) { return range.upperBound }
        return Int(double)
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A non-empty string of at most `max` code points (longer ones are refused: an ID, a color).
    static func string(_ value: Any?, max: Int) -> String? {
        guard let text = value as? String, !text.isEmpty, text.unicodeScalars.count <= max else { return nil }
        return text
    }

    /// A string cut to `max` code points (text shown to people: previews, comments, replies).
    static func text(_ value: Any?, max: Int) -> String? {
        guard let text = value as? String else { return nil }
        return DeviceInfo.prefix(text, scalars: max)
    }

    /// `0...1`.
    static func fraction(_ value: Any?) -> Double? {
        number(value).map { min(1, max(0, $0)) }
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, text.count <= 64 else { return nil }
        return dateFormatter.date(from: text) ?? fractionalDateFormatter.date(from: text)
    }

    static func object(_ data: Data, maxBytes: Int) -> [String: Any]? {
        guard data.count <= maxBytes else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The decimal for a coordinate in points: finite, within ±10,000,000, at most two places.
    static func points(_ value: Double) -> NSDecimalNumber {
        let clamped = value.isFinite ? min(10_000_000, max(-10_000_000, value)) : 0
        return NSDecimalNumber(string: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), clamped))
    }
}

extension PinsFeature {
    /// `features.pins`: an unknown or missing value is `off`.
    package static func parse(_ features: Any?) -> PinsFeature {
        guard let object = features as? [String: Any], let value = object["pins"] as? String else { return .off }
        return PinsFeature(rawValue: value) ?? .off
    }
}

extension PinStatus {
    package static let maxCount = 50
    static let maxIdLength = 64
    static let maxNameLength = 40
    static let maxGroupLength = 32

    /// One `statuses[]` entry; nil when its ID, name or color is missing or malformed.
    package static func parse(_ value: Any?) -> PinStatus? {
        guard let object = value as? [String: Any],
              let id = PinsJSON.string(object["id"], max: maxIdLength),
              let name = PinsJSON.text(object["name"], max: maxNameLength), !name.isEmpty,
              let color = object["color"] as? String,
              color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else { return nil }
        let group = PinsJSON.text(object["group"], max: maxGroupLength) ?? ""
        return PinStatus(id: id, name: name, color: color, group: group,
                         asksVersion: PinsJSON.bool(object["asksVersion"]) ?? false)
    }

    /// `statuses`: bad entries and repeated IDs dropped, the first 50 kept.
    package static func parseList(_ value: Any?) -> [PinStatus] {
        guard let list = value as? [Any] else { return [] }
        var seen = Set<String>()
        var statuses: [PinStatus] = []
        for item in list.prefix(maxCount * 4) {
            guard let status = parse(item), !seen.contains(status.id) else { continue }
            seen.insert(status.id)
            statuses.append(status)
            if statuses.count == maxCount { break }
        }
        return statuses
    }
}

extension PinAnchor {
    static let maxTargetLength = 512

    /// An anchor from JSON (`anchor` in a pin, or `meta.anchor`); nil when it is malformed, its
    /// target is empty or over 512 code points, or it encodes to more than 1 KB. A malformed
    /// `scroll` alone is dropped. Offsets are clamped to 0...1.
    package static func parse(_ value: Any?) -> PinAnchor? {
        guard let object = value as? [String: Any],
              let target = PinsJSON.string(object["target"], max: maxTargetLength),
              let offset = object["offset"] as? [String: Any],
              let x = PinsJSON.fraction(offset["x"]), let y = PinsJSON.fraction(offset["y"]) else { return nil }
        var anchor = PinAnchor(target: target, offsetX: x, offsetY: y)
        if let scroll = object["scroll"] as? [String: Any],
           let container = PinsJSON.string(scroll["container"], max: maxTargetLength),
           let point = scroll["offset"] as? [String: Any],
           let offsetX = PinsJSON.number(point["x"]), let offsetY = PinsJSON.number(point["y"]),
           let size = scroll["contentSize"] as? [String: Any],
           let width = PinsJSON.number(size["w"]), let height = PinsJSON.number(size["h"]) {
            anchor.scroll = Scroll(container: container, offsetX: offsetX, offsetY: offsetY,
                                   contentWidth: max(0, width), contentHeight: max(0, height))
        }
        return anchor.isSendable ? anchor : nil
    }

    /// `meta.anchor`'s JSON, as the spec's `PinAnchor` says: offsets rounded to four places,
    /// scroll values to two.
    package func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "target": target,
            "offset": ["x": SubmissionMeta.decimal(offsetX), "y": SubmissionMeta.decimal(offsetY)],
        ]
        if let scroll {
            object["scroll"] = [
                "container": scroll.container,
                "offset": ["x": PinsJSON.points(scroll.offsetX), "y": PinsJSON.points(scroll.offsetY)],
                "contentSize": ["w": PinsJSON.points(max(0, scroll.contentWidth)),
                                "h": PinsJSON.points(max(0, scroll.contentHeight))],
            ]
        }
        return object
    }

    /// The JSON's size in bytes (nil if it can't be encoded).
    package var encodedSize: Int? {
        (try? JSONSerialization.data(withJSONObject: jsonObject(), options: [.sortedKeys]))?.count
    }

    /// Whether the spec takes it: a target of 1 to 512 code points (a scroll container too) and
    /// at most 1 KB encoded.
    package var isSendable: Bool {
        guard !target.isEmpty, target.unicodeScalars.count <= PinAnchor.maxTargetLength else { return false }
        if let scroll, scroll.container.isEmpty || scroll.container.unicodeScalars.count > PinAnchor.maxTargetLength {
            return false
        }
        guard let size = encodedSize else { return false }
        return size <= PinAnchor.maxEncodedBytes
    }

    /// The anchor as it is sent: unchanged when the spec takes it; without `scroll` when only that
    /// makes it too big; nil otherwise.
    package var sendable: PinAnchor? {
        if isSendable { return self }
        var trimmed = self
        trimmed.scroll = nil
        return trimmed.isSendable ? trimmed : nil
    }
}

extension PinSummary {
    package static let maxPreviewLength = 200
    static let maxVersionLength = 64
    static let maxCount = 1_000_000

    /// One pin; nil when its ID, number or position is missing or malformed.
    package static func parse(_ value: Any?) -> PinSummary? {
        guard let object = value as? [String: Any],
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId),
              let number = PinsJSON.integer(object["number"], in: 0...maxCount), number >= 1,
              let x = PinsJSON.fraction(object["x"]), let y = PinsJSON.fraction(object["y"]) else { return nil }
        return PinSummary(id: id, number: number, x: x, y: y,
                          statusId: PinsJSON.string(object["statusId"], max: PinStatus.maxIdLength),
                          type: (object["type"] as? String).flatMap(FeedbackType.init(rawValue:)),
                          version: PinsJSON.string(object["version"], max: maxVersionLength),
                          upvotes: PinsJSON.integer(object["upvotes"], in: 0...maxCount) ?? 0,
                          replies: PinsJSON.integer(object["replies"], in: 0...maxCount) ?? 0,
                          mine: PinsJSON.bool(object["mine"]) ?? false,
                          upvoted: PinsJSON.bool(object["upvoted"]) ?? false,
                          preview: PinsJSON.text(object["preview"], max: maxPreviewLength) ?? "",
                          anchor: PinAnchor.parse(object["anchor"]))
    }
}

extension PinsPage {
    /// `GET /v1/sdk/pins`'s answer; nil when it isn't an object with a `pins` list. Bad pins and
    /// repeated IDs are dropped; at most `maxPins` pins and `maxVersions` versions are kept.
    package static func parse(_ data: Data) -> PinsPage? {
        guard let object = PinsJSON.object(data, maxBytes: APIRequests.maxPinsResponseBytes),
              let list = object["pins"] as? [Any] else { return nil }
        var seen = Set<String>()
        var pins: [PinSummary] = []
        for item in list {
            guard let pin = PinSummary.parse(item), !seen.contains(pin.id) else { continue }
            seen.insert(pin.id)
            pins.append(pin)
            if pins.count == maxPins { break }
        }
        var versions: [String] = []
        var seenVersions = Set<String>()
        for case let version as String in (object["versions"] as? [Any]) ?? [] {
            // A version with a comma can't be sent back as a filter value: not offered.
            guard !version.isEmpty, version.unicodeScalars.count <= PinSummary.maxVersionLength,
                  !version.contains(","), !seenVersions.contains(version) else { continue }
            seenVersions.insert(version)
            versions.append(version)
            if versions.count == maxVersions { break }
        }
        return PinsPage(pins: pins, versions: versions)
    }
}

extension PinAuthor {
    /// A reply's author: `you`, `team` or `tester`; anything else (unknown or missing) is `tester`.
    package static func parse(_ value: Any?) -> PinAuthor {
        (value as? String).flatMap(PinAuthor.init(rawValue:)) ?? .tester
    }

    /// The thread's own author: `you`, else `tester` (the team doesn't leave pins).
    package static func parseThreadAuthor(_ value: Any?) -> PinAuthor {
        parse(value) == .you ? .you : .tester
    }
}

extension PinReply {
    static let maxIdLength = 64

    /// One reply; nil when its ID is missing or its text empty.
    package static func parse(_ value: Any?) -> PinReply? {
        guard let object = value as? [String: Any],
              let id = PinsJSON.string(object["id"], max: maxIdLength),
              let text = PinsJSON.text(object["text"], max: PinThread.maxReplyLength), !text.isEmpty else { return nil }
        return PinReply(id: id, author: PinAuthor.parse(object["author"]), text: text,
                        createdAt: PinsJSON.date(object["createdAt"]))
    }

    /// `POST /v1/sdk/feedback/{id}/replies`'s answer.
    package static func parse(json data: Data) -> PinReply? {
        parse(PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes))
    }
}

extension PinThread {
    package static let maxCommentLength = 5000

    /// `GET /v1/sdk/feedback/{id}/thread`'s answer; nil when it isn't an object with an ID. Bad
    /// replies are dropped; the newest `maxReplies` are kept, oldest first.
    package static func parse(_ data: Data) -> PinThread? {
        guard let object = PinsJSON.object(data, maxBytes: APIRequests.maxThreadResponseBytes),
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId) else { return nil }
        let replies = ((object["replies"] as? [Any]) ?? []).compactMap(PinReply.parse)
        return PinThread(id: id, author: PinAuthor.parseThreadAuthor(object["author"]),
                         comment: PinsJSON.text(object["comment"], max: maxCommentLength) ?? "",
                         statusId: PinsJSON.string(object["statusId"], max: PinStatus.maxIdLength),
                         type: (object["type"] as? String).flatMap(FeedbackType.init(rawValue:)),
                         version: PinsJSON.string(object["version"], max: PinSummary.maxVersionLength),
                         createdAt: PinsJSON.date(object["createdAt"]),
                         upvotes: PinsJSON.integer(object["upvotes"], in: 0...PinSummary.maxCount) ?? 0,
                         upvoted: PinsJSON.bool(object["upvoted"]) ?? false,
                         replies: Array(replies.suffix(maxReplies)))
    }
}

extension UpvoteState {
    /// The upvote routes' answer; nil without both fields.
    package static func parse(_ data: Data) -> UpvoteState? {
        guard let object = PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes),
              let upvotes = PinsJSON.integer(object["upvotes"], in: 0...PinSummary.maxCount),
              let upvoted = PinsJSON.bool(object["upvoted"]) else { return nil }
        return UpvoteState(upvotes: upvotes, upvoted: upvoted)
    }
}
