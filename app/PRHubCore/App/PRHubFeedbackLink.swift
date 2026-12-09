import Foundation

/// A Feedback deep link (`prhub://feedback` or `prhub://feedback/<chat_id>`) handed to PRHub by another app.
struct PRHubFeedbackLink: Equatable, Sendable {
    static let scheme = "prhub"
    static let host = "feedback"

    /// The specific feedback chat to open, or `nil` for the Feedback list itself.
    let chatID: String?

    init?(_ incoming: URL) {
        guard let parts = URLComponents(url: incoming, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme,
              parts.host?.lowercased() == Self.host,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil
        else {
            return nil
        }
        let segments = incoming.pathComponents.filter { $0 != "/" }
        if segments.isEmpty {
            chatID = nil
            return
        }
        guard segments.count == 1, let id = segments.first, Self.isChatID(id) else {
            return nil
        }
        chatID = id
    }

    /// Matches FeedbackKit's server-minted chat identifier (`fb_` followed by 16 hex characters).
    static func isChatID(_ id: String) -> Bool {
        id.hasPrefix("fb_") && id.dropFirst(3).count == 16 && id.dropFirst(3).allSatisfy(\.isHexDigit)
    }
}
