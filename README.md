# pintiv iOS SDK

pintiv lets the people who use your app send visual feedback: they tap "Send feedback", drop a pin
on a screenshot of the app (with private views masked) and write a comment. pintiv delivers it to
your team.

- iOS 15.1 or later, Swift tools 5.9 (Xcode 26.2 or later).
- Swift Package Manager, from source. No third-party dependencies: the SDK is built from its own
  Swift targets and one small Objective-C target, with Apple's frameworks only.
- Licensed under the [Apache License 2.0](LICENSE).

## Install

The package's URL is `https://github.com/pintiv-sdk/pintiv-ios`. Its product is **Pintiv**; the
module to import is **FeedbackUI**.

### In Xcode

1. **File › Add Package Dependencies…**, and enter `https://github.com/pintiv-sdk/pintiv-ios`.
2. Pick the dependency rule **Up to Next Minor Version** from `0.1.0` (see "Versions" below).
3. Add the **Pintiv** library to your app target.

### In a Package.swift

```swift
dependencies: [
    .package(url: "https://github.com/pintiv-sdk/pintiv-ios", .upToNextMinor(from: "0.1.0")),
],
targets: [
    .target(
        name: "ExampleApp",
        dependencies: [.product(name: "Pintiv", package: "pintiv-ios")]
    ),
]
```

The app target's deployment target must be iOS 15.1 or later.

### Versions

Releases are tagged with [Semantic Versioning](https://semver.org) (`0.1.0`, `0.1.1`, …). Before
1.0.0 a minor release (`0.2.0`) may change the public API, so depend on **Up to Next Minor
Version** (`.upToNextMinor(from:)`): you get patch releases, which never break it. From 1.0.0, use
**Up to Next Major Version**. Each release's changes are in [CHANGELOG.md](CHANGELOG.md).

## Quick start

```swift
import FeedbackUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Pintiv.configure(projectKey: "pk_test_...")   // stores settings only: safe at launch
        return true
    }
}
```

Then open feedback from your own button, or turn on pintiv's floating button:

```swift
Pintiv.open()                       // from a "Send feedback" button or menu item
Pintiv.showsFloatingButton = true   // or pintiv's own button (off by default)
```

`import FeedbackUI` re-exports the capture and masking module (`FeedbackCore`), so one import
gives the whole public API. Every member of `Pintiv` can be called from any thread, never throws
and never crashes your app: a failure is dropped (debug builds log it).

## Configure

`Pintiv.configure(projectKey:apiHost:)` only stores the key and the host. Nothing is captured, no
request is sent and nothing is set up until feedback opens, so it is safe to call at launch.

A new pintiv project gets a sandbox key (`pk_test_...`) at once. Use it while you integrate;
screenshots sent with a sandbox key are deleted after 7 days.

`apiHost` is a `PintivAPIHost`, an enum with two values; no other host can be set:

| `apiHost` | Host | For |
| --- | --- | --- |
| `.production` (the default) | `https://api.pintiv.com` | App Store builds |
| `.staging` | `https://staging.api.pintiv.com` | Internal and TestFlight builds |

Each host has its own projects and keys: pass the key of a project on the host you pick. Both
values work the same in Debug and Release builds. `Pintiv.apiHost` reads back the host in use.

To pick the host by build configuration, give your internal configuration a Swift flag:

1. Duplicate the Release configuration (Project › Info › Configurations), for example as
   `Internal`, and archive TestFlight builds with a scheme that uses it.
2. In the app target's Build Settings, add `PINTIV_STAGING` to **Active Compilation Conditions**
   for `Internal` only (or, in its `.xcconfig`,
   `SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) PINTIV_STAGING`).
3. Branch on it:

```swift
#if PINTIV_STAGING
Pintiv.configure(projectKey: stagingProjectKey, apiHost: .staging)
#else
Pintiv.configure(projectKey: productionProjectKey)   // apiHost: .production
#endif
```

Sessions, the unsent draft, the cached project settings and the install ID are kept per host:
switching hosts closes an open feedback sheet and drops the old host's draft and cached settings.

## Open feedback

`open()` takes a masked screenshot in memory and shows it in pintiv's overlay, where the user drops
a pin and writes a comment. When there is no screenshot it opens a text-only sheet instead. It does
nothing while feedback is already open. The first `open()` (and the first after 10 minutes) asks
pintiv for the project's settings first and waits 3 seconds at most; when the project has feedback
turned off, nothing opens.

In feedback mode the screenshot keeps its true colors under a light pintiv tint, framed by a pintiv
border, and the status bar hides (it comes back when feedback closes, or goes text-only). ×
(close) and "No screenshot" sit in the status bar's strip, or just below the camera cutout when it
leaves too little room. While a finger is down on the screenshot, the controls fade; while the pin
is dragged, a magnifier above the finger shows the spot at 1.6×. The tint and the border come from
the project's settings (when they give no valid tint, the theme's `screenshotDim` applies) and are
drawn on screen only: they are never in the image that is sent. An app whose Info.plist sets
`UIViewControllerBasedStatusBarAppearance` to NO keeps its status bar, and the controls stay
below it.

