import PRKitCore
import PRKitDesign
import SwiftUI

public extension AppStorage where Value == Handedness {
    /// The device's handedness preference, `.right` until someone switches it in Settings, the toolbar, or View menu.
    init(handednessIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .defaultValue, Handedness.storageKey, store: store)
    }
}

public extension EnvironmentValues {
    @Entry var handedness: Handedness = .defaultValue
}

public extension Handedness {
    var icon: AppIcon {
        switch self {
        case .right: .handednessRight
        case .left: .handednessLeft
        }
    }

    var primaryEdge: Edge {
        switch self {
        case .right: .trailing
        case .left: .leading
        }
    }

    var oppositeEdge: Edge {
        switch self {
        case .right: .leading
        case .left: .trailing
        }
    }

    var primaryHorizontalAlignment: HorizontalAlignment {
        switch self {
        case .right: .trailing
        case .left: .leading
        }
    }

    var primaryAlignment: Alignment {
        switch self {
        case .right: .trailing
        case .left: .leading
        }
    }
}

/// Settings' "Handedness" block: switches between right-handed and left-handed ergonomics across thumb-zone triage
/// controls, diff side panels, and unfolded split-pane PR review.
public struct HandednessSection: View {
    @AppStorage(handednessIn: nil) private var handedness

    public init() {}

    public var body: some View {
        PRPageBlock(
            "Handedness",
            note: "Aligns primary PR triage actions, floating diff controls, and split-pane layout to your preferred thumb side."
        ) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Picker("Handedness", selection: selectionBinding) {
                    ForEach(Handedness.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("settings-handedness-picker")

                HStack(spacing: Space.sm) {
                    Image(handedness.icon)
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .accessibilityHidden(true)
                    Text(summaryText)
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-handedness-summary")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(handedness.title)
        .accessibilityIdentifier("settings-handedness-section")
    }

    private var summaryText: String {
        switch handedness {
        case .right:
            "Primary triage actions and diff panels align to the right; unfolded split view keeps PR details on the right."
        case .left:
            "Primary triage actions and diff panels align to the left; unfolded split view keeps PR details on the left."
        }
    }

    private var selectionBinding: Binding<Handedness> {
        Binding(
            get: { handedness },
            set: { next in
                guard handedness != next else {
                    return
                }
                withAnimation(AppMotion.swap) { handedness = next }
            }
        )
    }
}

/// Quick toolbar toggle that flips right-handed and left-handed layout in one tap.
/// Carries both a title and an SF Symbol in `Label` so it renders cleanly in horizontal bars, macOS toolbars,
/// and iPhone Duo vertical rails and overflow menus.
public struct HandednessToggleButton: View {
    @AppStorage(handednessIn: nil) private var handedness
    private let identifier: String

    public init(identifier: String = "pr-handedness-toggle") {
        self.identifier = identifier
    }

    public var body: some View {
        Button {
            withAnimation(AppMotion.swap) {
                handedness = handedness.toggled
            }
        } label: {
            Label(handedness.shortTitle, systemImage: handedness.icon.symbol)
        }
        #if os(macOS)
        .help("\(handedness.switchTitle) (⌥⌘H)")
        #endif
        .accessibilityLabel(handedness.switchTitle)
        .accessibilityValue(handedness.title)
        .accessibilityIdentifier(identifier)
    }
}

#if os(macOS)
    /// View → Handedness commands (⌥⌘H) synchronized with Settings and the toolbar toggle.
    public struct MacHandednessCommands: Commands {
        @AppStorage private var handedness: Handedness

        public init(store: UserDefaults? = nil) {
            _handedness = AppStorage(wrappedValue: .defaultValue, Handedness.storageKey, store: store)
        }

        public var body: some Commands {
            CommandGroup(after: .toolbar) {
                Divider()
                Menu("Handedness") {
                    ForEach(Handedness.allCases) { option in
                        Button {
                            handedness = option
                        } label: {
                            if handedness == option {
                                Label(option.title, systemImage: AppIcon.done.symbol)
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                }
                Button(handedness.switchTitle) {
                    handedness = handedness.toggled
                }
                .keyboardShortcut("h", modifiers: [.command, .option])
            }
        }
    }
#endif
