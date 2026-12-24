import CoreGraphics
import UIKit

/// Busy spots in pin mode: pins whose circles would overlap on screen
/// group into one bubble with the count; a tap spreads them around the spot. Pure: pin mode's
/// layout pass calls it with the pins' centers and circle sizes as drawn.
enum PinClusters {
    /// How far apart spread pins' centers are at least: their 44 pt touch targets never overlap.
    static let spreadSpacing: CGFloat = 44
    /// Where the first spread pin sits on its ring, in degrees (0 is to the right, clockwise on
    /// screen), as the design places it: up and to the left.
    static let spreadStartDegrees: CGFloat = -150
    /// The spread disc reaches this far past the outermost pins' circles.
    static let discMargin: CGFloat = 4
    /// Rings tried at most when spreading (a bound on the work; 200 pins fit well before it).
    static let maxRings = 40

    /// Two circles overlap: their centers are closer than the sum of their radii (circles that
    /// only touch don't, rounding aside: a thousandth of a point is "touching").
    static func overlaps(_ a: CGPoint, diameter da: CGFloat, _ b: CGPoint, diameter db: CGFloat) -> Bool {
        let reach = (da + db) / 2 - 0.001
        let dx = a.x - b.x, dy = a.y - b.y
        return dx * dx + dy * dy < reach * reach
    }

