# pintiv iOS SDK

pintiv lets the people who use your app send visual feedback: they tap "Send feedback", drop a pin
on a screenshot of the app (with private views masked) and write a comment. pintiv delivers it to
your team. With the project's in-app features on, they also see and upvote what others pinned on
the same screen, draw on the screenshot, find similar feedback, and follow their own feedback and
the team's replies.

- iOS 15.1 or later, Swift tools 5.9 (Xcode 26.2 or later).
- Swift Package Manager, from source. No third-party dependencies: the SDK is built from its own
  Swift targets and one small Objective-C target, with Apple's frameworks only.
- Licensed under the [Apache License 2.0](LICENSE).

## Install

The package's URL is `https://github.com/pintiv-sdk/pintiv-ios`. Its product is **Pintiv**; the
module to import is **FeedbackUI**.

### In Xcode

1. **File › Add Package Dependencies…**, and enter `https://github.com/pintiv-sdk/pintiv-ios`.
2. Pick the dependency rule **Up to Next Minor Version** from `0.4.0` (see "Versions" below).
3. Add the **Pintiv** library to your app target.

### In a Package.swift

```swift
dependencies: [
    .package(url: "https://github.com/pintiv-sdk/pintiv-ios", .upToNextMinor(from: "0.4.0")),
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

Releases are tagged with [Semantic Versioning](https://semver.org) (`0.4.0`, `0.4.1`, …). Before
1.0.0 a minor release (`0.5.0`) may change the public API, so depend on **Up to Next Minor
Version** (`.upToNextMinor(from:)`): you get patch releases, which never remove or change existing
API (new `PintivEvent` cases can come in any release, so give a `switch` a `default`). From
1.0.0, use **Up to Next Major Version**. Each release's changes are in [CHANGELOG.md](CHANGELOG.md).

## Quick start

```swift
import FeedbackUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Pintiv.configure(projectKey: "pk_test_...")   // light, safe at launch (see "Configure")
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

