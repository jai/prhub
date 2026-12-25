import Foundation
@testable import PRHubCore
@testable import PRKit
import Testing

/// Where PRHub keeps things on the device: a fixture's folder (`PRHubStorage.onDisk`) and the paired Worker's URL in the
/// Keychain (`WorkerURLStore`).
@MainActor
struct PRHubStorageTests {
    private let resources = IntegrationResources()

    private func checkout() throws -> PRSession {
        let defaults = resources.defaults()
        let storage = PRHubStorage.onDisk(
            directory: resources.directory(), defaults: defaults, sampleConfiguration: resources.defaults()
        )
        let environment = PRHubEnvironment.sample(
            usage: resources.usage(), storage: storage,
            build: PRHubBuild(hostedURL: nil, signInWithGitHub: false, selfHosted: true, samples: true),
            alertPermission: resources.alertPermission(defaults: defaults), network: PRNetwork(isOnline: true)
        )
        let model = environment.prs.model
        let row = try #require(model.rows.first { $0.number == 412 })
        return model.session(for: row)
    }

    @Test func issue193DescriptionEditorStartsWithTheEntireMarkdown() throws {
        let session = try checkout()
        let content = try #require(session.content)
        session.editDescription()
        #expect(session.openText(for: .description).wrappedValue == content.detail.body)
        #expect(content.detail.body.contains("\n\n"))
    }

    @Test func issue193LineDraftKeepsPastedIndentationAndBlankLines() throws {
        let session = try checkout()
        let target = PRComposerTarget.line(path: "src/checkout/CheckoutError.tsx", line: 9, side: .right)
        let text = "    await retryPayment(order.id);\n\n    setRetrying(false);"
        session.text(for: target).wrappedValue = text
        #expect(session.openText(for: target).wrappedValue == text)
    }

    @Test func issue193MultilineDraftSurvivesSwitchingReviewActions() throws {
        let session = try checkout()
        let review = session.text(for: .review(.comment))
        let comment = session.text(for: .comment)
        review.wrappedValue = "First line\nSecond line"
        #expect(comment.wrappedValue == "First line\nSecond line")
        comment.wrappedValue = "New first line\nNew second line"
        #expect(review.wrappedValue == "New first line\nNew second line")
    }

    @Test func issue193TwoLineDraftsStayIndependent() throws {
        let session = try checkout()
        let first = PRComposerTarget.line(path: "src/checkout/CheckoutError.tsx", line: 7, side: .right)
        let second = PRComposerTarget.line(path: "src/checkout/CheckoutError.tsx", line: 9, side: .right)
        session.text(for: first).wrappedValue = "First\nSecond"
        session.text(for: second).wrappedValue = "Third\nFourth"
        session.discardText(for: second)
        #expect(session.text(for: first).wrappedValue == "First\nSecond")
        #expect(session.openText(for: second).wrappedValue == nil)
    }

    @Test func issue193MultilineDraftSurvivesReopeningItsBinding() throws {
        let session = try checkout()
        let text = "Retry 🛒\nTry again"
        session.openText(for: .comment).wrappedValue = text
        #expect(session.text(for: .comment).wrappedValue == text)
    }

    /// "Try with sample PRs" from a paired environment: the samples' files go in their own folder, never the Worker's
    /// mirror, and leaving them clears their list settings from the preferences the list shares.
    @Test func theSamplesKeepTheirFilesApartAndLeaveNoListSettingBehind() throws {
        let directory = resources.directory()
        let defaults = resources.defaults()
        let storage = PRHubStorage.onDisk(directory: directory, defaults: defaults, sampleConfiguration: resources.defaults())
        let build = PRHubBuild(hostedURL: nil, signInWithGitHub: false, selfHosted: true, samples: true)
        let connection = PRHubEnvironment.sample(
            usage: resources.usage(), storage: storage, build: build,
            alertPermission: resources.alertPermission(defaults: defaults), network: PRNetwork(isOnline: true)
        ).connection
        let environment = PRHubEnvironment(
            connection: connection, storage: storage, alertPermission: resources.alertPermission(defaults: defaults),
            usage: resources.usage(), network: PRNetwork(isOnline: true)
        )
        let paired = Set(Self.names(in: directory.appending(path: "mirror")))

        environment.startSample()
        let row = try #require(environment.sample?.prs.model.rows.first)
        let sampleMirror = Self.names(in: directory.appending(path: "samples/mirror"))
        #expect(sampleMirror.contains(row.detailFileName), "the samples' files, in their own folder")
        #expect(Set(Self.names(in: directory.appending(path: "mirror"))) == paired, "the Worker's mirror untouched")

        defaults.set("acme,octocat|", forKey: "prOrgFilter")
        environment.endSample()
        #expect(defaults.object(forKey: "prOrgFilter") == nil)
    }

    @Test func theWorkersURLIsKeptInTheKeychainUntilDeleted() throws {
        let store = resources.keychain()
        #expect(try store.load() == nil)
        let first = try #require(URL(string: "https://pr-review.alex.workers.dev"))
        try store.save(first)
        #expect(try store.load() == first)
        let second = try #require(URL(string: "https://pr-review.acme.workers.dev"))
        try store.save(second)
        #expect(try store.load() == second, "a second save replaces the first")
        try store.delete()
        #expect(try store.load() == nil)
        try store.delete()
    }

    private static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }
}
