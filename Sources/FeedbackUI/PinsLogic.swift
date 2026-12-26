import CoreGraphics
import FeedbackNetwork
import Foundation
import os

// Pins on the screen: who sees pins, the filters' logic, and pins-win placement. Pure logic,
// unit-tested; the overlay calls it.

/// Whether pin mode shows pins: `features.pins` and the install's level.
enum PinsGate {
    /// What the install is, for `features.pins: testers`.
    struct Environment: Equatable {
        /// A Debug build (the SDK compiled with `DEBUG`).
        var isDebugBuild: Bool
        /// A TestFlight install: the sandbox App Store receipt and no embedded provisioning profile.
        var isTestFlight: Bool
        /// An internal build: the app configured pintiv's staging host, in a Debug build or a
        /// TestFlight install (never an App Store, ad hoc or enterprise install).
        var isInternalBuild: Bool
    }

    /// The environment the install's raw facts make, by `BuildFacts`'s rule.
    static func environment(_ facts: BuildFacts) -> Environment {
        Environment(isDebugBuild: facts.isDebugBuild, isTestFlight: facts.isTestFlight,
                    isInternalBuild: facts.isInternalBuild)
    }

    /// The running install's environment. Main thread or any: reads only constants and settings
    /// (the receipt's file name and the profile's presence are looked up once per process).
    static var currentEnvironment: Environment {
        let facts = currentFacts
        if facts.stagingOnStoreWarning != nil { StagingOnStoreWarning.logOnce(facts) }
        return environment(facts)
    }

    /// The running install's raw facts.
    static var currentFacts: BuildFacts {
        BuildFacts(isDebugBuild: isDebugBuild, receiptName: receiptName,
                   hasProvisioningProfile: hasProvisioningProfile,
                   isStagingHost: PintivStore.shared.read(\.apiHost) == .staging)
    }

    /// Whether this install counts as a tester.
    static func isTester(identityIsTester: Bool, environment: Environment) -> Bool {
        identityIsTester || environment.isDebugBuild || environment.isTestFlight || environment.isInternalBuild
    }

    /// Whether pins show: `everyone`, or `testers` and this install is one. `off`: never.
    static func isOn(_ setup: PinsSetup, environment: Environment) -> Bool {
        switch setup.feature {
        case .off: return false
        case .everyone: return true
        case .testers: return isTester(identityIsTester: setup.identityIsTester, environment: environment)
        }
    }

    private static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// The App Store receipt's file name (`sandboxReceipt` or `receipt`). Only the URL's last
    /// component is read, never the file. Computed once (a lazy, thread-safe static).
    private static let receiptName: String? = Bundle.main.appStoreReceiptURL?.lastPathComponent

    /// Whether the app carries `embedded.mobileprovision` (ad hoc, enterprise and development
    /// installs do; App Store and TestFlight installs don't). One file lookup, once per process.
    private static let hasProvisioningProfile: Bool =
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil

    static func isSandboxReceipt(_ url: URL?) -> Bool {
        url?.lastPathComponent == BuildFacts.sandboxReceiptName
    }
}

/// One warning per launch when an App Store install runs with the staging host: that install is a
/// store build, whatever the host. Never logs a key or anything about the user.
enum StagingOnStoreWarning {
    private static let logger = Logger(subsystem: "pintiv", category: "configure")
    private static let lock = NSLock()
    private static var logged = false

    static func logOnce(_ facts: BuildFacts) {
        guard let text = facts.stagingOnStoreWarning else { return }
        lock.lock()
        let first = !logged
        logged = true
        lock.unlock()
        guard first else { return }
        logger.warning("\(text, privacy: .public)")
    }
}

/// The filters by name, as `pinsFiltersApplied`'s `filters` reports the ones that differ from
/// their defaults, in this order (`UsageEventSpec.filterNames`). `show` is Show: Mine.
enum PinFilterField: String, CaseIterable, Equatable {
    case show
    case appVersion
    case when
    case status
    case type
}

/// The filters sheet's choices. Empty sets mean "all". The same rules as the web's filters.
struct PinFilters: Equatable {
    /// The most versions picked at once (the API's contract).
    static let maxVersions = 20
    /// The most statuses offered and picked (the API's contract).
    static let maxStatuses = 12
    /// The longest version string that can be picked.
    static let maxVersionLength = 64

    /// Empty means "All versions".
    var versions: Set<String> = []
    var since: PinsSince = .allTime
    var statusIds: Set<String> = []
    /// Empty, or both kinds: all.
    var types: Set<FeedbackType> = []

    /// A version that can be picked: 1 to 64 characters, no comma (the query's separator).
    static func isValidVersion(_ version: String) -> Bool {
        !version.isEmpty && version.count <= maxVersionLength && !version.contains(",")
    }

    /// Where the sheet starts: on the running version (All versions without a valid one).
    static func initial(runningVersion: String?) -> PinFilters {
        guard let runningVersion, isValidVersion(runningVersion) else { return PinFilters() }
        return PinFilters(versions: [runningVersion])
    }

