import DurableNetworking
import Foundation
#if os(iOS)
    import UIKit
#endif

/// The app's bundle ID: the keychain service its device secret and Worker URL live under. Installs from earlier PRHub
/// builds keep theirs under the same names, so they stay paired across updates.
public enum AppIdentity {
    static let bundleID: String = Bundle.main.bundleIdentifier ?? "com.jaigovindani.prreview"

    /// The XCTest host: the unit tests get an empty window instead of the live UI. Only a Debug build hosts tests, so a
    /// shipped one holds no test check (jai/agent-pager#358).
    public static var isRunningTests: Bool {
        #if DEBUG
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
            false
        #endif
    }

    /// What the app's words call the device it runs on.
    public static var deviceName: String {
        #if os(macOS)
            "Mac"
        #else
            "phone"
        #endif
    }

    /// What sign-in and pairing say when the Keychain refuses them.
    static var keychainProblem: String {
        "PRHub couldn't use this \(deviceName)'s keychain. Unlock the \(deviceName) and try again."
    }

    /// Whether a push can reach this app: the phone registers for them at launch (`AppDelegate`); the Mac does not.
    public static var receivesPushes: Bool {
        #if os(iOS)
            true
        #else
            false
        #endif
    }

    /// `<CFBundleShortVersionString> (<CFBundleVersion>)`.
    public static func appVersion(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(version) (\(build))"
    }

    /// Whether the device secret's "not found" may be believed: a keychain that cannot decrypt yet (a wake before the
    /// first unlock) has been seen to answer not-found (`DeviceSecretStore.loadOrCreate`).
    @MainActor static func protectedDataAvailability() -> @Sendable () -> Bool {
        #if os(iOS)
            let application = UIApplication.shared
            return { application.isProtectedDataAvailable }
        #else
            return { true }
        #endif
    }
}

/// The app's transports (DurableNetworking): nothing in PRHub makes a `URLSession` of its own.
enum AppNetwork {
    /// The PR screens' and the Worker client's: 15 s a request, and while someone is looking at the app a request made
    /// with no network waits for one. Nothing is repeated: a review or a comment must not land twice.
    static let transport = ReadsFailFastOffline(
        waiting: URLSessionTransport(isInForeground: { await appIsInForeground() }),
        quick: URLSessionTransport(policy: .quick),
        isOnline: { NetworkStatus.shared.isOnline }
    )
    /// Pairing and the hosted account's calls: one try, the request's own limit, no waiting for a network.
    static let oneTry = URLSessionTransport(policy: SessionPolicy(requestTimeout: 60, waitsForConnectivity: false))
    /// One outbox attempt: bounded request and resource timeouts so a socket wedged by app suspension fails quickly
    /// instead of stalling its lane; the outbox retries safely with its idempotency key (`client_ref`).
    static let outbox = URLSessionTransport(
        policy: SessionPolicy(requestTimeout: 20, waitsForConnectivity: false, resourceTimeout: 30)
    )
}

/// A read made while the system says there is no network fails at once, instead of waiting up to two minutes for one:
/// the screen keeps what it has and the offline banner says why. A write still waits, as before.
struct ReadsFailFastOffline: HTTPTransport {
    let waiting: any HTTPTransport
    let quick: any HTTPTransport
    let isOnline: @Sendable () -> Bool

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let isRead = (request.httpMethod ?? "GET") == "GET"
        return try await (isRead && !isOnline() ? quick : waiting).send(request)
    }
}

/// Whether someone is looking at the app: a request then waits for a network.
@MainActor
func appIsInForeground() -> Bool {
    #if os(iOS)
        UIApplication.shared.applicationState != .background
    #else
        true
    #endif
}
