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

    /// The anchor as it is sent, within the spec's `PinAnchor` rules (the server's `anchorSchema`):
    /// nil when its target isn't an `AnchorPath` (`AnchorPathCheck`) or its offset isn't a number;
    /// offsets kept within 0 to 1; `scroll` as `sendableScroll` makes it, and left out when only
    /// it makes the anchor over 1 KB.
    package var sendable: PinAnchor? {
        guard offsetX.isFinite, offsetY.isFinite, AnchorPathCheck.isValid(target) else { return nil }
        var anchor = self
        anchor.offsetX = min(max(offsetX, 0), 1)
        anchor.offsetY = min(max(offsetY, 0), 1)
        anchor.scroll = scroll.flatMap(Self.sendableScroll)
        if anchor.isSendable { return anchor }
        anchor.scroll = nil
        return anchor.isSendable ? anchor : nil
    }

    /// The spec's largest scroll offset and content side.
    static let maxScrollValue = 10_000_000.0

    /// `scroll` as the spec takes it: nil when its container isn't an `AnchorPath`, a number isn't
    /// finite, or the content has no size (a side not over 0: the server refuses it); offsets kept
    /// within 0 to 10,000,000 (a negative one, as at rest under a navigation bar, is 0), sides at
    /// least 0.01 (as the server rounds them).
    package static func sendableScroll(_ scroll: Scroll) -> Scroll? {
        let values = [scroll.offsetX, scroll.offsetY, scroll.contentWidth, scroll.contentHeight]
        guard values.allSatisfy(\.isFinite), scroll.contentWidth > 0, scroll.contentHeight > 0,
              AnchorPathCheck.isValid(scroll.container) else { return nil }
        func within(_ value: Double, _ low: Double) -> Double { min(max(value, low), maxScrollValue) }
        return Scroll(container: scroll.container, offsetX: within(scroll.offsetX, 0), offsetY: within(scroll.offsetY, 0),
                      contentWidth: within(scroll.contentWidth, 0.01), contentHeight: within(scroll.contentHeight, 0.01))
    }
}

/// The spec's `AnchorPath`: `/`-separated segments, at most 24; each starts with a letter or `_`,
/// then up to 63 letters, digits, `_`, `.`, `:` or `-`, and may end in `[1234]`; never 7 digits in
/// a row; at most 1,024 characters. The server's `anchorPathProblem` rules, checked on the device
/// (as the Android SDK's `AnchorPaths.isValid`).
package enum AnchorPathCheck {
    @_optimize(size)
    package static func isValid(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 1024 else { return false }
        var digitsInRow = 0
        for scalar in scalars {
            digitsInRow = ("0"..."9").contains(scalar) ? digitsInRow + 1 : 0
            if digitsInRow >= 7 { return false }
        }
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count <= 24 else { return false }
        return segments.allSatisfy { isSegment(Array($0.unicodeScalars)) }
    }

    @_optimize(size)
    package static func isSegment(_ scalars: [Unicode.Scalar]) -> Bool {
        var body = scalars[...]
        if let open = scalars.lastIndex(of: "["), scalars.last == "]" {
            let digits = scalars[(open + 1)..<(scalars.count - 1)]
            guard (1...4).contains(digits.count), digits.allSatisfy({ ("0"..."9").contains($0) }) else { return false }
            body = scalars[..<open]
        }
        guard let first = body.first, (1...64).contains(body.count),
              ("a"..."z").contains(first) || ("A"..."Z").contains(first) || first == "_" else { return false }
        return body.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) ||
                scalar == "_" || scalar == "." || scalar == ":" || scalar == "-"
        }
    }
}

extension PinSummary {
    package static let maxPreviewLength = 200
    /// How long the server's preview is at most (the comment's first 140 code points): a preview
    /// this long may have been cut.
    package static let serverPreviewLength = 140

