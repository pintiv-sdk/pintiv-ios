import CoreGraphics
import Foundation

/// The words pintiv's UI shows and reads out, as the approved frames have them. English only for
/// now.
enum PintivStrings {
    // State 2: feedback mode.
    static let cancel = "Cancel"
    static let cancelHint = "Closes feedback. Nothing is sent."
    static let noScreenshot = "No screenshot"
    static let noScreenshotHint = "Continues without a screenshot."
    static let pill = "Tap anywhere to leave feedback"
    static let canvasLabel = "Screenshot of this screen"
    static let canvasHintNoPin = "Double-tap to place a pin in the center. Pinch to zoom."
    static let canvasHintPinned = "Swipe up or down for actions that move the pin."
    static let pinLabel = "Pin"
    static let pinHint = "Drag to move. Touch and hold to remove."
    static let placePinAtCenter = "Place pin in the center"
    static let moveUp = "Move pin up"
    static let moveDown = "Move pin down"
    static let moveLeft = "Move pin left"
    static let moveRight = "Move pin right"
    static let removePin = "Remove pin"
    static let pinPlacedAnnouncement = "Pin placed"
    static let pinRemovedAnnouncement = "Pin removed"
    static let floatingButton = "Send feedback"
    static let floatingButtonHint = "Opens feedback on this screen. Drag to move the button."

    // The chooser (frame 46:2213), when the project lets people choose. The server's title and
    // subtitle replace these when sent.
    static let chooserTitle = "Feedback"
    static let chooserSubtitle = "Help make this app better."
    static let chooserCaptureTitle = "Point out something"
    static let chooserCaptureSubtitle = "Tap a spot in the app and leave a comment."
    static let chooserCaptureHint = "Closes this sheet so you can drop a pin."
    static let chooserIdeasTitle = "Explore ideas"
    static let chooserIdeasSubtitle = "Suggest improvements and vote on ideas."
    static let chooserLinkHint = "Opens in a Safari view. pintiv sends nothing with it."
    static let chooserClose = "Close"
    static let chooserCloseHint = "Closes this sheet."

    /// "Explore ideas opens the community feedback board." (shown after an ⓘ), under the options
    /// when there is a link option.
    static func chooserLinkNote(_ linkTitle: String) -> String {
        "\(linkTitle) opens the community feedback board."
    }

    // Go to the screen (Row 1: frames 3, 3b and 3c).
    static let pickScreenHintStep1 = "1. Navigate to the screen you want to give feedback on"
    static let pickScreenHintStep2 = "2. Then tap this icon"
    static let pickScreenHint = pickScreenHintStep1 + "\n" + pickScreenHintStep2
    /// After a drag left pin mode to scroll (114:4571).
    static let pickScreenScrollHintStep1 = "1. Scroll or go to the part you want"
    static let pickScreenScrollHint = pickScreenScrollHintStep1 + "\n" + pickScreenHintStep2
    /// Pin mode's VoiceOver action: the same switch as a drag (114:4571).
    static let scrollAppFirst = "Scroll the app first"
    static let pickScreenPin = "Send feedback on this screen"
    static let pickScreenPinHint = "Takes a screenshot of the screen on show."
    static let pickScreenClose = "Remove the pin"
    static let pickScreenCloseHint = "Removes pintiv’s pin. Nothing more is sent."
    static let pickScreenMoveLeft = "Move to left side"
    static let pickScreenMoveRight = "Move to right side"

    // States 3 and 4: the composer.
    static let composerTitle = "What could we improve here?"
    static let commentPlaceholder = "Tell us what you’d like to change or what isn’t working."
    static let commentLabel = "Your feedback"
    static let commentHint = "Required."
    static let review = "Review"
    static let thumbnailLabel = "Screenshot with your pin"
    static let thumbnailHint = "Opens the screenshot to review it or hide parts of it."
    static let typeIdea = "Suggest an idea"
    static let typeProblem = "Something’s wrong"
    static let getUpdatesTitle = "Get updates on this"
    static let getUpdatesSubtitle = "Sign in to hear back when the team replies"
    static let getUpdatesSignedIn = "You’ll get updates on this"
    static let getUpdatesSignedInSubtitle = "We’ll let you know when the team replies"
    static let send = "Send feedback"
    static let sendDisabledHint = "Write a comment first."
    /// The footer with a screenshot (the frame's line).
    static let footer = "Your screenshot goes only to the team that makes this app."
    /// The footer when there's no screenshot (text-only, or the screenshot was removed).
    static let footerTextOnly = "Your feedback goes only to the team that makes this app."

