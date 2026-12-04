import Foundation

/// Suggested reviewers (collaborators, recent reviewers, and teams) for a PR, as the Worker reads them from GitHub
/// (`GET /prs/{owner}/{repo}/{n}/reviewers`), and whether the viewer may edit this PR's reviewers.
public struct PRRepoReviewers: Decodable, Equatable, Sendable {
    public struct Reviewer: Decodable, Identifiable, Equatable, Sendable {
        /// GitHub username for a person, or team slug for a team.
        public let login: String
        /// Profile display name for a person, or human team name for a team.
        public let name: String?
        public let avatarUrl: String?
        public let team: Bool
        /// True when this person reviewed recent PRs on this repo.
        public let recent: Bool

        public init(
            login: String, name: String? = nil, avatarUrl: String? = nil, team: Bool = false, recent: Bool = false
        ) {
            self.login = login
            self.name = name
            self.avatarUrl = avatarUrl
            self.team = team
            self.recent = recent
        }

        public var id: String {
            team ? "team:\(login.lowercased())" : login.lowercased()
        }

        /// Display label: human team name for a team, or GitHub login for a person.
        public var displayName: String {
            team ? (name ?? login) : login
        }
    }

    public let reviewers: [Reviewer]
    /// True when the viewer authored the PR or has triage/write/maintain/admin access on the repo.
    public let canEdit: Bool

    public init(reviewers: [Reviewer], canEdit: Bool) {
        self.reviewers = reviewers
        self.canEdit = canEdit
    }
}
