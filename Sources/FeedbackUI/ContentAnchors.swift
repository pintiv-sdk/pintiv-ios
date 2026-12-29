@_spi(PintivWrapper) import FeedbackCore
import FeedbackNetwork
import UIKit

/// Pins on what a wrapper SDK answered for (`PintivContentHook`): an element of a Capacitor app's
/// page, a widget of a Flutter view. The anchor's target is `content:<route>/<id>`: the route the
/// element is in (its `/` written as `.`; `_` for none) and the wrapper's key or identifier (an
/// AnchorPath: a web element's ids, test ids, stable classes and tags, a widget's key), never text.
/// Placed again from the last answer of the wrapper's view (the screenshot's, asked when feedback
/// opens). An anchor that scrolls (Flutter sends its scrolling ancestor's offset) also records it,
/// with the container `content:<route>/scroll:/<axis>`: when the anchor is in no answer any more (a
/// lazy list let its row go), the pin moves by how far that container scrolled since, as a native
/// list's pin does (`PinPlacer`'s step 3).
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
        var best: (target: String, rect: CGRect, area: CGFloat, anchor: PintivContentAnchor)?
        for candidate in answer.anchors where candidate.visible {
            guard let rect = candidate.box.rect, rect.width > 0, rect.height > 0, rect.contains(local),
                  let target = target(route: candidate.route, id: candidate.id, source: candidate.source) else { continue }
            let area = rect.width * rect.height
            if best == nil || area < (best?.area ?? .infinity) { best = (target, rect, area, candidate) }
        }
        guard let best else { return nil }
        let frame = view.convert(best.rect, to: window)
        let offset = PinAnchorMath.offset(of: point, in: frame)
        let anchor = PinAnchor(target: best.target, offsetX: offset.x, offsetY: offset.y,
                               scroll: scroll(of: best.anchor, viewSize: view.bounds.size))
        // Within 1 KB: without its scroll when only that is too much; nil when the target alone is.
        guard let fitted = PinAnchorMath.fitted(anchor), fitted.target == best.target else { return nil }
        return fitted
    }

    // MARK: Scrolled content

    /// The source a content scroll container is named with (`content:<route>/scroll:/<axis>`): never
    /// one a wrapper sends (Flutter's are `key` and `semantics`), so it can't be an anchor's target.
    static let scrollSource = "scroll"
    /// The spec's largest scroll offset and content side (`PinAnchor.scroll`).
    static let maxScrollValue = 10_000_000.0

    /// The scroll container of the anchors in `route` that scroll along `axis` (`vertical` or
    /// `horizontal`): `content:<route>/scroll:/<axis>`. Nil for another axis or none.
    static func scrollContainer(route: String?, axis: String?) -> String? {
        guard let axis, axis == "vertical" || axis == "horizontal" else { return nil }
        return target(route: route, id: axis, source: scrollSource)
    }

    /// The offset along `axis` as a point (the other side 0), kept within the spec's 0 to 10,000,000
    /// (an overscroll's negative offset as 0). Nil for a number that isn't finite or another axis.
    static func scrollPoint(_ offset: Double?, axis: String?) -> CGPoint? {
        guard let offset, offset.isFinite, axis == "vertical" || axis == "horizontal" else { return nil }
        let value = CGFloat(min(max(offset, 0), maxScrollValue))
        return axis == "vertical" ? CGPoint(x: 0, y: value) : CGPoint(x: value, y: 0)
    }

    /// A pin's `scroll` from the anchor it was dropped on: its scrolling ancestor's
    /// offset, so the pin keeps its place by that offset once a lazy list has let the anchor's row go
    /// (the row is then in no answer). The content size isn't in the answer: the view's size stands
    /// in for it (the scale the team's views read offsets in; a vertical list is as wide as its view).
    /// Nil when the anchor doesn't scroll, or the view has no size.
    static func scroll(of anchor: PintivContentAnchor, viewSize: CGSize) -> PinAnchor.Scroll? {
        guard let container = scrollContainer(route: anchor.route, axis: anchor.scrollAxis),
              let point = scrollPoint(anchor.scrollOffset, axis: anchor.scrollAxis),
              viewSize.width.isFinite, viewSize.height.isFinite, viewSize.width > 0, viewSize.height > 0 else { return nil }
        return PinAnchor.Scroll(container: container, offsetX: Double(point.x), offsetY: Double(point.y),
                                contentWidth: min(Double(viewSize.width), maxScrollValue),
                                contentHeight: min(Double(viewSize.height), maxScrollValue))
    }

    /// A content scroll container now: its view, its offset (as `scrollPoint`) and the stems of the
    /// anchors in it (`stem`).
    struct ScrollLocated {
        weak var view: UIView?
        let offset: CGPoint
        var stems: Set<String> = []
    }

    /// A target's last level without its trailing digits (`row-20` is `row-`): a list's rows share
    /// it. A pin is placed by a container's offset only when an anchor of the same stem is in it now,
    /// so another list on the same route and axis (another tab's) never moves it.
    static func stem(of target: String) -> String {
        let last = target.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? target
        return String(String.UnicodeScalarView(last.unicodeScalars.reversed().drop { ("0"..."9").contains($0) }.reversed()))
    }

    /// Every content scroll container of the last answers of the wrapper views in `window`, with its
    /// offset now. A container whose anchors disagree (two lists on one route and axis, scrolled
    /// apart, or in two views) is left out: which one the pin was in can't be told, so the pin goes by
    /// its screenshot position, as before. With a `scope` (the sheet on top), only the wrapper views in
    /// it count: the screen under the sheet, with a list on the same route and axis, never makes the
    /// sheet's container ambiguous.
    @MainActor
    @_optimize(size)
    static func scrollIndex(in window: UIWindow, answers: PintivContentAnswers,
                            scope: UIView? = nil) -> [String: ScrollLocated] {
        var index: [String: ScrollLocated] = [:]
        var ambiguous: Set<String> = []
        for (view, answer) in answers.validEntries() where view.window === window && isView(view, in: scope) {
            for candidate in answer.anchors {
                guard let container = scrollContainer(route: candidate.route, axis: candidate.scrollAxis),
                      !ambiguous.contains(container),
                      let point = scrollPoint(candidate.scrollOffset, axis: candidate.scrollAxis),
                      let target = target(route: candidate.route, id: candidate.id, source: candidate.source) else { continue }
                if let kept = index[container] {
                    if kept.view !== view || abs(kept.offset.x - point.x) > 0.5 || abs(kept.offset.y - point.y) > 0.5 {
                        index[container] = nil
                        ambiguous.insert(container)
                    } else {
                        index[container]?.stems.insert(stem(of: target))
                    }
                } else {
                    index[container] = ScrollLocated(view: view, offset: point, stems: [stem(of: target)])
                }
            }
        }
        return index
    }

    /// Where a `content:` scroll container is now, for a pin on `target`: its offset and where its
    /// view can be seen (window points). Nil when no anchor of the last answers scrolls in it, it's
    /// ambiguous, or none of its anchors has the target's stem (another list).
    @MainActor
    @_optimize(size)
    static func locateScroll(_ container: String, for target: String, in window: UIWindow, resolver: PinTargetResolver,
                             answers: PintivContentAnswers? = nil) -> (offset: CGPoint, visible: CGRect)? {
        guard container.hasPrefix(prefix) else { return nil }
        let index: [String: ScrollLocated]
        if let answers {
            index = scrollIndex(in: window, answers: answers, scope: resolver.scope)
        } else if let kept = resolver.contentScrolls {
            index = kept
        } else {
            index = scrollIndex(in: window, answers: PintivContentHook.lastAnswers, scope: resolver.scope)
            resolver.contentScrolls = index
        }
        guard let found = index[container], found.stems.contains(stem(of: target)), let view = found.view,
              view.window === window, resolver.inScope(view) else { return nil }
        let visible = resolver.visibleArea(from: view).intersection(view.convert(view.bounds, to: window))
        return (found.offset, visible.isNull ? .zero : visible)
    }

    /// A target's view and rect (in the view), from the last answers: built once per placement pass.
    struct Located {
        weak var view: UIView?
        let rect: CGRect
        /// Whether any of it is on screen, as the wrapper measured it (inside what clips it).
        var shows = true
    }

    /// Every `content:` target of the last answers of the wrapper views in `window`, the first answer's
    /// rect for a target listed twice. With a `scope` (the sheet on top), only the wrapper views in it
    /// count: a target the screen under the sheet also lists is never taken from there.
    @MainActor
    @_optimize(size)
    static func targetIndex(in window: UIWindow, answers: PintivContentAnswers,
                            scope: UIView? = nil) -> [String: Located] {
        var index: [String: Located] = [:]
        for (view, answer) in answers.validEntries() where view.window === window && isView(view, in: scope) {
            for candidate in answer.anchors {
                guard let rect = candidate.box.rect,
                      let target = target(route: candidate.route, id: candidate.id, source: candidate.source),
                      index[target] == nil else { continue }
                index[target] = Located(view: view, rect: rect, shows: candidate.visible)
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
            index = targetIndex(in: window, answers: answers, scope: resolver.scope)
        } else if let kept = resolver.contentTargets {
            index = kept
        } else {
            index = targetIndex(in: window, answers: PintivContentHook.lastAnswers, scope: resolver.scope)
            resolver.contentTargets = index
        }
        guard let found = index[target], let view = found.view, view.window === window, resolver.inScope(view) else {
            return nil
        }
        let viewFrame = view.convert(view.bounds, to: window)
        let visible = resolver.visibleArea(from: view).intersection(viewFrame)
        let frame = view.convert(found.rect, to: window)
        let area = visible.isNull ? CGRect.zero : visible
        return PinTargetResolver.Location(frame: frame, visible: found.shows ? area : hiding(frame, from: area))
    }

    /// The part of `area` (window points) a pin on `frame` can show in when the wrapper says none of
    /// the target is on screen (a row scrolled under a bar that doesn't scroll, still inside the view):
    /// `area` cut off at the frame's edge, on the side of the frame, so the pin goes to the edge marker
    /// ("above" or "below") instead of floating over what covers it. `area` as it is when the frame
    /// is already outside it.
    static func hiding(_ frame: CGRect, from area: CGRect) -> CGRect {
        guard area.width > 0, area.height > 0, frame.intersects(area), frame.minY.isFinite, frame.maxY.isFinite else {
            return area
        }
        if frame.midY < area.midY {
            let top = min(max(area.minY, frame.maxY + 0.5), area.maxY)
            return CGRect(x: area.minX, y: top, width: area.width, height: max(0, area.maxY - top))
        }
        let bottom = max(min(area.maxY, frame.minY - 0.5), area.minY)
        return CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, bottom - area.minY))
    }

    /// Whether `view` is `scope` or inside it (always, with no scope), as `PinTargetResolver.inScope`.
    @MainActor
    private static func isView(_ view: UIView, in scope: UIView?) -> Bool {
        guard let scope else { return true }
        return view === scope || view.isDescendant(of: scope)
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