    static func footer(hasScreenshot: Bool) -> String { hasScreenshot ? footer : footerTextOnly }

    // State 5: screenshot review.
    static let reviewTitle = "Review screenshot"
    static let reviewClose = "Close"
    static let reviewCloseHint = "Closes the review without changes."
    static let reviewDone = "Done"
    static let hiddenByApp = "Hidden by the app"
    static let hiddenByYou = "Hidden by you · tap to undo"
    static let hiddenByYouLabel = "Hidden by you"
    static let hiddenByYouHint = "Double-tap to show this area again."
    static let reviewNote = "Black boxes are removed before anything is sent."
    static let hideArea = "Hide an area"
    static let hideAreaHint = "Then drag across the screenshot to cover the area."
    static let hideAreaActive = "Drag to hide"
    static let removeScreenshot = "Remove screenshot"
    static let removeScreenshotHint = "Sends your feedback without the screenshot."
    static let areaHiddenAnnouncement = "Area hidden"
    static let maxAreasHidden = "You can hide up to 50 areas. Tap one to undo it first."
    static let areaShownAnnouncement = "Area shown again"
    static let screenshotRemovedAnnouncement = "Screenshot removed"
    static let hideAreaVoiceOver = "Swipe up or down on the screenshot for actions that hide part of it."
    static let hideTopThird = "Hide the top third"
    static let hideMiddleThird = "Hide the middle third"
    static let hideBottomThird = "Hide the bottom third"

    // States 6 to 8.
    static let sending = "Sending…"
    static let stillSending = "Still sending…"
    static let successTitle = "Thanks for your feedback!"
    static let successBody = "We appreciate your help making the app better."
    static let failure = "Couldn’t send. Check your connection and try again."
    static let tryAgain = "Try again"
    static let close = "Close"
    static let closeHint = "Keeps your feedback for 24 hours to send later."

