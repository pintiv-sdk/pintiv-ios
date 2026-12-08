import CoreGraphics
import FeedbackNetwork
import Foundation
import UIKit

// Pin mode's drawing tools (§4, frames 1a and 1b): the tools, the marks and their caps, the
// events and the gate. Pure logic, unit-tested; `DrawingModeController` puts it on screen.

/// A drawing tool. `hide` is a redaction: painted into the screenshot's pixels, never sent as a mark.
enum DrawTool: String, CaseIterable, Sendable {
    case arrow, box, pen, highlight, hide

    /// The mark it makes on the wire; nil for `hide`.
    var annotationKind: DrawAnnotation.Kind? {
        switch self {
        case .arrow: return .arrow
        case .box: return .box
        case .pen: return .pen
        case .highlight: return .highlight
        case .hide: return nil
        }
    }

    /// Hide is always black: it has no colors.
    var hasColors: Bool { self != .hide }

    /// Arrow, box and hide are dragged from one corner (or the tail) to the other.
    var isTwoPoint: Bool { self == .arrow || self == .box || self == .hide }
}

/// A mark's color: red, yellow, pintiv blue or white (frame 1b).
enum DrawColor: String, CaseIterable, Sendable {
    case red, yellow, blue, white

    var annotationColor: DrawAnnotation.Color {
        switch self {
        case .red: return .red
        case .yellow: return .yellow
        case .blue: return .blue
        case .white: return .white
        }
    }

    /// The design's colors (blue is pintiv's, whatever the app's theme: it names the same color
    /// on the dashboard).
    var uiColor: UIColor {
        switch self {
        case .red: return PintivTheme.rgb(0xE5342B)
        case .yellow: return PintivTheme.rgb(0xFFD23F)
        case .blue: return PintivTheme.defaultPrimary
        case .white: return .white
        }
    }
}

/// One mark, in points 0 to 1 of the screenshot (top-left origin).
struct DrawMark: Equatable {
    var tool: DrawTool
    var color: DrawColor
    var points: [CGPoint]
}

/// The marks drawn in one pin mode, the mark being drawn, and the chosen tool and color. Bounded:
/// at most `maxMarks` marks and `maxHides` hidden areas, and `maxRawPoints` points in a stroke.
struct DrawingModel: Equatable {
    /// The marks sent (the server's limit).
    static let maxMarks = DrawAnnotations.maxMarks
    /// The hidden areas: as many as the review's masks.
    static let maxHides = CustomerMaskPainter.maxMasks
    /// A stroke keeps at most this many points while it is drawn; at the cap every other point goes
    /// (the ends stay), so a long stroke still follows the finger.
    static let maxRawPoints = 1_000
    /// A stroke's next point is kept only this far (0 to 1 of the screenshot) from the last one.
    static let minimumStep: CGFloat = 0.002
    /// An arrow or a box shorter than this (0 to 1 of the screenshot) is a stray tap.
    static let minimumLength: CGFloat = 0.01

    var tool: DrawTool = .arrow
    var color: DrawColor = .red
    private(set) var marks: [DrawMark] = []
    /// The mark under the finger, until it lifts.
    private(set) var current: DrawMark?

    var hasMarks: Bool { !marks.isEmpty }
    var markCount: Int { marks.filter { $0.tool != .hide }.count }
    var hideCount: Int { marks.filter { $0.tool == .hide }.count }

    /// Whether `tool` can start a new mark (its cap isn't reached).
    func canStart(_ tool: DrawTool) -> Bool {
        tool == .hide ? hideCount < Self.maxHides : markCount < Self.maxMarks
    }

    /// A finger went down at `point` (0 to 1). False when the cap is reached (nothing starts).
    @discardableResult
    mutating func begin(at point: CGPoint) -> Bool {
        guard let point = Self.clamped(point), canStart(tool) else {
            current = nil
            return false
        }
        current = DrawMark(tool: tool, color: color, points: tool.isTwoPoint ? [point, point] : [point])
        return true
    }

