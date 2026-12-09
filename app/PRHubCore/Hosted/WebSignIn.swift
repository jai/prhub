import AuthenticationServices
import Foundation
import Synchronization
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// The app's `Authenticate`: `ASWebAuthenticationSession` on `/auth/github/start`, catching the HTTPS callback
/// `https://<worker host>/auth/github/done`. Only an app with `webcredentials:<host>` in its associated domains may catch
/// it (app/Config/PRHub.xcconfig), so no other app can take the code. Not ephemeral: someone signed in to github.com in
/// Safari only has to authorize PRHub.
///
/// Explicitly `nonisolated`: `ASWebAuthenticationSession` invokes its completion handler on a background XPC queue on
/// macOS, so the completion closure must never inherit `@MainActor` isolation.
enum WebSignIn {
    /// Starts an authentication session on the main actor with a `nonisolated` `@Sendable` completion handler and
    /// returns `false` if the session could not start. Production builds an `ASWebAuthenticationSession`; unit tests
    /// inject a fake that invokes `completion` from a background GCD queue.
    typealias Starter = @MainActor @Sendable (
        _ start: URL,
        _ host: String,
        _ anchor: ASWebAuthenticationPresentationContextProviding,
        _ completion: @escaping @Sendable (URL?, (any Error)?) -> Void
    ) -> Bool

    static let live: Authenticate = { start, host in
        try await authenticate(start: start, host: host)
    }

    static func authenticate(
        start: URL,
        host: String,
        starter: Starter? = nil
    ) async throws -> URL {
        let hold = await MainActor.run { SessionHold() }
        let startSession: Starter = starter ?? { start, host, anchor, completion in
            let session = ASWebAuthenticationSession(
                url: start,
                callback: .https(host: host, path: SignInAttempt.callbackPath),
                completionHandler: completion
            )
            session.presentationContextProvider = anchor
            hold.session = session
            return session.start()
        }
        defer {
            Task { @MainActor in hold.session = nil }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let pending = Mutex<CheckedContinuation<URL, any Error>?>(continuation)
            let finish: @Sendable (Result<URL, any Error>) -> Void = { result in
                guard let waiting = pending.withLock({ state -> CheckedContinuation<URL, any Error>? in
                    let current = state
                    state = nil
                    return current
                }) else {
                    return
                }
                waiting.resume(with: result)
            }
            let completion = makeCompletionHandler(finish: finish)
            Task { @MainActor in
                if !startSession(start, host, hold.anchor, completion) {
                    finish(.failure(SignInError.sessionUnavailable))
                }
            }
        }
    }

    /// Creates a `nonisolated` `@Sendable` completion handler for `ASWebAuthenticationSession` so Swift 6 never emits
    /// a main-actor executor assertion (`_swift_task_checkIsolatedSwift`) when AuthenticationServices calls back on a
    /// background XPC queue.
    nonisolated static func makeCompletionHandler(
        finish: @escaping @Sendable (Result<URL, any Error>) -> Void
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        { url, error in
            finish(mapOutcome(url: url, error: error))
        }
    }

    nonisolated static func mapOutcome(url: URL?, error: (any Error)?) -> Result<URL, any Error> {
        if let url {
            return .success(url)
        }
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
            return .failure(SignInError.cancelled)
        }
        return .failure(SignInError.sessionUnavailable)
    }

    /// Retains the active `ASWebAuthenticationSession` and its presentation anchor on the main actor until completion.
    @MainActor
    private final class SessionHold {
        var session: ASWebAuthenticationSession?
        let anchor = PresentationAnchor()
    }

    /// The key window the sheet rises from, queried on the main actor.
    @MainActor
    private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
            #if os(iOS)
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
            #elseif os(macOS)
                return NSApplication.shared.keyWindow
                    ?? NSApplication.shared.mainWindow
                    ?? NSApplication.shared.windows.first
                    ?? ASPresentationAnchor()
            #else
                return ASPresentationAnchor()
            #endif
        }
    }
}
