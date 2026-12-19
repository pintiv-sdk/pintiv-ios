import UIKit

/// The camera cutout's real frame on each iPhone model, in portrait points from the screen's
/// top-left. There is no public API for it: the frames were measured once per model and are kept
/// here by the model identifier. Unknown models (and a screen size that doesn't match the model's,
/// as in Display Zoom) fall back to `TopStripGeometry.estimatedCutout`. Portrait phones only:
/// landscape and iPads get no cutout from here.
enum CutoutGeometry {
    struct Entry: Equatable {
        /// The portrait screen size the frame belongs to.
        let screen: CGSize
        let cutout: CGRect
        /// False for frames derived from a measured model of the same island (not measured).
        let measured: Bool
    }

    private static func island(width: CGFloat, height: CGFloat, minX: CGFloat, minY: CGFloat, measured: Bool,
                               islandWidth: CGFloat = 125.34) -> Entry {
        Entry(screen: CGSize(width: width, height: height),
              cutout: CGRect(x: minX, y: minY, width: islandWidth, height: 36.67), measured: measured)
    }

    /// The same 125.33 x 36.67 island, centered, at y 11 to 47.67: derived for the 393 and 430 pt
    /// phones (no simulator of them to measure on), not measured.
    private static func derivedIsland(width: CGFloat, height: CGFloat) -> Entry {
        Entry(screen: CGSize(width: width, height: height),
              cutout: CGRect(x: (width - 125.33) / 2, y: 11, width: 125.33, height: 36.67), measured: false)
    }

    private static func notch(width: CGFloat, height: CGFloat, minX: CGFloat, maxX: CGFloat, depth: CGFloat) -> Entry {
        Entry(screen: CGSize(width: width, height: height),
              cutout: CGRect(x: minX, y: 0, width: maxX - minX, height: depth), measured: true)
    }

    /// Islands measured from simulator screenshots (the island's black pixels); notches from each
    /// model's framebuffer mask.
    static let table: [String: Entry] = {
        var table: [String: Entry] = [:]
        func add(_ models: [String], _ entry: Entry) { for model in models { table[model] = entry } }
        // Dynamic Island.
        add(["iPhone18,3", "iPhone18,1", "iPhone17,1"],
            island(width: 402, height: 874, minX: 138.33, minY: 14, measured: true))
        add(["iPhone18,2", "iPhone17,2"], island(width: 440, height: 956, minX: 157.33, minY: 14, measured: true))
        add(["iPhone18,4"], island(width: 420, height: 912, minX: 147.33, minY: 20, measured: true))
        // iPhone 18 Pro and 18 Pro Max: a narrower island (94.66 pt), measured on the iOS 27.2 simulator.
        add(["iPhone19,2"], island(width: 402, height: 874, minX: 153.67, minY: 14, measured: true, islandWidth: 94.66))
        add(["iPhone19,3"], island(width: 440, height: 956, minX: 172.67, minY: 14, measured: true, islandWidth: 94.66))
        add(["iPhone15,2", "iPhone15,4", "iPhone16,1", "iPhone17,3"], derivedIsland(width: 393, height: 852))
        add(["iPhone15,3", "iPhone15,5", "iPhone16,2", "iPhone17,4"], derivedIsland(width: 430, height: 932))
        // Notch.
        add(["iPhone10,3", "iPhone10,6", "iPhone11,2", "iPhone12,3"],
            notch(width: 375, height: 812, minX: 79, maxX: 297, depth: 30))
        add(["iPhone11,4", "iPhone11,6", "iPhone12,5"], notch(width: 414, height: 896, minX: 97.67, maxX: 316.33, depth: 30))
        add(["iPhone11,8", "iPhone12,1"], notch(width: 414, height: 896, minX: 87, maxX: 327, depth: 33))
        add(["iPhone13,1"], notch(width: 360, height: 780, minX: 66.33, maxX: 293.67, depth: 33))
        add(["iPhone13,2", "iPhone13,3"], notch(width: 390, height: 844, minX: 85, maxX: 305, depth: 32))
        add(["iPhone13,4"], notch(width: 428, height: 926, minX: 104.33, maxX: 323.67, depth: 32))
        add(["iPhone14,4"], notch(width: 360, height: 780, minX: 91.33, maxX: 268.67, depth: 36))
        add(["iPhone14,5", "iPhone14,2", "iPhone14,7", "iPhone17,5", "iPhone18,5"],
            notch(width: 390, height: 844, minX: 109.33, maxX: 280.67, depth: 33.67))
        add(["iPhone14,3", "iPhone14,8"], notch(width: 428, height: 926, minX: 128.67, maxX: 299.33, depth: 33.67))
        return table
    }()

