@_spi(PintivWrapper) import FeedbackCore
import FeedbackNetwork
import UIKit

/// Pins on what a wrapper SDK answered for (`PintivContentHook`): an element of a Capacitor app's
/// page, a widget of a Flutter view. The anchor's target is `content:<route>/<id>`: the route the
/// element is in (its `/` written as `.`; `_` for none) and the wrapper's key or identifier (an
/// AnchorPath: a web element's ids, test ids, stable classes and tags, a widget's key), never text.
/// Placed again from the last answer of the wrapper's view (the screenshot's, asked when feedback
/// opens).
enum ContentAnchoring {
    static let prefix = "content:"
    /// The longest route segment (the spec's AnchorPath segment: 64 characters).
    static let maxSegment = 64

    /// The anchor for `point` (window points) when `deepest` is inside a view a wrapper answered for
    /// and an anchor of its last answer holds the point: the smallest one on screen. Nil otherwise
    /// (the native anchor is used then).
    @MainActor
    @_optimize(size)
    static func capture(at point: CGPoint, deepest: UIView, in window: UIWindow,
                        answers: PintivContentAnswers? = nil) -> PinAnchor? {
        let entries = (answers ?? PintivContentHook.lastAnswers).validEntries()
        guard !entries.isEmpty else { return nil }
        var current: UIView? = deepest
        var steps = 0
        while let view = current, view !== window, steps < PinViewTree.maxDepth {
            if let answer = entries.first(where: { $0.0 === view })?.1 {
                return anchor(at: point, in: view, answer: answer, window: window)
            }
            current = view.superview
            steps += 1
        }
        return nil
    }

    @MainActor
    @_optimize(size)
    private static func anchor(at point: CGPoint, in view: UIView, answer: PintivContentAnswer,
                               window: UIWindow) -> PinAnchor? {
        let local = view.convert(point, from: window)
        var best: (target: String, rect: CGRect, area: CGFloat)?
        for candidate in answer.anchors where candidate.visible {
            guard let rect = candidate.box.rect, rect.width > 0, rect.height > 0, rect.contains(local),
                  let target = target(route: candidate.route, id: candidate.id, source: candidate.source) else { continue }
            let area = rect.width * rect.height
            if best == nil || area < (best?.area ?? .infinity) { best = (target, rect, area) }
        }
        guard let best else { return nil }
        let frame = view.convert(best.rect, to: window)
        let offset = PinAnchorMath.offset(of: point, in: frame)
        let anchor = PinAnchor(target: best.target, offsetX: offset.x, offsetY: offset.y, scroll: nil)
        guard PinAnchorMath.encodedBytes(anchor) <= PinAnchor.maxEncodedBytes,
              best.target.unicodeScalars.count <= PinAnchorMath.maxTargetLength else { return nil }
        return anchor
    }

    /// A target's view and rect (in the view), from the last answers: built once per placement pass.
    struct Located {
        weak var view: UIView?
        let rect: CGRect
    }

    /// Every `content:` target of the last answers of the wrapper views in `window`, the first answer's
    /// rect for a target listed twice.
    @MainActor
    @_optimize(size)
    static func targetIndex(in window: UIWindow, answers: PintivContentAnswers) -> [String: Located] {
        var index: [String: Located] = [:]
        for (view, answer) in answers.validEntries() where view.window === window {
            for candidate in answer.anchors {
                guard let rect = candidate.box.rect,
                      let target = target(route: candidate.route, id: candidate.id, source: candidate.source),
                      index[target] == nil else { continue }
                index[target] = Located(view: view, rect: rect)
            }
        }
        return index
    }

    /// Where a `content:` target is now, from the last answer of a wrapper's view in `window`. Nil
    /// when no answer lists it (the pin then goes by its screenshot position). The resolver keeps the
    /// targets' index for its pass, so 200 pins cost one walk of the answers.
    @MainActor
    @_optimize(size)
    static func locate(_ target: String, in window: UIWindow, resolver: PinTargetResolver,
                       answers: PintivContentAnswers? = nil) -> PinTargetResolver.Location? {
        guard target.hasPrefix(prefix) else { return nil }
        let index: [String: Located]
        if let answers {
            index = targetIndex(in: window, answers: answers)
        } else if let kept = resolver.contentTargets {
            index = kept
        } else {
            index = targetIndex(in: window, answers: PintivContentHook.lastAnswers)
            resolver.contentTargets = index
        }
        guard let found = index[target], let view = found.view, view.window === window else { return nil }
        let viewFrame = view.convert(view.bounds, to: window)
        let visible = resolver.visibleArea(from: view).intersection(viewFrame)
        return PinTargetResolver.Location(frame: view.convert(found.rect, to: window), visible: visible.isNull ? .zero : visible)
    }

