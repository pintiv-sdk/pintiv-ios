import Foundation

/// "Is this fixed for you?", word for word as the approved design has it.
enum FixAskStrings {
    /// The card's header on the ask.
    static let yourFeedback = "Your feedback"
    /// The card's header on the short reply, and the ask's second button.
    static let stillHappening = "Still happening"
    static let yes = "Yes, it's fixed"
    static let notNow = "Not now"
    static let close = "Close"
    static let closeHint = "Asks again later."
    /// The ask's question, with the version the fix shipped in.
    static func question(version: String) -> String {
        "The team fixed this in \(version). Is it fixed for you?"
    }
    /// The quote's second line, as the web's: "You sent this Dec 14", then the version and the
    /// screen when there are ones, " · " between ("You sent this Dec 14 · 3.2.1 · Checkout"). With no
    /// date, the version and the screen alone; empty with none of them (the line goes).
    static func reportLine(date: String?, version: String?, screen: String?) -> String {
        [date.map { "You sent this \($0)" } ?? "", version ?? "", screen ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The comment as quoted on the card.
    static func quoted(_ comment: String) -> String { "\u{201C}\(comment)\u{201D}" }
    static let thumbnail = "Your screenshot"
    /// The short reply.
    static let whatsWrong = "What's still wrong?"
    static let textHint = "Optional."
    /// "Attach this screen (3.2.2)", with the version the app runs.
    static func attach(version: String?) -> String {
        guard let version, !version.isEmpty else { return "Attach this screen" }
        return "Attach this screen (\(version))"
    }
    static let send = "Send to the team"
    static let footer = "Your reply goes to your feedback's thread. The team can answer you there."
    /// The thanks toast.
    static let thanks = "Thanks! The team will see that it's fixed."
    /// Read by VoiceOver once a "Still happening" went (the design has no toast for it).
    static let stillSent = "Sent to the team."
}