    /// The groups of pins whose circles overlap, chains included (A over B and B over C is one
    /// group, even when A and C don't touch): indices into `centers`, ascending, groups ordered by
    /// their first index. Single pins aren't listed. `excluded` pins (the one whose thread is open)
    /// and pins at non-finite points never group. O(n²) with a union-find; pins are at most 200.
    static func groups(centers: [CGPoint], diameters: [CGFloat], excluded: Set<Int> = []) -> [[Int]] {
        let count = min(centers.count, diameters.count)
        guard count > 1 else { return [] }
        var parent = Array(0..<count)
        func root(_ index: Int) -> Int {
            var node = index
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        func usable(_ index: Int) -> Bool {
            !excluded.contains(index) && centers[index].x.isFinite && centers[index].y.isFinite
                && diameters[index].isFinite && diameters[index] > 0
        }
        for i in 0..<count where usable(i) {
            for j in (i + 1)..<count where usable(j) {
                guard overlaps(centers[i], diameter: diameters[i], centers[j], diameter: diameters[j]) else { continue }
                let a = root(i), b = root(j)
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        var byRoot: [Int: [Int]] = [:]
        for index in 0..<count where usable(index) { byRoot[root(index), default: []].append(index) }
        return byRoot.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    }

    /// The middle of a group's centers: where its bubble shows and its pins spread from.
    static func spot(of members: [Int], centers: [CGPoint]) -> CGPoint {
        let points = members.filter { centers.indices.contains($0) }.map { centers[$0] }
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// A group spread out: its pins' centers in the group's order, the disc behind them.
    struct Spread: Equatable {
        var center: CGPoint
        var discRadius: CGFloat
        var positions: [CGPoint]
    }

    /// Places `count` pins on rings around `spot`: the first ring 44 pt out, as many on each ring
    /// as fit 44 pt apart (the last ring's pins evenly spaced), the next ring 44 pt further out, so
    /// no two touch targets overlap. The spot moves in so the rings stay inside `bounds` (less half
    /// a touch target); on a screen too small for them, a ring's points outside it are skipped
    /// for the next ring's. Only when every ring up to `maxRings` is full do leftover pins sit at
    /// the center (more pins than the screen holds).
    static func spread(count: Int, around spot: CGPoint, within bounds: CGRect,
                       pinDiameter: CGFloat = 28) -> Spread {
        let spacing = spreadSpacing
        let area = bounds.insetBy(dx: spacing / 2, dy: spacing / 2)
        let safeSpot = CGPoint(x: spot.x.isFinite ? spot.x : bounds.midX, y: spot.y.isFinite ? spot.y : bounds.midY)
        guard count > 0, !area.isNull, area.width >= 0, area.height >= 0, bounds.width.isFinite, bounds.height.isFinite else {
            return Spread(center: safeSpot, discRadius: pinDiameter / 2 + discMargin,
                          positions: Array(repeating: safeSpot, count: max(0, count)))
        }
        // The rings this many pins need, to move the spot in by the outermost one.
        var rings = 0, room = 0
        while room < count, rings < maxRings {
            rings += 1
            room += capacity(radius: spacing * CGFloat(rings))
        }
        let outer = spacing * CGFloat(rings)
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, _ middle: CGFloat) -> CGFloat {
            low <= high ? min(max(value, low), high) : middle
        }
        let center = CGPoint(x: clamp(safeSpot.x, area.minX + outer, area.maxX - outer, area.midX),
                             y: clamp(safeSpot.y, area.minY + outer, area.maxY - outer, area.midY))
        let start = spreadStartDegrees * .pi / 180
        func point(radius: CGFloat, angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        var positions: [CGPoint] = []
        var ring = 0
        while positions.count < count, ring < maxRings {
            ring += 1
            let radius = spacing * CGFloat(ring)
            let slots = capacity(radius: radius)
            let remaining = count - positions.count
            let all = (0..<slots).map { point(radius: radius, angle: start + 2 * .pi * CGFloat($0) / CGFloat(slots)) }
            if remaining <= slots {
                // The last ring: its pins evenly spaced, when they all fit on screen.
                let even = (0..<remaining).map {
                    point(radius: radius, angle: start + 2 * .pi * CGFloat($0) / CGFloat(remaining))
                }
                if even.allSatisfy(area.contains) {
                    positions += even
                    break
                }
            }
            positions += all.filter(area.contains).prefix(remaining)
        }
        if positions.count < count {
            positions += Array(repeating: center, count: count - positions.count)
        }
        let farthest = positions.map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? 0
        return Spread(center: center, discRadius: farthest + pinDiameter / 2 + discMargin, positions: positions)
    }

    /// How many pins fit on a ring of `radius` with their centers `spreadSpacing` apart.
    static func capacity(radius: CGFloat) -> Int {
        guard radius.isFinite, radius > 0 else { return 1 }
        let half = min(1, spreadSpacing / (2 * radius))
        let slots = Int((CGFloat.pi / asin(half) + 1e-6).rounded(.down))
        return max(1, min(slots, 512))
    }
}

/// One bubble: a filled accent circle (36 pt, a 2 pt ring in the accent's edge color: white, or the
/// dark ink on a light accent, as its count; a soft shadow) with the count of
/// the pins under it. Its touch target is 44 pt. VoiceOver reads it as one element ("4 pins");
/// activating it spreads them.
final class PinClusterBubbleView: UIControl {
    static let diameter: CGFloat = 36
    static let touchSide: CGFloat = 44

    private let circle = UIView()
    let label = UILabel()
    /// The pins under it, as pin mode keys them.
    var members: [PinsModeController.ClusterMember] = []

    /// The ring's and the count's color (`PinEdge`).
    private var edgeColor: UIColor

    init(theme: PintivTheme) {
        edgeColor = PinEdge.color(on: theme.primary)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.touchSide, height: Self.touchSide))
        circle.isUserInteractionEnabled = false
        circle.backgroundColor = theme.primary
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.borderWidth = 2
        applyRingColor()
        // The design's shadow: #040838 at 20 %, 2 pt down, a 6 pt blur.
        circle.layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        circle.layer.shadowOpacity = 0.2
        circle.layer.shadowRadius = 3
        circle.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(circle)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.textColor = edgeColor
        circle.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = AnswersPinsStrings.clusterHint
        accessibilityIdentifier = "pintiv.cluster"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// A fresh config's Branding: the accent fill, its ring and count in the new edge color.
    func apply(theme: PintivTheme) {
        edgeColor = PinEdge.color(on: theme.primary)
        circle.backgroundColor = theme.primary
        label.textColor = edgeColor
        applyRingColor()
    }

    func setCount(_ count: Int) {
        label.text = "\(count)"
        accessibilityLabel = AnswersPinsStrings.clusterLabel(count)
    }

    private func applyRingColor() {
        circle.layer.borderColor = edgeColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.diameter
        circle.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        label.frame = circle.bounds.insetBy(dx: 4, dy: 4)
    }

    /// The visible circle, in the superview's coordinates.
    var circleFrame: CGRect {
        CGRect(x: center.x - Self.diameter / 2, y: center.y - Self.diameter / 2, width: Self.diameter, height: Self.diameter)
    }
}

/// The words of the reply dot, fixed pins and bubbles, as VoiceOver reads them.
enum AnswersPinsStrings {
    static let newReply = "New reply"
    static let fixed = "Fixed"
    /// What a fixed pin shows instead of its number.
    static let fixedMark = "✓"
    static let clusterHint = "Spreads them out."

    /// "4 pins" (a bubble).
    static func clusterLabel(_ count: Int) -> String { count == 1 ? "1 pin" : "\(count) pins" }

    /// "Pin 2, Fixed: …", "Your pin 1, New reply: …": the pin's label with what its look says.
    static func pinLabel(number: Int, preview: String, mine: Bool, fixed: Bool, newReply: Bool) -> String {
        var name = mine ? "Your pin \(number)" : "Pin \(number)"
        if fixed { name += ", \(Self.fixed)" }
        if newReply { name += ", \(Self.newReply)" }
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? name : "\(name): \(trimmed)"
    }
}

/// Pin mode's bubbles: the views (kept and reused, never made per layout pass), which pins hide in
/// one, the bubble spread out, and the reply dots already reported.
@MainActor
final class PinClusterState {
    /// Bubble views, reused; those past the current bubbles hide (their `members` empty).
    var bubbles: [PinClusterBubbleView] = []
    /// The pins hidden inside a bubble right now.
    var hidden: Set<PinsModeController.ClusterMember> = []
    /// The bubble spread out, its pins in order (numbered pins by number, then review pins); nil:
    /// none.
    var spread: [PinsModeController.ClusterMember]? {
        didSet { if (oldValue == nil) != (spread == nil) { onSpreadChanged?() } }
    }
    /// Called when a bubble spreads out or its pins group again (the hint makes way meanwhile).
    var onSpreadChanged: (() -> Void)?
    /// A bubble is spread out now.
    var isSpread: Bool { spread != nil }
    /// Where the spread pins sit, as last laid out.
    var spreadLayout: PinClusters.Spread?
    /// The translucent accent disc behind spread pins (takes no touches: a tap on it is "outside").
    let disc = UIView()
    /// The person's own pins whose reply dot was reported shown in this pin mode.
    var replyDotsReported: Set<String> = []

    init() {
        disc.isUserInteractionEnabled = false
        disc.isAccessibilityElement = false
        disc.isHidden = true
        disc.accessibilityIdentifier = "pintiv.cluster.spread"
    }
}

extension PinsModeController {
    /// A pin that can group: a numbered pin or one of App Review's review pins, by id.
    enum ClusterMember: Hashable {
        case pin(String)
        case review(String)
    }

    /// The pin whose thread is open, if it's one that groups.
    var openClusterMember: ClusterMember? {
        switch threadAnchor {
        case .pin(let id)?: return .pin(id)
        case .reviewPin(let id)?: return .review(id)
        default: return nil
        }
    }

    /// Groups the pins as they are placed now (called by `layout`, after the pins' centers are
    /// set): overlapping ones hide under a bubble at their middle, or sit on the spread rings when
    /// their bubble is the one spread. The open thread's pin, and the person's own pin with a new
    /// reply (its dot), never hide in a bubble; off-screen
    /// pins (edge markers) aren't here at all. Returns the bubbles' frames (what controls keep
    /// clear of).
    func layoutClusters(within area: CGRect) -> [CGRect] {
        let state = clusters
        let pinsHidden = isSuppressed || isSteppedAside
        var members: [ClusterMember] = []
        var centers: [CGPoint] = []
        var diameters: [CGFloat] = []
        var views: [UIView] = []
        for view in pinViews {
            members.append(.pin(view.pinId))
            centers.append(view.center)
            diameters.append(view.circleDiameter)
            views.append(view)
        }
        for view in reviewPinViews {
            members.append(.review(view.pinId))
            centers.append(view.center)
            diameters.append(TeamPinView.diameter)
            views.append(view)
        }
        var indexOf: [ClusterMember: Int] = [:]
        for (index, member) in members.enumerated() { indexOf[member] = index }
        var excluded = Set<Int>()
        if let open = openClusterMember, state.spread?.contains(open) != true, let index = indexOf[open] {
            excluded.insert(index)
        }
        // The person's own pin with a new reply never hides in a bubble: its red dot stays in sight,
        // even on a busy spot.
        for (index, view) in pinViews.enumerated() where view.showsReplyDot {
            excluded.insert(index)
        }
        let groups = pinsHidden ? [] : PinClusters.groups(centers: centers, diameters: diameters, excluded: excluded)
        var hidden = Set<ClusterMember>()
        var rects: [CGRect] = []
        var spreadLayout: PinClusters.Spread?
        var used = 0
        for group in groups {
            let keys = group.map { members[$0] }
            let spot = PinClusters.spot(of: group, centers: centers)
            if let spread = state.spread, spread.count == keys.count, Set(spread) == Set(keys) {
                let layout = PinClusters.spread(count: spread.count, around: spot, within: area)
                for (slot, key) in spread.enumerated() {
                    guard let index = indexOf[key], layout.positions.indices.contains(slot) else { continue }
                    views[index].center = layout.positions[slot]
                }
                spreadLayout = layout
                continue
            }
            hidden.formUnion(keys)
            let bubble = bubbleView(at: used)
            used += 1
            bubble.members = keys
            bubble.setCount(keys.count)
            bubble.bounds = CGRect(x: 0, y: 0, width: PinClusterBubbleView.touchSide, height: PinClusterBubbleView.touchSide)
            bubble.center = spot
            rects.append(bubble.circleFrame.insetBy(dx: -2, dy: -2))
        }
        for bubble in state.bubbles.dropFirst(used) { bubble.members = [] }
        state.hidden = hidden
        // The spread bubble is gone (its pins moved apart, or one left): nothing stays spread.
        if spreadLayout == nil { state.spread = nil }
        state.spreadLayout = spreadLayout
        if let layout = spreadLayout, let spread = state.spread {
            let side = 2 * layout.discRadius
            state.disc.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            state.disc.center = layout.center
            state.disc.layer.cornerRadius = layout.discRadius
            state.disc.backgroundColor = theme.primary.withAlphaComponent(0.08)
            // Over the other pins, under the controls and the card: the disc, then its pins.
            layer.insertSubview(state.disc, belowSubview: markerAbove)
            for key in spread {
                guard let index = indexOf[key] else { continue }
                layer.insertSubview(views[index], belowSubview: markerAbove)
            }
        }
        let tappable = !isComposing
        for (index, view) in views.enumerated() { view.isHidden = pinsHidden || hidden.contains(members[index]) }
        for bubble in state.bubbles {
            bubble.isHidden = pinsHidden || bubble.members.isEmpty
            bubble.isUserInteractionEnabled = tappable
            bubble.isAccessibilityElement = tappable
        }
        state.disc.isHidden = pinsHidden || spreadLayout == nil
        return rects
    }

    /// The bubble view at `index`, made once and kept.
    private func bubbleView(at index: Int) -> PinClusterBubbleView {
        if clusters.bubbles.indices.contains(index) { return clusters.bubbles[index] }
        let bubble = PinClusterBubbleView(theme: theme)
        bubble.addTarget(self, action: #selector(clusterBubbleTapped(_:)), for: .touchUpInside)
        layer.insertSubview(bubble, belowSubview: markerAbove)
        clusters.bubbles.append(bubble)
        return bubble
    }

    /// Reports `replyDotShown` once per pin per pin mode, the first time its dot is in sight.
    func reportReplyDots() {
        for view in pinViews where view.showsReplyDot && !view.isHidden {
            guard clusters.replyDotsReported.insert(view.pinId).inserted else { continue }
            AnswersEvents.replyDotShown()
        }
    }

    @objc func clusterBubbleTapped(_ sender: PinClusterBubbleView) {
        PintivFailSafe.run(.pins) {
            guard !isComposing, !sender.members.isEmpty else { return }
            spreadCluster(sender.members)
        }
    }

    /// Spreads a bubble's pins around its spot (the design's ring, on a translucent disc). An open
    /// thread closes first; VoiceOver moves to the first spread pin.
    func spreadCluster(_ members: [ClusterMember]) {
        guard members.count > 1 else { return }
        closeThread()
        var numbers: [String: Int] = [:]
        for pin in pins { numbers[pin.id] = pin.number }
        func order(_ member: ClusterMember) -> Int {
            switch member {
            case .pin(let id): return numbers[id] ?? Int.max
            case .review: return Int.max
            }
        }
        clusters.spread = members.enumerated().sorted { lhs, rhs in
            let a = order(lhs.element), b = order(rhs.element)
            return a != b ? a < b : lhs.offset < rhs.offset
        }.map(\.element)
        AnswersEvents.clusterExpanded(size: members.count)
        relayout()
        let first: UIView? = clusters.spread?.first.flatMap { member -> UIView? in
            switch member {
            case .pin(let id): return pinViews.first { $0.pinId == id }
            case .review(let id): return reviewPinViews.first { $0.pinId == id }
            }
        }
        if let first { UIAccessibility.post(notification: .layoutChanged, argument: first) }
    }

    /// Groups spread pins again (a tap outside them). True when some were spread.
    @discardableResult
    func collapseSpread() -> Bool {
        guard clusters.spread != nil else { return false }
        clusters.spread = nil
        relayout()
        return true
    }
}