    /// The most id levels kept (the route takes one, a source other than `key` another: 24 in all).
    static let maxIdLevels = 22

    /// `content:<route>/<id>` (`content:<route>/<source>:/<id>` for a source other than nil or `key`), the
    /// id made an AnchorPath: each level's other characters an AnchorPath can't hold as `_`, a level that
    /// starts with a digit or `-` behind `_`, at most 64 characters a level, its deepest 22 levels; the
    /// route's 7th digit in a row as `_`. Nil for an id that reads as text or data (white space, `@`, 7
    /// digits in a row), an empty one, or when the result still isn't an AnchorPath.
    @_optimize(size)
    static func target(route: String?, id: String, source: String? = nil) -> String? {
        // What reads as text or data is refused, never rewritten: white space, `@`, 7 digits in a row.
        guard !id.unicodeScalars.contains(where: { $0 == "@" || CharacterSet.whitespacesAndNewlines.contains($0) }),
              breakingDigitRuns(id) == id else { return nil }
        let levels = id.split(separator: "/", omittingEmptySubsequences: true).suffix(maxIdLevels).map { level($0) }
        guard !levels.isEmpty else { return nil }
        var parts = [breakingDigitRuns(prefix + routeSegment(route))]
        if let source, source != "key", !source.isEmpty { parts.append(level(Substring(source)) + ":") }
        parts.append(contentsOf: levels)
        let target = parts.joined(separator: "/")
        return AnchorPathCheck.isValid(target) ? target : nil
    }

    /// One id level as an AnchorPath segment (its `[n]` index kept when it is one).
    @_optimize(size)
    static func level(_ raw: Substring) -> String {
        var body = raw
        var index = ""
        if raw.hasSuffix("]"), let open = raw.lastIndex(of: "[") {
            let digits = raw[raw.index(after: open)..<raw.index(before: raw.endIndex)]
            if (1...4).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                index = String(raw[open...])
                body = raw[..<open]
            }
        }
        var out = ""
        for scalar in body.unicodeScalars {
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "_", ".", ":", "-": out.unicodeScalars.append(scalar)
            default: out.append("_")
            }
        }
        if let first = out.unicodeScalars.first, !(("a"..."z").contains(first) || ("A"..."Z").contains(first) || first == "_") {
            out = "_" + out
        }
        if out.isEmpty { out = "_" }
        if out.unicodeScalars.count > maxSegment { out = String(String.UnicodeScalarView(out.unicodeScalars.prefix(maxSegment))) }
        return out + index
    }

    /// The same text with every 7th digit in a row written as `_` (the spec refuses 7 digits in a row).
    @_optimize(size)
    static func breakingDigitRuns(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var run = 0
        for scalar in text.unicodeScalars {
            if ("0"..."9").contains(scalar) {
                run += 1
                if run == 7 {
                    out.append("_")
                    run = 0
                    continue
                }
            } else {
                run = 0
            }
            out.append(scalar)
        }
        return String(out)
    }

    /// The route as one AnchorPath segment's tail: `/` as `.`, any character an AnchorPath segment
    /// can't hold as `_`, the leading `/` dropped, at most what fits after `content:`; `_` for none.
    @_optimize(size)
    static func routeSegment(_ route: String?) -> String {
        guard let route else { return "_" }
        var out = ""
        for scalar in route.unicodeScalars {
            if out.isEmpty && scalar == "/" { continue }
            switch scalar {
            case "/": out.append(".")
            case "a"..."z", "A"..."Z", "0"..."9", "_", ".", ":", "-": out.unicodeScalars.append(scalar)
            default: out.append("_")
            }
        }
        if out.hasSuffix(".") { out.removeLast() }
        let room = maxSegment - prefix.count
        if out.unicodeScalars.count > room { out = String(String.UnicodeScalarView(out.unicodeScalars.prefix(room))) }
        return out.isEmpty ? "_" : out
    }
}

/// The spec's `AnchorPath`: `/`-separated segments, at most 24; each starts with a letter or `_`,
/// then up to 63 letters, digits, `_`, `.`, `:` or `-`, and may end in `[1234]`; never 7 digits in
/// a row; at most 1,024 characters.
enum AnchorPathCheck {
    @_optimize(size)
    static func isValid(_ value: String) -> Bool {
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
    private static func isSegment(_ scalars: [Unicode.Scalar]) -> Bool {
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
