import AuthenticationServices
import Foundation
@testable import PRHubCore
import Synchronization
import Testing

/// Regression tests for `WebSignIn.authenticate`: on macOS, `ASWebAuthenticationSession` invokes its completion handler
/// on a background XPC queue (`SafariLaunchAgent`). If the completion closure inherits `@MainActor` isolation, Swift 6
/// traps with `EXC_BREAKPOINT` / `_swift_task_checkIsolatedSwift` (`dispatch_assert_queue_fail`).
struct WebSignInTests {
    private static let startURL = URL(string: "https://worker.example/auth/github/start?state=abc")!
    private static let callbackURL = URL(string: "https://worker.example/auth/github/done?code=xyz&state=abc")!

    @Test func backgroundQueueCompletionReturnsCallbackURLWithoutMainActorTrap() async throws {
        let queue = DispatchQueue(label: "test.web-sign-in.xpc")
        let startedOnMain = Mutex(false)
        let completedOffMain = Mutex(false)

        let returned = try await WebSignIn.authenticate(start: Self.startURL, host: "worker.example") { _, _, _, completion in
            startedOnMain.withLock { $0 = Thread.isMainThread }
            queue.async {
                completedOffMain.withLock { $0 = !Thread.isMainThread }
                completion(Self.callbackURL, nil)
            }
            return true
        }

        #expect(returned == Self.callbackURL)
        #expect(startedOnMain.withLock { $0 }, "session starter runs on the main actor")
        #expect(completedOffMain.withLock { $0 }, "completion handler ran on a background queue without trapping")
    }

    @Test func backgroundQueueCancellationMapsToCancelled() async {
        let queue = DispatchQueue(label: "test.web-sign-in.cancel")
        await #expect(throws: SignInError.cancelled) {
            _ = try await WebSignIn.authenticate(start: Self.startURL, host: "worker.example") { _, _, _, completion in
                queue.async {
                    let error = NSError(
                        domain: ASWebAuthenticationSessionErrorDomain,
                        code: ASWebAuthenticationSessionError.canceledLogin.rawValue
                    )
                    completion(nil, error)
                }
                return true
            }
        }
    }

    @Test func backgroundQueueOtherErrorMapsToSessionUnavailable() async {
        let queue = DispatchQueue(label: "test.web-sign-in.error")
        await #expect(throws: SignInError.sessionUnavailable) {
            _ = try await WebSignIn.authenticate(start: Self.startURL, host: "worker.example") { _, _, _, completion in
                queue.async {
                    let error = NSError(
                        domain: ASWebAuthenticationSessionErrorDomain,
                        code: ASWebAuthenticationSessionError.presentationContextInvalid.rawValue
                    )
                    completion(nil, error)
                }
                return true
            }
        }
    }

    @Test func startFailureResumesOnceAndIgnoresLateBackgroundCallback() async {
        let queue = DispatchQueue(label: "test.web-sign-in.start-fail")
        let lateCallback = Mutex<(@Sendable (URL?, (any Error)?) -> Void)?>(nil)

        await #expect(throws: SignInError.sessionUnavailable) {
            _ = try await WebSignIn.authenticate(start: Self.startURL, host: "worker.example") { _, _, _, completion in
                lateCallback.withLock { $0 = completion }
                return false
            }
        }

        // Firing the completion handler afterward from a background queue must not double-resume or trap.
        if let completion = lateCallback.withLock({ $0 }) {
            await withCheckedContinuation { done in
                queue.async {
                    completion(Self.callbackURL, nil)
                    done.resume()
                }
            }
        }
    }

    @Test func duplicateBackgroundCallbacksResumeStrictlyOnce() async throws {
        let queue = DispatchQueue(label: "test.web-sign-in.duplicate")
        let returned = try await WebSignIn.authenticate(start: Self.startURL, host: "worker.example") { _, _, _, completion in
            queue.async {
                completion(Self.callbackURL, nil)
                completion(nil, NSError(domain: ASWebAuthenticationSessionErrorDomain, code: 1))
            }
            return true
        }
        #expect(returned == Self.callbackURL)
    }
}
