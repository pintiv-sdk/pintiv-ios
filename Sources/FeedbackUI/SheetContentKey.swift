import UIKit

/// A key for a view controller whose class name says nothing of what it shows, from its content:
/// every unnamed SwiftUI sheet is a `PresentationHostingController<AnyView>` and every unnamed React
/// Native `Modal` the same modal host class, so their class names alone would key them all as one
/// screen (and pins left on one would show on the others).
///
/// - A SwiftUI hosting controller whose root view is type-erased (`AnyView`, as SwiftUI presents a
///   `.sheet`, a `.fullScreenCover` or a popover): the type of the view the app gave it, read from
///   the erased view's type (`PresentationHostingController<ExtraSheet>`).
/// - A React Native `Modal`'s host: the first identifier (`testID`) in its content, breadth first
///   (`RCTFabricModalHostViewController<shop.sheet>`).
///
/// Both are the same on every launch and every build of the same code (type names and identifiers,
/// never addresses). Nil: not such a controller, or nothing to tell its content by (its class name
/// is then the key, as before). Main thread; bounded (a few reflection reads, at most
/// `maxModalViews` views looked at).
enum SheetContentKey {
    /// The most views of a React Native modal looked at for an identifier.
    static let maxModalViews = 256
    /// The most characters of an erased view's type name read.
    static let maxTypeNameLength = 4096
    /// The most class levels of a hosting view looked through for its root view.
    static let maxClassLevels = 8

    @MainActor @_optimize(size)
    static func key(of controller: UIViewController) -> String? {
        let className = String(describing: type(of: controller))
        let host = className.split(separator: "<", maxSplits: 1).first.map(String.init) ?? className
        let content: String?
        if isErasedSwiftUIHost(controller) {
            content = swiftUIContentName(of: controller)
        } else if isReactNativeModalHost(className) {
            content = reactNativeModalIdentifier(of: controller)
        } else {
            content = nil
        }
        guard let content, !content.isEmpty, !host.isEmpty else { return nil }
        return host + "<" + content + ">"
    }

    // MARK: SwiftUI

    /// SwiftUI's own hosting controller with a type-erased root view (an app's subclass has a class
    /// name of its own, which is its key).
    @_optimize(size)
    static func isErasedSwiftUIHost(_ controller: UIViewController) -> Bool {
        let name = String(reflecting: type(of: controller))
        return name.hasPrefix("SwiftUI.") && name.hasSuffix("<SwiftUI.AnyView>")
    }

    /// The name of the app's view in a SwiftUI hosting controller's erased root view: nil when its
    /// view isn't loaded, or no app type is found in it.
    @MainActor @_optimize(size)
    static func swiftUIContentName(of controller: UIViewController) -> String? {
        guard let view = controller.viewIfLoaded, let root = rootView(of: view) else { return nil }
        return contentName(ofValue: root)
    }

    /// The most values followed down from the erased root view to the app's own.
    static let maxWalk = 24
    /// The stored values followed down: SwiftUI's wrappers' content (an `AnyView`'s storage and its
    /// view, a modifier's content), and the branch a `switch` or an `if` in the sheet's closure took.
    static let followedLabels: Set<String> = ["storage", "view", "content", "trueContent", "falseContent", "some"]

    /// The app's view in `value`: followed down through SwiftUI's wrappers to the first value of an
    /// app type (so the branch a sheet's `switch` took is the one named, not the first one the
    /// closure's type lists), then named from its type (`contentName(inTypeName:)`). Where the walk
    /// stops at a system type it can't look into, the type name of what it reached is read instead.
    @_optimize(size)
    static func contentName(ofValue value: Any) -> String? {
        var current = value
        for _ in 0..<maxWalk {
            let typeName = String(reflecting: type(of: current))
            if isAppType(typeName) { return contentName(inTypeName: typeName) }
            guard let next = Mirror(reflecting: current).children.first(where: { followedLabels.contains($0.label ?? "") })
            else { return contentName(inTypeName: typeName) }
            current = next.value
        }
        return contentName(inTypeName: String(reflecting: type(of: current)))
    }

    /// Whether a type's full name is an app type's (its own module isn't a system one).
    @_optimize(size)
    static func isAppType(_ full: String) -> Bool {
        let cleaned = withoutContexts(String(full.prefix(maxTypeNameLength)))
        guard let dot = cleaned.firstIndex(of: "."),
              !cleaned[..<dot].contains(where: { "<>(), ".contains($0) }) else { return false }
        return !systemModules.contains(String(cleaned[..<dot]))
    }

