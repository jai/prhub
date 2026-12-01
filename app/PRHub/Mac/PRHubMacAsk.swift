import PRHubCore
import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI

/// Standalone macOS window for a PR's Ask AI conversation, opened from `PRAskSheet`'s Pop out button.
/// Shares the exact same live `PRSession` with the PR page and scales live with View → Make Text Bigger / Smaller.
struct PRHubMacAsk: View {
    static let windowID = "prhub-ask"

    let environment: PRHubEnvironment
    let ref: PullRequestRef?

    private var shown: PRHubEnvironment {
        environment.sample ?? environment
    }

    var body: some View {
        Group {
            if let ref, shown.isSample || shown.connection.isPaired {
                PRAskWindowView(kit: shown.prs, ref: ref)
                    .id(ObjectIdentifier(shown.prs))
            } else {
                ContentUnavailableView(
                    "Ask AI unavailable", systemImage: AppIcon.awaitingReply.symbol,
                    description: Text("Open a pull request and pop out its Ask AI chat to view it here.")
                )
                .accessibilityIdentifier("prhub-ask-window-unavailable")
            }
        }
        .prKitEnvironment(shown.prs)
        .macTextScaled(defaultStyle: .footnote, rebuildsIdentity: false)
        .frame(minWidth: 440, minHeight: 420)
    }
}