    /// This device's model identifier (for example "iPhone18,3"), read once. On the simulator,
    /// the simulated model's.
    static let currentModel: String? = {
        #if targetEnvironment(simulator)
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        #endif
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return machine.isEmpty ? nil : machine
    }()

    /// The table's frame for `model` when the screen (`bounds`, portrait) is that model's size.
    static func measured(model: String?, bounds: CGRect) -> CGRect? {
        guard let model, let entry = table[model], bounds.height >= bounds.width,
              abs(bounds.width - entry.screen.width) < 0.5, abs(bounds.height - entry.screen.height) < 0.5 else {
            return nil
        }
        return entry.cutout.offsetBy(dx: bounds.minX, dy: bounds.minY)
    }

    /// The cutout of a portrait phone, in `bounds`: the table's frame for `model`, else the
    /// estimate from the safe area. Nil in landscape, on iPads, and without a cutout.
    static func cutout(model: String?, bounds: CGRect, safeAreaTop: CGFloat, isPad: Bool) -> CGRect? {
        guard !isPad, bounds.height >= bounds.width else { return nil }
        if let frame = measured(model: model, bounds: bounds) { return frame }
        return TopStripGeometry.estimatedCutout(boundsWidth: bounds.width, safeAreaTop: safeAreaTop, isPortrait: true)?
            .offsetBy(dx: bounds.minX, dy: bounds.minY)
    }
}

/// A screen's four corner radii, in points, as the display has them in portrait (its own top left
/// is `topLeft`), or as the interface sees them once `oriented(_:)`.
struct CornerRadii: Equatable {
    var topLeft: CGFloat
    var topRight: CGFloat
    var bottomLeft: CGFloat
    var bottomRight: CGFloat

    init(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomLeft = bottomLeft
        self.bottomRight = bottomRight
    }

    /// The same radius at every corner.
    init(_ all: CGFloat) { self.init(topLeft: all, topRight: all, bottomLeft: all, bottomRight: all) }

    var largest: CGFloat { max(topLeft, topRight, bottomLeft, bottomRight) }
    var smallest: CGFloat { min(topLeft, topRight, bottomLeft, bottomRight) }
    var isUniform: Bool { largest == smallest }

    /// Each radius times `scale`, to the hundredth.
    func scaled(by scale: CGFloat) -> CornerRadii {
        func scaled(_ radius: CGFloat) -> CGFloat { (radius * scale * 100).rounded() / 100 }
        return CornerRadii(topLeft: scaled(topLeft), topRight: scaled(topRight), bottomLeft: scaled(bottomLeft),
                           bottomRight: scaled(bottomRight))
    }

    /// The display's portrait corners where the interface has them in `orientation` (landscape
    /// right: the display's top right is the interface's top left). Unknown: as portrait when
    /// `isPortrait`, else the smallest radius all round (it errs small, as the defaults do).
    func oriented(_ orientation: UIInterfaceOrientation, isPortrait: Bool) -> CornerRadii {
        switch orientation {
        case .portrait:
            return self
        case .portraitUpsideDown:
            return CornerRadii(topLeft: bottomRight, topRight: bottomLeft, bottomLeft: topRight, bottomRight: topLeft)
        case .landscapeRight:
            return CornerRadii(topLeft: topRight, topRight: bottomRight, bottomLeft: topLeft, bottomRight: bottomLeft)
        case .landscapeLeft:
            return CornerRadii(topLeft: bottomLeft, topRight: topLeft, bottomLeft: bottomRight, bottomRight: topRight)
        default:
            return isPortrait || isUniform ? self : CornerRadii(smallest)
        }
    }
}

/// The display's corner radii on each iPhone model, in points, so the pintiv border follows the
/// screen's real corners instead of a guess (a guess too round cuts into the screen). There is no
/// public API for them: the radii are the displays' own (each simulator's device profile lists
/// them per display and per corner), kept here by the model identifier, as `CutoutGeometry`
/// keeps the cutouts. A model with two screens (iPhone19,4) has one entry per screen, by its
/// size. Unknown models fall back to `defaultRadius`, which errs a little small (the line's
/// corner then hides under the glass rather than cutting into the screen).
enum DisplayCornerGeometry {
    /// One of a model's screens: its portrait size (nil: the model's one screen, at
    /// `CutoutGeometry.table`'s size when it has one) and its corners in portrait.
    struct Display: Equatable {
        let size: CGSize?
        let radii: CornerRadii
    }

