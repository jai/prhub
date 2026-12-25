#if DEBUG
    import Foundation
    import PRHubCore
    import SwiftUI

    #if os(macOS)
        /// Change the existing window in place so tests can check views created under the previous appearance.
        struct FixtureAppearanceCommands: Commands {
            var body: some Commands {
                CommandGroup(after: .toolbar) {
                    Button("Toggle fixture appearance") {
                        guard let window = NSApp.keyWindow else { return }
                        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                        window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
                    }
                    .keyboardShortcut("a", modifiers: [.command, .shift, .option])
                }
            }
        }
    #endif

    /// Debug launch scenarios are built in PRHubCore; appearance stays with the app's views.
    enum PRHubFixtureLaunch {
        static let appearanceKey = "PRHubAppearance"

        static func colorScheme(_ defaults: UserDefaults = .standard) -> ColorScheme? {
            switch defaults.string(forKey: appearanceKey) {
            case "dark": .dark
            case "light": .light
            default: nil
            }
        }

        @MainActor static func environment() -> PRHubEnvironment? {
            PRHubFixtureEnvironment.environment(usage: { UsageAnalytics.live(defaults: $0) }, testFlightGroup: .current)
        }

        static var isFixtureLaunch: Bool {
            PRHubUITestResources.isFixtureLaunch
        }

        static var forcesCompactWidth: Bool {
            ProcessInfo.processInfo.arguments.contains("-PRHubCompactWidth")
        }
    }
#endif