### The "Send feedback button" setting

What `open()` does first is set per app in pintiv's dashboard (Settings › General › Send feedback
button), and the SDK picks it up with the project's settings (fetched again on the first `open()`
after the 10 minutes they are kept), with no app update and no code:

- **Point at the screen** (the default): feedback mode opens right away on the current screen, as
  described above.
- **Let them choose**: a sheet asks first. "Point out something" closes it and shows
  pintiv's pin and a hint over the app; the app stays usable (every touch outside them reaches
  it), so the person can close a sheet of the app's or go to another screen, then tap the pin to
  open feedback mode there. ✕, or 10 minutes without a tap, removes the pin, and calling `open()`
  again shows the sheet again. "Explore ideas" opens the ideas board link set in the dashboard in
  a Safari view (a link that isn't plain https, is over 2,048 characters, or comes with a user
  name or password, isn't offered). Close, a tap outside or a swipe down closes the sheet.

Screens the app excluded still get the text-only sheet when the pin is tapped there. The sheet
follows Dynamic Type, Dark Mode and VoiceOver.

The floating button is 56 pt, draggable, and snaps to the nearest edge. It hides while feedback is
open (or the chooser, its Safari view or its pin is on screen) and on screens the app excluded.

- `Pintiv.isEnabled` (true by default) turns feedback off in the app: while it is false, `open()`
  does nothing and the floating button is hidden.
- `PintivSettings.isCaptureEnabled` (true by default) turns screenshots off: feedback opens with
  the text-only sheet.
- `Pintiv.setTheme(_:)` sets the colors of pintiv's UI (every `PintivTheme` color has a default);
  pintiv uses the system font, so its text follows Dynamic Type.
- `Pintiv.onEvent(_:)` sets one handler for pintiv's events (`PintivEvent`), called on the main
  thread. Events are counts only: no screenshot, text, user or device data. New events may be
  added, so give a `switch` a `default` case.

## Masking

pintiv paints a solid box over private views in every screenshot. Masks are painted into the
bitmap as the screen is drawn, in memory, before the image is shown, kept or sent. If the masks
can't be worked out safely, there is no screenshot and feedback goes text-only. The screenshot is
never written to disk.

Masked by default:

- secure text inputs (`isSecureTextEntry`: `UITextField`, `UITextView`, or a custom `UITextInput`
  view that reports it), whatever any setting says;
- every `WKWebView` (and its subclasses), as one box: the SDK can't see inside web content.

Mark other views private in UIKit with `pintivMasked`, and in SwiftUI with `.pintivMask()`:

```swift
cardNumberLabel.pintivMasked = true   // UIKit
Text(account.balance).pintivMask()    // SwiftUI
```

`.pintivMask()` puts a transparent marker over the view's layout frame. Apply it before effects that
move content (`.offset`, `.scaleEffect`, `.rotationEffect`), and clip content that draws outside its
frame (`.clipped()`) or mask a larger container.

To show a web view that never displays private data, opt it out:

```swift
helpWebView.pintivMasked = false   // UIKit
HelpPage().pintivMask(false)       // SwiftUI: a view that shows a web view
```

`.pintivMask(false)` unmasks only web views that lie entirely within the view's visible frame and
belong to the same view controller; secure fields and views marked private stay masked.

`pintivExcludedFromCapture` on a `UIWindow` leaves the whole window out of every screenshot (pintiv
sets it on its own windows); set it on your own overlays, such as a debug HUD:

```swift
debugWindow.pintivExcludedFromCapture = true
```

### Excluding screens

Name the screen on show with `Pintiv.setScreen(_:)`, and list the screens where pintiv must never
take a screenshot with `Pintiv.excludeScreens(_:)`:

```swift
Pintiv.excludeScreens(["payment", "account.security"])

override func viewDidAppear(_ animated: Bool) {   // UIKit
    super.viewDidAppear(animated)
    Pintiv.setScreen("payment")
}

PaymentView().onAppear { Pintiv.setScreen("payment") }   // SwiftUI
```

Feedback opened on an excluded screen goes straight to the text-only sheet, and the floating button
hides there. `excludeScreens(_:)` replaces the previous list and keeps at most 100 names; names are
cut to 100 characters. Pass nil to `setScreen(_:)` when no named screen is on show. The screen name
is sent with the feedback as its screen ID, so your team can filter by it.

## Identify the user, and reset

If your app has its own signed-in users, identify them with a token your backend makes:

```swift
Pintiv.identify(token: identityToken)
```

The token is an HS256 JWT signed with one of the project's identity secrets, with the claims `sub`
(the user ID), `iat` and `exp` (at most an hour after `iat`); `nbf`, `orgId`, `orgName`, `name` and
`email` are optional. Make it on your backend, never in the app, and give the SDK a new one before
it expires. The SDK keeps it in memory only.

`Pintiv.setContext(_:)` attaches string keys and values about the app's state (a plan, a feature
flag) to each submission: at most 20 pairs, keys and values up to 100 characters, kept in memory
only. Put no secrets or personal data in it.

