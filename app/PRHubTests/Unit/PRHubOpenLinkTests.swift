import Foundation
@testable import PRHubCore
@testable import PRKit
import Testing

struct PRHubOpenLinkTests {
    private static func incoming(_ target: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "prhub-pr"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: target)]
        return try #require(parts.url)
    }

    @Test(arguments: ["", "/files", "/changes"])
    func theOriginalGitHubURLAndItsPageAreKept(_ suffix: String) throws {
        let target = "https://github.com/acme/web/pull/412\(suffix)?w=1#diff-abcR12"
        let destination = try #require(try PRHubOpenLink(Self.incoming(target)))
        #expect(destination.url.absoluteString == target)
        #expect(destination.link == PRLink(ref: PullRequestRef(repo: "acme/web", number: 412),
                                           showsDiff: !suffix.isEmpty))
    }

    @Test(arguments: [
        "http://github.com/acme/web/pull/412",
        "https://github.com.evil.example/acme/web/pull/412",
        "https://github.com@evil.example/acme/web/pull/412",
        "https://name:password@github.com/acme/web/pull/412",
        "https://github.com/acme/web/issues/412",
        "https://github.com/acme/web/pull/0",
        "https://github.com/acme/web/pull/-1",
        "https://github.com/acme%2Fother/web/pull/412",
        "https://github.com:8443/acme/web/pull/412",
        "javascript:alert(1)",
    ])
    func onlyAGitHubHTTPSPullRequestIsAccepted(_ target: String) throws {
        #expect(try PRHubOpenLink(Self.incoming(target)) == nil)
    }

    @Test(arguments: [
        "prhub-pr://open",
        "prhub-pr://open?url=",
        "prhub-pr://open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412&url=other",
        "prhub-pr://open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412&extra=1",
        "prhub-pr://open/path?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412",
        "prhub-pr://user@open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412",
        "prhub-pr://open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412#fragment",
        "prhub-pr://setup?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412",
        "prhub://open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412",
        "https://open?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F412",
    ])
    func aMalformedOrAmbiguousHandoffIsRejected(_ text: String) throws {
        #expect(try PRHubOpenLink(#require(URL(string: text))) == nil)
    }

    @Test(arguments: [
        "https://github.com/acme/web/pull/412",
        "https://github.com/acme/web/pull/412/files?w=1&diff=split#diff-abcR12",
    ])
    func aSharedPullRequestLinkBecomesTheHandoffForTheSameURL(_ target: String) throws {
        let shared = try #require(URL(string: target))
        let handoff = try #require(PRHubOpenLink.handoff(for: shared))
        #expect(handoff.scheme == "prhub-pr")
        #expect(try #require(PRHubOpenLink(handoff)).url.absoluteString == target)
    }

    @Test(arguments: [
        "https://github.com/acme/web/issues/412",
        "https://example.com/acme/web/pull/412",
        "http://github.com/acme/web/pull/412",
    ])
    func aSharedLinkThatIsNotAPullRequestHasNoHandoff(_ target: String) throws {
        let shared = try #require(URL(string: target))
        #expect(PRHubOpenLink.handoff(for: shared) == nil)
    }

    #if DEBUG && os(macOS)
        @Test func macDebugBuildAcceptsDebugSchemesToAvoidHijackingProductionLaunchServices() throws {
            let target = "https://github.com/acme/web/pull/412"
            var parts = URLComponents()
            parts.scheme = PRHubOpenLink.debugScheme
            parts.host = "open"
            parts.queryItems = [URLQueryItem(name: "url", value: target)]
            let url = try #require(parts.url)
            let destination = try #require(PRHubOpenLink(url))
            #expect(destination.url.absoluteString == target)
            #expect(PRHubBuild.settingsURL.scheme == "prhub-debug")
            let feedbackURL = try #require(URL(string: "prhub-debug://feedback/fb_0123456789abcdef"))
            #expect(PRHubFeedbackLink(feedbackURL)?.chatID == "fb_0123456789abcdef")
            let setup = try SetupLink.parse(
                "prhub-debug://setup?worker=https%3A%2F%2Fpr-review.alex.workers.dev&code=7KQ2M9XA"
            )
            #expect(setup.code == "7KQ2M9XA")
        }
    #endif

    /// Guards the XcodeGen manifest (`app/project.yml`) that generates `PRHub/Info.plist`: Release (iOS + macOS) and
    /// iOS Debug must keep the shipping `prhub` / `prhub-pr` URL schemes, while macOS Debug isolates onto
    /// `prhub-debug` / `prhub-pr-debug` so local builds never compete with `/Applications/PRHub.app` in LaunchServices.
    @Test func projectSpecKeepsShippingURLSchemesForReleaseAndIsolatesMacDebug() throws {
        var repo = URL(filePath: #filePath)
        for _ in 0 ..< 4 {
            repo.deleteLastPathComponent()
        }
        // swiftlint:disable:next unit_test_no_io - the repo's own manifest is what this test is about
        let spec = try String(contentsOf: repo.appending(path: "app/project.yml"), encoding: .utf8)
        let lines = spec.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let prHubTarget = Self.yamlBlock(in: lines, header: "  PRHub:", indent: 2)
        #expect(!prHubTarget.isEmpty, "PRHub target present in app/project.yml")

        let urlTypes = Self.yamlBlock(in: prHubTarget, header: "        CFBundleURLTypes:", indent: 8)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(urlTypes.contains("- CFBundleURLName: setup"))
        #expect(urlTypes.contains("CFBundleURLSchemes: [$(PRHUB_URL_SCHEME)]"))
        #expect(urlTypes.contains("- CFBundleURLName: pull-request"))
        #expect(urlTypes.contains("CFBundleURLSchemes: [$(PRHUB_PR_URL_SCHEME)]"))

        let configs = Self.yamlBlock(in: prHubTarget, header: "      configs:", indent: 6)
        let release = Self.yamlMap(in: Self.yamlBlock(in: configs, header: "        Release:", indent: 8))
        let debug = Self.yamlMap(in: Self.yamlBlock(in: configs, header: "        Debug:", indent: 8))

        #expect(release["PRHUB_URL_SCHEME"] == PRHubFeedbackLink.scheme)
        #expect(release["PRHUB_PR_URL_SCHEME"] == PRHubOpenLink.scheme)
        #expect(
            release["PRHUB_URL_SCHEME[sdk=macosx*]"] == nil
                || release["PRHUB_URL_SCHEME[sdk=macosx*]"] == PRHubFeedbackLink.scheme
        )
        #expect(
            release["PRHUB_PR_URL_SCHEME[sdk=macosx*]"] == nil
                || release["PRHUB_PR_URL_SCHEME[sdk=macosx*]"] == PRHubOpenLink.scheme
        )

        #expect(debug["PRHUB_URL_SCHEME"] == PRHubFeedbackLink.scheme)
        #expect(debug["PRHUB_PR_URL_SCHEME"] == PRHubOpenLink.scheme)
        #expect(debug["PRHUB_URL_SCHEME[sdk=macosx*]"] == PRHubFeedbackLink.debugScheme)
        #expect(debug["PRHUB_PR_URL_SCHEME[sdk=macosx*]"] == PRHubOpenLink.debugScheme)
    }

    private static func yamlBlock(in lines: [String], header: String, indent: Int) -> [String] {
        guard let start = lines.firstIndex(where: { $0 == header }) else {
            return []
        }
        var block: [String] = []
        for line in lines[(start + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            let leadingSpaces = line.prefix(while: { $0 == " " }).count
            if leadingSpaces <= indent {
                break
            }
            block.append(line)
        }
        return block
    }

    private static func yamlMap(in lines: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else {
                continue
            }
            let key = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            result[key] = value
        }
        return result
    }
}
