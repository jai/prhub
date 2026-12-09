import Foundation
@testable import PRHubCore
import PRHubTestSupport
@testable import PRKit
import Testing

struct PRHubFeedbackLinkTests {
    @Test(arguments: [
        ("prhub://feedback", nil as String?),
        ("prhub://feedback/", nil as String?),
        ("prhub://feedback/fb_0123456789abcdef", "fb_0123456789abcdef"),
        ("prhub://feedback/fb_0123456789abcdef/", "fb_0123456789abcdef"),
        ("prhub://feedback/fb_0123456789abcdef?src=alert", "fb_0123456789abcdef"),
        ("PRHUB://FEEDBACK/fb_0123456789abcdef", "fb_0123456789abcdef"),
    ])
    func validFeedbackLinksParseTheOptionalChatID(text: String, chatID: String?) throws {
        let url = try #require(URL(string: text))
        let link = try #require(PRHubFeedbackLink(url))
        #expect(link.chatID == chatID)
    }

    @Test(arguments: [
        "prhub://settings",
        "prhub://setup?worker=https%3A%2F%2Fa.example&code=7KQ2M9XA",
        "prhub-pr://feedback/fb_0123456789abcdef",
        "https://feedback/fb_0123456789abcdef",
        "prhub://user@feedback/fb_0123456789abcdef",
        "prhub://feedback:8443/fb_0123456789abcdef",
        "prhub://feedback/fb_0123456789abcdef#frag",
        "prhub://feedback/not-a-chat",
        "prhub://feedback/fb_short",
        "prhub://feedback/fb_0123456789abcdef/extra",
    ])
    func malformedOrNonFeedbackLinksAreRejected(_ text: String) throws {
        #expect(try PRHubFeedbackLink(#require(URL(string: text))) == nil)
    }

    @MainActor @Test func openFeedbackLinkNavigatesToFeedbackAndChatWhenEnabled() throws {
        let resources = UnitResources()
        let serving = resources.paired(features: [.feedback])
        let chatURL = try #require(URL(string: "prhub://feedback/fb_0123456789abcdef"))
        let listURL = try #require(URL(string: "prhub://feedback"))
        let otherURL = try #require(URL(string: "prhub://settings"))

        #expect(!serving.openFeedbackLink(otherURL))
        #expect(serving.openFeedbackLink(chatURL))
        #expect(serving.navigation.selectedTab == .feedback)
        #expect(serving.navigation.feedbackChat?.chat == "fb_0123456789abcdef")

        let first = serving.navigation.feedbackChat
        #expect(serving.openFeedbackLink(chatURL))
        #expect(serving.navigation.feedbackChat != first, "re-opening the same chat mints a fresh request")

        #expect(serving.openFeedbackLink(listURL))
        #expect(serving.navigation.selectedTab == .feedback)
        #expect(serving.navigation.feedbackChat == nil)

        let disabled = resources.paired(features: [])
        #expect(disabled.openFeedbackLink(chatURL))
        #expect(disabled.navigation.selectedTab == .prs)
        #expect(disabled.navigation.feedbackChat == nil)

        let sample = resources.sample()
        #expect(sample.openFeedbackLink(chatURL))
        #expect(sample.navigation.feedbackChat == nil)
    }

    @MainActor @Test func coldLaunchFeedbackLinkReplaysOnceWorkerConfigLoads() async throws {
        let resources = UnitResources()
        let defaults = resources.defaults()
        let storage = resources.storage(settings: defaults)
        let config = DeviceConfig(features: [.feedback], login: "octocat")
        let connection = try WorkerConnection(
            endpoint: WorkerEndpoint(fixed: #require(URL(string: "https://worker.example.com"))),
            pairing: DevicePairing(pair: { _, _ in throw URLError(.badURL) }, save: { _ in }),
            fetchConfig: { _ in config }, forgetSecret: {}, defaults: defaults, build: UnitResources.build,
            usage: resources.usage()
        )
        let environment = PRHubEnvironment(
            connection: connection, storage: storage, alertPermission: resources.alertPermission(defaults: defaults),
            access: .offline, isSample: false, usage: resources.usage(), network: PRNetwork(isOnline: true)
        )
        environment.readDeliveredAlerts = { [] }
        let chatURL = try #require(URL(string: "prhub://feedback/fb_0123456789abcdef"))

        #expect(environment.connection.config == nil)
        #expect(environment.openFeedbackLink(chatURL))
        #expect(environment.navigation.selectedTab == .prs)
        #expect(environment.navigation.feedbackChat == nil)

        await environment.becameActive()
        #expect(environment.navigation.selectedTab == .feedback)
        #expect(environment.navigation.feedbackChat?.chat == "fb_0123456789abcdef")
    }
}
