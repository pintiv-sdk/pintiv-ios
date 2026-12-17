// swift-tools-version:5.9
// pintiv iOS SDK: Swift Package Manager manifest.
// The product is `Pintiv`; `import FeedbackUI` gives the whole public API.
import PackageDescription

let package = Package(
    name: "Pintiv",
    platforms: [
        .iOS("15.1"),
    ],
    products: [
        // `import FeedbackUI` gives the whole public API: `Pintiv` and its types, plus FeedbackCore's
        // masking API (`pintivMasked`, `pintivExcludedFromCapture`, `.pintivMask()`), which it
        // re-exports. Every public name starts with `Pintiv` or `pintiv`; capture is package-only.
        .library(name: "Pintiv", targets: ["FeedbackCore", "FeedbackUI"]),
    ],
    targets: [
        // A tiny Objective-C shim so UIKit exceptions raised while rendering are caught and
        // dropped instead of reaching the host app. Internal: not a product.
        .target(name: "FeedbackCoreObjC"),
        // Capture and masking.
        .target(
            name: "FeedbackCore",
            dependencies: ["FeedbackCoreObjC"]
        ),
        // Networking (internal): the API transport, config, submissions with retry, the
        // in-memory draft, identity and sign-in. It holds the SDK's privacy manifest.
        .target(
            name: "FeedbackNetwork",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        // The feedback flow's UI and the public entry point, `Pintiv`.
        .target(
            name: "FeedbackUI",
            dependencies: ["FeedbackCore", "FeedbackNetwork"]
        ),
    ]
)
