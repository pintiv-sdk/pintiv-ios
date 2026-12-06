# Changelog

All notable changes to the pintiv iOS SDK. Versions follow [Semantic Versioning](https://semver.org);
before 1.0.0, a minor version may change the public API.

## [0.1.0] - 2026-12-06

The first public release.

- `Pintiv.configure(projectKey:apiHost:)`, with `.production` and `.staging` hosts.
- Feedback with a masked screenshot and a pin, or text only: `Pintiv.open()` and the optional
  floating button.
- Masking: secure text inputs and web views by default, `pintivMasked` (UIKit) and
  `.pintivMask()` (SwiftUI), windows left out with `pintivExcludedFromCapture`, and excluded
  screens.
- Identity tokens (`identify(token:)`), context (`setContext(_:)`), `reset()`, themes and events.
- Sign-in for updates on feedback: email codes, and Google and Apple through the app's URL scheme.
- A privacy manifest (`PrivacyInfo.xcprivacy`).
- iOS 15.1 or later; Swift Package Manager; Apache License 2.0.