    var isAllVersions: Bool { versions.isEmpty }

    /// The types as they filter: both kinds is the same as none (all).
    var effectiveTypes: Set<FeedbackType> {
        types.count >= 2 ? [] : types
    }

    /// Ticks or unticks a version: picking one unticks "All versions"; clearing them all means
    /// All. An invalid version, or a 21st, is refused.
    mutating func toggleVersion(_ version: String) {
        guard Self.isValidVersion(version) else { return }
        if versions.contains(version) {
            versions.remove(version)
        } else if versions.count < Self.maxVersions {
            versions.insert(version)
        }
    }

    /// "All versions": every version's box is cleared.
    mutating func selectAllVersions() {
        versions.removeAll()
    }

    /// The badge: how many filters are on (versions, when, status, type: one each when not "all").
    var activeCount: Int {
        (versions.isEmpty ? 0 : 1) + (since == .allTime ? 0 : 1) + (statusIds.isEmpty ? 0 : 1)
            + (effectiveTypes.isEmpty ? 0 : 1)
    }

    /// These filters with only what can still apply: statuses the project's first 12 (`known`, the
    /// sheet's chips) still has, in the config's spelling, and valid versions, each list capped.
    func sanitized(knownStatusIds known: [String]) -> PinFilters {
        var byLowercased: [String: String] = [:]
        for id in known.prefix(Self.maxStatuses) where byLowercased[id.lowercased()] == nil {
            byLowercased[id.lowercased()] = id
        }
        var clean = self
        clean.statusIds = Set(statusIds.sorted().compactMap { byLowercased[$0.lowercased()] }.prefix(Self.maxStatuses))
        clean.versions = Set(versions.filter(Self.isValidVersion).sorted().prefix(Self.maxVersions))
        return clean
    }

    /// The filters (App version, When, Status, Type) that differ from `defaults`, in
    /// `PinFilterField`'s order.
    func changedFields(from defaults: PinFilters) -> [PinFilterField] {
        var fields: [PinFilterField] = []
        if versions != defaults.versions { fields.append(.appVersion) }
        if since != defaults.since { fields.append(.when) }
        if statusIds != defaults.statusIds { fields.append(.status) }
        if effectiveTypes != defaults.effectiveTypes { fields.append(.type) }
        return fields
    }

    /// How many filters (versions, when, status, type: one each) differ from `defaults`.
    func changedCount(from defaults: PinFilters) -> Int {
        changedFields(from: defaults).count
    }

    /// The filters that differ from where the sheet starts (`initial(runningVersion:)`, so the
    /// running version alone doesn't count), with Show: Mine first (All is the default).
    func changedFilters(scope: PinsScope, runningVersion: String?) -> [PinFilterField] {
        (scope == .mine ? [.show] : []) + changedFields(from: .initial(runningVersion: runningVersion))
    }

    /// The filter button's badge (and `pinsFiltersApplied`'s count): how many filters differ from
    /// their defaults (`changedFilters(scope:runningVersion:)`).
    func badgeCount(scope: PinsScope, runningVersion: String?) -> Int {
        changedFilters(scope: scope, runningVersion: runningVersion).count
    }

    /// `GET /v1/sdk/pins`'s query for these choices. Lists are sorted, so the same choices make
    /// the same query (and URL); invalid versions go, and each list keeps to its cap.
    func query(screen: String, scope: PinsScope) -> PinsQuery {
        PinsQuery(screen: screen, scope: scope,
                  versions: Array(versions.filter(Self.isValidVersion).sorted().prefix(Self.maxVersions)),
                  since: since, statusIds: Array(statusIds.sorted().prefix(Self.maxStatuses)),
                  types: effectiveTypes.sorted { $0.rawValue < $1.rawValue })
    }

    /// Whether a pin passes (the same rules the server applies, for the "Show N pins" count and a
    /// cached page). `since` isn't checked here: the summary has no date, the server filters it.
    /// A pin with no version passes only "All versions"; one with no status or type passes only
    /// when that filter is "all".
    func matches(_ pin: PinSummary) -> Bool {
        if !versions.isEmpty {
            guard let version = pin.version, versions.contains(version) else { return false }
        }
        if !statusIds.isEmpty {
            guard let statusId = pin.statusId, statusIds.contains(statusId) else { return false }
        }
        let types = effectiveTypes
        if !types.isEmpty {
            guard let type = pin.type, types.contains(type) else { return false }
        }
        return true
    }

    /// The pins that pass, in their order.
    func apply(to pins: [PinSummary]) -> [PinSummary] { pins.filter(matches) }
}

/// The filters and Show: All | Mine, kept for the app's session (memory only, gone when the app quits).
@MainActor
final class PinsSessionState {
    static let shared = PinsSessionState()
    /// Nil until the sheet is first used (pin mode then starts on the running version).
    var filters: PinFilters?
    var scope: PinsScope = .all