    // Offline (O1 to O4).
    static let offlineNote = "You're offline. Send saves this and sends it when you're back online."
    static let savedOffline = "Saved. Sends when you're back online."
    /// "2 saved reports sent", "1 saved report sent".
    static func savedReportsSent(_ count: Int) -> String {
        "\(count) saved \(count == 1 ? "report" : "reports") sent"
    }
    /// "Waiting to send · 2".
    static func waitingToSendHeader(_ count: Int) -> String { "Waiting to send · \(count)" }
    static let waitingToSendAccessibilityHeader = "Waiting to send"
    static let sentHeader = "Sent"
    static let waitingToSend = "Waiting to send"
    static let sendsWhenOnline = "Sends when you're back online"
    static let discard = "Discard"
    static let discardSavedAccessibility = "Discard this saved report"
    static let discardSavedTitle = "Discard this report?"
    static let discardSavedMessage = "It hasn't been sent."
    /// A saved report's age: "Just now", "5 min ago", "3 hr ago", "1 day ago", "2 days ago".
    static let justNow = "Just now"
    static func minutesAgo(_ minutes: Int) -> String { "\(minutes) min ago" }
    static func hoursAgo(_ hours: Int) -> String { "\(hours) hr ago" }
    static func daysAgo(_ days: Int) -> String { days == 1 ? "1 day ago" : "\(days) days ago" }
    /// The same, as VoiceOver reads it: "5 minutes ago".
    static func minutesAgoSpoken(_ minutes: Int) -> String { minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
    static func hoursAgoSpoken(_ hours: Int) -> String { hours == 1 ? "1 hour ago" : "\(hours) hours ago" }

    // State 4b: sign-in for updates, and its code step.
    static let signInTitle = "Get updates on this"
    static let signInBody = "Sign in so the team can reply. We’ll email you when your feedback gets a reply or changes status."
    static let continueWithGoogle = "Continue with Google"
    static let continueWithApple = "Continue with Apple"
    static let or = "or"
    static let emailLabel = "Email"
    static let emailPlaceholder = "name@example.com"
    static let emailMeACode = "Email me a code"
    static let notNow = "Not now"
    static let signInFooter = "We only use your email for updates about your feedback."
    static let codeTitle = "Enter your code"
    static let codeLabel = "Code"
    static let codePlaceholder = "6-digit code"
    static let verify = "Continue"
    static let useAnotherEmail = "Use a different email"
    static let resendCode = "Send a new code"
    static let signInFailed = "Couldn’t sign in. Try again."
    static let codeInvalid = "That code didn’t work. Check it and try again."
    static let emailInvalid = "Enter a valid email address."
    static let signedInAnnouncement = "Signed in. You’ll get updates on this."
    static let providerHint = "Opens a secure sign-in page."
    static let emailMeACodeHint = "Sends a sign-in code to this address."
    static let verifyHint = "Signs you in with this code."
    static let verifyDisabledHint = "Enter the 6-digit code first."
    static let useAnotherEmailHint = "Goes back to change the address."
    static let resendCodeHint = "Emails you a new code."
    static let notNowHint = "Goes back to your feedback without signing in."
    static let newCodeSentAnnouncement = "A new code was sent."
    static let inProgress = "In progress"

    /// "We sent a 6-digit code to name@example.com." Shown on screen only; never logged.
    static func codeBody(_ email: String) -> String {
        "We sent a 6-digit code to \(email). It works for 10 minutes."
    }

    /// "1,234 of 2,000 characters", read by VoiceOver near the limit.
    static func characterCount(_ count: Int, limit: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let used = formatter.string(from: NSNumber(value: count)) ?? "\(count)"
        let total = formatter.string(from: NSNumber(value: limit)) ?? "\(limit)"
        return "\(used) of \(total) characters"
    }

    // Pin mode with pins on (frame 3); Mine and All are the filters sheet's Show row (frame 4).
    static let pinsScopeMine = "Mine"
    static let pinsScopeAll = "All"
    static let filters = "Filters"
    static let filtersHint = "Opens the filters for the pins."
    static let pinThreadHint = "Opens its thread."
    static let markerHint = "Opens the first one’s thread."
    static let stepperLabel = "Pins"
    static let stepperHint = "Swipe up or down to step through the pins."
    static let previousPin = "Previous pin"
    static let nextPin = "Next pin"
    static let removeScreenshotShort = "Remove"

    /// "Filters, 2 on", or "Filters" when none is on.
    static func filtersLabel(on count: Int) -> String { count > 0 ? "\(filters), \(count) on" : filters }

    /// "Pin 2: Smooth pursuits starts…"
    static func pinThreadLabel(number: Int, preview: String) -> String {
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Pin \(number)" : "Pin \(number): \(trimmed)"
    }

    /// "↑ 3 above" and "↓ 2 below" (frame 3c).
    static func markerAbove(_ count: Int) -> String { "↑ \(count) above" }
    static func markerBelow(_ count: Int) -> String { "↓ \(count) below" }

    /// "3 pins above", "1 pin below", as VoiceOver reads the markers.
    static func markerLabel(_ count: Int, above: Bool) -> String {
        "\(count) \(count == 1 ? "pin" : "pins") \(above ? "above" : "below")"
    }

    /// "2 of 5".
    static func stepperValue(_ number: Int, of total: Int) -> String { "\(number) of \(total)" }

    /// "5 pins", before one is chosen.
    static func stepperNone(_ total: Int) -> String { "\(total) \(total == 1 ? "pin" : "pins")" }

    /// "Pin at 42% across, 17% down."
    static func pinValue(_ position: CGPoint) -> String {
        let x = Int((position.x * 100).rounded())
        let y = Int((position.y * 100).rounded())
        return "\(x)% across, \(y)% down"
    }
}