`Pintiv.configure(projectKey:apiHost:haptics:usageAnalytics:diagnostics:)` stores the key, the host,
the haptics choice, the usage-counts choice and the error-reports choice, and sets up a few light things: a listener for system
screenshots, a hook that notices a shake (your app's own shake handling runs first), the intro
tour's visit count, read and saved off the main thread, and a look at the folder of reports saved
offline (a listing, off the main thread). `configure` captures nothing and sends no request of its
own, so it is safe to call at launch. The one exception: when reports saved offline wait, it starts
sending them (see "Offline"). Before anyone opens feedback, a request can come only from the intro
tour's settings fetch (see "Intro tour"), from a shake or system screenshot (one that may open
feedback asks for the project's settings, within the bounds under "Open feedback"), from `reset()`
when someone is signed in (it asks pintiv to end the session), from reports saved offline earlier,
and from the anonymous counts of what pintiv showed or did (a tour tip, the screenshot prompt, a
saved report sent or deleted; see "What pintiv counts"). A capture can come only from the screenshot
prompt, whose thumbnail is a small masked capture kept in memory and never sent.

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

The install ID is kept per host, and sign-in sessions per host and project. Switching hosts closes
an open feedback sheet and drops the old host's draft and cached settings.

`haptics` is `true` by default: pintiv plays a few haptics (a pin dropping or landing, a step
between pins, feedback sent or failed, a drawing tool chosen, undo), and iOS plays them only when
the device and the system's haptics setting allow. Pass `haptics: false` to turn them all off.
Each `configure` call sets it again, so pass it every time you call `configure`.

`usageAnalytics` is `true` by default: the SDK sends pintiv anonymous counts of its feedback flow
(see "What pintiv counts" under Privacy). Pass `usageAnalytics: false` to send none. Like
`haptics`, each `configure` call sets it again.

`diagnostics` is `true` by default: when pintiv hits an error of its own, it tells pintiv (see
"When pintiv itself hits an error" under Privacy). Pass `diagnostics: false` to send none. Like
`haptics`, each `configure` call sets it again.

### When pintiv itself hits an error

pintiv never breaks your app over an error of its own. Every `Pintiv` call, the floating button,
the `.pintivFeedbackButton` and `.pintivTourAnchor` modifiers, shake, the screenshot prompt and
every touch and VoiceOver action on pintiv's own screens run inside a guard: a Swift error thrown there, or an
Objective-C exception raised there (by UIKit or by pintiv), is caught inside pintiv and never
reaches your code. After one, until the app is launched again, whatever pintiv shows closes (an
unsent comment is dropped), the floating button hides, and `feedback(from:placement:)`, `open()`,
`pointOut(from:)`, `pinHere(from:)`, shake, the screenshot prompt and the intro tour do nothing
(debug builds log why). The settings calls (`configure`, `setScreen`, `identify`, `reset`, …)
still store what they're given, so `reset()` still forgets the user, and reports saved offline
still send, with no pill on screen. An exception your own `onEvent` or `onEventWithProperties`
handler raises is yours: pintiv lets it through unchanged and doesn't report it. Your own Send feedback
buttons stay on screen (they're yours); a tap on one does nothing for the rest of that launch.
Swift can't catch a crash (a trap), which is why the SDK has no force unwrap, `try!`, `as!` or
`fatalError`.

Calling `configure` with another project key, on the same host too, drops the old project's My
feedback list, its thumbnails and any similar feedback shown, and its unsent draft is never offered
to the new one.

## Open feedback

Three calls open feedback. Each of your buttons picks one; what comes after (the pin, the comment
sheet, sending) is the same.

| Call | What it opens |
| --- | --- |
| `Pintiv.open()` | Feedback mode on the current screen, or the chooser when the project uses "Let them choose" (below). |
| `Pintiv.pointOut(from:)` | "Go to the screen" straight away: pintiv's pin and its hint over the app, no sheet. |
| `Pintiv.pinHere(from:)` | Pin mode on the current screen straight away, with "Tap anywhere to leave feedback". |

```swift
Pintiv.pointOut(from: pointOutButton)       // the pin flies from your button
Pintiv.pinHere(from: pinThisScreenButton)   // pin mode spreads from your button
```

`from` is optional: without it, the pin fades in, and pin mode spreads from the window's middle
with its prompt at the bottom. All three do nothing while `isEnabled` is false or feedback is
already open. With pins off for the project (or when its settings can't be had), `pointOut` and
`pinHere` do what `open()` does, as does `pinHere` on an excluded screen.

`open()` takes a masked screenshot in memory and shows it in pintiv's overlay, where the user drops
a pin and writes a comment. When there is no screenshot it opens a text-only sheet instead. It uses
the project's settings, asked for again on every open so a change made in the dashboard shows the
next time feedback opens: it waits up to 600 ms for them, then opens with the ones it has (newer
ones that arrive later are used from the next open). Only when it has none for this project and host
yet does it wait longer, 3 seconds at most; when the project has feedback turned off, nothing opens.
Coming back to the foreground, once something asked feedback to open in this launch, the app asks
again when its settings are a minute old or more. These requests are bounded: once settings are
cached, none within 5 seconds of the last (less when the project's cache time is shorter) and at
most 60 an hour; until a first answer arrives, each trigger asks again. Always one at a time, each
dropped after 10 seconds; when one fails, the settings in use are kept.

In feedback mode the screenshot keeps its true colors under a light pintiv tint, framed by a pintiv
border, and the status bar hides (it comes back when feedback closes, or goes text-only). × (close)
sits beside the camera cutout, or at the top where there is none. While a finger is down on the
screenshot, the controls fade; while the pin is dragged, a magnifier above the finger shows the
spot at 1.6×. The tint and the border come from the project's settings (when they give no valid
tint, the theme's `screenshotDim` applies) and are drawn on screen only: they are never in the
image that is sent. An app whose Info.plist sets `UIViewControllerBasedStatusBarAppearance` to NO
keeps its status bar, and the controls stay below it.

In the comment sheet, "Remove" under the screenshot's thumbnail sends text only (and drops the pin
and any drawing). Dragging the sheet's handle down lowers it to a bar, so the whole screenshot shows
and the pin can be moved; Continue, a tap on the bar or a drag up brings it back as it was. × with
a comment typed asks "Discard this feedback?" first.

**Drag to scroll.** In pin mode, before a pin drops, a drag on the frozen screen hands the screen
back: pin mode fades and "Go to the screen" opens, its pin where the finger lifted, so the person
can scroll the app to the part they want and then tap the pin. That first drag doesn't scroll the
app. VoiceOver offers the same as "Scroll the app first".

### Offline

With no connection, Send works as usual: the report, its screenshot already masked, is saved on the
device, the sheet closes and "Saved. Sends when you're back online." shows for 4 seconds; while the
sheet is open offline, a note above Send says so. No connection means no answer at all (no network,
a timeout, a lost connection), or `408`, `429` or `5xx` once the retries are spent; any other
refusal shows the usual error and is never saved.

Saved reports send themselves, oldest first and one at a time, each with its own idempotency key
(so none is ever made twice), when the network comes back, when the app comes to the foreground,
at `configure` and when feedback opens, even after the app was quit. A report goes only while the
same user is identified (and, if one was signed in, in the same sign-in session); otherwise it
waits. With the app in front, "2 saved reports sent" shows for 4 seconds. My feedback lists them
under "Waiting to send", with Discard. Your app needs no setup: no background mode and nothing in
the app delegate. What a saved report keeps, and for how long, is under "What the SDK keeps on the
device".

### The "Send feedback button" setting

What `open()` does first is set per app in pintiv's dashboard (Settings › General › Send feedback
button), and the SDK picks it up with the project's settings, with no app update and no code:

- **Point at the screen** (the default): feedback mode opens right away on the current screen, as
  described above.
- **Let them choose**: a sheet asks first. "Point out something" opens "Go to the screen".
  "Explore ideas" opens the ideas board link set in the dashboard in a Safari view (a link that
  isn't plain https, is over 2,048 characters, or comes with a user name or password, isn't
  offered). With My feedback on, the sheet also lists the person's own feedback (below). Close, a
  tap outside or a swipe down closes the sheet.

**Go to the screen:** pintiv's pin and a two-step hint float over the app, which stays usable
(every touch outside them reaches it), so the person can go to the screen they want and tap the
pin to open feedback mode there. After each send or cancel the pin comes back, so they can go on
to another screen; only its ✕ ends it. The pin can be dragged to either side and keeps that place
next time (VoiceOver: "Move to left side" and "Move to right side"). While it waits, `open()` and
`pinHere()` act as a tap on it.

Screens the app excluded still get the text-only sheet when the pin is tapped there. pintiv's
sheets follow Dynamic Type, Dark Mode (or the project's Branding theme) and VoiceOver.

The floating button is 56 pt, draggable, and snaps to the nearest edge. It hides while feedback,
the chooser or anything it opened is on screen, on screens the app excluded, while `isEnabled` is
false, and when the project has feedback turned off.

- `Pintiv.isEnabled` (true by default) turns feedback off in the app: while it is false, nothing
  opens, the floating button is hidden, and the screenshot prompt and shake do nothing.
- `PintivSettings.isCaptureEnabled` (true by default) turns screenshots off: feedback opens with
  the text-only sheet.
- `Pintiv.setTheme(_:)` sets the colors of pintiv's UI (every `PintivTheme` color has a default);
  pintiv uses the system font, so its text follows Dynamic Type.
- Branding is set in the dashboard; nothing to change in the app. The project's Branding settings
  (App settings › In-app features › Branding) make pintiv's own screens light, dark or match the
  app, and set an accent color for each theme in place of pintiv's blue (it wins over
  `setTheme`'s `primary`); text on the accent is white or near-black, whichever reads better.
  Changes show the next time feedback opens (the floating button takes them once feedback has
  opened in that launch), and never touch the app's own screens.

## In-app features

Each of these follows the project's **In-app features** settings in the pintiv dashboard, with no
app update and no code. New projects start with drawing, My feedback and the screenshot prompt on,
and with pins, similar feedback and shake off. In the dashboard each feature is On or Off.

- **Pins on the screen.** Pin mode shows the pins already left on this screen, found by its
  `setScreen(_:)` name (a screen with no name shows none), with a ‹ n of N › stepper. Tapping a pin
  opens its thread: the comment, its status, upvotes and replies, with "Add to this…" to reply.
  Authors show only as "You", "A tester", "Another tester" or "The team", and threads never show
  anyone's screenshot. Pins scrolled off screen show as "↑ 2 above" or "↓ 1 below"; the filter
  button narrows them (Show All or Mine, app version, when, status and type). A pin the person drops
  remembers the view it points at (its accessibility identifier, else its place in the view tree),
  so it stays on it as the screen scrolls: give the views people point at stable accessibility
  identifiers with no user data in them.
- **Drawing.** A pencil in pin mode opens arrow, box, pen, highlight and hide, in red, yellow, blue
  or white, with undo. Hide paints the area black into the screenshot on the device.
- **Similar feedback.** Once the comment is 12 characters or more and the person pauses, the
  comment sheet shows up to 3 similar items from the same screen (it needs a `setScreen(_:)`
  name), which the person can upvote instead of sending new feedback.
- **My feedback.** With "Let them choose", the chooser lists the person's own feedback with its
  status, the team's replies (a badge for new ones) and "Fixed in" a version, or "Update the app to
  get it". Each item opens its thread.
- **Screenshot prompt.** After a system screenshot, a banner offers to send feedback for 6 seconds,
  with a small thumbnail of pintiv's own masked capture (kept in memory). Sending uses pintiv's own
  masked capture of the screen: the system screenshot and Photos are never read, and no permission
  is needed.
- **Shake to report.** Shaking the device opens feedback as `open()` does. Your app's own shake
  handling runs first, and the system's shake to undo is left alone. No motion permission.

"Powered by pintiv" shows under the chooser, the comment sheet and My feedback unless the
project's branding settings turn it off; tapping it opens pintiv's website in Safari.

## Intro tour

pintiv shows a few tips, once per install, in a dark bubble: where to find Send feedback in your
app (from the third visit), then, in pin mode, where to tap, how to adjust the pin, and what
happens after the first send. A visit is a launch, or a return after 30 minutes or more away. The
project's settings can turn the tips off, and give the words for "where to find" (for example
"Profile › Send feedback").

Point the first tip at your own Send feedback button or row, and it spotlights it:

```swift
Pintiv.tour.anchor(sendFeedbackRow)   // UIKit: held weakly; nil clears it
SendFeedbackRow().pintivTourAnchor()  // SwiftUI (cornerRadius: optional, 12 pt by default)
Pintiv.tour.show()                    // shows the pin mode tips again next time
```

Without an anchor, the tip shows the project's words at the bottom of the screen instead. To have
them, from the second visit and until that tip has shown, the SDK fetches the project's settings
in the background a few seconds after the app becomes active: at most once a launch, and once a
day after a fetch that worked. Set the anchor at launch (or have its view on screen by then) and
the SDK skips this fetch.

## Events

- `Pintiv.onEvent(_:)` sets one handler for pintiv's events (`PintivEvent`), called on the main
  thread.
- `Pintiv.onEventWithProperties(_:)` sets a second handler, called right after, that also gets the
  event's `PintivEventProperties`: counts (such as `count` for the pins shown), fixed words (such
  as `entry`: `open`, `point_out`, `pin_here`, `shake` or `screenshot_prompt`, how feedback
  opened) and, on `opened`, whether your app turned haptics on (`configure`'s `haptics`). A
  property an event doesn't have is nil.

Events are counts only: no screenshot, text, user or device data. They are for your own analytics;
pintiv gets them only as the anonymous counts under "What pintiv counts" (none with
`usageAnalytics: false`). New events may be added, so give a `switch` a `default` case.

## Masking

pintiv paints a solid box over private views in every screenshot. Masks are painted into the
bitmap as the screen is drawn, in memory, before the image is shown, kept or sent. If the masks
can't be worked out safely, there is no screenshot and feedback goes text-only. An unmasked
screenshot is never written to disk: only a report saved offline keeps its masked JPEG on the
device until it is sent (see "Offline").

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

Feedback opened on an excluded screen never takes a screenshot of it: `open()` and `pinHere` go to
the text-only sheet, and so does tapping pintiv's pin there in "Go to the screen" (from `pointOut`
or the chooser's "Point out something"). The floating button hides there. `excludeScreens(_:)` replaces the previous list and keeps at most 100 names; names are
cut to 100 characters. Pass nil to `setScreen(_:)` when no named screen is on show. The screen name
is sent with the feedback as its screen ID, so your team can filter by it, and pins and similar
feedback use it to find what was left on the same screen. The project's settings can list
excluded screens too: feedback opened on one of them is text-only as well.

## Identify the user, and reset

If your app has its own signed-in users, identify them with a token your backend makes:

```swift
Pintiv.identify(token: identityToken)
```

The token is an HS256 JWT signed with one of the project's identity secrets, with the claims `sub`
(the user ID), `iat` and `exp` (at most an hour after `iat`); `nbf`, `orgId`, `orgName`, `name`,
`email` and `tester` are optional. Make it on your backend, never in the app, and give the SDK a
new one before it expires. The SDK keeps it in memory only.

With a `name` in the token, other people in the app see it on this person's pins and threads, as
the project's Names on pins setting shapes it ("Sam R." by default), with a round initial; the
person sees their own as "You", and people the app doesn't identify stay "A tester". The SDK shows
names exactly as pintiv's server sends them.

With an `email` in the token, the team's replies and status changes go to that email by default:
the comment's Updates switch starts on, a tap on it shows "Updates go to <email>" ("From your
<app> account. Tap to turn off."), and a tap on that turns updates off for this feedback: the
popover closes and the switch shows plain "Updates". A tap on the switch then turns them back on
(and shows the popover again). A tap outside the popover, or typing, closes it. pintiv's own "Get updates on this" sign-in never shows for this person. Without an `email`
claim, or without a token, Updates offers pintiv's sign-in as before. Put an `email` in the token
only when your app has verified it. The SDK sends the token with its settings request so pintiv
can tell it the person is covered; the email is kept in memory only, never logged, and never in an
event.

`Pintiv.setContext(_:)` attaches string keys and values about the app's state (a plan, a feature
flag) to each submission: at most 20 pairs, keys and values up to 100 characters, kept in memory
only. Put no secrets or personal data in it.

Call `Pintiv.reset()` when the user signs out of your app. It clears the identity token, the
context, any unsent draft and the reports saved offline (with their hashing key); ends the
sign-in session for the project and host in use (on the device, and on pintiv's server) and
deletes any other project's or host's session from the device;
gives the installation a new random install ID, so the next user's feedback can't be linked to
this user's; clears My feedback and its thumbnails; forgets where the person's updates went; and
starts the intro tour over. See "What the SDK keeps on the device" for what it leaves.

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

All requests go over HTTPS to the host picked with `apiHost`, with no cookies, no HTTP cache and no
redirects followed. Every request to pintiv's API carries the project key and the installation's
random install ID. Like any request an app makes, each one also carries iOS's standard headers:
the user agent (the app's name and build, and the iOS networking and Darwin versions) and the app's
preferred languages. The one exception is an error report (below): the project key alone, with a
fixed user agent (`pintiv-ios`) and language (`en`). `configure` sends nothing of its own: only reports saved offline earlier,
when some wait (below).

- **Project settings** (`GET /v1/sdk/config`), every time feedback opens (`open()`, `pointOut`,
  `pinHere`, shake and the screenshot prompt), and on a shake or system screenshot that may open
  feedback (not on an excluded screen, while feedback is open, or for the system's shake to undo;
  even when shake or the prompt then turns out to be off); when the app comes back to the foreground
  with settings a minute old or more (never before feedback was first asked to open in this launch);
  and for the intro tour (from the second visit, until its first tip has shown, only when the app
  set no tour anchor; at most once a launch, and once a day after a fetch that worked). Bounded as
  under "Open feedback" (once settings are cached, none within 5 seconds of the last and 60 an hour
  at most; one at a time). Besides the project key and the install ID, its headers are the platform
  (`X-Pintiv-Platform: ios`), the SDK version (`X-Pintiv-Sdk-Version`) and the app's bundle ID
  (`X-Pintiv-App-Id`, left out when it isn't a plain bundle ID). Nothing about the user, the device
  or the OS.
- **A submission**, when the user sends:
  - the comment, and the feedback type when the user picked one;
  - the screen name from `setScreen(_:)`, or null;
  - the app version and build, the platform, the OS version, the device model identifier (for
    example `iPhone15,2`), the SDK version and the locale;
  - the context from `setContext(_:)`, when set;
  - with a screenshot only: the masked JPEG, the pin's position, and the capture's size,
    orientation, scale, safe areas and whether the keyboard was up;
  - with pins on, what the pin points at: the view's accessibility identifier, or else its place
    in the app's view tree (the class names of its view controller and views, and a cell's
    section and row), the point within it, and the nearest scroll view (named the same way), its
    scroll position and its content size. Never the text, labels or values on screen. At most 1 KB;
  - with drawing on, the marks drawn on the screenshot (each mark's kind, color and points). Areas
    hidden with the hide tool are painted black into the image on the device and never sent on
    their own;
  - a random key per draft, so a retried send is never counted twice;
  - the identity token from `identify(token:)` and the sign-in session, when there are any.
- **A report saved offline**, later (see "Offline"): the same submission, byte for byte, with its
  own idempotency key and the install ID it was saved with. It goes only to the host it was saved
  for, while the same user is identified, with that user's current identity token and sign-in
  session.
- **Pins, threads, replies and upvotes**: with pins on, while pin mode is open, the screen name and
  the filters chosen (Mine or All, app versions, time range, statuses, type) to list the screen's
  pins. Then, from a pin or from an item in My feedback (even with pins off): the thread the person
  opens, the text of a reply they send, and their upvotes.
- **Similar feedback**, with that feature on, while the person types: the comment typed so far
  (once it is 12 characters or more, after a short pause; up to 5,000 characters) and the screen
  name, to find similar feedback on that screen. It is sent before the person taps Send, and even
  if they never do. An upvote from that list is sent as an upvote.
- **My feedback**, with that feature on, when the chooser opens: a request for the person's own
  feedback, and a "seen" mark when they open an item with new replies. Thumbnails of their own
  screenshots load only from pintiv's API host, with no project key, install ID, token or cookie.
- **The build kind**, on the pins, similar feedback and My feedback requests only (the
  `X-Pintiv-Build` header): `debug`, `testflight`, `internal` (the app uses `.staging`) or `store`,
  so the API can tell test builds from store builds. TestFlight is told by the name of the app's
  receipt file; the file is never read.
- The identity token and the sign-in session, when there are any, go with each submission and each
  pins, similar feedback and My feedback request, so pintiv knows whose feedback is whose.
- **Sign-in**, only when the user signs in: the email address and the code they type; for Google
  and Apple, the provider gives pintiv the email address and, when it has one, the person's name.
  `reset()` asks pintiv to end the session for the project and host in use.
- **When pintiv itself hits an error** (`POST /v1/sdk/diagnostics`), only then: one report per
  error (its type, the part of pintiv and the place pintiv caught it) per launch, at most 10 a
  launch, a few seconds after the first time, in the
  background; never retried (offline, it's dropped) and never stored. It holds only: `platform`
  (`ios`), `sdkVersion`, `osName` (`iOS`) and `osVersion` (`26.5`), `kind` (the error's type, such
  as `NSInvalidArgumentException`, or a Swift error's type name), `where` (the part of pintiv:
  `start`, `open`, `button`, `shortcut`, `sheet`, `identity`, `outbox`, …), `stack` (one frame:
  pintiv's own file name, function and line where it was caught; never your code's, never a path)
  and `count` (how many times it happened in the few seconds before the report went; later
  repeats in that launch aren't sent). No message (an exception's reason can
  hold your app's text), nothing about the app, the screen or the device beyond the iOS version,
  nothing about the person (no install ID, identity token, user ID or text) and no screenshot.
  `diagnostics: false` turns these reports off; pintiv still catches its errors and hides its
  button after one.

The user can hide more areas of the screenshot before sending, or remove it and send text only.

### What is never sent

- Unmasked pixels: masks are part of the image before any image object exists. If drawing or
  masking fails, there is no screenshot.
- Windows marked `pintivExcludedFromCapture`, pintiv's own UI, and excluded screens.
- The system screenshot that triggers the screenshot prompt: pintiv takes its own masked capture.
- Text, labels or values read from your views: the SDK never reads them (what the user types into
  pintiv is theirs to send). The screenshot shows the screen as it looks, minus the masked and
  hidden areas.
- Files, photos, contacts, location, motion data, the pasteboard, the advertising identifier or
  `identifierForVendor`: the SDK uses none of these APIs.
- Events beyond the anonymous counts below ("What pintiv counts"): `onEvent` and
  `onEventWithProperties` hand them to your app as they are. pintiv has no tracking or
  advertising code.
- Anything to the ideas board: with "Let them choose", its link opens in a Safari view
  (`SFSafariViewController`) exactly as set in the dashboard. pintiv adds no parameters, cookies
  or data. Like any web page, the board's site sees what a browser sends (the IP address, the
  user agent, and its own cookies from earlier visits in this app's Safari views). "Powered by
  pintiv" opens pintiv's website in Safari with fixed campaign tags only, nothing about the app or
  the person.

### What pintiv counts

Unless the app opts out, the SDK sends pintiv anonymous counts of its own feedback flow, so pintiv
can see where people stop and how long each step takes (`POST /v1/sdk/events`, to the `apiHost`
host). The `configure` call itself sends none (counts about saved reports it sends or deletes go
in the next batch), and no counts at all are sent while `isEnabled` is false.

- **Which steps:** the events `onEvent` gives the app (feedback opened, pin placed, comment sheet
  shown, Send tapped, sent, cancelled, a report saved offline, a tour tip shown, …), each with the
  time it happened. While feedback is open, each also says how many milliseconds since it opened,
  how it was opened (`button`, `shake`, `pin_here`, `point_out` or `other`) and whether it has a
  screenshot (`0` or `1` screens); "Go to the screen" showing says how it was opened too. Cancel and
  Discard say the step feedback was left at (`pin`, `comment`, `draw` or `sending`).
  `updatesToggled` says only whether updates are on and how (`app` or `pintiv`), never the email.
  A few events
  carry a count, a yes/no or a fixed value: on `opened`, whether the app turned haptics on; the pins
  shown (and how they were placed); the pin scope (mine or all) and the number of filters; the
  similar feedback found; the drawing tool; the side "Go to the screen"'s pin moved to, and how many
  reports were sent while it was open; the tour tip; how long a saved report waited; why one was
  deleted.
- **The random install ID:** each batch carries the project key, the platform, the SDK version, the
  app's bundle ID and the same random install ID as every other request (a UUID made by the SDK,
  not a device or advertising identifier). pintiv's analytics get only a one-way hash of it with
  the app's ID, so one installation's counts can be grouped without saying whose they are; no IP
  address or location is passed on. `reset()` gives the install a new ID and drops the counts not
  yet sent.
- **Never:** comment or reply text, screenshots, screen names, the context, user IDs, the identity
  token, email addresses or names.
- **How:** kept in memory only (at most 100 waiting; past that the oldest go), sent in batches every
  10 seconds while some wait (while feedback is open, at its close unless 50 wait), when feedback
  closes and when the app goes to the background (a short background task: no background mode). A
  batch that fails with no connection, `408`, `429` or `5xx` is tried once more, then dropped (when
  the server asks for a wait over 30 seconds, it is dropped at once and no counts are sent until
  then, an hour at most); any other refusal drops it at once. At most 60 requests an hour.
- **The opt-out:** `Pintiv.configure(projectKey: key, usageAnalytics: false)` sends none. On by
  default.

### What the SDK keeps on the device

The SDK writes files only for reports saved offline.

- **Reports saved offline** (`Application Support/pintiv/outbox` in your app's container), only
  after a send that found no connection: each report's submission as it would have been sent (the
  comment, the masked JPEG, the pin and what it points at, the drawn marks, the screen name, the
  context and the device details listed above), its idempotency key, when it was saved, the project
  key, the API host, the install ID, the screenshot's size, a random mark of the app launch that
  saved it (so `reset()` can tell older reports apart), and one-way hashes (HMAC-SHA256 with the key
  below) of the identified user's ID and of the sign-in session. Never a token, and never an
  unmasked screenshot. At most 10 reports or 50 MB (past that the oldest goes), each for 7 days at
  most. Excluded from backups, with iOS file protection (until the device is first unlocked),
  written and read off the main thread. Each report is deleted when it is sent, when the server
  refuses it for good, on Discard, after 7 days, when the app sends to another host, and on
  `reset()`, which deletes them all.
- **Keychain:** the sign-in session token, only after the user signs in, one per project and host
  (this app only, this device, never synced). `reset()` deletes them all; pintiv's server is asked
  to end only the one for the project and host in use. With the first report saved offline, a
  random key for its one-way hashes (so a hash can't be matched against guessed user IDs off the
  device); `reset()` deletes it.
- **UserDefaults:**
  - the random install ID (a UUID, one per host; not a device or advertising identifier).
    `reset()` replaces the current host's;
  - the intro tour's state: the number of visits, which tips were seen or skipped, and the
    project's tour settings last read (on or off, the "where to find" words, whether shake was on,
    when they were read, and the project key and host they belong to). `reset()` starts it over;
  - where the person left "Go to the screen"'s pin (its side and height). `reset()` keeps it.
- **In memory only:** the screenshot, the unsent draft (until it is sent, discarded or 24 hours
  old; a send that finds no connection moves it to the reports saved offline), the identity token,
  the context, the cached project settings, the pin filters chosen, the similar feedback found,
  the My feedback list and its thumbnails (at most 60), and the anonymous counts not yet sent (at
  most 100). All of it goes when the app is terminated.
- **The ideas board's website data:** when someone opens the board, iOS keeps that site's
  cookies and website data for the app's Safari views (in the app's container, apart from
  Safari's). iOS manages it, not the SDK, and `reset()` doesn't remove it.

### Privacy manifest

The package includes a privacy manifest (`PrivacyInfo.xcprivacy`, in the FeedbackNetwork target),
which Xcode adds to your app's privacy report:

- no tracking, and no tracking domains;
- collected, linked to the user, for App Functionality only, never for tracking: other user content
  (the comment, also while typing for similar feedback, the screenshot, drawn marks and replies),
  email address and name (only after the user signs in, or from your identity token), user ID
  (only when your app passes an identity token), device ID (the random install ID), product
  interaction (the screen name, the pin's position and what it points at, upvotes and filters) and
  other diagnostic data (device model, OS version, locale, app and SDK version, build kind);
- collected, not linked to the user, for Analytics, never for tracking: product interaction
  (pintiv's anonymous counts of the feedback flow, "What pintiv counts" above; none with
  `usageAnalytics: false`);
- collected, not linked to the user, for App Functionality, never for tracking: other diagnostic
  data (pintiv's reports of its own errors, "When pintiv itself hits an error" above; none with
  `diagnostics: false`);
- one required-reason API: UserDefaults, reason `CA92.1` (the SDK's own keys in your app's
  defaults).

How you answer Apple's App Privacy questions is your call; the facts above are what the SDK
collects. Context you pass with `setContext(_:)` is yours to declare.

For the counts, App Store Connect's **Product Interaction** gets the **Analytics** purpose, not
linked to the user and not used for tracking. App Store Connect asks once per data type whether it
is linked: the product interaction sent with feedback (the screen name and the pin) is linked, so
Product Interaction as a whole stays linked, with App Functionality and Analytics. With
`usageAnalytics: false`, Analytics isn't a purpose.

The error reports are **Other Diagnostic Data**, for **App Functionality**, not linked to the user
and not used for tracking. The diagnostic data sent with feedback (device model, OS version,
locale, app version) is linked, so App Store Connect's one answer for Other Diagnostic Data stays
linked, for App Functionality. With `diagnostics: false`, no error reports are sent; the
diagnostic data sent with feedback stays.

## Support

Questions and problems: support@pintiv.com.

## License

Copyright 2026 pintiv. Licensed under the Apache License, Version 2.0: see [LICENSE](LICENSE) and
[NOTICE](NOTICE).