    static let table: [String: [Display]] = {
        var table: [String: [Display]] = [:]
        func add(_ models: [String], _ radius: CGFloat) {
            for model in models { table[model] = [Display(size: nil, radii: CornerRadii(radius))] }
        }
        // iPhone SE (2nd and 3rd generation): square corners (a home button).
        add(["iPhone12,8", "iPhone14,6"], 0)
        // iPhone X, XS, XS Max, 11 Pro, 11 Pro Max.
        add(["iPhone10,3", "iPhone10,6", "iPhone11,2", "iPhone11,4", "iPhone11,6", "iPhone12,3", "iPhone12,5"], 39)
        // iPhone XR, 11.
        add(["iPhone11,8", "iPhone12,1"], 41.5)
        // iPhone 12 mini, 13 mini.
        add(["iPhone13,1", "iPhone14,4"], 44)
        // iPhone 12, 12 Pro, 13, 13 Pro, 14, 16e and the 390 pt notch models after it.
        add(["iPhone13,2", "iPhone13,3", "iPhone14,5", "iPhone14,2", "iPhone14,7", "iPhone17,5", "iPhone18,5"], 47.33)
        // iPhone 12 Pro Max, 13 Pro Max, 14 Plus.
        add(["iPhone13,4", "iPhone14,3", "iPhone14,8"], 53.33)
        // iPhone 14 Pro, 14 Pro Max, 15, 15 Plus, 15 Pro, 15 Pro Max, 16, 16 Plus.
        add(["iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5", "iPhone16,1", "iPhone16,2", "iPhone17,3",
             "iPhone17,4"], 55)
        // iPhone 16 Pro, 16 Pro Max, 17, 17 Pro, 17 Pro Max, Air, 18 Pro, 18 Pro Max.
        add(["iPhone17,1", "iPhone17,2", "iPhone18,3", "iPhone18,1", "iPhone18,2", "iPhone18,4", "iPhone19,2",
             "iPhone19,3"], 62)
        // iPhone19,4: two screens. The outer one (466 x 678 pt) has 8 pt corners on its left (the
        // fold's side) and 59 pt on its right; the inner one (669 x 951 pt) 55 pt all round.
        table["iPhone19,4"] = [
            Display(size: CGSize(width: 466, height: 678),
                    radii: CornerRadii(topLeft: 8, topRight: 59, bottomLeft: 8, bottomRight: 59)),
            Display(size: CGSize(width: 669, height: 951), radii: CornerRadii(55)),
        ]
        return table
    }()

    /// The radius for a screen not in the table: none without rounded corners (no home
    /// indicator); iPads about 18 pt; Dynamic Island phones (top inset 51 pt or more) 55 pt and
    /// notch phones 39 pt, the smallest of each kind.
    static func defaultRadius(safeAreaInsets: UIEdgeInsets, isPad: Bool) -> CGFloat {
        guard safeAreaInsets.bottom > 0 || max(safeAreaInsets.left, safeAreaInsets.right) > 0 else { return 0 }
        if isPad { return 18 }
        return max(safeAreaInsets.top, safeAreaInsets.left, safeAreaInsets.right) >= 51 ? 55 : 39
    }

    /// The display's corner radii in `bounds`, as the interface in `orientation` has them: the
    /// table's for `model` (the screen of that size; with one screen, scaled when it is zoomed:
    /// Display Zoom shows fewer, larger points), else the default all round.
    static func radii(model: String?, bounds: CGRect, safeAreaInsets: UIEdgeInsets, isPad: Bool,
                      orientation: UIInterfaceOrientation = .unknown) -> CornerRadii {
        let fallback = CornerRadii(defaultRadius(safeAreaInsets: safeAreaInsets, isPad: isPad))
        guard !isPad, let model, let displays = table[model], let first = displays.first,
              bounds.width > 0, bounds.height > 0 else { return fallback }
        let short = min(bounds.width, bounds.height), long = max(bounds.width, bounds.height)
        let isPortrait = bounds.height >= bounds.width
        guard displays.count == 1 else {
            // Several screens: the one this is, by its size; else (a window that isn't a whole
            // screen) the smallest corner of all, all round.
            if let display = displays.first(where: { display in
                display.size.map { abs(short - $0.width) < 0.5 && abs(long - $0.height) < 0.5 } ?? false
            }) {
                return display.radii.oriented(orientation, isPortrait: isPortrait)
            }
            return CornerRadii(displays.map(\.radii.smallest).min() ?? fallback.smallest)
        }
        let radii = first.radii.oriented(orientation, isPortrait: isPortrait)
        guard let screen = first.size ?? CutoutGeometry.table[model]?.screen else { return radii }
        // Portrait or landscape: the shorter side against the model's.
        guard abs(short - screen.width) >= 0.5 else { return radii }
        // Zoomed (or a window that isn't the whole screen): scaled, never past the default's
        // bounds of sense (a window much smaller than the screen gets the default).
        let scale = short / screen.width
        guard scale > 0.75, scale < 1.25 else { return fallback }
        return radii.scaled(by: scale)
    }
}
