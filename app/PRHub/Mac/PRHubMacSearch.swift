import PRHubCore
import PRKit
import PRKitDesign
import SwiftUI

/// The Search button in the PRs window's toolbar, and Window → Search PRs (⇧⌘K): the phone's Search tab as a window
/// of its own on macOS. Clicking any result opens that PR directly in the PRs window.
struct PRHubMacSearch: View {
    static let windowID = "prhub-search"

    let environment: PRHubEnvironment
    @AppStorage(MacTextSize.key) private var textScale = MacTextSize.standard

    private var shown: PRHubEnvironment {
        environment.sample ?? environment
    }

    var body: some View {
        Group {
            if shown.connection.config?.isOn(.search) == true || shown.isSample {
                PRSearchView(model: shown.search) { ref in
                    shown.navigation.showPullRequest(ref)
                }
            } else {
                ContentUnavailableView(
                    "Search unavailable", systemImage: AppIcon.search.symbol,
                    description: Text("This Worker does not have PR search enabled.")
                )
                .accessibilityIdentifier("prhub-search-unavailable")
            }
        }
        .prKitEnvironment(shown.prs)
        .font(.appBody)
        .id(textScale)
        .frame(minWidth: 560, minHeight: 460)
    }
}