Call `Pintiv.reset()` when the user signs out of your app. It clears the identity token, the
context, the sign-in session and any unsent draft, and gives the installation a new random install
ID, so the next user's feedback can't be linked to this user's.

## Sign-in for updates: the callback URL type

In the feedback composer, people can sign in ("Get updates on this") with the methods the project
turns on in pintiv. Email codes need nothing from your app. Google and Apple open in an in-app
browser (`ASWebAuthenticationSession`, an ephemeral session that shares no cookies with Safari) and
come back to the app through the scheme of the project's return URL, for example `com.example.app`
for `com.example.app://pintiv-auth`. The SDK gets the scheme from the project's settings; your app
only registers it as one of its URL types, in its Info.plist:

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleURLName</key>
        <string>com.example.app.pintiv-auth</string>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>com.example.app</string>
        </array>
    </dict>
</array>
```

Without the scheme there, only the email code is offered (debug builds log a warning). The return
URL must use a custom scheme: an `https` return URL can't be caught by the in-app browser on
iOS 15.1, so Google and Apple aren't offered for it.

## Privacy

### What is sent

All requests go over HTTPS to the host picked with `apiHost`, with no cookies and no HTTP cache.
Every request carries the project key and the installation's random install ID.

- **Project settings**, when feedback opens: the platform (`ios`), the SDK version and the app's
  bundle ID. Nothing about the device, the OS version or the user.
- **A submission**, when the user sends:
  - the comment, and the feedback type when the user picked one;
  - the screen name from `setScreen(_:)`, or null;
  - the app version and build, the platform, the OS version, the device model identifier (for
    example `iPhone15,2`), the SDK version and the locale;
  - the context from `setContext(_:)`, when set;
  - with a screenshot only: the masked JPEG, the pin's position, and the capture's size,
    orientation, scale, safe areas and whether the keyboard was up;
  - the identity token from `identify(token:)` and the sign-in session, when there are any.
- **Sign-in**, only when the user signs in: the email address and the code they type; for Google
  and Apple, the provider gives pintiv the email address and, when it has one, the person's name.

The user can hide more areas of the screenshot before sending, or remove it and send text only.

### What is never sent

- Unmasked pixels: masks are part of the image before any image object exists. If drawing or
  masking fails, there is no screenshot.
- Windows marked `pintivExcludedFromCapture`, pintiv's own UI, and excluded screens.
- Files, photos, contacts, location, the pasteboard, the advertising identifier or
  `identifierForVendor`: the SDK uses none of these APIs.
- Anything in `onEvent` beyond the event's name. pintiv has no tracking or advertising code.
- Anything to the ideas board: with "Let them choose", its link opens in a Safari view
  (`SFSafariViewController`) exactly as set in the dashboard. pintiv adds no parameters, cookies
  or data. Like any web page, the board's site sees what a browser sends (the IP address, the
  user agent, and its own cookies from earlier visits in this app's Safari views).

### What the SDK keeps on the device

- **Keychain:** the sign-in session token, only after the user signs in (this app only, this
  device, never synced). `reset()` deletes it.
- **UserDefaults:** the random install ID (a UUID, one per host; not a device or advertising
  identifier). `reset()` replaces it.
- **In memory only:** the screenshot, the unsent draft (until it is sent, discarded or 24 hours
  old), the identity token, the context and the cached project settings.
- **The ideas board's website data:** when someone opens the board, iOS keeps that site's
  cookies and website data for the app's Safari views (in the app's container, apart from
  Safari's). iOS manages it, not the SDK, and `reset()` doesn't remove it.

### Privacy manifest

The package includes a privacy manifest (`PrivacyInfo.xcprivacy`, in the FeedbackNetwork target),
which Xcode adds to your app's privacy report:

- no tracking, and no tracking domains;
- collected, linked to the user, for App Functionality only, never for tracking: other user content
  (the comment and the screenshot), email address and name (only after the user signs in, or from
  your identity token), user ID (only when your app passes an identity token), device ID (the
  random install ID), product interaction (the screen name from `setScreen(_:)` and the pin's
  position) and other diagnostic data (device model, OS version, locale, app and SDK
  version);
- one required-reason API: UserDefaults, reason `CA92.1` (the SDK's own keys in your app's
  defaults).

How you answer Apple's App Privacy questions is your call; the facts above are what the SDK
collects. Context you pass with `setContext(_:)` is yours to declare.

## Support

Questions and problems: support@pintiv.com.

## License

Copyright 2026 pintiv. Licensed under the Apache License, Version 2.0: see [LICENSE](LICENSE) and
[NOTICE](NOTICE).
