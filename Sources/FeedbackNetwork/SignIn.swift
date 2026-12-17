import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// PKCE (RFC 7636, S256) for the Google and Apple sign-in.
package enum PKCE {
    /// 32 random bytes as base64url without padding: 43 characters.
    package static func makeVerifier() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return base64url(Data(bytes))
    }

    /// base64url (no padding) of the verifier's SHA-256.
    package static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    package static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Who signed in (`SessionCustomer`). Kept in memory; never logged.
package struct SignedInCustomer: Sendable, Equatable {
    package var method: SignInMethod
    package var email: String?
}

/// Why a sign-in failed.
package enum SignInFailure: Error, Sendable, Equatable {
    /// The user closed the in-app browser, or the provider said `access_denied`.
    case cancelled
    /// The API refused or failed (`invalidCode`, `rateLimited`, `signInMethodUnavailable`…).
    case api(APIFailure)
    /// The provider or the server's check of its ID token failed (`server_error`, `invalid_token`).
    case provider(String)
    /// The return URL wasn't the one this sign-in waits for (wrong scheme, no code, replayed,
    /// or another sign-in's).
    case invalidCallback
    /// Another sign-in is already running.
    case inProgress
    /// The in-app browser could not be shown.
    case unavailable
}

/// The in-app browser. The real one is `ASWebAuthenticationSession`; tests use a fake.
package protocol WebAuthenticating: Sendable {
    /// Opens `url` and returns the URL the browser was sent back to (`callbackScheme://…`).
    func authenticate(url: URL, callbackScheme: String) async -> Result<URL, SignInFailure>
    /// Closes the browser, if open.
    func cancel()
}

/// `ASWebAuthenticationSession`, in an ephemeral browser session (no cookies shared with Safari),
/// shown over the foreground scene's key window.
package final class SystemWebAuthenticator: WebAuthenticating, @unchecked Sendable {
    /// The browser's window provider, kept apart so this class isn't tied to the main actor:
    /// `cancel()` may be called from any thread.
    private let anchorProvider = PresentationAnchorProvider()
    private let lock = NSLock()
    private var session: ASWebAuthenticationSession?
    /// Bumped by `cancel()` and by each new sign-in: a browser queued before a cancel never opens,
    /// and an old browser's completion never touches a newer one.
    private var ticket = 0

    package init() {}

    package func authenticate(url: URL, callbackScheme: String) async -> Result<URL, SignInFailure> {
        let mine: Int = lock.pintivLocked {
            ticket += 1
            return ticket
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Result<URL, SignInFailure>, Never>) in
            let once = ResumeOnce(continuation)
            // `self` held for this one hop to the main queue (as before); the browser's completion
            // holds it weakly.
            DispatchQueue.main.async { [self] in
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callback, error in
                    self?.release(ticket: mine)
                    if let callback {
                        once.resume(.success(callback))
                    } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                        once.resume(.failure(.cancelled))
                    } else {
                        once.resume(.failure(.unavailable))
                    }
                }
                session.presentationContextProvider = self.anchorProvider
                session.prefersEphemeralWebBrowserSession = true
                // The check and the store in one step: a cancel() either comes before it (and the
                // browser never opens) or finds the session (and closes it).
                let current: Bool = self.lock.pintivLocked {
                    guard self.ticket == mine else { return false }
                    self.session = session
                    return true
                }
                guard current else {
                    once.resume(.failure(.cancelled))
                    return
                }
                if !session.start() {
                    self.release(ticket: mine)
                    once.resume(.failure(.unavailable))
                }
            }
        }
    }

    /// How many sign-ins and cancels there were (for the tests, to order a cancel after a start).
    package var ticketForTests: Int { lock.pintivLocked { ticket } }

    package func cancel() {
        let current: ASWebAuthenticationSession? = lock.pintivLocked {
            ticket += 1
            let current = session
            session = nil
            return current
        }
        guard let current else { return }
        DispatchQueue.main.async { current.cancel() }
    }

    /// Drops the session if it is still the one for `ticket`.
    private func release(ticket mine: Int) {
        lock.pintivLocked {
            if ticket == mine { session = nil }
        }
    }
}

/// Shows the in-app browser over the foreground scene's key window (UIKit calls it on the main
/// thread).
final class PresentationAnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            if let window = active?.windows.first(where: { $0.isKeyWindow }) ?? active?.windows.first {
                return window
            }
            return ASPresentationAnchor()
        }
    }
}

/// Resumes a continuation once, whichever callback comes first.
final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}

/// The parts of a sign-in response the SDK keeps.
enum SessionResponse {
    static func parse(_ body: Data) -> (token: String, customer: SignedInCustomer)? {
        guard body.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let token = object["sessionToken"] as? String, SessionStore.isValidToken(token),
              let customer = parseCustomer(object["customer"]) else { return nil }
        return (token, customer)
    }

    static func parseCustomer(_ value: Any?) -> SignedInCustomer? {
        guard let customer = value as? [String: Any], let methodName = customer["method"] as? String,
              let method = SignInMethod(rawValue: methodName) else { return nil }
        return SignedInCustomer(method: method, email: customer["email"] as? String)
    }
}

/// The return URL's answer from the Google or Apple sign-in.
package enum SignInCallback: Equatable {
    case code(String)
    case error(String)

    /// Reads `callbackScheme://…?code=pexc_…` or `?error=…`. Nil for anything else: another
    /// scheme, both or neither, several of either, or a code that isn't an exchange code.
    package static func parse(_ url: URL, expectedScheme: String) -> SignInCallback? {
        guard url.scheme?.lowercased() == expectedScheme.lowercased(),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let codes = items.filter { $0.name == "code" }
        let errors = items.filter { $0.name == "error" }
        switch (codes.count, errors.count) {
        case (1, 0):
            guard let code = codes[0].value, code.count <= 256,
                  code.range(of: "^pexc_[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
            return .code(code)
        case (0, 1):
            guard let error = errors[0].value, !error.isEmpty, error.count <= 64 else { return nil }
            return .error(error)
        default:
            return nil
        }
    }
}