    /// The preview may be only the start of the comment (it is as long as the server's cut).
    package var previewMayBeCut: Bool { preview.unicodeScalars.count >= Self.serverPreviewLength }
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
                          anchor: PinAnchor.parse(object["anchor"]),
                          reactions: PinReaction.parseList(object["reactions"]),
                          editedAt: PinsJSON.date(object["editedAt"]),
                          byline: PinByline.parse(object["byline"]),
                          newReply: PinsJSON.bool(object["newReply"]) ?? false,
                          fixed: PinsJSON.bool(object["fixed"]) ?? false,
                          fixedIn: fixedIn(object),
                          createdAt: PinsJSON.date(object["createdAt"]))
    }

    /// `fixedIn`, kept only while `fixed` is true (the server gives it only then).
    static func fixedIn(_ object: [String: Any]) -> String? {
        guard PinsJSON.bool(object["fixed"]) == true else { return nil }
        return PinsJSON.string(object["fixedIn"], max: maxVersionLength)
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

extension PinByline {
    /// `byline` (`SdkByline`): nil when it isn't an object with a known `kind`, a `name` of 1 to
    /// 160 code points and an `initial` of 1 to 16 (then the model's `author` decides, as with an
    /// older server). Control characters (`Cc`: line breaks, NUL) are dropped from both (the server
    /// drops them already); nothing else is changed, so an emoji's joiners stay: the SDK shows
    /// them as the server gives them.
    package static func parse(_ value: Any?) -> PinByline? {
        guard let object = value as? [String: Any],
              let kind = (object["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let name = shown(object["name"], max: maxNameScalars),
              let initial = shown(object["initial"], max: maxInitialScalars) else { return nil }
        return PinByline(kind: kind, name: name, initial: initial)
    }

    /// The string without control characters, trimmed; nil when it isn't a string, is over
    /// `max` code points, or nothing is left.
    private static func shown(_ value: Any?, max: Int) -> String? {
        guard let text = value as? String, text.unicodeScalars.count <= max else { return nil }
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .control
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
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

    static let maxRefusalCodeLength = 64

    /// One reply; nil when its ID is missing or its text empty. Its images are kept only when
    /// their links are on `imageBase`'s host (none without one); `imagesRefused`'s `code` is
    /// kept as a short string.
    package static func parse(_ value: Any?, imageBase: APIBase? = nil) -> PinReply? {
        guard let object = value as? [String: Any],
              let id = PinsJSON.string(object["id"], max: maxIdLength),
              let text = PinsJSON.text(object["text"], max: PinThread.maxReplyLength), !text.isEmpty else { return nil }
        let refused = (object["imagesRefused"] as? [String: Any]).flatMap {
            PinsJSON.string($0["code"], max: maxRefusalCodeLength)
        }
        let author = PinAuthor.parse(object["author"])
        return PinReply(id: id, author: author, text: text,
                        createdAt: PinsJSON.date(object["createdAt"]),
                        images: PinImage.parseList(object["images"], base: imageBase),
                        imagesRefused: refused, editedAt: PinsJSON.date(object["editedAt"]),
                        byline: PinByline.parse(object["byline"]),
                        reactions: PinReaction.parseList(object["reactions"]),
                        isNew: PinsJSON.bool(object["isNew"]) ?? false,
                        // The team's reply on a review pin only: its member's name and initials.
                        teamByline: author == .team ? ReviewPinByline.parse(object["teamByline"]) : nil)
    }

    /// `POST /v1/sdk/feedback/{id}/replies`'s answer.
    package static func parse(json data: Data, imageBase: APIBase? = nil) -> PinReply? {
        parse(PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes), imageBase: imageBase)
    }
}

extension PinThread {
    package static let maxCommentLength = 5000

    /// `GET /v1/sdk/feedback/{id}/thread`'s answer; nil when it isn't an object with an ID. Bad
    /// replies are dropped; the newest `maxReplies` are kept, oldest first. Images are kept only
    /// when their links are on `imageBase`'s host (none without one).
    package static func parse(_ data: Data, imageBase: APIBase? = nil) -> PinThread? {
        guard let object = PinsJSON.object(data, maxBytes: APIRequests.maxThreadResponseBytes),
              let rawId = object["id"] as? String, let id = APIRequests.validFeedbackId(rawId) else { return nil }
        let replies = ((object["replies"] as? [Any]) ?? []).compactMap { PinReply.parse($0, imageBase: imageBase) }
        return PinThread(id: id, author: PinAuthor.parseThreadAuthor(object["author"]),
                         comment: PinsJSON.text(object["comment"], max: maxCommentLength) ?? "",
                         statusId: PinsJSON.string(object["statusId"], max: PinStatus.maxIdLength),
                         type: (object["type"] as? String).flatMap(FeedbackType.init(rawValue:)),
                         version: PinsJSON.string(object["version"], max: PinSummary.maxVersionLength),
                         createdAt: PinsJSON.date(object["createdAt"]),
                         upvotes: PinsJSON.integer(object["upvotes"], in: 0...PinSummary.maxCount) ?? 0,
                         upvoted: PinsJSON.bool(object["upvoted"]) ?? false,
                         replies: Array(replies.suffix(maxReplies)),
                         reactions: PinReaction.parseList(object["reactions"]),
                         images: PinImage.parseList(object["images"], base: imageBase),
                         editedAt: PinsJSON.date(object["editedAt"]),
                         byline: PinByline.parse(object["byline"]),
                         fixed: PinsJSON.bool(object["fixed"]) ?? false,
                         fixedIn: PinSummary.fixedIn(object))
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

extension ReactionState {
    /// The reaction routes' answer; nil without `upvotes` and `upvoted`, or without a
    /// `reactions` list that is empty (an emoji call's answer once nothing is left) or holds a
    /// valid reaction.
    package static func parse(_ data: Data) -> ReactionState? {
        guard let object = PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes),
              let upvotes = PinsJSON.integer(object["upvotes"], in: 0...PinSummary.maxCount),
              let upvoted = PinsJSON.bool(object["upvoted"]),
              let list = object["reactions"] as? [Any] else { return nil }
        let reactions = PinReaction.parseList(list)
        guard !reactions.isEmpty || list.isEmpty else { return nil }
        return ReactionState(reactions: reactions, upvotes: upvotes, upvoted: upvoted)
    }
}

extension ReplyReactionState {
    /// The reply reaction routes' answer; nil when it isn't an object with a `reactions` list.
    /// An empty list is valid: the reply has none now.
    package static func parse(_ data: Data) -> ReplyReactionState? {
        guard let object = PinsJSON.object(data, maxBytes: HTTPTransport.maxResponseBytes),
              object["reactions"] is [Any] else { return nil }
        return ReplyReactionState(reactions: PinReaction.parseList(object["reactions"]))
    }
}

extension PinReaction {
    /// The most entries read from an answer's `reactions` (the rest are ignored): the spec's 20,
    /// the different emoji a comment takes, 👍 among them, and one more for an older server,
    /// which listed the feedback's upvotes as a 21st.
    static let maxEntriesRead = 21

    /// `reactions` (`SdkReactions`): empty when missing, not a list or without a valid entry.
    /// Otherwise the five in the spec's order (one the answer left out counts 0, not given), then
    /// every other emoji given (`count` above 0 or the caller's), in the answer's order. An entry
    /// is read by its old key (`reaction`), else by its `emoji` (exactly one emoji, at most 32
    /// bytes); anything else and repeats are dropped.
    package static func parseList(_ value: Any?) -> [PinReaction] {
        guard let list = value as? [Any] else { return [] }
        var found: [PinReactionKey: PinReaction] = [:]
        var others: [PinReactionKey] = []
        for item in list.prefix(maxEntriesRead) {
            guard let object = item as? [String: Any],
                  let key = (object["reaction"] as? String).flatMap(PinReactionKey.legacy(key:))
                    ?? (object["emoji"] as? String).flatMap(PinReactionKey.init(emoji:)),
                  found[key] == nil else { continue }
            let reaction = PinReaction(key: key, count: PinsJSON.integer(object["count"], in: 0...PinSummary.maxCount) ?? 0,
                                       reacted: PinsJSON.bool(object["reacted"]) ?? false)
            if !key.isLegacy {
                guard reaction.count > 0 || reaction.reacted else { continue }
                others.append(key)
            }
            found[key] = reaction
        }
        guard !found.isEmpty else { return [] }
        return PinReactionKey.allCases.map { found[$0] ?? PinReaction(key: $0) } + others.compactMap { found[$0] }
    }
}

extension PinImage {
    static let maxIdLength = 64
    static let maxURLLength = 2048
    static let maxSide = 2048

    /// `images`: at most `PinThread.maxImages`, each on `base`'s host; empty without a base.
    package static func parseList(_ value: Any?, base: APIBase?) -> [PinImage] {
        guard let base, let list = value as? [Any] else { return [] }
        var seen = Set<String>()
        var images: [PinImage] = []
        for item in list.prefix(PinThread.maxImages * 4) {
            guard let image = parse(item, base: base), !seen.contains(image.id) else { continue }
            seen.insert(image.id)
            images.append(image)
            if images.count == PinThread.maxImages { break }
        }
        return images
    }

    /// One image (`SdkImage`); nil when its ID, link or size is missing or malformed, or its link
    /// isn't on the API's own host (`url(_:base:)`).
    package static func parse(_ value: Any?, base: APIBase) -> PinImage? {
        guard let object = value as? [String: Any],
              let id = PinsJSON.string(object["id"], max: maxIdLength),
              let url = url(object["url"], base: base),
              let width = PinsJSON.integer(object["width"], in: 0...maxSide), width >= 1,
              let height = PinsJSON.integer(object["height"], in: 0...maxSide), height >= 1 else { return nil }
        return PinImage(id: id, url: url, width: width, height: height)
    }

    /// An image link the SDK loads: absolute, at most 2,048 characters, no user, on `base`'s
    /// scheme, host and port (so `https`, or `http` only when the API itself is on loopback);
    /// in debug builds, also the debug stub's image host while it is on. Anything else is nil.
    package static func url(_ value: Any?, base: APIBase) -> URL? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= maxURLLength,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        #if DEBUG
        if let stub = debugImageHost, host == stub, scheme == "http" || scheme == "https" { return url }
        #endif
        guard scheme == base.scheme, host == base.host,
              (url.port ?? defaultPort(scheme)) == (base.port ?? defaultPort(base.scheme)) else { return nil }
        return url
    }

    private static func defaultPort(_ scheme: String) -> Int {
        scheme == "http" ? 80 : 443
    }
}

#if DEBUG
extension PinImage {
    /// Debug builds only: the debug stub's image host, accepted besides the API's own while the
    /// stub network is on (set by FeedbackUI). Any thread.
    package static var debugImageHost: String? {
        get { debugImageHostBox.value }
        set { debugImageHostBox.value = newValue }
    }

    private static let debugImageHostBox = PinImageHostBox()
}

private final class PinImageHostBox: @unchecked Sendable {
    private let lock = NSLock()
    private var host: String?
    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return host }
        set { lock.lock(); host = newValue?.lowercased(); lock.unlock() }
    }
}
#endif