    /// The hosting view's root view (its `_rootView` stored property), from its class or the ones
    /// above it.
    @MainActor
    @_optimize(size)
    private static func rootView(of view: UIView) -> Any? {
        var mirror: Mirror? = Mirror(reflecting: view)
        var level = 0
        while let current = mirror, level < maxClassLevels {
            if let found = current.children.first(where: { $0.label == "_rootView" }) {
                return String(reflecting: type(of: found.value)) == "SwiftUI.AnyView" ? found.value : nil
            }
            mirror = current.superclassMirror
            level += 1
        }
        return nil
    }

    /// Modules whose types are never the app's own content (SwiftUI's wrappers around it, and the
    /// system's types it is built of).
    static let systemModules: Set<String> = [
        "SwiftUI", "SwiftUICore", "Swift", "_Concurrency", "Foundation", "UIKit", "Combine", "CoreGraphics",
        "CoreFoundation", "Observation", "ObjectiveC", "Dispatch", "__C", "_StringProcessing", "CoreData",
        "SwiftData", "MapKit", "Charts", "WebKit", "PhotosUI", "AVKit", "StoreKit", "TipKit",
        "FeedbackCore", "FeedbackUI", "FeedbackNetwork",
    ]

    /// The first app type in a type's full name (`Module.Type`, generic arguments included), without
    /// its module, and the first app type among its own generic arguments when it has some
    /// (`Wrapper<Content>`): `SwiftUI.ModifiedContent<SwiftUI.SheetContent<App.ExtraSheet, …>, …>`
    /// gives `ExtraSheet`. Private types' `(unknown context at $…)` parts, which change from build to
    /// build, are dropped. Nil: no app type in it.
    @_optimize(size)
    static func contentName(inTypeName full: String) -> String? {
        let cleaned = withoutContexts(String(full.prefix(maxTypeNameLength))).replacingOccurrences(of: "->", with: " ")
        var tokens: [(name: String, depth: Int)] = []
        var depth = 0
        var current = ""
        func flush() {
            if !current.isEmpty { tokens.append((current, depth)) }
            current = ""
        }
        for character in cleaned {
            switch character {
            case "<", "(", "[":
                flush()
                depth += 1
            case ">", ")", "]":
                flush()
                depth -= 1
            case ",", " ", ":", "?", "&":
                flush()
            default:
                current.append(character)
            }
        }
        flush()
        func appName(_ token: String) -> String? {
            guard let dot = token.firstIndex(of: "."), !systemModules.contains(String(token[..<dot])) else { return nil }
            let own = String(token[token.index(after: dot)...])
            return own.isEmpty ? nil : own
        }
        guard let first = tokens.firstIndex(where: { appName($0.name) != nil }),
              let name = appName(tokens[first].name) else { return nil }
        // Its own generic argument: the next app type deeper than it, before the tokens return to its depth.
        for token in tokens[(first + 1)...] {
            if token.depth <= tokens[first].depth { break }
            if let inner = appName(token.name) { return name + "<" + inner + ">" }
        }
        return name
    }

    /// `name` without its parenthesized contexts (`(unknown context at $1c7adae34).`), which hold
    /// addresses.
    @_optimize(size)
    static func withoutContexts(_ name: String) -> String {
        var result = ""
        var skipping = false
        var skipNextDot = false
        var index = name.startIndex
        while index < name.endIndex {
            let character = name[index]
            if !skipping, character == "(", name[index...].hasPrefix("(unknown context at ") {
                skipping = true
            } else if skipping {
                if character == ")" {
                    skipping = false
                    skipNextDot = true
                }
            } else if skipNextDot, character == "." {
                skipNextDot = false
            } else {
                skipNextDot = false
                result.append(character)
            }
            index = name.index(after: index)
        }
        return result
    }

    // MARK: React Native

    /// React Native's modal host view controllers (`RCTFabricModalHostViewController`, and the old
    /// architecture's `RCTModalHostViewController`).
    static func isReactNativeModalHost(_ className: String) -> Bool {
        className.hasPrefix("RCT") && className.hasSuffix("ModalHostViewController")
    }

    /// The first identifier in a React Native modal's content, breadth first (its content's
    /// outermost `testID`): nil when none is found within `maxModalViews` views.
    @MainActor @_optimize(size)
    static func reactNativeModalIdentifier(of controller: UIViewController) -> String? {
        guard let root = controller.viewIfLoaded else { return nil }
        var queue: [UIView] = root.subviews
        var head = 0
        while head < queue.count, head < maxModalViews {
            let view = queue[head]
            head += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            if let identifier = PinViewTree.anchorIdentifier(view) { return identifier }
            if queue.count < maxModalViews { queue.append(contentsOf: view.subviews) }
        }
        return nil
    }
}
