# Changelog

All notable changes to the pintiv iOS SDK. Versions follow [Semantic Versioning](https://semver.org);
before 1.0.0, a minor version may change the public API.

## [0.2.0] - Unreleased

The feedback chooser, driven by the project's settings: no new API, and no change in the app.

- `Pintiv.open()` follows the dashboard's "Send feedback button" setting. "Point at the screen"
  (the default) opens feedback mode on the current screen, as before. "Let them choose" shows a
  sheet first: point out something in the app, or explore the project's ideas board.
- Point out something: pintiv's pin and a hint float over the app, which stays usable, so the
  person can go to the screen they mean and tap the pin there. ✕, or 10 minutes without a tap,
  removes it.
- The ideas board opens in a Safari view (`SFSafariViewController`), with nothing added by pintiv:
  no parameters, cookies or data.
- New events, counts only: `chooserShown`, `chooserCaptureChosen`, `chooserLinkOpened`,
  `chooserDismissed`, `pickScreenShown` and `pickScreenCancelled`.
- The floating button hides while the chooser, the Safari view or the pin is on screen.
- Feedback mode keeps the screenshot's true colors under a light pintiv tint (instead of the
  dim), with a pintiv border around the screen, both from the project's settings and never in the
  sent image; `PintivTheme.screenshotDim` applies when the settings give no valid tint.
- The status bar hides in feedback mode; × and "No screenshot" move into its strip (below the
  camera cutout when it leaves too little room). The controls fade while a finger is down. An
  app whose Info.plist sets `UIViewControllerBasedStatusBarAppearance` to NO keeps its status bar,
  and the controls stay below it.
- A magnifier shows the spot under the pin at 1.6× while the pin is dragged.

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