    /// The finger moved to `point`: a two-point mark's end follows it; a stroke gains a point.
    mutating func move(to point: CGPoint) {
        guard var mark = current, let point = Self.clamped(point) else { return }
        if !mark.tool.isTwoPoint, let last = mark.points.last,
           hypot(point.x - last.x, point.y - last.y) < Self.minimumStep { return }
        // Let go of the stored mark first, so its points are changed in place, not copied per sample.
        current = nil
        if mark.tool.isTwoPoint {
            mark.points = [mark.points.first ?? point, point]
        } else {
            if mark.points.count >= Self.maxRawPoints { mark.points = Self.halved(mark.points) }
            mark.points.append(point)
        }
        current = mark
    }

    /// The finger lifted: the mark is kept (and returned) unless it is too small to be meant.
    mutating func end() -> DrawMark? {
        guard let mark = current else { return nil }
        current = nil
        guard Self.isMeant(mark), canStart(mark.tool) else { return nil }
        marks.append(mark)
        return mark
    }

    /// The touch was taken away (a system gesture): nothing is kept.
    mutating func cancel() {
        current = nil
    }

    /// Removes the last mark (a hidden area included). False when there is none.
    @discardableResult
    mutating func undo() -> Bool {
        guard !marks.isEmpty else { return false }
        marks.removeLast()
        return true
    }

    /// The marks sent as `meta.annotations` (every mark but `hide`), in the order drawn.
    var annotations: [DrawAnnotation] {
        marks.compactMap { mark in
            guard let kind = mark.tool.annotationKind else { return nil }
            return DrawAnnotation(kind: kind, color: mark.color.annotationColor,
                                  points: mark.points.map { DrawPoint(x: Double($0.x), y: Double($0.y)) })
        }
    }

    /// The hidden areas (0 to 1 of the screenshot), painted black into the JPEG.
    var hideRects: [CGRect] {
        marks.compactMap { mark in
            guard mark.tool == .hide, let first = mark.points.first, let last = mark.points.last else { return nil }
            return CustomerMaskPainter.normalizedRect(from: first, to: last)
        }
    }

    static func isMeant(_ mark: DrawMark) -> Bool {
        guard let first = mark.points.first, let last = mark.points.last else { return false }
        switch mark.tool {
        case .hide: return CustomerMaskPainter.normalizedRect(from: first, to: last) != nil
        case .arrow: return hypot(last.x - first.x, last.y - first.y) >= minimumLength
        case .box: return abs(last.x - first.x) >= minimumLength && abs(last.y - first.y) >= minimumLength
        case .pen, .highlight: return mark.points.count >= 2
        }
    }

    /// Every other point, the first and the last kept.
    static func halved(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2, let last = points.last else { return points }
        var result = stride(from: 0, to: points.count - 1, by: 2).map { points[$0] }
        result.append(last)
        return result
    }

    private static func clamped(_ point: CGPoint) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }
}

/// What the drawing hands the composer at Next: the marks to send and the areas to paint black.
struct DrawingOutput: Equatable {
    var annotations: [DrawAnnotation]
    var hideRects: [CGRect]

    static let empty = DrawingOutput(annotations: [], hideRects: [])
}

/// Whether pin mode shows the drawing tools: `features.drawing` and the install's level. No
/// features client (or no config): off.
enum DrawingGate {
    static func isOn(_ setup: FeaturesSetup?, environment: PinsGate.Environment) -> Bool {
        guard let setup else { return false }
        return FeatureGate.isOn(.drawing, setup, environment: environment)
    }
}

/// The drawing's events (§10), counts only.
enum DrawingUIEvent: Equatable {
    case toolboxOpened
    case toolboxClosed
    /// A mark was finished with this tool.
    case toolUsed(DrawTool)
    case undone
}

@MainActor
enum DrawingEvents {
    /// Test hook: every drawing event, in order.
    static var eventsForTests: [DrawingUIEvent]?

    static func emit(_ event: DrawingUIEvent) {
        eventsForTests?.append(event)
        let (name, properties) = mapped(event)
        PintivStore.shared.emit(name, properties: properties)
    }

    /// The public event and its properties.
    nonisolated static func mapped(_ event: DrawingUIEvent) -> (PintivEvent, PintivEventProperties) {
        switch event {
        case .toolboxOpened: return (.toolboxOpened, .none)
        case .toolboxClosed: return (.toolboxClosed, .none)
        case let .toolUsed(tool): return (.drawToolUsed, PintivEventProperties(tool: tool.rawValue))
        case .undone: return (.drawUndone, .none)
        }
    }
}