    /// Where a pins call answered `403 feature_off`: the project key and API host, and the
    /// config's `features.pins` then.
    struct FeatureOff: Equatable {
        var projectKey: String?
        var apiHost: PintivAPIHost
        var feature: PinsFeature
    }

    /// The last `feature_off` answer, kept for the app's session: while it holds, pin mode opens
    /// as 0.2.0's. Nil: none.
    private(set) var featureOff: FeatureOff?

    /// A pins call answered `feature_off` for this project and host, under `feature`.
    func recordFeatureOff(projectKey: String?, apiHost: PintivAPIHost, feature: PinsFeature) {
        featureOff = FeatureOff(projectKey: projectKey, apiHost: apiHost, feature: feature)
    }

    /// Whether pins stay off at open: a `feature_off` was recorded for this project and host and
    /// the config's `features.pins` hasn't changed since. Otherwise (another project or host, or a
    /// refreshed config with other features) the record is cleared.
    func isFeatureOff(projectKey: String?, apiHost: PintivAPIHost, feature: PinsFeature) -> Bool {
        guard let featureOff else { return false }
        if featureOff == FeatureOff(projectKey: projectKey, apiHost: apiHost, feature: feature) { return true }
        self.featureOff = nil
        return false
    }

    /// `Pintiv.reset()`: pins are asked for again.
    func clearFeatureOff() {
        featureOff = nil
    }

    func reset() {
        filters = nil
        scope = .all
        featureOff = nil
    }
}

/// Pins win: a control that would cover a pin slides along its edge to the nearest
/// clear spot.
enum PinsWin {
    enum Axis: Equatable {
        /// Slides left or right (controls on the top or bottom edge).
        case horizontal
        /// Slides up or down (controls on a side edge).
        case vertical
    }

    /// `controls`, in order, each moved along `axis` the least distance so it covers none of
    /// `pins` (and no control placed before it), staying inside `bounds`. A control already clear
    /// stays; one with no clear spot stays where it was. Ties go right (or down). Rects only
    /// touching count as clear. O(controls × pins²), fine for 200 pins.
    static func place(_ controls: [CGRect], avoiding pins: [CGRect], within bounds: CGRect, axis: Axis) -> [CGRect] {
        let pins = pins.filter(isUsable)
        var placed: [CGRect] = []
        placed.reserveCapacity(controls.count)
        for control in controls {
            guard isUsable(control), isUsable(bounds) else {
                placed.append(control)
                continue
            }
            placed.append(slide(control, avoiding: pins + placed, within: bounds, axis: axis))
        }
        return placed
    }

    /// One control, slid along `axis` to the clear spot nearest where it is.
    static func slide(_ control: CGRect, avoiding obstacles: [CGRect], within bounds: CGRect, axis: Axis) -> CGRect {
        // Only obstacles across the control's band (its extent across the axis) can be in the way.
        let inBand = obstacles.filter { overlapsAcross($0, control, axis: axis) }
        guard inBand.contains(where: { overlaps($0, control) }) else { return control }
        let start = along(control.origin, axis)
        let length = axis == .horizontal ? control.width : control.height
        let low = axis == .horizontal ? bounds.minX : bounds.minY
        let high = (axis == .horizontal ? bounds.maxX : bounds.maxY) - length
        guard high >= low else { return control }
        // The spots worth trying: against either side of each obstacle, and the bounds' ends.
        var candidates: [CGFloat] = [low, high]
        for obstacle in inBand {
            candidates.append(axis == .horizontal ? obstacle.maxX : obstacle.maxY)
            candidates.append((axis == .horizontal ? obstacle.minX : obstacle.minY) - length)
        }
        var best: CGFloat?
        for candidate in candidates where candidate >= low && candidate <= high {
            let moved = moved(control, to: candidate, axis: axis)
            guard !inBand.contains(where: { overlaps($0, moved) }) else { continue }
            if let current = best {
                let distance = abs(candidate - start), bestDistance = abs(current - start)
                if distance < bestDistance || (distance == bestDistance && candidate > current) { best = candidate }
            } else {
                best = candidate
            }
        }
        guard let best else { return control }
        return moved(control, to: best, axis: axis)
    }

    /// Whether two rects share some area (touching edges don't).
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    private static func overlapsAcross(_ a: CGRect, _ b: CGRect, axis: Axis) -> Bool {
        axis == .horizontal ? (a.minY < b.maxY && b.minY < a.maxY) : (a.minX < b.maxX && b.minX < a.maxX)
    }

    private static func along(_ point: CGPoint, _ axis: Axis) -> CGFloat {
        axis == .horizontal ? point.x : point.y
    }

    private static func moved(_ rect: CGRect, to position: CGFloat, axis: Axis) -> CGRect {
        var rect = rect
        if axis == .horizontal { rect.origin.x = position } else { rect.origin.y = position }
        return rect
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
            && rect.width.isFinite && rect.height.isFinite
    }
}
