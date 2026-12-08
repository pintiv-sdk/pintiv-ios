# Changelog

All notable changes to the pintiv iOS SDK. Versions follow [Semantic Versioning](https://semver.org);
before 1.0.0, a minor version may change the public API.

## [0.3.0] - 2026-12-08

Pins on the screen, drawing, similar feedback, My feedback, new ways to open feedback, an intro
tour and haptics. Each feature follows the project's In-app features settings in the pintiv
dashboard; new projects start with drawing, My feedback and the screenshot prompt on. Still iOS
15.1 or later, with no new permission or Info.plist key.

- Pins: pin mode shows the pins already left on the screen (named with `setScreen(_:)`), with a
  ‹ n of N › stepper. Tapping a pin opens its thread: the comment, its status, upvotes and
  replies. A dropped pin remembers the view it points at (its accessibility identifier or its
  place in the view tree, never its text), so it stays on it as the screen scrolls.
- Edge markers ("↑ 2 above", "↓ 1 below") lead to pins scrolled off screen, and Filters narrows
  them: Show (All or Mine), app version, when, status and type.
- Drawing tools in pin mode: arrow, box, pen, highlight and hide, in four colors, with undo. Hide
  is painted black into the screenshot on the device.
- Similar feedback: from 12 characters, the comment sheet shows up to 3 similar items from the
  same screen, which the person can upvote instead of sending.
- My feedback, in the chooser ("Let them choose"): the person's own feedback, with its status,
  the team's replies (a badge for new ones) and "Fixed in" a version.
- The screenshot prompt: after a system screenshot, a banner offers to send feedback for 6
  seconds, with pintiv's own masked capture (Photos is never read).
- Shake to report: shaking the device opens feedback (no motion permission).
- `Pintiv.pointOut(from:)` opens "Go to the screen" straight away, its pin flying from the app's
  button; `Pintiv.pinHere(from:)` opens pin mode on the current screen. Both follow `open()`'s
  rules, and do what `open()` does when the project has pins off.
- "Go to the screen"'s pintiv pin can be dragged to either side, and stays until its ✕: it comes
  back after each send. While it waits, `open()` and `pinHere()` act as a tap on it.
- The comment sheet lowers to a bar (drag its handle down) to show the whole screen and move the
  pin, and asks before discarding a typed comment.
- Drag to scroll: in pin mode, a drag before the pin drops hands the screen back so the person
  can scroll first, then tap the pin.
- The intro tour: a few tips, once per install, where to find Send feedback in the app and how
  pin mode works. `Pintiv.tour.anchor(_:)` (UIKit) or `.pintivTourAnchor()` (SwiftUI) points the
  first tip at the app's own Send feedback button; `Pintiv.tour.show()` shows the pin mode tips
  again. The project's settings can turn the tour off.
- Haptics at a few moments (a pin dropping, feedback sent, …), following the system's setting:
  `configure(projectKey:apiHost:haptics:)` takes `haptics: false` to turn them off.
- "Powered by pintiv" under the chooser, the comment sheet and My feedback, unless the project
  turns it off.

Changed:

- "Go to the screen" no longer ends after 10 minutes without a tap: only its ✕ ends it, and
  `pickScreenCancelled` now fires only then.
- `Pintiv.reset()` also clears My feedback and starts the intro tour over.
- `PintivEvent` has new cases, so a `switch` over it with no `default` no longer compiles. Nothing
  is deprecated or removed.

New events, counts only: `pickScreenHintShown`, `launcherMoved`, `pinsShown`, `pinOpened`,
`pinsStepped`, `pinUpvoted`, `pinUnupvoted`, `pinReplySent`, `pinsScopeChanged`,
`pinsFiltersApplied`, `toolboxOpened`, `toolboxClosed`, `drawToolUsed`, `drawUndone`,
`similarShown`, `similarUpvoted`, `myFeedbackOpened`, `myFeedbackItemOpened`,
`screenshotPromptShown`, `screenshotPromptAccepted`, `screenshotPromptDismissed`, `shakeOpened`,
`poweredByTapped`, `composerLowered`, `composerRestored`, `pinMovedBeforeSend`,
`feedbackDiscardAsked`, `feedbackDiscarded`, `pinModeLeftToScroll`, `tourTipShown`, `tourTipDone`
and `tourSkipped`. `Pintiv.onEventWithProperties(_:)` gets each event with its
`PintivEventProperties` (counts and short labels, such as `entry`: how feedback opened);
`onEvent(_:)` is unchanged.

## [0.2.0] - 2026-12-06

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
